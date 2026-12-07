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

      def self.encode(image : Image, io : IO, format : Format, quality : Int32 = 90) : Nil
        nrgba = to_nrgba(image)
        case format
        when .png?
          CrImage::PNG.write(io, nrgba)
        when .jpeg?
          q = quality.clamp(1, 100)
          CrImage::JPEG.write(io, nrgba, q)
        when .web_p?
          CrImage::WEBP.write(io, nrgba)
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

        pixels = Slice(Float32).new(w * h * 4, 0.0_f32)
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
        out = nrgba.pix
        pix = image.pixels
        srgb = image.color_space.srgb?
        total = image.width * image.height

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

          out[idx] = (r * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
          out[idx + 1] = (g * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
          out[idx + 2] = (b * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
          out[idx + 3] = (a * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
          i += 1
        end

        nrgba
      end
    end
  end
end
