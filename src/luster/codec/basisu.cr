require "file_utils"
require "json"

module Luster
  # BasisU KTX2 supercompression encoding mode.
  enum Ktx2Mode
    Auto
    Uastc
    Etc1s

    def self.parse(str : String) : self
      case str.strip.downcase
      when "auto"  then Auto
      when "uastc" then Uastc
      when "etc1s" then Etc1s
      else
        raise ValidationError.new("Unsupported ktx2_mode '#{str}' (expected auto, uastc, or etc1s)")
      end
    end

    def label : String
      case self
      in Auto  then "auto"
      in Uastc then "uastc"
      in Etc1s then "etc1s"
      end
    end

    # Resolves whether UASTC should be used given whether the texture holds linear data.
    # Matches `facet`'s BasisU conventions: UASTC for normal/ORM/data maps, ETC1S for color.
    def uastc?(is_data : Bool) : Bool
      case self
      in Uastc then true
      in Etc1s then false
      in Auto  then is_data
      end
    end

    def to_json(json : JSON::Builder) : Nil
      json.string(label)
    end

    def self.new(pull : JSON::PullParser) : self
      parse(pull.read_string)
    end
  end

  module Codec
    # BasisU (`UASTC` / `ETC1S`) KTX2 encoder adapter.
    #
    # Probes for `toktx`, `basisu`, `ktx`, or `facet` on `PATH` so `luster` stays zero-C-dependency.
    module BasisU
      BACKENDS = {"toktx", "basisu", "ktx", "facet"}

      def self.backend : String?
        BACKENDS.each do |bin|
          return bin if Process.find_executable(bin)
        end
        nil
      end

      def self.available? : Bool
        !backend.nil?
      end

      def self.encode_ktx2(
        image : Image,
        io : IO,
        mode : Ktx2Mode = Ktx2Mode::Auto,
        is_data : Bool = false,
        is_normal : Bool = false,
        quality : Int32 = 85,
        gen_mips : Bool = true,
        max_levels : Int32? = nil,
        rdo : Bool = true,
      ) : Nil
        bin_name = backend
        unless bin_name
          raise FormatError.new("BasisU KTX2 encoding requires 'toktx', 'basisu', 'ktx', or 'facet' on PATH, but none was found")
        end

        bin_path = Process.find_executable(bin_name) ||
                   raise FormatError.new("BasisU KTX2 backend '#{bin_name}' disappeared from PATH")

        use_uastc = mode.uastc?(is_data)
        q = quality.clamp(1, 100)
        uastc_level = if q <= 40
                        0
                      elsif q <= 75
                        1
                      elsif q <= 90
                        2
                      else
                        3
                      end
        etc1s_qlevel = (1 + (q * 254) // 100).clamp(1, 255)

        tmp_dir = File.tempname("luster_basisu_")
        Dir.mkdir_p(tmp_dir)
        begin
          png_name = if is_normal
                       "input_normal.png"
                     elsif is_data
                       "input_orm.png"
                     else
                       "input_albedo.png"
                     end
          in_png = File.join(tmp_dir, png_name)
          out_ktx2 = File.join(tmp_dir, "output.ktx2")

          # Ensure 8-bit PNG reflects the requested color space semantics for the external encoder.
          encode_img = if is_data
                         if image.color_space.linear?
                           image
                         else
                           copy = image.clone
                           copy.color_space = ColorSpace::Linear
                           copy
                         end
                       elsif image.color_space.srgb?
                         image
                       else
                         copy = image.clone
                         copy.color_space = ColorSpace::SRGB
                         copy
                       end
          Luster.write(in_png, encode_img, format: Format::PNG, bit_depth: 8, png_compression: PngCompression::Fast)

          cmd_args = build_backend_args(
            bin_name: bin_name,
            in_png: in_png,
            out_ktx2: out_ktx2,
            use_uastc: use_uastc,
            is_data: is_data,
            quality: q,
            uastc_level: uastc_level,
            etc1s_qlevel: etc1s_qlevel,
            gen_mips: gen_mips,
            max_levels: max_levels,
            rdo: rdo
          )

          out_io = IO::Memory.new
          err_io = IO::Memory.new
          status = Process.run(bin_path, args: cmd_args, output: out_io, error: err_io)
          unless status.success? && File.file?(out_ktx2) && File.size(out_ktx2) > 0
            detail = err_io.to_s.strip
            detail = out_io.to_s.strip if detail.empty?
            raise FormatError.new("#{bin_name} BasisU KTX2 encoding failed (exit #{status.exit_code})#{detail.empty? ? "" : ": #{detail}"}")
          end

          encoded = Luster.read_file_bytes(out_ktx2, action: "read")
          io.write(encoded)
        ensure
          FileUtils.rm_rf(tmp_dir) if Dir.exists?(tmp_dir)
        end
      end

      def self.encode_ktx2(
        image : Image,
        mode : Ktx2Mode = Ktx2Mode::Auto,
        is_data : Bool = false,
        is_normal : Bool = false,
        quality : Int32 = 85,
        gen_mips : Bool = true,
        max_levels : Int32? = nil,
        rdo : Bool = true,
      ) : Bytes
        io = IO::Memory.new
        encode_ktx2(
          image,
          io,
          mode: mode,
          is_data: is_data,
          is_normal: is_normal,
          quality: quality,
          gen_mips: gen_mips,
          max_levels: max_levels,
          rdo: rdo
        )
        io.to_slice
      end

      def self.build_backend_args(
        bin_name : String,
        in_png : String,
        out_ktx2 : String,
        use_uastc : Bool,
        is_data : Bool,
        quality : Int32,
        uastc_level : Int32,
        etc1s_qlevel : Int32,
        gen_mips : Bool,
        max_levels : Int32?,
        rdo : Bool,
      ) : Array(String)
        case bin_name
        when "toktx"
          args = [
            "--t2",
            "--encode", use_uastc ? "uastc" : "etc1s",
            "--assign_oetf", is_data ? "linear" : "srgb",
          ]
          if use_uastc
            args << "--uastc_quality" << uastc_level.to_s << "--zcmp" << "6"
            args << "--uastc_rdo_l" << "1.0" if rdo && !is_data
          else
            args << "--qlevel" << etc1s_qlevel.to_s
          end
          if gen_mips
            args << "--genmipmap"
            if lvls = max_levels
              args << "--levels" << lvls.to_s
            end
          end
          args << out_ktx2 << in_png
          args
        when "basisu"
          args = ["-ktx2"]
          if use_uastc
            args << "-uastc" << "-uastc_level" << uastc_level.to_s
            args << "-uastc_rdo_l" << "1.0" if rdo && !is_data
          else
            args << "-q" << etc1s_qlevel.to_s
          end
          args << "-linear" if is_data
          args << "-mipmap" if gen_mips
          args << "-output_file" << out_ktx2 << in_png
          args
        when "ktx"
          args = [
            "create",
            "--format", is_data ? "R8G8B8A8_UNORM" : "R8G8B8A8_SRGB",
            "--encode", use_uastc ? "uastc" : "basis-lz",
          ]
          if use_uastc
            args << "--zstd" << "6"
          else
            args << "--qlevel" << etc1s_qlevel.to_s
          end
          args << "--generate-mipmap" if gen_mips
          args << in_png << out_ktx2
          args
        when "facet"
          [
            "tex",
            in_png,
            "-o", out_ktx2,
            "--format", "ktx2",
            "--ktx2-mode", use_uastc ? "uastc" : "etc1s",
            "--quality", quality.to_s,
          ]
        else
          raise FormatError.new("Unsupported BasisU backend '#{bin_name}'")
        end
      end
    end
  end
end
