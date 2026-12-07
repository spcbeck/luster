module Luster
  module Transforms
    # Linear-space separable resampler with proper downscale kernel support scaling,
    # optional alpha-edge bleed, and normal-map renormalization.
    module Resize
      enum Filter
        Lanczos
        Bicubic
        Bilinear
        Box

        def self.parse(str : String) : Filter
          case str.strip.downcase
          when "lanczos", "lanczos3" then Lanczos
          when "bicubic", "cubic"    then Bicubic
          when "bilinear", "linear"  then Bilinear
          when "box"                 then Box
          else
            raise ValidationError.new("Unsupported resize filter '#{str}' (expected lanczos, bicubic, bilinear, or box)")
          end
        end

        def radius : Float64
          case self
          when Lanczos  then 3.0
          when Bicubic  then 2.0
          when Bilinear then 1.0
          when Box      then 0.5
          else               1.0
          end
        end

        def weight(x : Float64) : Float64
          ax = x.abs
          case self
          when Lanczos
            return 1.0 if ax < 1e-8
            return 0.0 if ax >= 3.0
            px = Math::PI * ax
            (Math.sin(px) / px) * (Math.sin(px / 3.0) / (px / 3.0))
          when Bicubic
            # Catmull-Rom spline (a = -0.5)
            if ax < 1.0
              1.5 * ax * ax * ax - 2.5 * ax * ax + 1.0
            elsif ax < 2.0
              -0.5 * ax * ax * ax + 2.5 * ax * ax - 4.0 * ax + 2.0
            else
              0.0
            end
          when Bilinear
            ax < 1.0 ? 1.0 - ax : 0.0
          when Box
            ax <= 0.5 ? 1.0 : 0.0
          else
            0.0
          end
        end
      end

      # Computes target `(width, height)` respecting aspect ratio when one dimension or `max_size` is given.
      def self.resolve_dimensions(
        src_w : Int32,
        src_h : Int32,
        width : Int32? = nil,
        height : Int32? = nil,
        max_size : Int32? = nil,
      ) : {Int32, Int32}
        if max_px = max_size
          raise ValidationError.new("max_size must be positive (got #{max_px})") if max_px <= 0
          if src_w > max_px || src_h > max_px
            if src_w >= src_h
              target_w = max_px
              target_h = ((max_px.to_f64 * src_h.to_f64) / src_w.to_f64).round.to_i32.clamp(1, max_px)
              return {target_w, target_h}
            else
              target_h = max_px
              target_w = ((max_px.to_f64 * src_w.to_f64) / src_h.to_f64).round.to_i32.clamp(1, max_px)
              return {target_w, target_h}
            end
          else
            return {src_w, src_h}
          end
        end

        if w = width
          raise ValidationError.new("width must be positive (got #{w})") if w <= 0
          if h = height
            raise ValidationError.new("height must be positive (got #{h})") if h <= 0
            return {w, h}
          end
          target_h = ((w.to_f64 * src_h.to_f64) / src_w.to_f64).round.to_i32.clamp(1, Int32::MAX)
          return {w, target_h}
        end

        if h = height
          raise ValidationError.new("height must be positive (got #{h})") if h <= 0
          target_w = ((h.to_f64 * src_w.to_f64) / src_h.to_f64).round.to_i32.clamp(1, Int32::MAX)
          return {target_w, h}
        end

        {src_w, src_h}
      end

      def self.call(
        image : Image,
        width : Int32? = nil,
        height : Int32? = nil,
        max_size : Int32? = nil,
        filter : Filter = Filter::Lanczos,
        normal_map : Bool = false,
        bleed : Bool = false,
        bleed_radius : Int32 = 8,
      ) : Image
        src = bleed ? Bleed.call(image, radius: bleed_radius) : image
        dst_w, dst_h = resolve_dimensions(src.width, src.height, width, height, max_size)
        out_cs = normal_map ? ColorSpace::Linear : src.color_space

        if dst_w == src.width && dst_h == src.height
          result = src.clone
          result.color_space = out_cs
          return normal_map ? Normal.renormalize(result) : result
        end

        hdr = out_cs.hdr?

        # Pass 1: Horizontal (src.width x src.height -> dst_w x src.height)
        temp = if dst_w == src.width
                 src.pixels
               else
                 resample_horizontal(src.pixels, src.width, src.height, dst_w, filter, hdr)
               end

        # Pass 2: Vertical (dst_w x src.height -> dst_w x dst_h)
        final_pix = if dst_h == src.height
                      if dst_w == src.width
                        src.pixels.dup
                      else
                        temp
                      end
                    else
                      resample_vertical(temp, dst_w, src.height, dst_h, filter, hdr)
                    end

        result = Image.new(dst_w, dst_h, out_cs, final_pix)
        normal_map ? Normal.renormalize(result) : result
      end

      private struct KernelTap
        getter start : Int32
        getter weights : Array(Float64)

        def initialize(@start : Int32, @weights : Array(Float64))
        end
      end

      private def self.build_taps(src_len : Int32, dst_len : Int32, filter : Filter) : Array(KernelTap)
        scale = dst_len.to_f64 / src_len.to_f64
        downscale = scale < 1.0
        support = downscale ? (filter.radius / scale) : filter.radius
        filter_scale = downscale ? scale : 1.0

        Array(KernelTap).new(dst_len) do |dst_i|
          center = (dst_i.to_f64 + 0.5) / scale - 0.5
          left = (center - support).floor.to_i32
          right = (center + support).ceil.to_i32

          weights = Array(Float64).new(right - left + 1, 0.0)
          sum = 0.0
          k = left
          idx = 0
          while k <= right
            d = (k.to_f64 - center) * filter_scale
            w = filter.weight(d)
            weights[idx] = w
            sum += w
            k += 1
            idx += 1
          end

          if sum.abs < 1e-12
            nearest = center.round.to_i32.clamp(0, src_len - 1)
            KernelTap.new(nearest, [1.0])
          else
            inv_sum = 1.0 / sum
            weights.map! { |v| v * inv_sum }
            KernelTap.new(left, weights)
          end
        end
      end

      private def self.resample_horizontal(src : Slice(Float32), src_w : Int32, h : Int32, dst_w : Int32, filter : Filter, hdr : Bool) : Slice(Float32)
        taps = build_taps(src_w, dst_w, filter)
        out = Slice(Float32).new(dst_w * h * 4, 0.0_f32)
        max_x = src_w - 1

        h.times do |y|
          src_row = y * src_w * 4
          dst_row = y * dst_w * 4

          dst_w.times do |dx|
            tap = taps[dx]
            r = 0.0
            g = 0.0
            b = 0.0
            a = 0.0

            tap.weights.each_with_index do |w, j|
              next if w == 0.0
              sx = (tap.start + j).clamp(0, max_x)
              s_idx = src_row + sx * 4
              r += src[s_idx].to_f64 * w
              g += src[s_idx + 1].to_f64 * w
              b += src[s_idx + 2].to_f64 * w
              a += src[s_idx + 3].to_f64 * w
            end

            d_idx = dst_row + dx * 4
            out[d_idx] = (hdr ? (r < 0.0 ? 0.0 : r) : r.clamp(0.0, 1.0)).to_f32
            out[d_idx + 1] = (hdr ? (g < 0.0 ? 0.0 : g) : g.clamp(0.0, 1.0)).to_f32
            out[d_idx + 2] = (hdr ? (b < 0.0 ? 0.0 : b) : b.clamp(0.0, 1.0)).to_f32
            out[d_idx + 3] = a.clamp(0.0, 1.0).to_f32
          end
        end

        out
      end

      private def self.resample_vertical(src : Slice(Float32), w : Int32, src_h : Int32, dst_h : Int32, filter : Filter, hdr : Bool) : Slice(Float32)
        taps = build_taps(src_h, dst_h, filter)
        out = Slice(Float32).new(w * dst_h * 4, 0.0_f32)
        max_y = src_h - 1

        dst_h.times do |dy|
          tap = taps[dy]
          dst_row = dy * w * 4

          w.times do |x|
            r = 0.0
            g = 0.0
            b = 0.0
            a = 0.0

            tap.weights.each_with_index do |wt, j|
              next if wt == 0.0
              sy = (tap.start + j).clamp(0, max_y)
              s_idx = (sy * w + x) * 4
              r += src[s_idx].to_f64 * wt
              g += src[s_idx + 1].to_f64 * wt
              b += src[s_idx + 2].to_f64 * wt
              a += src[s_idx + 3].to_f64 * wt
            end

            d_idx = dst_row + x * 4
            out[d_idx] = (hdr ? (r < 0.0 ? 0.0 : r) : r.clamp(0.0, 1.0)).to_f32
            out[d_idx + 1] = (hdr ? (g < 0.0 ? 0.0 : g) : g.clamp(0.0, 1.0)).to_f32
            out[d_idx + 2] = (hdr ? (b < 0.0 ? 0.0 : b) : b.clamp(0.0, 1.0)).to_f32
            out[d_idx + 3] = a.clamp(0.0, 1.0).to_f32
          end
        end

        out
      end
    end
  end
end
