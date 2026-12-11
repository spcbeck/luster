module Luster
  module Transforms
    # Dilates RGB values outward into transparent pixels (`a <= alpha_threshold`)
    # so bilinear/mipmap filtering does not sample black fringes around cutouts.
    module Bleed
      private UNFILLED = 0_u8
      private FILLED   = 1_u8
      private QUEUED   = 2_u8

      def self.call(image : Image, radius : Int32 = 8, alpha_threshold : Float32 = 0.0_f32, copy_if_opaque : Bool = true) : Image
        raise ValidationError.new("Bleed radius must be >= 0 (got #{radius})") if radius < 0

        w = image.width
        h = image.height
        total = w * h

        return (copy_if_opaque ? image.clone : image) if radius == 0

        src_pix = image.pixels
        has_transparent = false
        i = 0
        while i < total
          if src_pix[i * 4 + 3] <= alpha_threshold
            has_transparent = true
            break
          end
          i += 1
        end
        return (copy_if_opaque ? image.clone : image) unless has_transparent

        result = image.clone
        pix = result.pixels
        state = Bytes.new(total, UNFILLED)

        total.times do |j|
          state[j] = FILLED if pix[j * 4 + 3] > alpha_threshold
        end

        frontier = [] of Int32
        next_frontier = [] of Int32
        wave_rgb = Slice(Float32).empty

        h.times do |y|
          y_min = y > 0 ? y - 1 : 0
          y_max = y < h - 1 ? y + 1 : h - 1
          w.times do |x|
            idx = y * w + x
            next unless state[idx] == FILLED
            enqueue_neighbors(x, y, w, y_min, y_max, state, frontier)
          end
        end

        radius.times do |wave_idx|
          break if frontier.empty?

          needed = frontier.size * 3
          wave_rgb = Slice(Float32).new(needed, 0.0_f32) if wave_rgb.size < needed

          # Compute phase: average RGB of already-filled 8-connected neighbors.
          frontier.each_with_index do |idx, k|
            x = idx % w
            y = idx // w
            x_min = x > 0 ? x - 1 : 0
            x_max = x < w - 1 ? x + 1 : w - 1
            y_min = y > 0 ? y - 1 : 0
            y_max = y < h - 1 ? y + 1 : h - 1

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
                  if state[n_idx] == FILLED
                    p_idx = n_idx * 4
                    sum_r += pix[p_idx]
                    sum_g += pix[p_idx + 1]
                    sum_b += pix[p_idx + 2]
                    count += 1
                  end
                end
                nx += 1
              end
              ny += 1
            end

            w_idx = k * 3
            if count > 0
              inv = 1.0_f32 / count.to_f32
              wave_rgb[w_idx] = sum_r * inv
              wave_rgb[w_idx + 1] = sum_g * inv
              wave_rgb[w_idx + 2] = sum_b * inv
            else
              wave_rgb[w_idx] = 0.0_f32
              wave_rgb[w_idx + 1] = 0.0_f32
              wave_rgb[w_idx + 2] = 0.0_f32
            end
          end

          # Commit phase: write wave RGB (alpha untouched) and mark pixels filled.
          frontier.each_with_index do |idx, k|
            p_idx = idx * 4
            w_idx = k * 3
            pix[p_idx] = wave_rgb[w_idx]
            pix[p_idx + 1] = wave_rgb[w_idx + 1]
            pix[p_idx + 2] = wave_rgb[w_idx + 2]
            state[idx] = FILLED
          end

          # Expand phase: queue unvisited neighbors for the next wave.
          if wave_idx + 1 < radius
            next_frontier.clear
            frontier.each do |idx|
              x = idx % w
              y = idx // w
              y_min = y > 0 ? y - 1 : 0
              y_max = y < h - 1 ? y + 1 : h - 1
              enqueue_neighbors(x, y, w, y_min, y_max, state, next_frontier)
            end
            frontier, next_frontier = next_frontier, frontier
          end
        end

        result
      end

      private def self.enqueue_neighbors(
        x : Int32,
        y : Int32,
        w : Int32,
        y_min : Int32,
        y_max : Int32,
        state : Bytes,
        frontier : Array(Int32),
      ) : Nil
        x_min = x > 0 ? x - 1 : 0
        x_max = x < w - 1 ? x + 1 : w - 1
        ny = y_min
        while ny <= y_max
          nx = x_min
          while nx <= x_max
            if nx != x || ny != y
              n_idx = ny * w + nx
              if state[n_idx] == UNFILLED
                state[n_idx] = QUEUED
                frontier << n_idx
              end
            end
            nx += 1
          end
          ny += 1
        end
      end
    end
  end
end
