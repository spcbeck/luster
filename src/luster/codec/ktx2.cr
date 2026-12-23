require "compress/zlib"
require "./gpu_pixel_format"

module Luster
  module Codec
    # Pure-Crystal Khronos KTX2 container reader, writer, and header inspector.
    #
    # Supports `supercompressionScheme` 0 (None), 2 (Zstandard via optional `zstd` CLI), and 3 (ZLIB,
    # defaulting to `DEFAULT_ZLIB_LEVEL = 4` compressed across mip levels in parallel via `Luster::Parallel`)
    # for uncompressed RGBA8/RGBA16F/RGBA32F 2D textures and 6-face cubemaps with arbitrary mip chains,
    # and inspects headers of any KTX2 file.
    module KTX2
      MAGIC              = Bytes[0xAB, 0x4B, 0x54, 0x58, 0x20, 0x32, 0x30, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]
      DEFAULT_ZLIB_LEVEL = 4
      DEFAULT_ZSTD_LEVEL = 3

      class_property in_process_zstd_compressor : Proc(Bytes, Int32, Bytes)? = nil
      class_property in_process_zstd_decompressor : Proc(Bytes, Int32, Bytes)? = nil
      @@zstd_cli_mutex = Sync::Mutex.new

      enum Supercompression : UInt32
        None         = 0
        BasisLZ      = 1
        Zstd         = 2
        Zlib         = 3
        UastcHdr6x6i = 4

        def self.parse(str : String) : Supercompression
          case str.strip.downcase
          when "none", "0" then None
          when "zstd", "2" then Zstd
          when "zlib", "3" then Zlib
          else
            raise ValidationError.new("Unsupported KTX2 supercompression '#{str}' for encoding (expected none, zlib, or zstd)")
          end
        end

        def label : String
          case self
          when None         then "none"
          when BasisLZ      then "basis_lz"
          when Zstd         then "zstd"
          when Zlib         then "zlib"
          when UastcHdr6x6i then "uastc_hdr_6x6i"
          else                   "scheme_#{value}"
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
        getter? has_alpha : Bool
        getter channels : Int32
        getter bit_depth : Int32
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
          @kvd_offset : UInt32,
          @kvd_length : UInt32,
        )
        end
      end

      struct Container
        getter width : Int32
        getter height : Int32
        getter depth : Int32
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
          @depth : Int32 = 1,
        )
        end

        def to_texture_container : TextureContainer
          TextureContainer.new(
            format: Format::KTX2,
            width: @width,
            height: @height,
            depth: @depth,
            face_count: @face_count,
            level_count: @level_count,
            pixel_format: @pixel_format,
            mip_levels: @mip_levels,
            supercompression: @supercompression,
            kvd: @kvd
          )
        end
      end

      def self.looks_like_ktx2?(bytes : Bytes) : Bool
        bytes.size >= MAGIC.size && bytes[0, MAGIC.size] == MAGIC
      end

      def self.inspect(bytes : Bytes) : HeaderInfo
        raise FormatError.new("Truncated KTX2 header (#{bytes.size} bytes)") if bytes.size < 80
        raise FormatError.new("Invalid KTX2 magic identifier") unless looks_like_ktx2?(bytes)

        vk_format = Binary.read_u32(bytes, 12)
        type_size = Binary.read_u32(bytes, 16)
        width = Binary.checked_dimension(Binary.read_u32(bytes, 20), "KTX2 width")
        raw_height = Binary.read_u32(bytes, 24)
        raise FormatError.new("Invalid KTX2 height #{raw_height}") if raw_height > Int32::MAX.to_u32
        height = Math.max(1, raw_height.to_i32)
        raw_depth = Binary.read_u32(bytes, 28)
        raise FormatError.new("Invalid KTX2 depth #{raw_depth}") if raw_depth > Int32::MAX.to_u32
        depth = raw_depth.to_i32
        raw_layers = Binary.read_u32(bytes, 32)
        raise FormatError.new("Invalid KTX2 layerCount #{raw_layers}") if raw_layers > Int32::MAX.to_u32
        layer_count = raw_layers.to_i32
        raw_faces = Binary.read_u32(bytes, 36)
        raise FormatError.new("Invalid KTX2 faceCount #{raw_faces}") if raw_faces > Int32::MAX.to_u32
        face_count = Math.max(1, raw_faces.to_i32)
        raw_levels = Binary.read_u32(bytes, 40)
        raise FormatError.new("Invalid KTX2 levelCount #{raw_levels}") if raw_levels > Int32::MAX.to_u32
        level_count = Math.max(1, raw_levels.to_i32)
        supercomp_raw = Binary.read_u32(bytes, 44)
        dfd_offset = Binary.read_u32(bytes, 48)
        dfd_length = Binary.read_u32(bytes, 52)
        kvd_offset = Binary.read_u32(bytes, 56)
        kvd_length = Binary.read_u32(bytes, 60)

        supercomp_name = Supercompression.from_value?(supercomp_raw).try(&.label) || "scheme_#{supercomp_raw}"

        vk_name, channels, bit_depth, has_alpha = describe_vk_format(vk_format, type_size)
        if (vk_format == 0_u32 || vk_format == 1000066000_u32 || vk_format == 1000066004_u32) &&
           dfd_length >= 16_u32 && dfd_offset.to_i64 + 16_i64 <= bytes.size.to_i64
          color_model = bytes[dfd_offset.to_i32 + 12]
          case color_model
          when 163_u8 then vk_name = "BASIS_ETC1S"
          when 166_u8 then vk_name = "BASIS_UASTC"
          when 167_u8
            vk_name = "BASIS_UASTC_HDR_4X4"
            channels = 3
            bit_depth = 16
            has_alpha = false
          when 168_u8
            vk_name = "BASIS_UASTC_HDR_6X6I"
            channels = 3
            bit_depth = 16
            has_alpha = false
          when 169_u8
            vk_name = if dfd_length >= 20_u32 && dfd_offset.to_i64 + 18_i64 <= bytes.size.to_i64
                        bw = bytes[dfd_offset.to_i32 + 16].to_i32 + 1
                        bh = bytes[dfd_offset.to_i32 + 17].to_i32 + 1
                        "BASIS_XUASTC_LDR_#{bw}X#{bh}"
                      else
                        "BASIS_XUASTC_LDR"
                      end
          end
        end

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
          kvd_offset: kvd_offset,
          kvd_length: kvd_length
        )
      end

      def self.decode(bytes : Bytes, color_space : ColorSpace? = nil) : Container
        info = inspect(bytes)
        raise FormatError.new("Unsupported KTX2 texture array (layerCount=#{info.layer_count})") if info.layer_count > 1
        if info.depth > 0 && info.face_count > 1
          raise FormatError.new("Invalid 3D KTX2 cubemap (depth=#{info.depth}, faceCount=#{info.face_count})")
        end
        is_3d = info.depth > 0
        eff_depth = is_3d ? info.depth : 1

        pixel_format = GPUPixelFormat.from_vk_format?(info.vk_format)
        if pixel_format.nil? || pixel_format.block_compressed?
          raise FormatError.new("Unsupported KTX2 vkFormat #{info.vk_format_name} (#{info.vk_format}); only RGBA8/RGBA16F/RGBA32F are decodable in pure Crystal")
        end

        supercomp = Supercompression.from_value?(info.supercompression_raw) ||
                    raise FormatError.new("Unsupported KTX2 supercompression scheme #{info.supercompression_raw}")
        case supercomp
        when .none?, .zlib?
          # Supported natively in pure Crystal
        when .zstd?
          zstd_bin = in_process_zstd_decompressor.nil? ? find_zstd_executable(for_decode: true) : nil
        when .basis_lz?, .uastc_hdr6x6i?
          raise FormatError.new("KTX2 #{supercomp.label} supercompression requires external BasisU decoder")
        end

        level_index_end = 80_i64 + info.level_count.to_i64 * 24_i64
        raise FormatError.new("Truncated KTX2 level index") if bytes.size.to_i64 < level_index_end

        levels = Array(LevelIndexEntry).new(info.level_count) do |lvl|
          base = 80 + lvl * 24
          LevelIndexEntry.new(
            Binary.read_u64(bytes, base),
            Binary.read_u64(bytes, base + 8),
            Binary.read_u64(bytes, base + 16)
          )
        end

        kvd = parse_kvd(bytes, info.kvd_offset, info.kvd_length)
        bpp = pixel_format.bytes_per_pixel
        cs = color_space || pixel_format.color_space

        mip_levels = Array(Array(Image)).new(info.level_count) do |lvl|
          entry = levels[lvl]
          offset = entry.byte_offset
          length = entry.byte_length
          if offset > bytes.size.to_u64 || length > (bytes.size.to_u64 - offset) || length > Int32::MAX.to_u64
            raise FormatError.new("KTX2 mip level #{lvl} out of bounds")
          end
          if entry.uncompressed_byte_length > Int32::MAX.to_u64
            raise FormatError.new("KTX2 mip level #{lvl} uncompressed length exceeds Int32::MAX")
          end

          mw = Math.max(1, info.width >> lvl)
          mh = Math.max(1, info.height >> lvl)
          slice_count = is_3d ? Math.max(1, eff_depth >> lvl) : info.face_count
          face_size = Binary.checked_byte_size(mw, mh, bpp)
          expected_total = Binary.checked_byte_size(mw, mh, bpp, slice_count)

          raw_slice = bytes[offset.to_i32, length.to_i32]
          level_bytes = if supercomp.zlib? || supercomp.zstd?
                          if entry.uncompressed_byte_length > expected_total.to_u64
                            raise FormatError.new("KTX2 mip level #{lvl} uncompressed length #{entry.uncompressed_byte_length} exceeds expected #{expected_total} bytes")
                          end
                          expected_uncomp = entry.uncompressed_byte_length > 0_u64 ? entry.uncompressed_byte_length.to_i32 : expected_total
                          if supercomp.zlib?
                            decompress_zlib(raw_slice, expected_uncomp)
                          else
                            decompress_zstd(raw_slice, expected_uncomp, zstd_bin)
                          end
                        else
                          raw_slice
                        end

          raise FormatError.new("KTX2 mip level #{lvl} payload too small (expected #{expected_total} bytes, got #{level_bytes.size})") if level_bytes.size < expected_total

          Array(Image).new(slice_count) do |slice_idx|
            slice_data = level_bytes[slice_idx * face_size, face_size]
            pixel_format.raw_to_image(slice_data, mw, mh, cs)
          end
        end

        Container.new(
          width: info.width,
          height: info.height,
          depth: eff_depth,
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
        zlib_level : Int32 = DEFAULT_ZLIB_LEVEL,
        zstd_level : Int32 = DEFAULT_ZSTD_LEVEL,
        quality : Int32 = 90,
        target : Target? = nil,
      ) : Nil
        fmt = pixel_format || GPUPixelFormat.for_color_space(image.color_space)
        encode([[image]], io, fmt, supercompression, zlib_level, zstd_level, quality: quality, target: target)
      end

      def self.encode(
        cubemap : Cubemap,
        io : IO,
        pixel_format : GPUPixelFormat? = nil,
        supercompression : Supercompression = Supercompression::None,
        zlib_level : Int32 = DEFAULT_ZLIB_LEVEL,
        zstd_level : Int32 = DEFAULT_ZSTD_LEVEL,
        quality : Int32 = 90,
        target : Target? = nil,
      ) : Nil
        fmt = pixel_format || GPUPixelFormat.for_color_space(cubemap.color_space)
        encode([cubemap.faces], io, fmt, supercompression, zlib_level, zstd_level, quality: quality, target: target)
      end

      # Encodes a single 3D `Volume` into a spec-compliant Khronos KTX2 container (`pixelDepth >= 1`).
      def self.encode(
        volume : Volume,
        io : IO,
        pixel_format : GPUPixelFormat? = nil,
        supercompression : Supercompression = Supercompression::None,
        zlib_level : Int32 = DEFAULT_ZLIB_LEVEL,
        zstd_level : Int32 = DEFAULT_ZSTD_LEVEL,
      ) : Nil
        fmt = pixel_format || GPUPixelFormat.for_color_space(volume.color_space)
        encode([volume], io, fmt, supercompression, zlib_level, zstd_level)
      end

      # Encodes a 3D mipmap chain of `Volume` levels into a spec-compliant Khronos KTX2 container (`pixelDepth >= 1`).
      def self.encode(
        volumes : Array(Volume),
        io : IO,
        pixel_format : GPUPixelFormat? = nil,
        supercompression : Supercompression = Supercompression::None,
        zlib_level : Int32 = DEFAULT_ZLIB_LEVEL,
        zstd_level : Int32 = DEFAULT_ZSTD_LEVEL,
      ) : Nil
        validate_encode_compression(supercompression, zlib_level, zstd_level)
        zstd_bin = (supercompression.zstd? && in_process_zstd_compressor.nil?) ? find_zstd_executable : nil

        base_w, base_h, base_d, level_count = Binary.validate_volume_mip_chain(volumes, "KTX2")
        fmt = pixel_format || GPUPixelFormat.for_color_space(volumes[0].color_space)
        if fmt.block_compressed?
          raise ValidationError.new("Block-compressed pixel format '#{fmt.label}' is not supported for 3D KTX2 volumes")
        end
        mip_levels = volumes.map(&.slices)

        write_container(
          io: io,
          mip_levels: mip_levels,
          base_w: base_w,
          base_h: base_h,
          pixel_depth: base_d,
          face_count: 1,
          level_count: level_count,
          orientation: "rdi",
          fmt: fmt,
          supercompression: supercompression,
          zlib_level: zlib_level,
          zstd_level: zstd_level,
          zstd_bin: zstd_bin
        )
      end

      # Encodes `[level][face]` mip levels into a spec-compliant Khronos KTX2 container.
      def self.encode(
        mip_levels : Array(Array(Image)),
        io : IO,
        pixel_format : GPUPixelFormat? = nil,
        supercompression : Supercompression = Supercompression::None,
        zlib_level : Int32 = DEFAULT_ZLIB_LEVEL,
        zstd_level : Int32 = DEFAULT_ZSTD_LEVEL,
        quality : Int32 = 90,
        target : Target? = nil,
      ) : Nil
        validate_encode_compression(supercompression, zlib_level, zstd_level)
        zstd_bin = (supercompression.zstd? && in_process_zstd_compressor.nil?) ? find_zstd_executable : nil

        base_w, base_h, level_count, face_count = Binary.validate_mip_chain(mip_levels, "KTX2")
        base_img = mip_levels[0][0]
        fmt = pixel_format || GPUPixelFormat.for_color_space(base_img.color_space)

        write_container(
          io: io,
          mip_levels: mip_levels,
          base_w: base_w,
          base_h: base_h,
          pixel_depth: 0,
          face_count: face_count,
          level_count: level_count,
          orientation: "rd",
          fmt: fmt,
          supercompression: supercompression,
          zlib_level: zlib_level,
          zstd_level: zstd_level,
          zstd_bin: zstd_bin,
          quality: quality,
          target: target
        )
      end

      private def self.validate_encode_compression(
        supercompression : Supercompression,
        zlib_level : Int32,
        zstd_level : Int32,
      ) : Nil
        if supercompression.basis_lz? || supercompression.uastc_hdr6x6i?
          raise ValidationError.new("KTX2 encoding only supports 'none', 'zlib', or 'zstd' supercompression")
        end
        if supercompression.zlib? && !(0..9).includes?(zlib_level)
          raise ValidationError.new("KTX2 zlib_level must be between 0 and 9 (got #{zlib_level})")
        end
        if supercompression.zstd? && !(1..19).includes?(zstd_level)
          raise ValidationError.new("KTX2 zstd_level must be between 1 and 19 (got #{zstd_level})")
        end
      end

      private def self.write_container(
        io : IO,
        mip_levels : Array(Array(Image)),
        base_w : Int32,
        base_h : Int32,
        pixel_depth : Int32,
        face_count : Int32,
        level_count : Int32,
        orientation : String,
        fmt : GPUPixelFormat,
        supercompression : Supercompression,
        zlib_level : Int32,
        zstd_level : Int32,
        zstd_bin : String?,
        quality : Int32 = 90,
        target : Target? = nil,
      ) : Nil
        # Encode block payloads before emitting headers so backend errors fail cleanly.
        raw_levels = if fmt.block_compressed?
                       block_levels = BlockEncoder.encode_blocks(mip_levels, fmt, quality: quality)
                       Array(Bytes).new(level_count) do |lvl|
                         buf = IO::Memory.new
                         block_levels[lvl].each do |face_bytes|
                           buf.write(face_bytes)
                         end
                         buf.to_slice
                       end
                     else
                       Array(Bytes).new(level_count) do |lvl|
                         buf = IO::Memory.new
                         mip_levels[lvl].each do |img|
                           buf.write(fmt.image_to_raw(img))
                         end
                         buf.to_slice
                       end
                     end

        # Godot 4's KTX2 loader rejects VK_FORMAT_BC7_SRGB_BLOCK; keep sRGB block encoding
        # while tagging the container header/DFD as BC7_UNORM with linear transfer function.
        header_fmt = (target.try(&.godot4?) && fmt == GPUPixelFormat::BC7SRGB) ? GPUPixelFormat::BC7Unorm : fmt

        dfd = build_dfd(header_fmt)
        kvd = build_kvd({
          "KTXorientation" => orientation,
          "KTXwriter"      => "luster #{Luster::VERSION}",
        })

        level_index_bytes = level_count * 24
        dfd_offset = 80 + level_index_bytes
        kvd_offset = dfd_offset + dfd.size
        # KTX2 spec: uncompressed level data must be aligned to lcm(texelBlockSize, 4) (or 1 when supercompressed).
        align = if header_fmt.block_compressed?
                  supercompression.none? ? Math.max(4, header_fmt.bytes_per_block) : 1
                else
                  Math.max(4, header_fmt.bytes_per_pixel)
                end
        data_start = align_up(kvd_offset + kvd.size, align)

        stored_levels = compress_levels(raw_levels, supercompression, zlib_level, zstd_level, zstd_bin)

        entries = Array(LevelIndexEntry).new(level_count, LevelIndexEntry.new(0_u64, 0_u64, 0_u64))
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
        Binary.write_u32(io, header_fmt.vk_format)
        Binary.write_u32(io, header_fmt.type_size.to_u32)
        Binary.write_u32(io, base_w.to_u32)
        Binary.write_u32(io, base_h.to_u32)
        Binary.write_u32(io, pixel_depth.to_u32) # pixelDepth (0 for 2D/cubemap, >= 1 for 3D)
        Binary.write_u32(io, 0_u32)              # layerCount
        Binary.write_u32(io, face_count.to_u32)
        Binary.write_u32(io, level_count.to_u32)
        Binary.write_u32(io, supercompression.value)
        Binary.write_u32(io, dfd_offset.to_u32)
        Binary.write_u32(io, dfd.size.to_u32)
        Binary.write_u32(io, kvd_offset.to_u32)
        Binary.write_u32(io, kvd.size.to_u32)
        Binary.write_u64(io, 0_u64) # sgdByteOffset
        Binary.write_u64(io, 0_u64) # sgdByteLength

        # Write Level Index (mip 0 .. levelCount - 1)
        entries.each do |entry|
          Binary.write_u64(io, entry.byte_offset)
          Binary.write_u64(io, entry.byte_length)
          Binary.write_u64(io, entry.uncompressed_byte_length)
        end

        # Write DFD and KVD
        io.write(dfd)
        io.write(kvd)

        # Write level payloads (smallest mip first) with exact alignment padding
        written_pos = kvd_offset.to_i64 + kvd.size.to_i64
        (level_count - 1).downto(0) do |lvl|
          entry = entries[lvl]
          pad = entry.byte_offset.to_i64 - written_pos
          pad.times { io.write_byte(0_u8) } if pad > 0
          payload = stored_levels[lvl]
          io.write(payload)
          written_pos = entry.byte_offset.to_i64 + payload.size.to_i64
        end
      end

      private def self.build_dfd(fmt : GPUPixelFormat) : Bytes
        if fmt.block_compressed?
          return build_block_dfd(fmt)
        end

        # Khronos DFD v1.3 basic block: 4-byte totalSize + 24-byte header + 4 * 16-byte sample descriptors = 92 bytes
        buf = Bytes.new(92, 0_u8)
        Binary.encode_u32(buf, 0, 92_u32)
        Binary.encode_u16(buf, 4, 0_u16)   # vendorId
        Binary.encode_u16(buf, 6, 0_u16)   # descriptorType
        Binary.encode_u16(buf, 8, 2_u16)   # versionNumber
        Binary.encode_u16(buf, 10, 88_u16) # descriptorBlockSize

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
          Binary.encode_u16(buf, s_off, bit_offset)
          buf[s_off + 2] = (bpc - 1).to_u8
          # Bit 6 = signed (0x40), Bit 7 = float (0x80)
          buf[s_off + 3] = is_float ? (cid | 0xC0_u8) : cid
          if is_float
            Binary.encode_u32(buf, s_off + 8, (-1.0_f32).unsafe_as(UInt32))
            Binary.encode_u32(buf, s_off + 12, 1.0_f32.unsafe_as(UInt32))
          else
            Binary.encode_u32(buf, s_off + 8, 0_u32)
            Binary.encode_u32(buf, s_off + 12, 255_u32)
          end
        end

        buf
      end

      private def self.build_block_dfd(fmt : GPUPixelFormat) : Bytes
        is_etc2_rgba = fmt == GPUPixelFormat::ETC2RGBA8Unorm || fmt == GPUPixelFormat::ETC2RGBA8SRGB
        total_size = is_etc2_rgba ? 60 : 44
        buf = Bytes.new(total_size, 0_u8)
        Binary.encode_u32(buf, 0, total_size.to_u32)
        Binary.encode_u16(buf, 4, 0_u16)
        Binary.encode_u16(buf, 6, 0_u16)
        Binary.encode_u16(buf, 8, 2_u16)
        Binary.encode_u16(buf, 10, (total_size - 4).to_u16)

        buf[12] = fmt.bc7? ? 134_u8 : 161_u8 # colorModel: BC7=134, ETC2=161
        buf[13] = 1_u8                       # colorPrimaries = BT709 / sRGB
        buf[14] = fmt.srgb? ? 2_u8 : 1_u8    # transferFunction: 2=sRGB, 1=Linear
        buf[15] = 0_u8                       # flags
        buf[16] = 3_u8                       # texelBlockDimension[0] = 4-1
        buf[17] = 3_u8                       # texelBlockDimension[1] = 4-1
        buf[20] = fmt.bytes_per_block.to_u8  # bytesPlane[0]

        if is_etc2_rgba
          # Sample 0: Alpha (EAC, bits 0..63, channel 15, linear flag 0x10 for sRGB)
          Binary.encode_u16(buf, 28, 0_u16)
          buf[30] = 63_u8
          buf[31] = fmt.srgb? ? (15_u8 | 0x10_u8) : 15_u8
          Binary.encode_u32(buf, 36, 0_u32)
          Binary.encode_u32(buf, 40, UInt32::MAX)

          # Sample 1: RGB (ETC2, bits 64..127, channel 2)
          Binary.encode_u16(buf, 44, 64_u16)
          buf[46] = 63_u8
          buf[47] = 2_u8
          Binary.encode_u32(buf, 52, 0_u32)
          Binary.encode_u32(buf, 56, UInt32::MAX)
        elsif fmt.bc7?
          # Single 128-bit BC7 sample (bits 0..127, channel 0)
          Binary.encode_u16(buf, 28, 0_u16)
          buf[30] = 127_u8
          buf[31] = 0_u8
          Binary.encode_u32(buf, 36, 0_u32)
          Binary.encode_u32(buf, 40, UInt32::MAX)
        else
          # Single 64-bit ETC2 RGB8 sample (bits 0..63, channel 2)
          Binary.encode_u16(buf, 28, 0_u16)
          buf[30] = 63_u8
          buf[31] = 2_u8
          Binary.encode_u32(buf, 36, 0_u32)
          Binary.encode_u32(buf, 40, UInt32::MAX)
        end

        buf
      end

      private def self.build_kvd(entries : Hash(String, String)) : Bytes
        io = IO::Memory.new
        entries.keys.sort!.each do |key|
          val = entries[key]
          raw_len = key.bytesize + 1 + val.bytesize + 1
          Binary.write_u32(io, raw_len.to_u32)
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
        return result if offset > bytes.size.to_u32 || length > (bytes.size.to_u32 - offset)

        start = offset.to_i32
        finish = start + length.to_i32

        pos = start
        while pos + 4 <= finish
          kv_len = Binary.read_u32(bytes, pos).to_i32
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

      private def self.compress_levels(
        raw_levels : Array(Bytes),
        supercompression : Supercompression,
        zlib_level : Int32,
        zstd_level : Int32,
        zstd_bin : String? = nil,
      ) : Array(Bytes)
        return raw_levels if supercompression.none?

        stored = Array(Bytes).new(raw_levels.size, Bytes.empty)
        if supercompression.zlib?
          Parallel.each_index(raw_levels.size) do |lvl|
            stored[lvl] = compress_zlib(raw_levels[lvl], level: zlib_level)
          end
        elsif supercompression.zstd?
          if hook = in_process_zstd_compressor
            Parallel.each_index(raw_levels.size) do |lvl|
              stored[lvl] = hook.call(raw_levels[lvl], zstd_level)
            end
          else
            # Serialize zstd CLI invocations to avoid multi-threaded fork deadlocks.
            bin = zstd_bin || find_zstd_executable
            raw_levels.size.times do |lvl|
              stored[lvl] = compress_zstd(raw_levels[lvl], level: zstd_level, zstd_bin: bin)
            end
          end
        end
        stored
      end

      private def self.compress_zlib(data : Bytes, level : Int32 = DEFAULT_ZLIB_LEVEL) : Bytes
        io = IO::Memory.new
        Compress::Zlib::Writer.open(io, level: level) do |writer|
          writer.write(data)
        end
        io.to_slice
      end

      private def self.read_exact_stream(stream : IO, expected_size : Int32, label : String) : Bytes
        result = Bytes.new(expected_size)
        filled = 0
        while filled < expected_size
          read_len = stream.read(result[filled..])
          break if read_len == 0
          filled += read_len
        end
        if filled < expected_size
          raise FormatError.new("KTX2 #{label} decompression yielded #{filled} bytes (expected #{expected_size})")
        end
        extra = uninitialized UInt8[1]
        if stream.read(extra.to_slice) > 0
          raise FormatError.new("KTX2 #{label} decompression exceeded expected #{expected_size} bytes")
        end
        result
      end

      private def self.decompress_zlib(compressed : Bytes, expected_size : Int32) : Bytes
        io = IO::Memory.new(compressed)
        result = Bytes.empty
        Compress::Zlib::Reader.open(io) do |reader|
          result = read_exact_stream(reader, expected_size, "zlib")
        end
        result
      rescue ex : Luster::Error
        raise ex
      rescue ex
        raise FormatError.new("Failed to decompress KTX2 zlib payload: #{ex.message}")
      end

      private def self.find_zstd_executable(for_decode : Bool = false) : String
        Process.find_executable("zstd") || begin
          msg = "KTX2 zstd supercompression requires the 'zstd' CLI on PATH (install zstd or use --supercompression zlib/none)"
          raise for_decode ? FormatError.new(msg) : Error.new(msg)
        end
      end

      private def self.run_zstd_pipe(zstd_bin : String, args : Array(String), input_bytes : Bytes, & : IO -> Nil) : {Process::Status, String}
        @@zstd_cli_mutex.synchronize do
          proc = Process.new(zstd_bin, args, input: Process::Redirect::Pipe, output: Process::Redirect::Pipe, error: Process::Redirect::Pipe)
          writer_done = Channel(Nil).new(1)
          err_ch = Channel(String).new(1)

          spawn do
            proc.input.write(input_bytes)
          rescue IO::Error
          ensure
            begin
              proc.input.close
            rescue IO::Error
            end
            writer_done.send(nil)
          end

          spawn do
            err_ch.send(proc.error.gets_to_end)
          rescue IO::Error
            err_ch.send("")
          ensure
            begin
              proc.error.close
            rescue IO::Error
            end
          end

          begin
            yield proc.output
          rescue ex
            begin
              proc.terminate
            rescue
            end
            begin
              proc.output.close
            rescue IO::Error
            end
            writer_done.receive
            err_ch.receive
            begin
              proc.wait
            rescue
            end
            raise ex
          end

          begin
            proc.output.close
          rescue IO::Error
          end
          writer_done.receive
          err_msg = err_ch.receive
          {proc.wait, err_msg}
        end
      end

      private def self.compress_zstd(data : Bytes, level : Int32 = DEFAULT_ZSTD_LEVEL, zstd_bin : String? = nil) : Bytes
        if hook = in_process_zstd_compressor
          return hook.call(data, level)
        end
        bin = zstd_bin || find_zstd_executable
        out_io = IO::Memory.new
        status, err_msg = run_zstd_pipe(bin, ["-q", "-c", "-#{level}", "--stream-size=#{data.size}"], data) do |stdout_io|
          IO.copy(stdout_io, out_io)
        end
        unless status.success?
          detail = err_msg.strip
          suffix = detail.empty? ? "" : ": #{detail}"
          raise Error.new("zstd compression failed (exit #{status.exit_code})#{suffix}")
        end
        out_io.to_slice
      end

      private def self.decompress_zstd(compressed : Bytes, expected_size : Int32, zstd_bin : String? = nil) : Bytes
        if hook = in_process_zstd_decompressor
          result = hook.call(compressed, expected_size)
          unless result.size == expected_size
            raise FormatError.new("KTX2 zstd decompression yielded #{result.size} bytes (expected #{expected_size})")
          end
          return result
        end
        bin = zstd_bin || find_zstd_executable(for_decode: true)
        result = Bytes.empty
        status, err_msg = run_zstd_pipe(bin, ["-d", "-q", "-c"], compressed) do |stdout_io|
          result = read_exact_stream(stdout_io, expected_size, "zstd")
        end
        unless status.success?
          detail = err_msg.strip
          suffix = detail.empty? ? "" : ": #{detail}"
          raise FormatError.new("Failed to decompress KTX2 zstd payload#{suffix}")
        end
        result
      rescue ex : Luster::Error
        raise ex
      rescue ex
        raise FormatError.new("Failed to decompress KTX2 zstd payload: #{ex.message}")
      end

      private def self.describe_vk_format(vk : UInt32, type_size : UInt32) : {String, Int32, Int32, Bool}
        case vk
        when          0_u32 then {"UNDEFINED", 4, 8, true}
        when         37_u32 then {"R8G8B8A8_UNORM", 4, 8, true}
        when         43_u32 then {"R8G8B8A8_SRGB", 4, 8, true}
        when         44_u32 then {"B8G8R8A8_UNORM", 4, 8, true}
        when         50_u32 then {"B8G8R8A8_SRGB", 4, 8, true}
        when         97_u32 then {"R16G16B16A16_SFLOAT", 4, 16, true}
        when        109_u32 then {"R32G32B32A32_SFLOAT", 4, 32, true}
        when        131_u32 then {"BC1_RGB_UNORM_BLOCK", 3, 8, false}
        when        133_u32 then {"BC1_RGBA_UNORM_BLOCK", 4, 8, true}
        when        137_u32 then {"BC3_UNORM_BLOCK", 4, 8, true}
        when        139_u32 then {"BC4_UNORM_BLOCK", 1, 8, false}
        when        141_u32 then {"BC5_UNORM_BLOCK", 2, 8, false}
        when        145_u32 then {"BC7_UNORM_BLOCK", 4, 8, true}
        when        146_u32 then {"BC7_SRGB_BLOCK", 4, 8, true}
        when        147_u32 then {"ETC2_R8G8B8_UNORM_BLOCK", 3, 8, false}
        when        148_u32 then {"ETC2_R8G8B8_SRGB_BLOCK", 3, 8, false}
        when        151_u32 then {"ETC2_R8G8B8A8_UNORM_BLOCK", 4, 8, true}
        when        152_u32 then {"ETC2_R8G8B8A8_SRGB_BLOCK", 4, 8, true}
        when        157_u32 then {"ASTC_4x4_UNORM_BLOCK", 4, 8, true}
        when        158_u32 then {"ASTC_4x4_SRGB_BLOCK", 4, 8, true}
        when 1000066000_u32 then {"ASTC_4x4_SFLOAT_BLOCK", 3, 16, false}
        when 1000066004_u32 then {"ASTC_6x6_SFLOAT_BLOCK", 3, 16, false}
        else                     {"VK_FORMAT_#{vk}", 4, Math.max(8, type_size.to_i32 * 8), true}
        end
      end

      private def self.align_up(value : T, align : Int32) : T forall T
        rem = value % align
        rem == 0 ? value : value + (align - rem)
      end
    end
  end
end
