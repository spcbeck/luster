module Luster
  module Transforms
    # Channel extraction and ORM unpacking utilities (inverse of `Transforms::Pack`).
    module Unpack
      # Extracts a single channel (or luma) into a linear grayscale RGBA `Image` (`R = G = B = val`, `A = 1.0`).
      def self.channel(
        image : Image,
        selector : Pack::ChannelSelector,
        invert : Bool = false,
      ) : Image
        w = image.width
        h = image.height
        out_img = Image.new(w, h, ColorSpace::Linear)
        src = image.pixels.to_unsafe
        dst = out_img.pixels.to_unsafe
        min_rows = (w.to_i64 * h.to_i64 >= 262_144_i64) ? 64 : Int32::MAX

        Parallel.each_row_chunk(h, min_rows: min_rows) do |y_start, y_end|
          i = y_start * w
          stop = y_end * w
          while i < stop
            idx = i * 4
            raw = case selector
                  in Pack::ChannelSelector::R    then src[idx]
                  in Pack::ChannelSelector::G    then src[idx + 1]
                  in Pack::ChannelSelector::B    then src[idx + 2]
                  in Pack::ChannelSelector::A    then src[idx + 3]
                  in Pack::ChannelSelector::Luma then ColorSpace.luma(src[idx], src[idx + 1], src[idx + 2])
                  end
            val = raw.clamp(0.0_f32, 1.0_f32)
            val = 1.0_f32 - val if invert
            dst[idx] = val
            dst[idx + 1] = val
            dst[idx + 2] = val
            dst[idx + 3] = 1.0_f32
            i += 1
          end
        end

        out_img
      end

      # Splits a packed ORM (Occlusion / Roughness / Metallic) texture into `{ao, roughness, metallic}`.
      def self.orm(image : Image) : {Image, Image, Image}
        {
          channel(image, Pack::ChannelSelector::R),
          channel(image, Pack::ChannelSelector::G),
          channel(image, Pack::ChannelSelector::B),
        }
      end
    end
  end
end
