require "file_utils"
require "./binary"
require "./dds"
require "./gpu_pixel_format"

module Luster
  module Codec
    # Encodes pre-baked 2D and cubemap mipmap chains directly into GPU block-compressed
    # payloads (`BC7`, `ETC2_RGB8`, `ETC2_RGBA8`) preserving every supplied mip level.
    #
    # Uses an optional in-process encoder hook for companion libraries/tests, or delegates
    # to `basisu` (Basis Universal >= 2.0) on `PATH` so `luster` stays zero-C-dependency.
    module BlockEncoder
      KTX1_MAGIC = Bytes[0xAB, 0x4B, 0x54, 0x58, 0x20, 0x31, 0x31, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]

      class_property in_process_block_encoder : Proc(Array(Array(Image)), GPUPixelFormat, Int32, Array(Array(Bytes)))? = nil

      def self.available? : Bool
        !in_process_block_encoder.nil? || !Process.find_executable("basisu").nil?
      end

      def self.encode_blocks(
        mip_levels : Array(Array(Image)),
        pixel_format : GPUPixelFormat,
        quality : Int32 = 90,
      ) : Array(Array(Bytes))
        unless pixel_format.block_compressed?
          raise ValidationError.new("BlockEncoder requires a block-compressed GPUPixelFormat (got #{pixel_format.label})")
        end

        base_w, base_h, level_count, face_count = Binary.validate_mip_chain(mip_levels, "BlockEncoder")
        q = quality.clamp(1, 100)

        if hook = in_process_block_encoder
          result = hook.call(mip_levels, pixel_format, q)
          validate_block_payloads(result, base_w, base_h, level_count, face_count, pixel_format)
          return result
        end

        basisu_bin = Process.find_executable("basisu") ||
                     raise FormatError.new("Block-compressed #{pixel_format.label} encoding requires 'basisu' (Basis Universal >= 2.0) on PATH or an in-process block encoder hook")

        tmp_dir = File.tempname("luster_block_")
        Dir.mkdir_p(tmp_dir)
        begin
          out_levels = Array(Array(Bytes)).new(level_count) { Array(Bytes).new(face_count, Bytes.empty) }
          src_pf = pixel_format.srgb? ? GPUPixelFormat::RGBA8SRGB : GPUPixelFormat::RGBA8Unorm

          face_count.times do |face_idx|
            face_mips = Array(Array(Image)).new(level_count) { |lvl| [mip_levels[lvl][face_idx]] }
            in_dds = File.join(tmp_dir, "in_f#{face_idx}.dds")
            File.open(in_dds, "wb") do |file|
              DDS.encode(face_mips, file, pixel_format: src_pf)
            end

            face_blocks = if pixel_format.bc7?
                            encode_face_bc7(basisu_bin, tmp_dir, face_idx, in_dds, base_w, base_h, level_count, pixel_format, q)
                          else
                            encode_face_etc2(basisu_bin, tmp_dir, face_idx, in_dds, base_w, base_h, level_count, pixel_format, q)
                          end

            level_count.times do |lvl|
              out_levels[lvl][face_idx] = face_blocks[lvl]
            end
          end

          out_levels
        ensure
          FileUtils.rm_rf(tmp_dir) if Dir.exists?(tmp_dir)
        end
      end

      def self.build_bc7_dds_args(
        in_dds : String,
        out_dds : String,
        pixel_format : GPUPixelFormat,
        quality : Int32,
      ) : Array(String)
        q = quality.clamp(1, 100)
        args = [
          "-dds",
          "-dds_format", "BC7",
          pixel_format.srgb? ? "-srgb" : "-linear",
        ]
        if q <= 50
          args << "-dds_bc7f" << "-dds_bc7f_level" << "0"
        elsif q <= 75
          args << "-dds_bc7f" << "-dds_bc7f_level" << "1"
        elsif q <= 90
          args << "-dds_bc7e_scalar" << "-dds_bc7e_scalar_level" << "2"
        else
          args << "-dds_bc7e_scalar" << "-dds_bc7e_scalar_level" << "4"
        end
        args << "-output_file" << out_dds << in_dds
        args
      end

      def self.build_etc2_uastc_args(
        in_dds : String,
        out_ktx2 : String,
        pixel_format : GPUPixelFormat,
        uastc_level : Int32,
      ) : Array(String)
        [
          "-ktx2",
          "-uastc",
          "-uastc_level", uastc_level.to_s,
          "-ktx2_no_zstandard",
          pixel_format.srgb? ? "-srgb" : "-linear",
          "-output_file", out_ktx2,
          in_dds,
        ]
      end

      def self.extract_dds_block_levels(
        bytes : Bytes,
        base_w : Int32,
        base_h : Int32,
        level_count : Int32,
        pixel_format : GPUPixelFormat,
      ) : Array(Bytes)
        info = DDS.inspect(bytes)
        expected_dxgi = pixel_format.dxgi_format
        unless info.data_offset == 148 &&
               info.dxgi_format == expected_dxgi &&
               info.width == base_w &&
               info.height == base_h &&
               info.level_count == level_count
          raise FormatError.new(
            "Unexpected basisu BC7 DDS output (got #{info.width}x#{info.height}, #{info.level_count} levels, dxgi=#{info.dxgi_format}, data_offset=#{info.data_offset}; expected #{base_w}x#{base_h}, #{level_count} levels, dxgi=#{expected_dxgi}, data_offset=148)"
          )
        end

        levels = Array(Bytes).new(level_count)
        pos = info.data_offset
        level_count.times do |lvl|
          mw = Math.max(1, base_w >> lvl)
          mh = Math.max(1, base_h >> lvl)
          lvl_size = pixel_format.level_byte_size(mw, mh)
          if lvl_size > bytes.size - pos
            raise FormatError.new("Truncated basisu BC7 DDS payload at mip level #{lvl} (expected #{lvl_size} bytes)")
          end
          levels << bytes[pos, lvl_size]
          pos += lvl_size
        end

        levels
      end

      def self.extract_ktx1_block_levels(
        bytes : Bytes,
        base_w : Int32,
        base_h : Int32,
        level_count : Int32,
        pixel_format : GPUPixelFormat,
      ) : Array(Bytes)
        raise FormatError.new("Truncated KTX1 header (#{bytes.size} bytes)") if bytes.size < 64
        raise FormatError.new("Invalid KTX1 magic identifier") unless bytes[0, KTX1_MAGIC.size] == KTX1_MAGIC

        endianness = Binary.read_u32(bytes, 12)
        raise FormatError.new("Unsupported KTX1 endianness 0x#{endianness.to_s(16)}") unless endianness == 0x04030201_u32

        width = Binary.read_u32(bytes, 36).to_i32
        height = Binary.read_u32(bytes, 40).to_i32
        levels_in_file = Binary.read_u32(bytes, 56).to_i32
        kvd_len = Binary.read_u32(bytes, 60).to_i64

        unless width == base_w && height == base_h && levels_in_file == level_count
          raise FormatError.new(
            "Unexpected basisu KTX1 output (got #{width}x#{height}, #{levels_in_file} levels; expected #{base_w}x#{base_h}, #{level_count} levels)"
          )
        end

        if kvd_len < 0_i64 || 64_i64 + kvd_len > bytes.size.to_i64
          raise FormatError.new("Truncated KTX1 key-value metadata section")
        end

        levels = Array(Bytes).new(level_count)
        pos = 64 + kvd_len.to_i32
        level_count.times do |lvl|
          raise FormatError.new("Truncated KTX1 mip #{lvl} imageSize field") if bytes.size - pos < 4
          img_size = Binary.read_u32(bytes, pos).to_i64
          pos += 4

          mw = Math.max(1, base_w >> lvl)
          mh = Math.max(1, base_h >> lvl)
          expected_size = pixel_format.level_byte_size(mw, mh).to_i64
          unless img_size == expected_size
            raise FormatError.new("Unexpected KTX1 mip #{lvl} payload size #{img_size} bytes (expected #{expected_size})")
          end
          if img_size > (bytes.size - pos).to_i64
            raise FormatError.new("Truncated KTX1 mip #{lvl} payload (expected #{img_size} bytes)")
          end

          size_i32 = img_size.to_i32
          levels << bytes[pos, size_i32]
          padded = (size_i32 + 3) & ~3
          pos += padded
        end

        levels
      end

      private def self.encode_face_bc7(
        basisu_bin : String,
        tmp_dir : String,
        face_idx : Int32,
        in_dds : String,
        base_w : Int32,
        base_h : Int32,
        level_count : Int32,
        pixel_format : GPUPixelFormat,
        quality : Int32,
      ) : Array(Bytes)
        out_dds = File.join(tmp_dir, "out_f#{face_idx}.dds")
        args = build_bc7_dds_args(in_dds, out_dds, pixel_format, quality)
        run_basisu!(basisu_bin, args, out_dds, "#{pixel_format.label} DDS encoding")
        dds_bytes = Luster.read_file_bytes(out_dds, action: "read")
        extract_dds_block_levels(dds_bytes, base_w, base_h, level_count, pixel_format)
      end

      private def self.encode_face_etc2(
        basisu_bin : String,
        tmp_dir : String,
        face_idx : Int32,
        in_dds : String,
        base_w : Int32,
        base_h : Int32,
        level_count : Int32,
        pixel_format : GPUPixelFormat,
        quality : Int32,
      ) : Array(Bytes)
        uastc_level = if quality <= 40
                        0
                      elsif quality <= 75
                        1
                      elsif quality <= 90
                        2
                      else
                        3
                      end
        tmp_ktx2 = File.join(tmp_dir, "tmp_uastc_f#{face_idx}.ktx2")
        uastc_args = build_etc2_uastc_args(in_dds, tmp_ktx2, pixel_format, uastc_level)
        run_basisu!(basisu_bin, uastc_args, tmp_ktx2, "#{pixel_format.label} UASTC staging")

        export_fmt = case pixel_format
                     when GPUPixelFormat::ETC2RGB8Unorm, GPUPixelFormat::ETC2RGB8SRGB
                       "ETC1"
                     else
                       "ETC2"
                     end
        tmp_ktx1 = File.join(tmp_dir, "tmp_etc_f#{face_idx}.ktx")
        export_args = ["-export_ktx", export_fmt, "-output_file", tmp_ktx1, tmp_ktx2]
        run_basisu!(basisu_bin, export_args, tmp_ktx1, "#{pixel_format.label} KTX1 export")

        ktx1_bytes = Luster.read_file_bytes(tmp_ktx1, action: "read")
        extract_ktx1_block_levels(ktx1_bytes, base_w, base_h, level_count, pixel_format)
      end

      private def self.run_basisu!(basisu_bin : String, args : Array(String), expected_output : String, label : String) : Nil
        out_io = IO::Memory.new
        err_io = IO::Memory.new
        status = Process.run(basisu_bin, args: args, output: out_io, error: err_io)
        unless status.success? && File.file?(expected_output) && File.size(expected_output) > 0
          detail = err_io.to_s.strip
          detail = out_io.to_s.strip if detail.empty?
          raise FormatError.new("basisu #{label} failed (exit #{status.exit_code})#{detail.empty? ? "" : ": #{detail}"}")
        end
      end

      private def self.validate_block_payloads(
        result : Array(Array(Bytes)),
        base_w : Int32,
        base_h : Int32,
        level_count : Int32,
        face_count : Int32,
        pixel_format : GPUPixelFormat,
      ) : Nil
        unless result.size == level_count
          raise FormatError.new("Block encoder returned #{result.size} mip levels (expected #{level_count})")
        end
        level_count.times do |lvl|
          faces = result[lvl]
          unless faces.size == face_count
            raise FormatError.new("Block encoder returned #{faces.size} faces at mip #{lvl} (expected #{face_count})")
          end
          mw = Math.max(1, base_w >> lvl)
          mh = Math.max(1, base_h >> lvl)
          expected_size = pixel_format.level_byte_size(mw, mh)
          face_count.times do |face_idx|
            actual_size = faces[face_idx].size
            unless actual_size == expected_size
              raise FormatError.new("Block encoder returned #{actual_size} bytes for mip #{lvl} face #{face_idx} (expected #{expected_size})")
            end
          end
        end
      end
    end
  end
end
