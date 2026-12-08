module Luster
  module Codec
    # Shared little-endian binary I/O, overflow-safe bounds checks, mip-chain validation,
    # and RGBA8/BGRA8 pixel conversion helpers used across codecs.
    module Binary
      def self.read_u16(bytes : Bytes, offset : Int32) : UInt16
        IO::ByteFormat::LittleEndian.decode(UInt16, bytes[offset, 2])
      end

      def self.read_u32(bytes : Bytes, offset : Int32) : UInt32
        IO::ByteFormat::LittleEndian.decode(UInt32, bytes[offset, 4])
      end

      def self.read_u64(bytes : Bytes, offset : Int32) : UInt64
        IO::ByteFormat::LittleEndian.decode(UInt64, bytes[offset, 8])
      end

      def self.write_u32(io : IO, val : UInt32) : Nil
        io.write_bytes(val, IO::ByteFormat::LittleEndian)
      end

      def self.write_u64(io : IO, val : UInt64) : Nil
        io.write_bytes(val, IO::ByteFormat::LittleEndian)
      end

      def self.encode_u16(buf : Bytes, offset : Int32, val : UInt16) : Nil
        IO::ByteFormat::LittleEndian.encode(val, buf[offset, 2])
      end

      def self.encode_u32(buf : Bytes, offset : Int32, val : UInt32) : Nil
        IO::ByteFormat::LittleEndian.encode(val, buf[offset, 4])
      end

      def self.checked_dimension(val : UInt32, label : String) : Int32
        if val == 0_u32 || val > Int32::MAX.to_u32
          raise FormatError.new("Invalid #{label} #{val}")
        end
        val.to_i32
      end

      def self.checked_byte_size(width : Int32, height : Int32, bpp : Int32, faces : Int32 = 1) : Int32
        if width <= 0 || height <= 0 || bpp <= 0 || faces <= 0
          raise FormatError.new("Invalid image buffer dimensions #{width}x#{height} (bpp=#{bpp}, faces=#{faces})")
        end
        total = width.to_i64 * height.to_i64 * bpp.to_i64 * faces.to_i64
        if total > Int32::MAX
          raise FormatError.new("Image buffer size (#{width}x#{height}, #{faces} face(s), #{bpp} bpp) exceeds Int32::MAX")
        end
        total.to_i32
      end

      def self.validate_mip_chain(mip_levels : Array(Array(Image)), container_name : String) : {Int32, Int32, Int32, Int32}
        raise ValidationError.new("#{container_name} requires at least 1 mip level") if mip_levels.empty?
        level_count = mip_levels.size
        face_count = mip_levels[0].size
        unless face_count == 1 || face_count == 6
          raise ValidationError.new("#{container_name} face count must be 1 (2D) or 6 (cubemap), got #{face_count}")
        end

        base = mip_levels[0][0]
        base_w = base.width
        base_h = base.height

        level_count.times do |lvl|
          faces = mip_levels[lvl]
          unless faces.size == face_count
            raise ValidationError.new("#{container_name} mip level #{lvl} has #{faces.size} faces (expected #{face_count})")
          end
          ew = Math.max(1, base_w >> lvl)
          eh = Math.max(1, base_h >> lvl)
          faces.each_with_index do |img, face_idx|
            if img.width != ew || img.height != eh
              raise ValidationError.new("#{container_name} mip #{lvl} face #{face_idx} dimensions #{img.width}x#{img.height} do not match expected #{ew}x#{eh}")
            end
          end
        end

        {base_w, base_h, level_count, face_count}
      end

      def self.float_to_u8(val : Float32) : UInt8
        (val.clamp(0.0_f32, 1.0_f32) * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
      end

      def self.float_to_u16(val : Float32) : UInt16
        (val.clamp(0.0_f32, 1.0_f32) * 65535.0_f32).round.clamp(0.0_f32, 65535.0_f32).to_u16
      end

      def self.encode_rgba8(image : Image, out_buf : Bytes, srgb : Bool) : Nil
        total = image.width * image.height
        pix = image.pixels
        i = 0
        while i < total
          idx = i * 4
          r = pix[idx].clamp(0.0_f32, 1.0_f32)
          g = pix[idx + 1].clamp(0.0_f32, 1.0_f32)
          b = pix[idx + 2].clamp(0.0_f32, 1.0_f32)
          a = pix[idx + 3].clamp(0.0_f32, 1.0_f32)

          if srgb
            r = ColorSpace.linear_to_srgb(r)
            g = ColorSpace.linear_to_srgb(g)
            b = ColorSpace.linear_to_srgb(b)
          end

          out_buf[idx] = float_to_u8(r)
          out_buf[idx + 1] = float_to_u8(g)
          out_buf[idx + 2] = float_to_u8(b)
          out_buf[idx + 3] = float_to_u8(a)
          i += 1
        end
      end

      def self.encode_rgba16_be(image : Image, out_buf : Bytes, srgb : Bool) : Nil
        total = image.width * image.height
        pix = image.pixels
        i = 0
        while i < total
          src = i * 4
          dst = i * 8
          r = pix[src].clamp(0.0_f32, 1.0_f32)
          g = pix[src + 1].clamp(0.0_f32, 1.0_f32)
          b = pix[src + 2].clamp(0.0_f32, 1.0_f32)
          a = pix[src + 3].clamp(0.0_f32, 1.0_f32)

          if srgb
            r = ColorSpace.linear_to_srgb(r)
            g = ColorSpace.linear_to_srgb(g)
            b = ColorSpace.linear_to_srgb(b)
          end

          ru = float_to_u16(r)
          gu = float_to_u16(g)
          bu = float_to_u16(b)
          au = float_to_u16(a)

          out_buf[dst] = (ru >> 8).to_u8
          out_buf[dst + 1] = (ru & 0xFF_u16).to_u8
          out_buf[dst + 2] = (gu >> 8).to_u8
          out_buf[dst + 3] = (gu & 0xFF_u16).to_u8
          out_buf[dst + 4] = (bu >> 8).to_u8
          out_buf[dst + 5] = (bu & 0xFF_u16).to_u8
          out_buf[dst + 6] = (au >> 8).to_u8
          out_buf[dst + 7] = (au & 0xFF_u16).to_u8
          i += 1
        end
      end

      def self.decode_rgba8(raw : Bytes, width : Int32, height : Int32, color_space : ColorSpace) : Image
        total_bytes = checked_byte_size(width, height, 4)
        total = width * height
        pixels = Slice(Float32).new(total_bytes, 0.0_f32)
        srgb = color_space.srgb?

        i = 0
        while i < total
          idx = i * 4
          r = raw[idx].to_f32 / 255.0_f32
          g = raw[idx + 1].to_f32 / 255.0_f32
          b = raw[idx + 2].to_f32 / 255.0_f32
          a = raw[idx + 3].to_f32 / 255.0_f32
          pixels[idx] = srgb ? ColorSpace.srgb_to_linear(r) : r
          pixels[idx + 1] = srgb ? ColorSpace.srgb_to_linear(g) : g
          pixels[idx + 2] = srgb ? ColorSpace.srgb_to_linear(b) : b
          pixels[idx + 3] = a
          i += 1
        end

        Image.new(width, height, color_space, pixels)
      end

      def self.decode_bgra8(raw : Bytes, width : Int32, height : Int32, color_space : ColorSpace) : Image
        total_bytes = checked_byte_size(width, height, 4)
        total = width * height
        pixels = Slice(Float32).new(total_bytes, 0.0_f32)
        srgb = color_space.srgb?

        i = 0
        while i < total
          idx = i * 4
          b = raw[idx].to_f32 / 255.0_f32
          g = raw[idx + 1].to_f32 / 255.0_f32
          r = raw[idx + 2].to_f32 / 255.0_f32
          a = raw[idx + 3].to_f32 / 255.0_f32
          pixels[idx] = srgb ? ColorSpace.srgb_to_linear(r) : r
          pixels[idx + 1] = srgb ? ColorSpace.srgb_to_linear(g) : g
          pixels[idx + 2] = srgb ? ColorSpace.srgb_to_linear(b) : b
          pixels[idx + 3] = a
          i += 1
        end

        Image.new(width, height, color_space, pixels)
      end
    end
  end
end
