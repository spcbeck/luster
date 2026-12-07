require "compress/zlib"
require "./gpu_pixel_format"

module Luster
  module Codec
    # Pure-Crystal Khronos KTX2 container reader, writer, and header inspector.
    #
    # Supports `supercompressionScheme` 0 (None) and 3 (ZLIB) for uncompressed RGBA8/RGBA16F/RGBA32F
    # 2D textures and 6-face cubemaps with arbitrary mip chains, and inspects headers of any KTX2 file.
    module KTX2
      MAGIC = Bytes[0xAB, 0x4B, 0x54, 0x58, 0x20, 0x32, 0x30, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]

      enum Supercompression : UInt32
        None    = 0
        BasisLZ = 1
        Zstd    = 2
        Zlib    = 3

        def self.parse(str : String) : Supercompression
          case str.strip.downcase
          when "none", "0" then None
          when "zlib", "3" then Zlib
          else
            raise ValidationError.new("Unsupported KTX2 supercompression '#{str}' for encoding (expected none or zlib)")
          end
        end

        def label : String
          case self
          when None    then "none"
          when BasisLZ then "basis_lz"
          when Zstd    then "zstd"
          when Zlib    then "zlib"
          else              "unknown"
          end
        end
      end

      struct LevelIndexEntry
        getter byte_offset : UInt64
        getter byte_length : UInt64
        getter uncompressed_byte_length : UInt64

        def initialize(@byte_offset : UInt64, @byte_length : UInt64, @uncompressed_byte_length : UInt64)
        end
      end

      struct HeaderInfo
        getter width : Int32
        getter height : Int32
        getter depth : Int32
        getter layer_count : Int32
        getter face_count : Int32
        getter level_count : Int32
        getter vk_format : UInt32
        getter vk_format_name : String
        getter type_size : UInt32
        getter supercompression_raw : UInt32
        getter supercompression_name : String
        getter has_alpha : Bool
        getter channels : Int32
        getter bit_depth : Int32
        getter dfd_offset : UInt32
        getter dfd_length : UInt32
        getter kvd_offset : UInt32
        getter kvd_length : UInt32

        def initialize(
          @width : Int32,
          @height : Int32,
          @depth : Int32,
          @layer_count : Int32,
          @face_count : Int32,
          @level_count : Int32,
          @vk_format : UInt32,
          @vk_format_name : String,
          @type_size : UInt32,
          @supercompression_raw : UInt32,
          @supercompression_name : String,
          @has_alpha : Bool,
          @channels : Int32,
          @bit_depth : Int32,
          @dfd_offset : UInt32,
          @dfd_length : UInt32,
          @kvd_offset : UInt32,
          @kvd_length : UInt32,
        )
        end
      end

      struct Container
        getter width : Int32
        getter height : Int32
        getter face_count : Int32
        getter level_count : Int32
        getter pixel_format : GPUPixelFormat
        getter supercompression : Supercompression
        getter mip_levels : Array(Array(Image))
        getter kvd : Hash(String, String)

        def initialize(
          @width : Int32,
          @height : Int32,
          @face_count : Int32,
          @level_count : Int32,
          @pixel_format : GPUPixelFormat,
          @supercompression : Supercompression,
          @mip_levels : Array(Array(Image)),
          @kvd : Hash(String, String) = {} of String => String,
        )
        end
      end

      def self.looks_like_ktx2?(bytes : Bytes) : Bool
        bytes.size >= MAGIC.size && bytes[0, MAGIC.size] == MAGIC
      end

      def self.inspect(bytes : Bytes) : HeaderInfo
        raise FormatError.new("Truncated KTX2 header (#{bytes.size} bytes)") if bytes.size < 80
        raise FormatError.new("Invalid KTX2 magic identifier") unless looks_like_ktx2?(bytes)

        vk_format = read_u32(bytes, 12)
        type_size = read_u32(bytes, 16)
        width = read_u32(bytes, 20).to_i32
        height = Math.max(1, read_u32(bytes, 24).to_i32)
        depth = read_u32(bytes, 28).to_i32
        layer_count = read_u32(bytes, 32).to_i32
        face_count = Math.max(1, read_u32(bytes, 36).to_i32)
        level_count = Math.max(1, read_u32(bytes, 40).to_i32)
        supercomp_raw = read_u32(bytes, 44)
        dfd_offset = read_u32(bytes, 48)
        dfd_length = read_u32(bytes, 52)
        kvd_offset = read_u32(bytes, 56)
        kvd_length = read_u32(bytes, 60)

        raise FormatError.new("Invalid KTX2 width #{width}") if width <= 0

        supercomp_name = case supercomp_raw
                         when 0_u32 then "none"
                         when 1_u32 then "basis_lz"
                         when 2_u32 then "zstd"
                         when 3_u32 then "zlib"
                         else            "scheme_#{supercomp_raw}"
                         end

        vk_name, channels, bit_depth, has_alpha = describe_vk_format(vk_format, type_size)

        HeaderInfo.new(
          width: width,
          height: height,
          depth: depth,
          layer_count: layer_count,
          face_count: face_count,
          level_count: level_count,
          vk_format: vk_format,
          vk_format_name: vk_name,
          type_size: type_size,
          supercompression_raw: supercomp_raw,
          supercompression_name: supercomp_name,
          has_alpha: has_alpha,
          channels: channels,
          bit_depth: bit_depth,
          dfd_offset: dfd_offset,
          dfd_length: dfd_length,
          kvd_offset: kvd_offset,
          kvd_length: kvd_length
        )
      end

      def self.decode(bytes : Bytes, color_space : ColorSpace? = nil) : Container
        info = inspect(bytes)
        raise FormatError.new("Unsupported 3D KTX2 texture (depth=#{info.depth})") if info.depth > 1
        raise FormatError.new("Unsupported KTX2 texture array (layerCount=#{info.layer_count})") if info.layer_count > 1

        pixel_format = GPUPixelFormat.from_vk_format?(info.vk_format) ||
                       raise FormatError.new("Unsupported KTX2 vkFormat #{info.vk_format_name} (#{info.vk_format}); only RGBA8/RGBA16F/RGBA32F are decodable in pure Crystal")

        supercomp = case info.supercompression_raw
                    when 0_u32 then Supercompression::None
                    when 3_u32 then Supercompression::Zlib
                    when 1_u32
                      raise FormatError.new("KTX2 BasisLZ supercompression requires external BasisU decoder")
                    when 2_u32
                      raise FormatError.new("KTX2 Zstd supercompression is not supported by pure-Crystal stdlib (use zlib or none)")
                    else
                      raise FormatError.new("Unsupported KTX2 supercompression scheme #{info.supercompression_raw}")
                    end

        level_index_end = 80 + info.level_count * 24
        raise FormatError.new("Truncated KTX2 level index") if bytes.size < level_index_end

        levels = Array(LevelIndexEntry).new(info.level_count) do |lvl|
          base = 80 + lvl * 24
          LevelIndexEntry.new(
            read_u64(bytes, base),
            read_u64(bytes, base + 8),
            read_u64(bytes, base + 16)
          )
        end

        kvd = parse_kvd(bytes, info.kvd_offset, info.kvd_length)
        bpp = pixel_format.bytes_per_pixel
        cs = color_space || pixel_format.color_space

        mip_levels = Array(Array(Image)).new(info.level_count) do |lvl|
          entry = levels[lvl]
          offset = entry.byte_offset.to_i64
          length = entry.byte_length.to_i64
          raise FormatError.new("KTX2 mip level #{lvl} out of bounds") if offset < 0 || length < 0 || offset + length > bytes.size

          raw_slice = bytes[offset.to_i32, length.to_i32]
          level_bytes = if supercomp.zlib?
                          decompress_zlib(raw_slice, entry.uncompressed_byte_length.to_i32)
                        else
                          raw_slice
                        end

          mw = Math.max(1, info.width >> lvl)
          mh = Math.max(1, info.height >> lvl)
          face_size = mw * mh * bpp
          expected_total = face_size * info.face_count
          raise FormatError.new("KTX2 mip level #{lvl} payload too small (expected #{expected_total} bytes, got #{level_bytes.size})") if level_bytes.size < expected_total

          Array(Image).new(info.face_count) do |face|
            face_slice = level_bytes[face * face_size, face_size]
            pixel_format.raw_to_image(face_slice, mw, mh, cs)
          end
        end

        Container.new(
          width: info.width,
          height: info.height,
          face_count: info.face_count,
          level_count: info.level_count,
          pixel_format: pixel_format,
          supercompression: supercomp,
          mip_levels: mip_levels,
          kvd: kvd
        )
      end

      def self.encode(
        image : Image,
        io : IO,
        pixel_format : GPUPixelFormat? = nil,
        supercompression : Supercompression = Supercompression::None,
      ) : Nil
        fmt = pixel_format || GPUPixelFormat.for_color_space(image.color_space)
        encode([[image]], io, fmt, supercompression)
      end

      def self.encode(
        cubemap : Cubemap,
        io : IO,
        pixel_format : GPUPixelFormat? = nil,
        supercompression : Supercompression = Supercompression::None,
      ) : Nil
        fmt = pixel_format || GPUPixelFormat.for_color_space(cubemap.color_space)
        encode([cubemap.faces], io, fmt, supercompression)
      end

      # Encodes `[level][face]` mip levels into a spec-compliant Khronos KTX2 container.
      def self.encode(
        mip_levels : Array(Array(Image)),
        io : IO,
        pixel_format : GPUPixelFormat? = nil,
        supercompression : Supercompression = Supercompression::None,
      ) : Nil
        raise ValidationError.new("KTX2 requires at least 1 mip level") if mip_levels.empty?
        if supercompression.basis_lz? || supercompression.zstd?
          raise ValidationError.new("KTX2 encoding only supports 'none' or 'zlib' supercompression")
        end

        level_count = mip_levels.size
        face_count = mip_levels[0].size
        raise ValidationError.new("KTX2 face count must be 1 (2D) or 6 (cubemap), got #{face_count}") unless face_count == 1 || face_count == 6

        base_img = mip_levels[0][0]
        base_w = base_img.width
        base_h = base_img.height
        fmt = pixel_format || GPUPixelFormat.for_color_space(base_img.color_space)

        level_count.times do |lvl|
          faces = mip_levels[lvl]
          raise ValidationError.new("KTX2 mip level #{lvl} has #{faces.size} faces (expected #{face_count})") unless faces.size == face_count
          ew = Math.max(1, base_w >> lvl)
          eh = Math.max(1, base_h >> lvl)
          faces.each_with_index do |img, f|
            if img.width != ew || img.height != eh
              raise ValidationError.new("KTX2 mip #{lvl} face #{f} dimensions #{img.width}x#{img.height} do not match expected #{ew}x#{eh}")
            end
          end
        end

        dfd = build_dfd(fmt)
        kvd = build_kvd({
          "KTXorientation" => "rd",
          "KTXwriter"      => "luster #{Luster::VERSION}",
        })

        level_index_bytes = level_count * 24
        dfd_offset = 80 + level_index_bytes
        kvd_offset = dfd_offset + dfd.size
        # KTX2 spec: uncompressed level data must be aligned to lcm(typeSize * 4, 4) (at least 4 bytes).
        align = Math.max(4, fmt.bytes_per_pixel)
        data_start = align_up(kvd_offset + kvd.size, align)

        # Build payload bytes per level (stored smallest mip first in file body, indexed mip 0 first).
        raw_levels = Array(Bytes).new(level_count) do |lvl|
          buf = IO::Memory.new
          mip_levels[lvl].each do |face_img|
            buf.write(fmt.image_to_raw(face_img))
          end
          buf.to_slice
        end

        stored_levels = Array(Bytes).new(level_count) do |lvl|
          if supercompression.zlib?
            compress_zlib(raw_levels[lvl])
          else
            raw_levels[lvl]
          end
        end

        entries = Array(LevelIndexEntry?).new(level_count, nil)
        cursor = data_start.to_i64
        # Smallest mip first: level_count - 1 down to 0
        (level_count - 1).downto(0) do |lvl|
          cursor = align_up(cursor, align)
          payload = stored_levels[lvl]
          entries[lvl] = LevelIndexEntry.new(
            byte_offset: cursor.to_u64,
            byte_length: payload.size.to_u64,
            uncompressed_byte_length: raw_levels[lvl].size.to_u64
          )
          cursor += payload.size
        end

        # Write 80-byte header
        io.write(MAGIC)
        write_u32(io, fmt.vk_format)
        write_u32(io, fmt.type_size.to_u32)
        write_u32(io, base_w.to_u32)
        write_u32(io, base_h.to_u32)
        write_u32(io, 0_u32) # pixelDepth
        write_u32(io, 0_u32) # layerCount
        write_u32(io, face_count.to_u32)
        write_u32(io, level_count.to_u32)
        write_u32(io, supercompression.value)
        write_u32(io, dfd_offset.to_u32)
        write_u32(io, dfd.size.to_u32)
        write_u32(io, kvd_offset.to_u32)
        write_u32(io, kvd.size.to_u32)
        write_u64(io, 0_u64) # sgdByteOffset
        write_u64(io, 0_u64) # sgdByteLength

        # Write Level Index (mip 0 .. levelCount - 1)
        entries.each do |entry_opt|
          entry = entry_opt.not_nil!
          write_u64(io, entry.byte_offset)
          write_u64(io, entry.byte_length)
          write_u64(io, entry.uncompressed_byte_length)
        end

        # Write DFD and KVD
        io.write(dfd)
        io.write(kvd)

        # Write level payloads (smallest mip first) with exact alignment padding
        written_pos = kvd_offset.to_i64 + kvd.size.to_i64
        (level_count - 1).downto(0) do |lvl|
          entry = entries[lvl].not_nil!
          pad = entry.byte_offset.to_i64 - written_pos
          pad.times { io.write_byte(0_u8) } if pad > 0
          payload = stored_levels[lvl]
          io.write(payload)
          written_pos = entry.byte_offset.to_i64 + payload.size.to_i64
        end
      end

      private def self.build_dfd(fmt : GPUPixelFormat) : Bytes
        # Khronos DFD v1.3 basic block: 4-byte totalSize + 24-byte header + 4 * 16-byte sample descriptors = 92 bytes
        buf = Bytes.new(92, 0_u8)
        encode_u32(buf, 0, 92_u32)
        encode_u16(buf, 4, 0_u16)   # vendorId
        encode_u16(buf, 6, 0_u16)   # descriptorType
        encode_u16(buf, 8, 2_u16)   # versionNumber
        encode_u16(buf, 10, 88_u16) # descriptorBlockSize

        buf[12] = 1_u8                                           # colorModel = RGBSDA
        buf[13] = 1_u8                                           # colorPrimaries = BT709 / sRGB
        buf[14] = fmt == GPUPixelFormat::RGBA8SRGB ? 2_u8 : 1_u8 # transferFunction: 2=sRGB, 1=Linear
        buf[15] = 0_u8                                           # flags
        # bytesPlane[0] at offset 20
        buf[20] = fmt.bytes_per_pixel.to_u8

        bpc = fmt.bit_depth
        is_float = fmt == GPUPixelFormat::RGBA16F || fmt == GPUPixelFormat::RGBA32F
        channel_ids = [0_u8, 1_u8, 2_u8, 15_u8] # R, G, B, A

        channel_ids.each_with_index do |cid, idx|
          s_off = 28 + idx * 16
          bit_offset = (idx * bpc).to_u16
          encode_u16(buf, s_off, bit_offset)
          buf[s_off + 2] = (bpc - 1).to_u8
          # Bit 6 = signed (0x40), Bit 7 = float (0x80)
          buf[s_off + 3] = is_float ? (cid | 0xC0_u8) : cid
          if is_float
            encode_u32(buf, s_off + 8, (-1.0_f32).unsafe_as(UInt32))
            encode_u32(buf, s_off + 12, 1.0_f32.unsafe_as(UInt32))
          else
            encode_u32(buf, s_off + 8, 0_u32)
            encode_u32(buf, s_off + 12, 255_u32)
          end
        end

        buf
      end

      private def self.build_kvd(entries : Hash(String, String)) : Bytes
        io = IO::Memory.new
        entries.keys.sort.each do |key|
          val = entries[key]
          raw_len = key.bytesize + 1 + val.bytesize + 1
          write_u32(io, raw_len.to_u32)
          io.write(key.to_slice)
          io.write_byte(0_u8)
          io.write(val.to_slice)
          io.write_byte(0_u8)
          pad = (4 - (raw_len % 4)) % 4
          pad.times { io.write_byte(0_u8) }
        end
        io.to_slice
      end

      private def self.parse_kvd(bytes : Bytes, offset : UInt32, length : UInt32) : Hash(String, String)
        result = {} of String => String
        return result if length == 0_u32

        start = offset.to_i32
        finish = start + length.to_i32
        return result if start < 0 || finish > bytes.size

        pos = start
        while pos + 4 <= finish
          kv_len = read_u32(bytes, pos).to_i32
          pos += 4
          break if kv_len <= 0 || pos + kv_len > finish

          kv_slice = bytes[pos, kv_len]
          if nul_idx = kv_slice.index(0_u8)
            key = String.new(kv_slice[0, nul_idx])
            val_slice = kv_slice[(nul_idx + 1)..]
            val_end = val_slice.size
            val_end -= 1 if val_end > 0 && val_slice[val_end - 1] == 0_u8
            result[key] = String.new(val_slice[0, val_end])
          end

          padded = align_up(kv_len, 4)
          pos += padded
        end

        result
      end

      private def self.compress_zlib(data : Bytes) : Bytes
        io = IO::Memory.new
        Compress::Zlib::Writer.open(io) do |writer|
          writer.write(data)
        end
        io.to_slice
      end

      private def self.decompress_zlib(compressed : Bytes, expected_size : Int32) : Bytes
        io = IO::Memory.new(compressed)
        result = Compress::Zlib::Reader.open(io) do |reader|
          reader.getb_to_end
        end
        if expected_size > 0 && result.size < expected_size
          raise FormatError.new("KTX2 zlib decompression yielded #{result.size} bytes (expected #{expected_size})")
        end
        result
      rescue ex : Luster::Error
        raise ex
      rescue ex
        raise FormatError.new("Failed to decompress KTX2 zlib payload: #{ex.message}")
      end

      private def self.describe_vk_format(vk : UInt32, type_size : UInt32) : {String, Int32, Int32, Bool}
        case vk
        when   0_u32 then {"UNDEFINED", 4, 8, true}
        when  37_u32 then {"R8G8B8A8_UNORM", 4, 8, true}
        when  43_u32 then {"R8G8B8A8_SRGB", 4, 8, true}
        when  44_u32 then {"B8G8R8A8_UNORM", 4, 8, true}
        when  50_u32 then {"B8G8R8A8_SRGB", 4, 8, true}
        when  97_u32 then {"R16G16B16A16_SFLOAT", 4, 16, true}
        when 109_u32 then {"R32G32B32A32_SFLOAT", 4, 32, true}
        when 131_u32 then {"BC1_RGB_UNORM_BLOCK", 3, 8, false}
        when 133_u32 then {"BC1_RGBA_UNORM_BLOCK", 4, 8, true}
        when 137_u32 then {"BC3_UNORM_BLOCK", 4, 8, true}
        when 139_u32 then {"BC4_UNORM_BLOCK", 1, 8, false}
        when 141_u32 then {"BC5_UNORM_BLOCK", 2, 8, false}
        when 145_u32 then {"BC7_UNORM_BLOCK", 4, 8, true}
        when 146_u32 then {"BC7_SRGB_BLOCK", 4, 8, true}
        when 147_u32 then {"ETC2_R8G8B8_UNORM_BLOCK", 3, 8, false}
        when 148_u32 then {"ETC2_R8G8B8_SRGB_BLOCK", 3, 8, false}
        when 151_u32 then {"ETC2_R8G8B8A8_UNORM_BLOCK", 4, 8, true}
        when 152_u32 then {"ETC2_R8G8B8A8_SRGB_BLOCK", 4, 8, true}
        when 157_u32 then {"ASTC_4x4_UNORM_BLOCK", 4, 8, true}
        when 158_u32 then {"ASTC_4x4_SRGB_BLOCK", 4, 8, true}
        else              {"VK_FORMAT_#{vk}", 4, Math.max(8, type_size.to_i32 * 8), true}
        end
      end

      private def self.align_up(value : Int32, align : Int32) : Int32
        rem = value % align
        rem == 0 ? value : value + (align - rem)
      end

      private def self.align_up(value : Int64, align : Int32) : Int64
        rem = value % align
        rem == 0 ? value : value + (align - rem)
      end

      private def self.read_u32(bytes : Bytes, offset : Int32) : UInt32
        IO::ByteFormat::LittleEndian.decode(UInt32, bytes[offset, 4])
      end

      private def self.read_u64(bytes : Bytes, offset : Int32) : UInt64
        IO::ByteFormat::LittleEndian.decode(UInt64, bytes[offset, 8])
      end

      private def self.write_u32(io : IO, val : UInt32) : Nil
        io.write_bytes(val, IO::ByteFormat::LittleEndian)
      end

      private def self.write_u64(io : IO, val : UInt64) : Nil
        io.write_bytes(val, IO::ByteFormat::LittleEndian)
      end

      private def self.encode_u16(buf : Bytes, offset : Int32, val : UInt16) : Nil
        IO::ByteFormat::LittleEndian.encode(val, buf[offset, 2])
      end

      private def self.encode_u32(buf : Bytes, offset : Int32, val : UInt32) : Nil
        IO::ByteFormat::LittleEndian.encode(val, buf[offset, 4])
      end
    end
  end
end
