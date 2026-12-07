module Luster
  module Codec
    # Pure-Crystal TGA (Truevision TARGA) decoder, encoder, and header inspector.
    #
    # Supports:
    # - Image type 2: uncompressed true-color (24-bit BGR, 32-bit BGRA)
    # - Image type 3: uncompressed grayscale (8-bit)
    # - Image type 10: RLE-compressed true-color (24-bit BGR, 32-bit BGRA)
    # - Image type 11: RLE-compressed grayscale (8-bit)
    module TGA
      FOOTER_SIGNATURE = "TRUEVISION-XFILE.\0"

      struct HeaderInfo
        getter width : Int32
        getter height : Int32
        getter channels : Int32
        getter bit_depth : Int32
        getter has_alpha : Bool
        getter image_type : UInt8
        getter id_length : UInt8
        getter color_map_type : UInt8
        getter color_map_length : UInt16
        getter color_map_depth : UInt8
        getter pixel_depth : UInt8
        getter image_descriptor : UInt8

        def initialize(
          @width : Int32,
          @height : Int32,
          @channels : Int32,
          @bit_depth : Int32,
          @has_alpha : Bool,
          @image_type : UInt8,
          @id_length : UInt8,
          @color_map_type : UInt8,
          @color_map_length : UInt16,
          @color_map_depth : UInt8,
          @pixel_depth : UInt8,
          @image_descriptor : UInt8,
        )
        end

        def top_to_bottom? : Bool
          (@image_descriptor & 0x20_u8) != 0
        end

        def rle? : Bool
          @image_type == 10_u8 || @image_type == 11_u8
        end

        def grayscale? : Bool
          @image_type == 3_u8 || @image_type == 11_u8
        end
      end

      # Returns true if `bytes` looks like a valid supported TGA file.
      def self.looks_like_tga?(bytes : Bytes) : Bool
        return false if bytes.size < 18
        if bytes.size >= 26
          footer_slice = bytes[bytes.size - 18, 18]
          return true if footer_slice == FOOTER_SIGNATURE.to_slice
        end

        id_len = bytes[0]
        cmap_type = bytes[1]
        img_type = bytes[2]
        width = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[12, 2]).to_i32
        height = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[14, 2]).to_i32
        bpp = bytes[16]

        return false unless cmap_type == 0_u8 || cmap_type == 1_u8
        return false unless img_type.in?(2_u8, 3_u8, 10_u8, 11_u8)
        return false if width <= 0 || height <= 0
        valid_bpp = case img_type
                    when 2_u8, 10_u8 then bpp == 24_u8 || bpp == 32_u8
                    when 3_u8, 11_u8 then bpp == 8_u8
                    else                  false
                    end
        return false unless valid_bpp

        cmap_len = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[5, 2]).to_i32
        cmap_depth = bytes[7].to_i32
        cmap_bytes = cmap_type == 1_u8 ? cmap_len * ((cmap_depth + 7) // 8) : 0
        bytes.size >= 18 + id_len.to_i32 + cmap_bytes
      end

      # Parses only the 18-byte TGA header for fast inspection.
      def self.inspect(bytes : Bytes) : HeaderInfo
        raise FormatError.new("TGA buffer too small (#{bytes.size} bytes)") if bytes.size < 18

        id_length = bytes[0]
        color_map_type = bytes[1]
        image_type = bytes[2]
        color_map_length = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[5, 2])
        color_map_depth = bytes[7]
        width = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[12, 2]).to_i32
        height = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[14, 2]).to_i32
        pixel_depth = bytes[16]
        image_descriptor = bytes[17]

        raise FormatError.new("Invalid TGA dimensions #{width}x#{height}") if width <= 0 || height <= 0

        channels, has_alpha = case image_type
                              when 2_u8, 10_u8
                                case pixel_depth
                                when 24_u8 then {3, false}
                                when 32_u8 then {4, true}
                                else
                                  raise FormatError.new("Unsupported TGA true-color bit depth: #{pixel_depth}")
                                end
                              when 3_u8, 11_u8
                                raise FormatError.new("Unsupported TGA grayscale bit depth: #{pixel_depth}") unless pixel_depth == 8_u8
                                {1, false}
                              else
                                raise FormatError.new("Unsupported TGA image type: #{image_type}")
                              end

        HeaderInfo.new(
          width: width,
          height: height,
          channels: channels,
          bit_depth: 8,
          has_alpha: has_alpha,
          image_type: image_type,
          id_length: id_length,
          color_map_type: color_map_type,
          color_map_length: color_map_length,
          color_map_depth: color_map_depth,
          pixel_depth: pixel_depth,
          image_descriptor: image_descriptor
        )
      end

      # Decodes a TGA byte buffer into a linear `Luster::Image`.
      def self.decode(bytes : Bytes, color_space : ColorSpace = ColorSpace::SRGB) : Image
        info = inspect(bytes)
        cmap_bytes = info.color_map_type == 1_u8 ? info.color_map_length.to_i32 * ((info.color_map_depth.to_i32 + 7) // 8) : 0
        offset = 18 + info.id_length.to_i32 + cmap_bytes
        raise FormatError.new("Truncated TGA header/metadata") if offset > bytes.size

        bpp_bytes = info.pixel_depth.to_i32 // 8
        total_pixels = info.width * info.height
        raw = if info.rle?
                decode_rle(bytes[offset..], total_pixels, bpp_bytes)
              else
                expected = total_pixels * bpp_bytes
                raise FormatError.new("Truncated TGA pixel data (expected #{expected} bytes, got #{bytes.size - offset})") if bytes.size - offset < expected
                bytes[offset, expected]
              end

        pixels = Slice(Float32).new(total_pixels * 4, 0.0_f32)
        srgb = color_space.srgb?
        top_to_bottom = info.top_to_bottom?

        info.height.times do |src_y|
          dst_y = top_to_bottom ? src_y : (info.height - 1 - src_y)
          info.width.times do |x|
            src_idx = (src_y * info.width + x) * bpp_bytes
            dst_idx = (dst_y * info.width + x) * 4

            if info.grayscale?
              v = raw[src_idx].to_f32 / 255.0_f32
              lin = srgb ? ColorSpace.srgb_to_linear(v) : v
              pixels[dst_idx] = lin
              pixels[dst_idx + 1] = lin
              pixels[dst_idx + 2] = lin
              pixels[dst_idx + 3] = 1.0_f32
            else
              b = raw[src_idx].to_f32 / 255.0_f32
              g = raw[src_idx + 1].to_f32 / 255.0_f32
              r = raw[src_idx + 2].to_f32 / 255.0_f32
              a = bpp_bytes == 4 ? raw[src_idx + 3].to_f32 / 255.0_f32 : 1.0_f32

              pixels[dst_idx] = srgb ? ColorSpace.srgb_to_linear(r) : r
              pixels[dst_idx + 1] = srgb ? ColorSpace.srgb_to_linear(g) : g
              pixels[dst_idx + 2] = srgb ? ColorSpace.srgb_to_linear(b) : b
              pixels[dst_idx + 3] = a
            end
          end
        end

        Image.new(info.width, info.height, color_space, pixels)
      end

      # Encodes a `Luster::Image` as TGA to `io`.
      def self.encode(image : Image, io : IO, rle : Bool = false) : Nil
        has_alpha = image.has_transparency?
        bpp_bytes = has_alpha ? 4 : 3
        pixel_depth = (bpp_bytes * 8).to_u8
        image_type = rle ? 10_u8 : 2_u8
        descriptor = (0x20_u8 | (has_alpha ? 8_u8 : 0_u8)) # top-left origin

        header = Bytes.new(18, 0_u8)
        header[2] = image_type
        IO::ByteFormat::LittleEndian.encode(image.width.to_u16, header[12, 2])
        IO::ByteFormat::LittleEndian.encode(image.height.to_u16, header[14, 2])
        header[16] = pixel_depth
        header[17] = descriptor
        io.write(header)

        total = image.width * image.height
        raw = Bytes.new(total * bpp_bytes)
        pix = image.pixels
        srgb = image.color_space.srgb?

        total.times do |i|
          src_idx = i * 4
          dst_idx = i * bpp_bytes
          r_f = pix[src_idx].clamp(0.0_f32, 1.0_f32)
          g_f = pix[src_idx + 1].clamp(0.0_f32, 1.0_f32)
          b_f = pix[src_idx + 2].clamp(0.0_f32, 1.0_f32)
          a_f = pix[src_idx + 3].clamp(0.0_f32, 1.0_f32)

          if srgb
            r_f = ColorSpace.linear_to_srgb(r_f)
            g_f = ColorSpace.linear_to_srgb(g_f)
            b_f = ColorSpace.linear_to_srgb(b_f)
          end

          raw[dst_idx] = (b_f * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
          raw[dst_idx + 1] = (g_f * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
          raw[dst_idx + 2] = (r_f * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
          raw[dst_idx + 3] = (a_f * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8 if has_alpha
        end

        if rle
          write_rle(io, raw, total, bpp_bytes)
        else
          io.write(raw)
        end
      end

      private def self.decode_rle(data : Bytes, total_pixels : Int32, bpp_bytes : Int32) : Bytes
        out_buf = Bytes.new(total_pixels * bpp_bytes)
        pos = 0
        pixel_idx = 0

        while pixel_idx < total_pixels
          raise FormatError.new("Truncated TGA RLE packet") if pos >= data.size
          header = data[pos]
          pos += 1
          count = (header & 0x7F_u8).to_i32 + 1
          raise FormatError.new("TGA RLE packet overflows pixel count") if pixel_idx + count > total_pixels

          if (header & 0x80_u8) != 0
            raise FormatError.new("Truncated TGA RLE run pixel") if pos + bpp_bytes > data.size
            sample = data[pos, bpp_bytes]
            pos += bpp_bytes
            count.times do
              sample.copy_to(out_buf + (pixel_idx * bpp_bytes))
              pixel_idx += 1
            end
          else
            needed = count * bpp_bytes
            raise FormatError.new("Truncated TGA RLE literal run") if pos + needed > data.size
            data[pos, needed].copy_to(out_buf + (pixel_idx * bpp_bytes))
            pos += needed
            pixel_idx += count
          end
        end

        out_buf
      end

      private def self.write_rle(io : IO, raw : Bytes, total_pixels : Int32, bpp_bytes : Int32) : Nil
        i = 0
        while i < total_pixels
          run_len = 1
          while i + run_len < total_pixels && run_len < 128 && pixels_equal?(raw, i, i + run_len, bpp_bytes)
            run_len += 1
          end

          if run_len >= 2
            io.write_byte((0x80_u8 | (run_len - 1).to_u8))
            io.write(raw[i * bpp_bytes, bpp_bytes])
            i += run_len
          else
            lit_len = 1
            while i + lit_len < total_pixels && lit_len < 128
              break if i + lit_len + 1 < total_pixels && pixels_equal?(raw, i + lit_len, i + lit_len + 1, bpp_bytes)
              lit_len += 1
            end
            io.write_byte((lit_len - 1).to_u8)
            io.write(raw[i * bpp_bytes, lit_len * bpp_bytes])
            i += lit_len
          end
        end
      end

      private def self.pixels_equal?(raw : Bytes, a_idx : Int32, b_idx : Int32, bpp_bytes : Int32) : Bool
        ao = a_idx * bpp_bytes
        bo = b_idx * bpp_bytes
        bpp_bytes.times do |k|
          return false if raw[ao + k] != raw[bo + k]
        end
        true
      end
    end
  end
end
