require "crimage"

module Luster
  module Codec
    # Thin adapter over `naqvis/crimage` for PNG, JPEG, and WebP decoding and encoding.
    #
    # Always encodes through `CrImage::NRGBA` (non-premultiplied alpha) so RGB values on
    # transparent pixels (such as after alpha bleed) are preserved intact.
    module CrImageAdapter
      def self.decode(bytes : Bytes, format : Format, color_space : ColorSpace) : Image
        io = IO::Memory.new(bytes)
        cr_img = case format
                 when .png?
                   CrImage::PNG.read(io)
                 when .jpeg?
                   CrImage::JPEG.read(io)
                 when .web_p?
                   CrImage::WEBP.read(io)
                 else
                   raise FormatError.new("CrImage adapter does not handle #{format}")
                 end
        from_crimage(cr_img, color_space)
      rescue ex : Luster::Error
        raise ex
      rescue ex
        raise FormatError.new("Failed to decode #{format}: #{ex.message}")
      end

      def self.encode(image : Image, io : IO, format : Format, quality : Int32 = 90, bit_depth : Int32 = 8) : Nil
        unless bit_depth == 8 || bit_depth == 16
          raise ValidationError.new("Unsupported bit depth #{bit_depth} (expected 8 or 16)")
        end
        if bit_depth == 16 && !format.png?
          raise ValidationError.new("16-bit encoding is only supported for PNG format (got #{format.label})")
        end

        case format
        when .png?
          if bit_depth == 16
            CrImage::PNG.write(io, to_nrgba64(image))
          else
            CrImage::PNG.write(io, to_nrgba(image))
          end
        when .jpeg?
          q = quality.clamp(1, 100)
          CrImage::JPEG.write(io, to_nrgba(image), q)
        when .web_p?
          CrImage::WEBP.write(io, to_nrgba(image))
        else
          raise FormatError.new("CrImage adapter does not handle #{format}")
        end
      rescue ex : Luster::Error
        raise ex
      rescue ex
        raise FormatError.new("Failed to encode #{format}: #{ex.message}")
      end

      def self.from_crimage(cr_img : CrImage::Image, color_space : ColorSpace) : Image
        bounds = cr_img.bounds
        w = bounds.width
        h = bounds.height
        raise FormatError.new("Decoded image has invalid dimensions #{w}x#{h}") if w <= 0 || h <= 0

        total_floats = Binary.checked_byte_size(w, h, 4)
        pixels = Slice(Float32).new(total_floats, 0.0_f32)
        srgb = color_space.srgb?
        min_x = bounds.min.x
        min_y = bounds.min.y

        case cr_img
        when CrImage::NRGBA
          pix = cr_img.pix
          stride = cr_img.stride
          h.times do |y|
            row = y * stride
            w.times do |x|
              src = row + x * 4
              dst = (y * w + x) * 4
              r = pix[src].to_f32 / 255.0_f32
              g = pix[src + 1].to_f32 / 255.0_f32
              b = pix[src + 2].to_f32 / 255.0_f32
              a = pix[src + 3].to_f32 / 255.0_f32
              pixels[dst] = srgb ? ColorSpace.srgb_to_linear(r) : r
              pixels[dst + 1] = srgb ? ColorSpace.srgb_to_linear(g) : g
              pixels[dst + 2] = srgb ? ColorSpace.srgb_to_linear(b) : b
              pixels[dst + 3] = a
            end
          end
        when CrImage::NRGBA64
          pix = cr_img.pix
          stride = cr_img.stride
          h.times do |y|
            row = y * stride
            w.times do |x|
              src = row + x * 8
              dst = (y * w + x) * 4
              r = (pix[src].to_u16 << 8 | pix[src + 1].to_u16).to_f32 / 65535.0_f32
              g = (pix[src + 2].to_u16 << 8 | pix[src + 3].to_u16).to_f32 / 65535.0_f32
              b = (pix[src + 4].to_u16 << 8 | pix[src + 5].to_u16).to_f32 / 65535.0_f32
              a = (pix[src + 6].to_u16 << 8 | pix[src + 7].to_u16).to_f32 / 65535.0_f32
              pixels[dst] = srgb ? ColorSpace.srgb_to_linear(r) : r
              pixels[dst + 1] = srgb ? ColorSpace.srgb_to_linear(g) : g
              pixels[dst + 2] = srgb ? ColorSpace.srgb_to_linear(b) : b
              pixels[dst + 3] = a
            end
          end
        when CrImage::Gray
          pix = cr_img.pix
          stride = cr_img.stride
          h.times do |y|
            row = y * stride
            w.times do |x|
              v = pix[row + x].to_f32 / 255.0_f32
              lin = srgb ? ColorSpace.srgb_to_linear(v) : v
              dst = (y * w + x) * 4
              pixels[dst] = lin
              pixels[dst + 1] = lin
              pixels[dst + 2] = lin
              pixels[dst + 3] = 1.0_f32
            end
          end
        when CrImage::Gray16
          pix = cr_img.pix
          stride = cr_img.stride
          h.times do |y|
            row = y * stride
            w.times do |x|
              src = row + x * 2
              v = (pix[src].to_u16 << 8 | pix[src + 1].to_u16).to_f32 / 65535.0_f32
              lin = srgb ? ColorSpace.srgb_to_linear(v) : v
              dst = (y * w + x) * 4
              pixels[dst] = lin
              pixels[dst + 1] = lin
              pixels[dst + 2] = lin
              pixels[dst + 3] = 1.0_f32
            end
          end
        else
          # CrImage::RGBA and general CrImage::Image types return premultiplied 16-bit RGBA from `.rgba`.
          h.times do |y|
            w.times do |x|
              cr_r, cr_g, cr_b, cr_a = cr_img.at(min_x + x, min_y + y).rgba
              dst = (y * w + x) * 4
              a = cr_a.to_f32 / 65535.0_f32
              if cr_a == 0_u32
                r = 0.0_f32
                g = 0.0_f32
                b = 0.0_f32
              elsif cr_a == 65535_u32
                r = cr_r.to_f32 / 65535.0_f32
                g = cr_g.to_f32 / 65535.0_f32
                b = cr_b.to_f32 / 65535.0_f32
              else
                inv_a = 1.0_f32 / a
                r = ((cr_r.to_f32 / 65535.0_f32) * inv_a).clamp(0.0_f32, 1.0_f32)
                g = ((cr_g.to_f32 / 65535.0_f32) * inv_a).clamp(0.0_f32, 1.0_f32)
                b = ((cr_b.to_f32 / 65535.0_f32) * inv_a).clamp(0.0_f32, 1.0_f32)
              end
              pixels[dst] = srgb ? ColorSpace.srgb_to_linear(r) : r
              pixels[dst + 1] = srgb ? ColorSpace.srgb_to_linear(g) : g
              pixels[dst + 2] = srgb ? ColorSpace.srgb_to_linear(b) : b
              pixels[dst + 3] = a
            end
          end
        end

        Image.new(w, h, color_space, pixels)
      end

      def self.to_nrgba(image : Image) : CrImage::NRGBA
        nrgba = CrImage.nrgba(image.width, image.height)
        Binary.encode_rgba8(image, nrgba.pix, image.color_space.srgb?)
        nrgba
      end

      def self.to_nrgba64(image : Image) : CrImage::NRGBA64
        nrgba64 = CrImage.nrgba64(image.width, image.height)
        Binary.encode_rgba16_be(image, nrgba64.pix, image.color_space.srgb?)
        nrgba64
      end
    end
  end
end
