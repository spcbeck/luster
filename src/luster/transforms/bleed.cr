module Luster
  module Transforms
    # Dilates RGB values outward into transparent pixels (`a <= alpha_threshold`)
    # so bilinear/mipmap filtering does not sample black fringes around cutouts.
    module Bleed
      def self.call(image : Image, radius : Int32 = 8, alpha_threshold : Float32 = 0.0_f32) : Image
        raise ValidationError.new("Bleed radius must be >= 0 (got #{radius})") if radius < 0

        w = image.width
        h = image.height
        total = w * h

        result = image.clone
        return result if radius == 0

        filled = Array(Bool).new(total, false)
        src_pix = result.pixels

        total.times do |i|
          filled[i] = src_pix[i * 4 + 3] > alpha_threshold
        end

        dst_buf = Slice(Float32).new(src_pix.size, 0.0_f32)
        src_pix.copy_to(dst_buf)
        next_filled = filled.dup

        radius.times do
          changed = false

          h.times do |y|
            y_min = y > 0 ? y - 1 : 0
            y_max = y < h - 1 ? y + 1 : h - 1

            w.times do |x|
              idx = y * w + x
              next if filled[idx]

              x_min = x > 0 ? x - 1 : 0
              x_max = x < w - 1 ? x + 1 : w - 1

              sum_r = 0.0_f32
              sum_g = 0.0_f32
              sum_b = 0.0_f32
              count = 0

              ny = y_min
              while ny <= y_max
                nx = x_min
                while nx <= x_max
                  if nx != x || ny != y
                    n_idx = ny * w + nx
                    if filled[n_idx]
                      p_idx = n_idx * 4
                      sum_r += src_pix[p_idx]
                      sum_g += src_pix[p_idx + 1]
                      sum_b += src_pix[p_idx + 2]
                      count += 1
                    end
                  end
                  nx += 1
                end
                ny += 1
              end

              if count > 0
                inv = 1.0_f32 / count.to_f32
                p_idx = idx * 4
                dst_buf[p_idx] = sum_r * inv
                dst_buf[p_idx + 1] = sum_g * inv
                dst_buf[p_idx + 2] = sum_b * inv
                # Preserve original alpha
                next_filled[idx] = true
                changed = true
              end
            end
          end

          break unless changed
          dst_buf.copy_to(src_pix)
          filled.replace(next_filled)
        end

        result
      end
    end
  end
end
