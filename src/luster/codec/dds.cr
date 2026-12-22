require "./gpu_pixel_format"

module Luster
  module Codec
    # Pure-Crystal Microsoft DDS (DirectDraw Surface) container reader, writer, and header inspector.
    #
    # Writes modern `DX10` extended headers (`RGBA8_UNORM`, `RGBA8_SRGB`, `RGBA16F`, `RGBA32F`)
    # for 2D textures and 6-face cubemaps with mip chains, and inspects headers of compressed DDS files too.
    module DDS
      MAGIC = "DDS ".to_slice

      DDSD_CAPS        =     0x1_u32
      DDSD_HEIGHT      =     0x2_u32
      DDSD_WIDTH       =     0x4_u32
      DDSD_PITCH       =     0x8_u32
      DDSD_PIXELFORMAT =  0x1000_u32
      DDSD_MIPMAPCOUNT = 0x20000_u32
      DDSD_LINEARSIZE  = 0x80000_u32

      DDPF_ALPHAPIXELS =  0x1_u32
      DDPF_FOURCC      =  0x4_u32
      DDPF_RGB         = 0x40_u32

      DDSCAPS_COMPLEX =      0x8_u32
      DDSCAPS_TEXTURE =   0x1000_u32
      DDSCAPS_MIPMAP  = 0x400000_u32

      DDSCAPS2_CUBEMAP          =  0x200_u32
      DDSCAPS2_CUBEMAP_ALLFACES = 0xFC00_u32

      D3D10_RESOURCE_DIMENSION_TEXTURE2D =   3_u32
      D3D10_RESOURCE_MISC_TEXTURECUBE    = 0x4_u32

      struct HeaderInfo
        getter width : Int32
        getter height : Int32
        getter face_count : Int32
        getter level_count : Int32
        getter dxgi_format : UInt32?
        getter format_name : String
        getter? has_alpha : Bool
        getter channels : Int32
        getter bit_depth : Int32
        getter data_offset : Int32
        getter? legacy_bgra : Bool
        getter resource_dimension : UInt32
        getter array_size : UInt32
        getter depth : UInt32

        def initialize(
          @width : Int32,
          @height : Int32,
          @face_count : Int32,
          @level_count : Int32,
          @dxgi_format : UInt32?,
          @format_name : String,
          @has_alpha : Bool,
          @channels : Int32,
          @bit_depth : Int32,
          @data_offset : Int32,
          @legacy_bgra : Bool = false,
          @resource_dimension : UInt32 = D3D10_RESOURCE_DIMENSION_TEXTURE2D,
          @array_size : UInt32 = 1_u32,
          @depth : UInt32 = 1_u32,
        )
        end
      end

      struct Container
        getter width : Int32
        getter height : Int32
        getter face_count : Int32
        getter level_count : Int32
        getter pixel_format : GPUPixelFormat
        getter mip_levels : Array(Array(Image))

        def initialize(
          @width : Int32,
          @height : Int32,
          @face_count : Int32,
          @level_count : Int32,
          @pixel_format : GPUPixelFormat,
          @mip_levels : Array(Array(Image)),
        )
        end

        def to_texture_container : TextureContainer
          TextureContainer.new(
            format: Format::DDS,
            width: @width,
            height: @height,
            face_count: @face_count,
            level_count: @level_count,
            pixel_format: @pixel_format,
            mip_levels: @mip_levels
          )
        end
      end

      def self.looks_like_dds?(bytes : Bytes) : Bool
        bytes.size >= 4 && bytes[0, 4] == MAGIC
      end

      def self.inspect(bytes : Bytes) : HeaderInfo
        raise FormatError.new("Truncated DDS header (#{bytes.size} bytes)") if bytes.size < 128
        raise FormatError.new("Invalid DDS magic") unless looks_like_dds?(bytes)

        dw_size = Binary.read_u32(bytes, 4)
        raise FormatError.new("Invalid DDS header size #{dw_size}") unless dw_size == 124_u32

        flags = Binary.read_u32(bytes, 8)
        height = Binary.checked_dimension(Binary.read_u32(bytes, 12), "DDS height")
        width = Binary.checked_dimension(Binary.read_u32(bytes, 16), "DDS width")
        dw_depth = Binary.read_u32(bytes, 24)
        mip_count_raw = Binary.read_u32(bytes, 28)
        raise FormatError.new("Invalid DDS mipmap count #{mip_count_raw}") if mip_count_raw > Int32::MAX.to_u32
        level_count = (flags & DDSD_MIPMAPCOUNT) != 0 ? Math.max(1, mip_count_raw.to_i32) : 1

        pf_size = Binary.read_u32(bytes, 76)
        raise FormatError.new("Invalid DDS pixel format size #{pf_size}") unless pf_size == 32_u32
        pf_flags = Binary.read_u32(bytes, 80)
        fourcc = String.new(bytes[84, 4])
        rgb_bit_count = Binary.read_u32(bytes, 88).to_i32
        r_mask = Binary.read_u32(bytes, 92)
        g_mask = Binary.read_u32(bytes, 96)
        b_mask = Binary.read_u32(bytes, 100)

        caps2 = Binary.read_u32(bytes, 112)
        is_cubemap = (caps2 & DDSCAPS2_CUBEMAP) != 0

        if (pf_flags & DDPF_FOURCC) != 0 && fourcc == "DX10"
          raise FormatError.new("Truncated DDS DX10 extended header") if bytes.size < 148
          dxgi = Binary.read_u32(bytes, 128)
          resource_dim = Binary.read_u32(bytes, 132)
          misc_flag = Binary.read_u32(bytes, 136)
          array_size = Binary.read_u32(bytes, 140)
          is_cubemap ||= (misc_flag & D3D10_RESOURCE_MISC_TEXTURECUBE) != 0
          face_count = is_cubemap ? 6 : 1
          name, channels, bit_depth, has_alpha = describe_dxgi_format(dxgi)
          return HeaderInfo.new(
            width: width,
            height: height,
            face_count: face_count,
            level_count: level_count,
            dxgi_format: dxgi,
            format_name: name,
            has_alpha: has_alpha,
            channels: channels,
            bit_depth: bit_depth,
            data_offset: 148,
            legacy_bgra: false,
            resource_dimension: resource_dim,
            array_size: Math.max(1_u32, array_size),
            depth: Math.max(1_u32, dw_depth)
          )
        end

        face_count = is_cubemap ? 6 : 1
        if (pf_flags & DDPF_FOURCC) != 0
          fmt_name, channels, has_alpha = case fourcc
                                          when "DXT1" then {"BC1_UNORM", 4, true}
                                          when "DXT3" then {"BC2_UNORM", 4, true}
                                          when "DXT5" then {"BC3_UNORM", 4, true}
                                          when "ATI1" then {"BC4_UNORM", 1, false}
                                          when "ATI2" then {"BC5_UNORM", 2, false}
                                          else             {fourcc, 4, true}
                                          end
          return HeaderInfo.new(
            width: width,
            height: height,
            face_count: face_count,
            level_count: level_count,
            dxgi_format: nil,
            format_name: fmt_name,
            has_alpha: has_alpha,
            channels: channels,
            bit_depth: 8,
            data_offset: 128,
            legacy_bgra: false
          )
        end

        if (pf_flags & DDPF_RGB) != 0 && rgb_bit_count == 32
          is_bgra = r_mask == 0x00FF0000_u32 && g_mask == 0x0000FF00_u32 && b_mask == 0x000000FF_u32
          is_rgba = r_mask == 0x000000FF_u32 && g_mask == 0x0000FF00_u32 && b_mask == 0x00FF0000_u32
          unless is_bgra || is_rgba
            raise FormatError.new("Unsupported 32-bit legacy DDS channel masks (R=0x#{r_mask.to_s(16)}, G=0x#{g_mask.to_s(16)}, B=0x#{b_mask.to_s(16)})")
          end
          has_alpha = (pf_flags & DDPF_ALPHAPIXELS) != 0
          fmt_name = if is_bgra
                       has_alpha ? "B8G8R8A8_UNORM" : "B8G8R8X8_UNORM"
                     else
                       has_alpha ? "R8G8B8A8_UNORM" : "R8G8B8X8_UNORM"
                     end
          return HeaderInfo.new(
            width: width,
            height: height,
            face_count: face_count,
            level_count: level_count,
            dxgi_format: 28_u32,
            format_name: fmt_name,
            has_alpha: has_alpha,
            channels: has_alpha ? 4 : 3,
            bit_depth: 8,
            data_offset: 128,
            legacy_bgra: is_bgra
          )
        end

        raise FormatError.new("Unsupported legacy DDS pixel format (flags=0x#{pf_flags.to_s(16)}, bpp=#{rgb_bit_count})")
      end

      def self.decode(bytes : Bytes, color_space : ColorSpace? = nil) : Container
        info = inspect(bytes)
        if info.depth > 1_u32 || (info.resource_dimension != D3D10_RESOURCE_DIMENSION_TEXTURE2D && info.resource_dimension != 0_u32)
          raise FormatError.new("Unsupported multi-slice or non-2D DDS resource (dimension=#{info.resource_dimension}, depth=#{info.depth})")
        end
        if info.array_size > 1_u32
          raise FormatError.new("Unsupported DDS texture array (arraySize=#{info.array_size})")
        end
        dxgi = info.dxgi_format || raise FormatError.new("Unsupported compressed DDS format '#{info.format_name}' in pure Crystal")
        pixel_format = GPUPixelFormat.from_dxgi_format?(dxgi)
        if pixel_format.nil? || pixel_format.block_compressed?
          raise FormatError.new("Unsupported compressed DDS DXGI format #{info.format_name} (#{dxgi}) in pure Crystal")
        end

        bpp = pixel_format.bytes_per_pixel
        cs = color_space || pixel_format.color_space

        # Initialize [level][face] matrix
        mip_levels = Array(Array(Image?)).new(info.level_count) do
          Array(Image?).new(info.face_count, nil)
        end

        pos = info.data_offset
        # DDS stores face-major, mip-major
        info.face_count.times do |face|
          info.level_count.times do |lvl|
            mw = Math.max(1, info.width >> lvl)
            mh = Math.max(1, info.height >> lvl)
            size = Binary.checked_byte_size(mw, mh, bpp)
            raise FormatError.new("Truncated DDS payload at face #{face} mip #{lvl}") if size > bytes.size - pos

            slice = bytes[pos, size]
            pos += size
            img = if info.legacy_bgra?
                    Binary.decode_bgra8(slice, mw, mh, cs)
                  else
                    pixel_format.raw_to_image(slice, mw, mh, cs)
                  end
            unless info.has_alpha?
              pix = img.pixels
              idx = 3
              while idx < pix.size
                pix[idx] = 1.0_f32
                idx += 4
              end
            end
            mip_levels[lvl][face] = img
          end
        end

        final_levels = mip_levels.map(&.compact)
        Container.new(
          width: info.width,
          height: info.height,
          face_count: info.face_count,
          level_count: info.level_count,
          pixel_format: pixel_format,
          mip_levels: final_levels
        )
      end

      def self.encode(image : Image, io : IO, pixel_format : GPUPixelFormat? = nil, quality : Int32 = 90) : Nil
        fmt = pixel_format || GPUPixelFormat.for_color_space(image.color_space)
        encode([[image]], io, fmt, quality: quality)
      end

      def self.encode(cubemap : Cubemap, io : IO, pixel_format : GPUPixelFormat? = nil, quality : Int32 = 90) : Nil
        fmt = pixel_format || GPUPixelFormat.for_color_space(cubemap.color_space)
        encode([cubemap.faces], io, fmt, quality: quality)
      end

      # Encodes `[level][face]` mip levels into a DX10 DDS container (face-major, mip-major).
      def self.encode(
        mip_levels : Array(Array(Image)),
        io : IO,
        pixel_format : GPUPixelFormat? = nil,
        quality : Int32 = 90,
      ) : Nil
        base_w, base_h, level_count, face_count = Binary.validate_mip_chain(mip_levels, "DDS")
        base = mip_levels[0][0]
        fmt = pixel_format || GPUPixelFormat.for_color_space(base.color_space)
        dxgi = fmt.dxgi_format

        # Encode block payloads before writing headers so errors never leave partial DDS output.
        block_levels = fmt.block_compressed? ? BlockEncoder.encode_blocks(mip_levels, fmt, quality: quality) : nil

        io.write(MAGIC)

        # DDS_HEADER (124 bytes)
        flags = DDSD_CAPS | DDSD_HEIGHT | DDSD_WIDTH | DDSD_PIXELFORMAT | DDSD_MIPMAPCOUNT
        pitch_or_linear_size = if fmt.block_compressed?
                                 flags |= DDSD_LINEARSIZE
                                 fmt.level_byte_size(base_w, base_h).to_u32
                               else
                                 flags |= DDSD_PITCH
                                 (base_w * fmt.bytes_per_pixel).to_u32
                               end
        caps = DDSCAPS_TEXTURE
        if level_count > 1 || face_count == 6
          caps |= DDSCAPS_COMPLEX
        end
        caps |= DDSCAPS_MIPMAP if level_count > 1
        caps2 = face_count == 6 ? (DDSCAPS2_CUBEMAP | DDSCAPS2_CUBEMAP_ALLFACES) : 0_u32

        Binary.write_u32(io, 124_u32)
        Binary.write_u32(io, flags)
        Binary.write_u32(io, base_h.to_u32)
        Binary.write_u32(io, base_w.to_u32)
        Binary.write_u32(io, pitch_or_linear_size)
        Binary.write_u32(io, 1_u32) # dwDepth
        Binary.write_u32(io, level_count.to_u32)
        11.times { Binary.write_u32(io, 0_u32) }

        # DDS_PIXELFORMAT (32 bytes) -> DX10
        Binary.write_u32(io, 32_u32)
        Binary.write_u32(io, DDPF_FOURCC)
        io.write("DX10".to_slice)
        5.times { Binary.write_u32(io, 0_u32) }

        Binary.write_u32(io, caps)
        Binary.write_u32(io, caps2)
        3.times { Binary.write_u32(io, 0_u32) }

        # DDS_HEADER_DXT10 (20 bytes)
        Binary.write_u32(io, dxgi)
        Binary.write_u32(io, D3D10_RESOURCE_DIMENSION_TEXTURE2D)
        Binary.write_u32(io, face_count == 6 ? D3D10_RESOURCE_MISC_TEXTURECUBE : 0_u32)
        Binary.write_u32(io, 1_u32) # arraySize
        Binary.write_u32(io, 0_u32) # miscFlags2

        # Write face-major, mip-major payload
        face_count.times do |face_idx|
          level_count.times do |lvl|
            if blocks = block_levels
              io.write(blocks[lvl][face_idx])
            else
              io.write(fmt.image_to_raw(mip_levels[lvl][face_idx]))
            end
          end
        end
      end

      private def self.describe_dxgi_format(dxgi : UInt32) : {String, Int32, Int32, Bool}
        case dxgi
        when  2_u32 then {"R32G32B32A32_FLOAT", 4, 32, true}
        when 10_u32 then {"R16G16B16A16_FLOAT", 4, 16, true}
        when 28_u32 then {"R8G8B8A8_UNORM", 4, 8, true}
        when 29_u32 then {"R8G8B8A8_UNORM_SRGB", 4, 8, true}
        when 71_u32 then {"BC1_UNORM", 4, 8, true}
        when 72_u32 then {"BC1_UNORM_SRGB", 4, 8, true}
        when 74_u32 then {"BC2_UNORM", 4, 8, true}
        when 77_u32 then {"BC3_UNORM", 4, 8, true}
        when 80_u32 then {"BC4_UNORM", 1, 8, false}
        when 83_u32 then {"BC5_UNORM", 2, 8, false}
        when 95_u32 then {"BC6H_UF16", 3, 16, false}
        when 98_u32 then {"BC7_UNORM", 4, 8, true}
        when 99_u32 then {"BC7_UNORM_SRGB", 4, 8, true}
        else             {"DXGI_FORMAT_#{dxgi}", 4, 8, true}
        end
      end
    end
  end
end
