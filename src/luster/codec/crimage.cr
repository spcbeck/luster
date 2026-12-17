require "crimage"
require "./crimage_jpeg_patch"
require "./crimage_webp_patch"
require "./crimage_png_patch"

module Luster
  module Codec
    # Thin adapter over `naqvis/crimage` for PNG, JPEG, and WebP decoding and encoding.
    #
    # Always encodes through `CrImage::NRGBA` (non-premultiplied alpha) so RGB values on
    # transparent pixels (such as after alpha bleed) are preserved intact.
    module CrImageAdapter
      def self.decode_raw(bytes : Bytes, format : Format) : CrImage::Image
        Codec.validate_decode_limits(bytes, format)
        io = IO::Memory.new(bytes)
        case format
        when .png?
          CrImage::PNG::Reader.read(io, Codec.decode_limits.to_crimage_guard_config)
        when .jpeg?
          CrImage::JPEG.read(io)
        when .web_p?
          CrImage::WEBP.read(io)
        else
          raise FormatError.new("CrImage adapter does not handle #{format}")
        end
      rescue ex : Luster::Error
        raise ex
      rescue ex
        raise FormatError.new("Failed to decode #{format}: #{ex.message}")
      end

      def self.decode(bytes : Bytes, format : Format, color_space : ColorSpace) : Image
        from_crimage(decode_raw(bytes, format), color_space)
      end

      def self.extract_channel(
        cr_img : CrImage::Image,
        selector : Transforms::Pack::ChannelSelector,
        color_space : ColorSpace,
      ) : {Int32, Int32, Slice(Float32)}
        bounds = cr_img.bounds
        w = bounds.width
        h = bounds.height
        raise FormatError.new("Decoded image has invalid dimensions #{w}x#{h}") if w <= 0 || h <= 0

        total = Binary.checked_byte_size(w, h, 1)
        chan_buf = Slice(Float32).new(total, 0.0_f32)
        stream_channel(cr_img, selector, color_space, false, chan_buf, 0, 1)
        {w, h, chan_buf}
      end

      def self.extract_channel_into(
        cr_img : CrImage::Image,
        dst_pix : Slice(Float32),
        dst_offset : Int32,
        selector : Transforms::Pack::ChannelSelector,
        invert : Bool,
        color_space : ColorSpace,
      ) : Nil
        stream_channel(cr_img, selector, color_space, invert, dst_pix, dst_offset, 4)
      end

      def self.encode(image : Image, io : IO, format : Format, quality : Int32 = 90, bit_depth : Int32 = 8) : Nil
        Codec.validate_bit_depth(format, bit_depth)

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
          q = quality.clamp(1, 100)
          CrImage::WEBP.write(io, to_nrgba(image), CrImage::WEBP::Options.new(quality: q))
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
        rgb_lut = ColorSpace.u8_to_f32_lut(srgb)
        alpha_lut = ColorSpace.u8_to_f32_lut(false)

        case cr_img
        when CrImage::NRGBA
          pix = cr_img.pix
          stride = cr_img.stride
          h.times do |y|
            row = y * stride
            dst_row = y * w * 4
            w.times do |x|
              src = row + x * 4
              dst = dst_row + x * 4
              pixels[dst] = rgb_lut.unsafe_fetch(pix[src].to_i32)
              pixels[dst + 1] = rgb_lut.unsafe_fetch(pix[src + 1].to_i32)
              pixels[dst + 2] = rgb_lut.unsafe_fetch(pix[src + 2].to_i32)
              pixels[dst + 3] = alpha_lut.unsafe_fetch(pix[src + 3].to_i32)
            end
          end
        when CrImage::RGBA
          pix = cr_img.pix
          stride = cr_img.stride
          h.times do |y|
            row = y * stride
            dst_row = y * w * 4
            w.times do |x|
              src = row + x * 4
              dst = dst_row + x * 4
              a_b = pix[src + 3]
              if a_b == 255_u8
                pixels[dst] = rgb_lut.unsafe_fetch(pix[src].to_i32)
                pixels[dst + 1] = rgb_lut.unsafe_fetch(pix[src + 1].to_i32)
                pixels[dst + 2] = rgb_lut.unsafe_fetch(pix[src + 2].to_i32)
                pixels[dst + 3] = 1.0_f32
              elsif a_b == 0_u8
                pixels[dst] = 0.0_f32
                pixels[dst + 1] = 0.0_f32
                pixels[dst + 2] = 0.0_f32
                pixels[dst + 3] = 0.0_f32
              else
                inv_a = 1.0_f32 / a_b.to_f32
                r = (pix[src].to_f32 * inv_a).clamp(0.0_f32, 1.0_f32)
                g = (pix[src + 1].to_f32 * inv_a).clamp(0.0_f32, 1.0_f32)
                b = (pix[src + 2].to_f32 * inv_a).clamp(0.0_f32, 1.0_f32)
                pixels[dst] = srgb ? ColorSpace.srgb_to_linear(r) : r
                pixels[dst + 1] = srgb ? ColorSpace.srgb_to_linear(g) : g
                pixels[dst + 2] = srgb ? ColorSpace.srgb_to_linear(b) : b
                pixels[dst + 3] = alpha_lut.unsafe_fetch(a_b.to_i32)
              end
            end
          end
        when CrImage::NRGBA64
          pix = cr_img.pix
          stride = cr_img.stride
          inv_65535 = 1.0_f32 / 65535.0_f32
          h.times do |y|
            row = y * stride
            dst_row = y * w * 4
            w.times do |x|
              src = row + x * 8
              dst = dst_row + x * 4
              r16 = pix[src].to_u16 << 8 | pix[src + 1].to_u16
              g16 = pix[src + 2].to_u16 << 8 | pix[src + 3].to_u16
              b16 = pix[src + 4].to_u16 << 8 | pix[src + 5].to_u16
              a = (pix[src + 6].to_u16 << 8 | pix[src + 7].to_u16).to_f32 * inv_65535
              pixels[dst] = srgb ? ColorSpace.srgb_u16_to_linear(r16) : r16.to_f32 * inv_65535
              pixels[dst + 1] = srgb ? ColorSpace.srgb_u16_to_linear(g16) : g16.to_f32 * inv_65535
              pixels[dst + 2] = srgb ? ColorSpace.srgb_u16_to_linear(b16) : b16.to_f32 * inv_65535
              pixels[dst + 3] = a
            end
          end
        when CrImage::RGBA64
          pix = cr_img.pix
          stride = cr_img.stride
          inv_65535 = 1.0_f32 / 65535.0_f32
          h.times do |y|
            row = y * stride
            dst_row = y * w * 4
            w.times do |x|
              src = row + x * 8
              dst = dst_row + x * 4
              a16 = pix[src + 6].to_u16 << 8 | pix[src + 7].to_u16
              if a16 == 65535_u16
                r16 = pix[src].to_u16 << 8 | pix[src + 1].to_u16
                g16 = pix[src + 2].to_u16 << 8 | pix[src + 3].to_u16
                b16 = pix[src + 4].to_u16 << 8 | pix[src + 5].to_u16
                pixels[dst] = srgb ? ColorSpace.srgb_u16_to_linear(r16) : r16.to_f32 * inv_65535
                pixels[dst + 1] = srgb ? ColorSpace.srgb_u16_to_linear(g16) : g16.to_f32 * inv_65535
                pixels[dst + 2] = srgb ? ColorSpace.srgb_u16_to_linear(b16) : b16.to_f32 * inv_65535
                pixels[dst + 3] = 1.0_f32
              elsif a16 == 0_u16
                pixels[dst] = 0.0_f32
                pixels[dst + 1] = 0.0_f32
                pixels[dst + 2] = 0.0_f32
                pixels[dst + 3] = 0.0_f32
              else
                r16 = (pix[src].to_u16 << 8 | pix[src + 1].to_u16).to_f32
                g16 = (pix[src + 2].to_u16 << 8 | pix[src + 3].to_u16).to_f32
                b16 = (pix[src + 4].to_u16 << 8 | pix[src + 5].to_u16).to_f32
                inv_a = 1.0_f32 / a16.to_f32
                r = (r16 * inv_a).clamp(0.0_f32, 1.0_f32)
                g = (g16 * inv_a).clamp(0.0_f32, 1.0_f32)
                b = (b16 * inv_a).clamp(0.0_f32, 1.0_f32)
                pixels[dst] = srgb ? ColorSpace.srgb_to_linear(r) : r
                pixels[dst + 1] = srgb ? ColorSpace.srgb_to_linear(g) : g
                pixels[dst + 2] = srgb ? ColorSpace.srgb_to_linear(b) : b
                pixels[dst + 3] = a16.to_f32 * inv_65535
              end
            end
          end
        when CrImage::Gray
          pix = cr_img.pix
          stride = cr_img.stride
          h.times do |y|
            row = y * stride
            dst_row = y * w * 4
            w.times do |x|
              lin = rgb_lut.unsafe_fetch(pix[row + x].to_i32)
              dst = dst_row + x * 4
              pixels[dst] = lin
              pixels[dst + 1] = lin
              pixels[dst + 2] = lin
              pixels[dst + 3] = 1.0_f32
            end
          end
        when CrImage::Gray16
          pix = cr_img.pix
          stride = cr_img.stride
          inv_65535 = 1.0_f32 / 65535.0_f32
          h.times do |y|
            row = y * stride
            dst_row = y * w * 4
            w.times do |x|
              src = row + x * 2
              v16 = pix[src].to_u16 << 8 | pix[src + 1].to_u16
              lin = srgb ? ColorSpace.srgb_u16_to_linear(v16) : v16.to_f32 * inv_65535
              dst = dst_row + x * 4
              pixels[dst] = lin
              pixels[dst + 1] = lin
              pixels[dst + 2] = lin
              pixels[dst + 3] = 1.0_f32
            end
          end
        when CrImage::Paletted
          palette = cr_img.palette
          pal_count = palette.size
          raise FormatError.new("Paletted image has empty palette") if pal_count == 0
          pal_floats = Slice(Float32).new(pal_count * 4, 0.0_f32)
          palette.each_with_index do |color, p_idx|
            off = p_idx * 4
            case color
            when CrImage::Color::NRGBA
              pal_floats[off] = rgb_lut.unsafe_fetch(color.r.to_i32)
              pal_floats[off + 1] = rgb_lut.unsafe_fetch(color.g.to_i32)
              pal_floats[off + 2] = rgb_lut.unsafe_fetch(color.b.to_i32)
              pal_floats[off + 3] = alpha_lut.unsafe_fetch(color.a.to_i32)
            else
              cr_r, cr_g, cr_b, cr_a = color.rgba
              r, g, b, a = decode_premul_16(cr_r, cr_g, cr_b, cr_a, srgb)
              pal_floats[off] = r
              pal_floats[off + 1] = g
              pal_floats[off + 2] = b
              pal_floats[off + 3] = a
            end
          end

          pix = cr_img.pix
          stride = cr_img.stride
          h.times do |y|
            row = y * stride
            dst_row = y * w * 4
            w.times do |x|
              pal_idx = pix[row + x].to_i32
              raise FormatError.new("Palette index #{pal_idx} out of bounds (palette size #{pal_count})") if pal_idx >= pal_count
              p_off = pal_idx * 4
              dst = dst_row + x * 4
              pixels[dst] = pal_floats.unsafe_fetch(p_off)
              pixels[dst + 1] = pal_floats.unsafe_fetch(p_off + 1)
              pixels[dst + 2] = pal_floats.unsafe_fetch(p_off + 2)
              pixels[dst + 3] = pal_floats.unsafe_fetch(p_off + 3)
            end
          end
        else
          # General CrImage::Image fallback returns premultiplied 16-bit RGBA from `.rgba`.
          h.times do |y|
            dst_row = y * w * 4
            w.times do |x|
              cr_r, cr_g, cr_b, cr_a = cr_img.at(min_x + x, min_y + y).rgba
              r, g, b, a = decode_premul_16(cr_r, cr_g, cr_b, cr_a, srgb)
              dst = dst_row + x * 4
              pixels[dst] = r
              pixels[dst + 1] = g
              pixels[dst + 2] = b
              pixels[dst + 3] = a
            end
          end
        end

        Image.new(w, h, color_space, pixels)
      end

      private def self.decode_premul_16(cr_r : UInt32, cr_g : UInt32, cr_b : UInt32, cr_a : UInt32, srgb : Bool) : {Float32, Float32, Float32, Float32}
        if cr_a == 0_u32
          return {0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32}
        end
        inv_65535 = 1.0_f32 / 65535.0_f32
        a = cr_a.to_f32 * inv_65535
        if cr_a == 65535_u32
          r = cr_r.to_f32 * inv_65535
          g = cr_g.to_f32 * inv_65535
          b = cr_b.to_f32 * inv_65535
        else
          inv_a = 1.0_f32 / cr_a.to_f32
          r = (cr_r.to_f32 * inv_a).clamp(0.0_f32, 1.0_f32)
          g = (cr_g.to_f32 * inv_a).clamp(0.0_f32, 1.0_f32)
          b = (cr_b.to_f32 * inv_a).clamp(0.0_f32, 1.0_f32)
        end
        if srgb
          {ColorSpace.srgb_to_linear(r), ColorSpace.srgb_to_linear(g), ColorSpace.srgb_to_linear(b), a}
        else
          {r, g, b, a}
        end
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

      private def self.select_channel_value(
        r : Float32,
        g : Float32,
        b : Float32,
        a : Float32,
        selector : Transforms::Pack::ChannelSelector,
        invert : Bool,
      ) : Float32
        raw = case selector
              in Transforms::Pack::ChannelSelector::R    then r
              in Transforms::Pack::ChannelSelector::G    then g
              in Transforms::Pack::ChannelSelector::B    then b
              in Transforms::Pack::ChannelSelector::A    then a
              in Transforms::Pack::ChannelSelector::Luma then ColorSpace.luma(r, g, b)
              end
        v = raw.clamp(0.0_f32, 1.0_f32)
        invert ? (1.0_f32 - v) : v
      end

      private def self.stream_channel(
        cr_img : CrImage::Image,
        selector : Transforms::Pack::ChannelSelector,
        color_space : ColorSpace,
        invert : Bool,
        dst_pix : Slice(Float32),
        dst_offset : Int32,
        dst_stride : Int32,
      ) : Nil
        bounds = cr_img.bounds
        w = bounds.width
        h = bounds.height
        raise FormatError.new("Decoded image has invalid dimensions #{w}x#{h}") if w <= 0 || h <= 0

        srgb = color_space.srgb?
        min_x = bounds.min.x
        min_y = bounds.min.y
        rgb_lut = ColorSpace.u8_to_f32_lut(srgb)
        alpha_lut = ColorSpace.u8_to_f32_lut(false)
        dst_ptr = dst_pix.to_unsafe

        case cr_img
        when CrImage::NRGBA
          pix_ptr = cr_img.pix.to_unsafe
          stride = cr_img.stride
          rgb_ptr = rgb_lut.to_unsafe
          alpha_ptr = alpha_lut.to_unsafe
          h.times do |y|
            row = y * stride
            dst_row = y * w * dst_stride + dst_offset
            w.times do |x|
              src = row + x * 4
              v = case selector
                  in Transforms::Pack::ChannelSelector::R
                    rgb_ptr[pix_ptr[src].to_i32]
                  in Transforms::Pack::ChannelSelector::G
                    rgb_ptr[pix_ptr[src + 1].to_i32]
                  in Transforms::Pack::ChannelSelector::B
                    rgb_ptr[pix_ptr[src + 2].to_i32]
                  in Transforms::Pack::ChannelSelector::A
                    alpha_ptr[pix_ptr[src + 3].to_i32]
                  in Transforms::Pack::ChannelSelector::Luma
                    ColorSpace.luma(
                      rgb_ptr[pix_ptr[src].to_i32],
                      rgb_ptr[pix_ptr[src + 1].to_i32],
                      rgb_ptr[pix_ptr[src + 2].to_i32]
                    )
                  end
              v = v.clamp(0.0_f32, 1.0_f32)
              dst_ptr[dst_row + x * dst_stride] = invert ? (1.0_f32 - v) : v
            end
          end
        when CrImage::RGBA
          pix_ptr = cr_img.pix.to_unsafe
          stride = cr_img.stride
          rgb_ptr = rgb_lut.to_unsafe
          alpha_ptr = alpha_lut.to_unsafe
          h.times do |y|
            row = y * stride
            dst_row = y * w * dst_stride + dst_offset
            w.times do |x|
              src = row + x * 4
              a_b = pix_ptr[src + 3]
              r, g, b, a = if a_b == 255_u8
                             {rgb_ptr[pix_ptr[src].to_i32], rgb_ptr[pix_ptr[src + 1].to_i32], rgb_ptr[pix_ptr[src + 2].to_i32], 1.0_f32}
                           elsif a_b == 0_u8
                             {0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32}
                           else
                             inv_a = 1.0_f32 / a_b.to_f32
                             rf = (pix_ptr[src].to_f32 * inv_a).clamp(0.0_f32, 1.0_f32)
                             gf = (pix_ptr[src + 1].to_f32 * inv_a).clamp(0.0_f32, 1.0_f32)
                             bf = (pix_ptr[src + 2].to_f32 * inv_a).clamp(0.0_f32, 1.0_f32)
                             {
                               srgb ? ColorSpace.srgb_to_linear(rf) : rf,
                               srgb ? ColorSpace.srgb_to_linear(gf) : gf,
                               srgb ? ColorSpace.srgb_to_linear(bf) : bf,
                               alpha_ptr[a_b.to_i32],
                             }
                           end
              dst_ptr[dst_row + x * dst_stride] = select_channel_value(r, g, b, a, selector, invert)
            end
          end
        when CrImage::NRGBA64
          pix_ptr = cr_img.pix.to_unsafe
          stride = cr_img.stride
          inv_65535 = 1.0_f32 / 65535.0_f32
          h.times do |y|
            row = y * stride
            dst_row = y * w * dst_stride + dst_offset
            w.times do |x|
              src = row + x * 8
              r16 = pix_ptr[src].to_u16 << 8 | pix_ptr[src + 1].to_u16
              g16 = pix_ptr[src + 2].to_u16 << 8 | pix_ptr[src + 3].to_u16
              b16 = pix_ptr[src + 4].to_u16 << 8 | pix_ptr[src + 5].to_u16
              a = (pix_ptr[src + 6].to_u16 << 8 | pix_ptr[src + 7].to_u16).to_f32 * inv_65535
              r = srgb ? ColorSpace.srgb_u16_to_linear(r16) : r16.to_f32 * inv_65535
              g = srgb ? ColorSpace.srgb_u16_to_linear(g16) : g16.to_f32 * inv_65535
              b = srgb ? ColorSpace.srgb_u16_to_linear(b16) : b16.to_f32 * inv_65535
              dst_ptr[dst_row + x * dst_stride] = select_channel_value(r, g, b, a, selector, invert)
            end
          end
        when CrImage::RGBA64
          pix_ptr = cr_img.pix.to_unsafe
          stride = cr_img.stride
          inv_65535 = 1.0_f32 / 65535.0_f32
          h.times do |y|
            row = y * stride
            dst_row = y * w * dst_stride + dst_offset
            w.times do |x|
              src = row + x * 8
              a16 = pix_ptr[src + 6].to_u16 << 8 | pix_ptr[src + 7].to_u16
              r, g, b, a = if a16 == 65535_u16
                             r16 = pix_ptr[src].to_u16 << 8 | pix_ptr[src + 1].to_u16
                             g16 = pix_ptr[src + 2].to_u16 << 8 | pix_ptr[src + 3].to_u16
                             b16 = pix_ptr[src + 4].to_u16 << 8 | pix_ptr[src + 5].to_u16
                             {
                               srgb ? ColorSpace.srgb_u16_to_linear(r16) : r16.to_f32 * inv_65535,
                               srgb ? ColorSpace.srgb_u16_to_linear(g16) : g16.to_f32 * inv_65535,
                               srgb ? ColorSpace.srgb_u16_to_linear(b16) : b16.to_f32 * inv_65535,
                               1.0_f32,
                             }
                           elsif a16 == 0_u16
                             {0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32}
                           else
                             r16 = (pix_ptr[src].to_u16 << 8 | pix_ptr[src + 1].to_u16).to_f32
                             g16 = (pix_ptr[src + 2].to_u16 << 8 | pix_ptr[src + 3].to_u16).to_f32
                             b16 = (pix_ptr[src + 4].to_u16 << 8 | pix_ptr[src + 5].to_u16).to_f32
                             inv_a = 1.0_f32 / a16.to_f32
                             rf = (r16 * inv_a).clamp(0.0_f32, 1.0_f32)
                             gf = (g16 * inv_a).clamp(0.0_f32, 1.0_f32)
                             bf = (b16 * inv_a).clamp(0.0_f32, 1.0_f32)
                             {
                               srgb ? ColorSpace.srgb_to_linear(rf) : rf,
                               srgb ? ColorSpace.srgb_to_linear(gf) : gf,
                               srgb ? ColorSpace.srgb_to_linear(bf) : bf,
                               a16.to_f32 * inv_65535,
                             }
                           end
              dst_ptr[dst_row + x * dst_stride] = select_channel_value(r, g, b, a, selector, invert)
            end
          end
        when CrImage::Gray
          pix_ptr = cr_img.pix.to_unsafe
          stride = cr_img.stride
          rgb_ptr = rgb_lut.to_unsafe
          h.times do |y|
            row = y * stride
            dst_row = y * w * dst_stride + dst_offset
            w.times do |x|
              lin = rgb_ptr[pix_ptr[row + x].to_i32]
              dst_ptr[dst_row + x * dst_stride] = select_channel_value(lin, lin, lin, 1.0_f32, selector, invert)
            end
          end
        when CrImage::Gray16
          pix_ptr = cr_img.pix.to_unsafe
          stride = cr_img.stride
          inv_65535 = 1.0_f32 / 65535.0_f32
          h.times do |y|
            row = y * stride
            dst_row = y * w * dst_stride + dst_offset
            w.times do |x|
              src = row + x * 2
              v16 = pix_ptr[src].to_u16 << 8 | pix_ptr[src + 1].to_u16
              lin = srgb ? ColorSpace.srgb_u16_to_linear(v16) : v16.to_f32 * inv_65535
              dst_ptr[dst_row + x * dst_stride] = select_channel_value(lin, lin, lin, 1.0_f32, selector, invert)
            end
          end
        when CrImage::Paletted
          palette = cr_img.palette
          pal_count = palette.size
          raise FormatError.new("Paletted image has empty palette") if pal_count == 0
          pal_vals = Slice(Float32).new(pal_count, 0.0_f32)
          palette.each_with_index do |color, p_idx|
            r, g, b, a = case color
                         when CrImage::Color::NRGBA
                           {
                             rgb_lut.unsafe_fetch(color.r.to_i32),
                             rgb_lut.unsafe_fetch(color.g.to_i32),
                             rgb_lut.unsafe_fetch(color.b.to_i32),
                             alpha_lut.unsafe_fetch(color.a.to_i32),
                           }
                         else
                           cr_r, cr_g, cr_b, cr_a = color.rgba
                           decode_premul_16(cr_r, cr_g, cr_b, cr_a, srgb)
                         end
            pal_vals[p_idx] = select_channel_value(r, g, b, a, selector, invert)
          end

          pix_ptr = cr_img.pix.to_unsafe
          stride = cr_img.stride
          pal_ptr = pal_vals.to_unsafe
          h.times do |y|
            row = y * stride
            dst_row = y * w * dst_stride + dst_offset
            w.times do |x|
              pal_idx = pix_ptr[row + x].to_i32
              raise FormatError.new("Palette index #{pal_idx} out of bounds (palette size #{pal_count})") if pal_idx >= pal_count
              dst_ptr[dst_row + x * dst_stride] = pal_ptr[pal_idx]
            end
          end
        else
          h.times do |y|
            dst_row = y * w * dst_stride + dst_offset
            w.times do |x|
              cr_r, cr_g, cr_b, cr_a = cr_img.at(min_x + x, min_y + y).rgba
              r, g, b, a = decode_premul_16(cr_r, cr_g, cr_b, cr_a, srgb)
              dst_ptr[dst_row + x * dst_stride] = select_channel_value(r, g, b, a, selector, invert)
            end
          end
        end
      end
    end
  end
end
