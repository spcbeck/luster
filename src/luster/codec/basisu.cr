require "file_utils"
require "json"

module Luster
  # BasisU KTX2 supercompression encoding mode.
  enum Ktx2Mode
    Auto
    Uastc
    Etc1s
    Xuastc4x4
    Xuastc5x4
    Xuastc5x5
    Xuastc6x5
    Xuastc6x6
    Xuastc8x5
    Xuastc8x6
    Xuastc10x5
    Xuastc10x6
    Xuastc8x8
    Xuastc10x8
    Xuastc10x10
    Xuastc12x10
    Xuastc12x12
    UastcHdr4x4
    UastcHdr6x6i

    def self.parse(str : String) : self
      case str.strip.downcase
      when "auto"                            then Auto
      when "uastc"                           then Uastc
      when "etc1s"                           then Etc1s
      when "xuastc", "xuastc_6x6"            then Xuastc6x6
      when "xuastc_4x4"                      then Xuastc4x4
      when "xuastc_5x4"                      then Xuastc5x4
      when "xuastc_5x5"                      then Xuastc5x5
      when "xuastc_6x5"                      then Xuastc6x5
      when "xuastc_8x5"                      then Xuastc8x5
      when "xuastc_8x6"                      then Xuastc8x6
      when "xuastc_10x5"                     then Xuastc10x5
      when "xuastc_10x6"                     then Xuastc10x6
      when "xuastc_8x8"                      then Xuastc8x8
      when "xuastc_10x8"                     then Xuastc10x8
      when "xuastc_10x10"                    then Xuastc10x10
      when "xuastc_12x10"                    then Xuastc12x10
      when "xuastc_12x12"                    then Xuastc12x12
      when "uastc_hdr", "uastc_hdr_4x4"      then UastcHdr4x4
      when "uastc_hdr_6x6i", "uastc_hdr_6x6" then UastcHdr6x6i
      else
        raise ValidationError.new(
          "Unsupported ktx2_mode '#{str}' (expected auto, uastc, etc1s, xuastc[_WxH], uastc_hdr_4x4, or uastc_hdr_6x6i)"
        )
      end
    end

    def label : String
      case self
      in Auto         then "auto"
      in Uastc        then "uastc"
      in Etc1s        then "etc1s"
      in Xuastc4x4    then "xuastc_4x4"
      in Xuastc5x4    then "xuastc_5x4"
      in Xuastc5x5    then "xuastc_5x5"
      in Xuastc6x5    then "xuastc_6x5"
      in Xuastc6x6    then "xuastc_6x6"
      in Xuastc8x5    then "xuastc_8x5"
      in Xuastc8x6    then "xuastc_8x6"
      in Xuastc10x5   then "xuastc_10x5"
      in Xuastc10x6   then "xuastc_10x6"
      in Xuastc8x8    then "xuastc_8x8"
      in Xuastc10x8   then "xuastc_10x8"
      in Xuastc10x10  then "xuastc_10x10"
      in Xuastc12x10  then "xuastc_12x10"
      in Xuastc12x12  then "xuastc_12x12"
      in UastcHdr4x4  then "uastc_hdr_4x4"
      in UastcHdr6x6i then "uastc_hdr_6x6i"
      end
    end

    def hdr? : Bool
      self == UastcHdr4x4 || self == UastcHdr6x6i
    end

    def xuastc? : Bool
      case self
      when Xuastc4x4, Xuastc5x4, Xuastc5x5, Xuastc6x5, Xuastc6x6,
           Xuastc8x5, Xuastc8x6, Xuastc10x5, Xuastc10x6, Xuastc8x8,
           Xuastc10x8, Xuastc10x10, Xuastc12x10, Xuastc12x12
        true
      else
        false
      end
    end

    # Resolves whether UASTC should be used given whether the texture holds linear data.
    # Matches `facet`'s BasisU conventions: UASTC for normal/ORM/data maps, ETC1S for color.
    def uastc?(is_data : Bool) : Bool
      case self
      when Etc1s then false
      when Auto  then is_data
      else            true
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
    # BasisU (`UASTC` / `ETC1S` / `XUASTC` / `UASTC_HDR`) KTX2 encoder adapter.
    #
    # Probes for `toktx`, `basisu`, `ktx`, or `facet` on `PATH` so `luster` stays zero-C-dependency,
    # while allowing companion libraries (e.g. `geode` + `facet`) to register in-process encoder hooks.
    module BasisU
      BACKENDS = {"toktx", "basisu", "ktx", "facet"}

      class_property in_process_ldr_encoder : Proc(Image, Ktx2Mode, Bool, Bool, Int32, Bool, Bool, Bytes)? = nil
      class_property in_process_ldr_mips_encoder : Proc(Array(Image), Ktx2Mode, Bool, Bool, Int32, Bool, Bytes)? = nil
      class_property in_process_hdr_encoder : Proc(Array(Array(Image)), Ktx2Mode, Int32, Bool, Bytes)? = nil

      def self.supports_custom_mips?(mode : Ktx2Mode) : Bool
        mode.hdr? || !in_process_ldr_mips_encoder.nil? || !select_ldr_mips_backend(mode).nil?
      end

      def self.backend : String?
        BACKENDS.each do |bin|
          return bin if Process.find_executable(bin)
        end
        nil
      end

      def self.available? : Bool
        !in_process_ldr_encoder.nil? || !in_process_hdr_encoder.nil? || !backend.nil?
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
        if mode.hdr?
          encode_ktx2_hdr([[image]], io, mode: mode, quality: quality, gen_mips: gen_mips)
          return
        end

        if hook = in_process_ldr_encoder
          io.write(hook.call(image, mode, is_data, is_normal, quality, gen_mips, rdo))
          return
        end

        bin_name = select_ldr_backend(mode)
        unless bin_name
          raise FormatError.new("BasisU KTX2 encoding for mode '#{mode.label}' requires 'facet' (or 'toktx'/'basisu'/'ktx' for uastc/etc1s) on PATH")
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
            mode: mode,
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

      def self.encode_ktx2(
        mips : Array(Image),
        io : IO,
        mode : Ktx2Mode = Ktx2Mode::Auto,
        is_data : Bool = false,
        is_normal : Bool = false,
        quality : Int32 = 85,
        rdo : Bool = true,
      ) : Nil
        Binary.validate_mip_chain(mips.map { |lvl| [lvl] }, "BasisU")

        if mode.hdr?
          encode_ktx2_hdr(mips.map { |lvl| [lvl] }, io, mode: mode, quality: quality, gen_mips: mips.size > 1)
          return
        end

        if mips.size == 1
          encode_ktx2(
            mips[0],
            io,
            mode: mode,
            is_data: is_data,
            is_normal: is_normal,
            quality: quality,
            gen_mips: false,
            rdo: rdo
          )
          return
        end

        if hook = in_process_ldr_mips_encoder
          io.write(hook.call(mips, mode, is_data, is_normal, quality, rdo))
          return
        end

        bin_name = select_ldr_mips_backend(mode)
        unless bin_name
          raise FormatError.new("BasisU KTX2 custom mip encoding for mode '#{mode.label}' requires 'basisu' (or 'toktx' for uastc/etc1s) on PATH or an in-process mip encoder hook")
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

        tmp_dir = File.tempname("luster_basisu_mips_")
        Dir.mkdir_p(tmp_dir)
        begin
          out_ktx2 = File.join(tmp_dir, "output.ktx2")
          cmd_args = if bin_name == "basisu"
                       in_dds = File.join(tmp_dir, "input_mips.dds")
                       src_pf = is_data ? GPUPixelFormat::RGBA8Unorm : GPUPixelFormat::RGBA8SRGB
                       File.open(in_dds, "wb") do |file|
                         DDS.encode(mips.map { |lvl| [lvl] }, file, pixel_format: src_pf)
                       end
                       build_mips_backend_args(
                         bin_name: bin_name,
                         inputs: [in_dds],
                         out_ktx2: out_ktx2,
                         use_uastc: use_uastc,
                         is_data: is_data,
                         quality: q,
                         uastc_level: uastc_level,
                         etc1s_qlevel: etc1s_qlevel,
                         rdo: rdo,
                         mode: mode
                       )
                     else
                       mip_pngs = Array(String).new(mips.size) do |idx|
                         mip_path = File.join(tmp_dir, "mip_#{idx}.png")
                         encode_img = ensure_color_space_tag(mips[idx], is_data)
                         Luster.write(mip_path, encode_img, format: Format::PNG, bit_depth: 8, png_compression: PngCompression::Fast)
                         mip_path
                       end
                       build_mips_backend_args(
                         bin_name: bin_name,
                         inputs: mip_pngs,
                         out_ktx2: out_ktx2,
                         use_uastc: use_uastc,
                         is_data: is_data,
                         quality: q,
                         uastc_level: uastc_level,
                         etc1s_qlevel: etc1s_qlevel,
                         rdo: rdo,
                         mode: mode
                       )
                     end

          out_io = IO::Memory.new
          err_io = IO::Memory.new
          status = Process.run(bin_path, args: cmd_args, output: out_io, error: err_io)
          unless status.success? && File.file?(out_ktx2) && File.size(out_ktx2) > 0
            detail = err_io.to_s.strip
            detail = out_io.to_s.strip if detail.empty?
            raise FormatError.new("#{bin_name} BasisU KTX2 custom-mip encoding failed (exit #{status.exit_code})#{detail.empty? ? "" : ": #{detail}"}")
          end

          encoded = Luster.read_file_bytes(out_ktx2, action: "read")
          io.write(encoded)
        ensure
          FileUtils.rm_rf(tmp_dir) if Dir.exists?(tmp_dir)
        end
      end

      def self.encode_ktx2(
        mips : Array(Image),
        mode : Ktx2Mode = Ktx2Mode::Auto,
        is_data : Bool = false,
        is_normal : Bool = false,
        quality : Int32 = 85,
        rdo : Bool = true,
      ) : Bytes
        io = IO::Memory.new
        encode_ktx2(
          mips,
          io,
          mode: mode,
          is_data: is_data,
          is_normal: is_normal,
          quality: quality,
          rdo: rdo
        )
        io.to_slice
      end

      def self.encode_ktx2_hdr(
        mip_levels : Array(Array(Image)),
        io : IO,
        mode : Ktx2Mode = Ktx2Mode::UastcHdr4x4,
        quality : Int32 = 85,
        gen_mips : Bool = true,
      ) : Nil
        unless mode.hdr?
          raise ValidationError.new("HDR KTX2 encoding requires uastc_hdr_4x4 or uastc_hdr_6x6i (got '#{mode.label}')")
        end

        if hook = in_process_hdr_encoder
          io.write(hook.call(mip_levels, mode, quality, gen_mips))
          return
        end

        facet_bin = Process.find_executable("facet") ||
                    raise FormatError.new("HDR KTX2 encoding ('#{mode.label}') requires 'facet' on PATH or an in-process encoder hook")

        tmp_dir = File.tempname("luster_basisu_hdr_")
        Dir.mkdir_p(tmp_dir)
        begin
          in_ktx2 = File.join(tmp_dir, "input_hdr.ktx2")
          out_ktx2 = File.join(tmp_dir, "output_hdr.ktx2")
          File.open(in_ktx2, "wb") do |file|
            KTX2.encode(mip_levels, file, GPUPixelFormat::RGBA32F, KTX2::Supercompression::None)
          end

          cmd_args = [
            "tex",
            in_ktx2,
            "-o", out_ktx2,
            "--format", "ktx2",
            "--ktx2-mode", mode.label,
            "--quality", quality.clamp(1, 100).to_s,
          ]
          out_io = IO::Memory.new
          err_io = IO::Memory.new
          status = Process.run(facet_bin, args: cmd_args, output: out_io, error: err_io)
          unless status.success? && File.file?(out_ktx2) && File.size(out_ktx2) > 0
            detail = err_io.to_s.strip
            detail = out_io.to_s.strip if detail.empty?
            raise FormatError.new("facet HDR BasisU KTX2 encoding failed (exit #{status.exit_code})#{detail.empty? ? "" : ": #{detail}"}")
          end

          encoded = Luster.read_file_bytes(out_ktx2, action: "read")
          io.write(encoded)
        ensure
          FileUtils.rm_rf(tmp_dir) if Dir.exists?(tmp_dir)
        end
      end

      def self.encode_ktx2_hdr(
        mip_levels : Array(Array(Image)),
        mode : Ktx2Mode = Ktx2Mode::UastcHdr4x4,
        quality : Int32 = 85,
        gen_mips : Bool = true,
      ) : Bytes
        io = IO::Memory.new
        encode_ktx2_hdr(mip_levels, io, mode: mode, quality: quality, gen_mips: gen_mips)
        io.to_slice
      end

      private def self.ensure_color_space_tag(image : Image, is_data : Bool) : Image
        if is_data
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
      end

      private def self.select_ldr_backend(mode : Ktx2Mode) : String?
        if mode.xuastc?
          return "facet" if Process.find_executable("facet")
          return "basisu" if Process.find_executable("basisu")
          return
        end
        backend
      end

      private def self.select_ldr_mips_backend(mode : Ktx2Mode) : String?
        return "basisu" if Process.find_executable("basisu")
        return "toktx" if !mode.xuastc? && Process.find_executable("toktx")
        nil
      end

      def self.build_mips_backend_args(
        bin_name : String,
        inputs : Array(String),
        out_ktx2 : String,
        use_uastc : Bool,
        is_data : Bool,
        quality : Int32,
        uastc_level : Int32,
        etc1s_qlevel : Int32,
        rdo : Bool,
        mode : Ktx2Mode = Ktx2Mode::Auto,
      ) : Array(String)
        case bin_name
        when "basisu"
          args = ["-ktx2"]
          if mode.xuastc?
            args << "-#{mode.label.sub("xuastc_", "xuastc_ldr_")}" << "-q" << quality.to_s
          elsif use_uastc
            args << "-uastc" << "-uastc_level" << uastc_level.to_s
            args << "-uastc_rdo_l" << "1.0" if rdo && !is_data
          else
            args << "-q" << etc1s_qlevel.to_s
          end
          args << (is_data ? "-linear" : "-srgb")
          args << "-output_file" << out_ktx2
          args.concat(inputs)
          args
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
          args << "--levels" << inputs.size.to_s
          args << out_ktx2
          args.concat(inputs)
          args
        else
          raise FormatError.new("Unsupported BasisU custom-mip backend '#{bin_name}'")
        end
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
        mode : Ktx2Mode = Ktx2Mode::Auto,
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
          if mode.xuastc?
            args << "-#{mode.label.sub("xuastc_", "xuastc_ldr_")}" << "-q" << quality.to_s
          elsif use_uastc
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
          mode_arg = mode.xuastc? ? mode.label : (use_uastc ? "uastc" : "etc1s")
          [
            "tex",
            in_png,
            "-o", out_ktx2,
            "--format", "ktx2",
            "--ktx2-mode", mode_arg,
            "--quality", quality.to_s,
          ]
        else
          raise FormatError.new("Unsupported BasisU backend '#{bin_name}'")
        end
      end
    end
  end
end
