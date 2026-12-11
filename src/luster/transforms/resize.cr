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
          in Lanczos  then 3.0
          in Bicubic  then 2.0
          in Bilinear then 1.0
          in Box      then 0.5
          end
        end

        def weight(x : Float64) : Float64
          ax = x.abs
          case self
          in Lanczos
            return 1.0 if ax < 1e-8
            return 0.0 if ax >= 3.0
            px = Math::PI * ax
            (Math.sin(px) / px) * (Math.sin(px / 3.0) / (px / 3.0))
          in Bicubic
            # Catmull-Rom spline (a = -0.5)
            if ax < 1.0
              1.5 * ax * ax * ax - 2.5 * ax * ax + 1.0
            elsif ax < 2.0
              -0.5 * ax * ax * ax + 2.5 * ax * ax - 4.0 * ax + 2.0
            else
              0.0
            end
          in Bilinear
            ax < 1.0 ? 1.0 - ax : 0.0
          in Box
            ax <= 0.5 ? 1.0 : 0.0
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
        src = bleed ? Bleed.call(image, radius: bleed_radius, copy_if_opaque: false) : image
        dst_w, dst_h = resolve_dimensions(src.width, src.height, width, height, max_size)
        out_cs = normal_map ? ColorSpace::Linear : src.color_space

        if dst_w == src.width && dst_h == src.height
          result = src.clone
          result.color_space = out_cs
          return normal_map ? Normal.renormalize!(result) : result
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
                      temp
                    else
                      resample_vertical(temp, dst_w, src.height, dst_h, filter, hdr)
                    end

        result = Image.new(dst_w, dst_h, out_cs, final_pix)
        normal_map ? Normal.renormalize!(result) : result
      end

      def self.resample_channel(
        src : Slice(Float32),
        src_w : Int32,
        src_h : Int32,
        dst_w : Int32,
        dst_h : Int32,
        filter : Filter = Filter::Lanczos,
      ) : Slice(Float32)
        if dst_w == src_w && dst_h == src_h
          copy = Slice(Float32).new(src.size, 0.0_f32)
          src.copy_to(copy)
          return copy
        end

        temp = if dst_w == src_w
                 src
               else
                 resample_channel_horizontal(src, src_w, src_h, dst_w, filter)
               end

        if dst_h == src_h
          if temp.same?(src)
            copy = Slice(Float32).new(src.size, 0.0_f32)
            src.copy_to(copy)
            copy
          else
            temp
          end
        else
          resample_channel_vertical(temp, dst_w, src_h, dst_h, filter)
        end
      end

      private struct KernelTap
        getter indices : Slice(Int32)
        getter weights : Slice(Float64)

        def initialize(@indices : Slice(Int32), @weights : Slice(Float64))
        end
      end

      private def self.build_taps(src_len : Int32, dst_len : Int32, filter : Filter) : Array(KernelTap)
        scale = dst_len.to_f64 / src_len.to_f64
        downscale = scale < 1.0
        support = downscale ? (filter.radius / scale) : filter.radius
        filter_scale = downscale ? scale : 1.0
        max_idx = src_len - 1

        Array(KernelTap).new(dst_len) do |dst_i|
          center = (dst_i.to_f64 + 0.5) / scale - 0.5
          left = (center - support).floor.to_i32
          right = (center + support).ceil.to_i32

          indices = [] of Int32
          weights = [] of Float64
          sum = 0.0
          k = left
          while k <= right
            w = filter.weight((k.to_f64 - center) * filter_scale)
            if w != 0.0
              clamped = k.clamp(0, max_idx)
              if !indices.empty? && indices.last == clamped
                weights[weights.size - 1] += w
              else
                indices << clamped
                weights << w
              end
              sum += w
            end
            k += 1
          end

          if sum.abs < 1e-12
            nearest = center.round.to_i32.clamp(0, max_idx)
            KernelTap.new(Slice(Int32).new(1, nearest), Slice(Float64).new(1, 1.0))
          else
            inv_sum = 1.0 / sum
            count = indices.size
            idx_slice = Slice(Int32).new(count) { |i| indices.unsafe_fetch(i) }
            wt_slice = Slice(Float64).new(count) { |i| weights.unsafe_fetch(i) * inv_sum }
            KernelTap.new(idx_slice, wt_slice)
          end
        end
      end

      private def self.resample_horizontal(src : Slice(Float32), src_w : Int32, h : Int32, dst_w : Int32, filter : Filter, hdr : Bool) : Slice(Float32)
        taps = build_taps(src_w, dst_w, filter)
        out = Slice(Float32).new(dst_w * h * 4, 0.0_f32)
        src_ptr = src.to_unsafe
        out_ptr = out.to_unsafe
        min_rows = (src_w.to_i64 * h.to_i64 >= 262_144_i64 || dst_w.to_i64 * h.to_i64 >= 262_144_i64) ? 64 : Int32::MAX

        Parallel.each_row_chunk(h, min_rows: min_rows) do |y_start, y_end|
          y = y_start
          while y < y_end
            src_row = y * src_w * 4
            dst_row = y * dst_w * 4

            dx = 0
            while dx < dst_w
              tap = taps.unsafe_fetch(dx)
              tap_indices = tap.indices
              tap_weights = tap.weights
              tap_count = tap_indices.size

              r = 0.0
              g = 0.0
              b = 0.0
              a = 0.0

              tap_idx = 0
              while tap_idx < tap_count
                w = tap_weights.unsafe_fetch(tap_idx)
                s_idx = src_row + tap_indices.unsafe_fetch(tap_idx) * 4
                r += src_ptr[s_idx].to_f64 * w
                g += src_ptr[s_idx + 1].to_f64 * w
                b += src_ptr[s_idx + 2].to_f64 * w
                a += src_ptr[s_idx + 3].to_f64 * w
                tap_idx += 1
              end

              d_idx = dst_row + dx * 4
              out_ptr[d_idx] = (hdr ? (r < 0.0 ? 0.0 : r) : r.clamp(0.0, 1.0)).to_f32
              out_ptr[d_idx + 1] = (hdr ? (g < 0.0 ? 0.0 : g) : g.clamp(0.0, 1.0)).to_f32
              out_ptr[d_idx + 2] = (hdr ? (b < 0.0 ? 0.0 : b) : b.clamp(0.0, 1.0)).to_f32
              out_ptr[d_idx + 3] = a.clamp(0.0, 1.0).to_f32
              dx += 1
            end
            y += 1
          end
        end

        out
      end

      private def self.resample_vertical(src : Slice(Float32), w : Int32, src_h : Int32, dst_h : Int32, filter : Filter, hdr : Bool) : Slice(Float32)
        taps = build_taps(src_h, dst_h, filter)
        out = Slice(Float32).new(w * dst_h * 4, 0.0_f32)
        row_floats = w * 4
        src_ptr = src.to_unsafe
        out_ptr = out.to_unsafe
        min_rows = (w.to_i64 * src_h.to_i64 >= 262_144_i64 || w.to_i64 * dst_h.to_i64 >= 262_144_i64) ? 64 : Int32::MAX

        Parallel.each_row_chunk(dst_h, min_rows: min_rows) do |y_start, y_end|
          row_acc = Slice(Float64).new(row_floats, 0.0)
          acc_ptr = row_acc.to_unsafe
          dy = y_start
          while dy < y_end
            row_acc.fill(0.0)
            tap = taps.unsafe_fetch(dy)
            tap_indices = tap.indices
            tap_weights = tap.weights
            tap_count = tap_indices.size

            tap_idx = 0
            while tap_idx < tap_count
              src_row = tap_indices.unsafe_fetch(tap_idx) * row_floats
              weight = tap_weights.unsafe_fetch(tap_idx)
              k = 0
              while k < row_floats
                acc_ptr[k] += src_ptr[src_row + k].to_f64 * weight
                k += 1
              end
              tap_idx += 1
            end

            dst_row = dy * row_floats
            x = 0
            while x < w
              off = x * 4
              r = acc_ptr[off]
              g = acc_ptr[off + 1]
              b = acc_ptr[off + 2]
              a = acc_ptr[off + 3]

              d_idx = dst_row + off
              out_ptr[d_idx] = (hdr ? (r < 0.0 ? 0.0 : r) : r.clamp(0.0, 1.0)).to_f32
              out_ptr[d_idx + 1] = (hdr ? (g < 0.0 ? 0.0 : g) : g.clamp(0.0, 1.0)).to_f32
              out_ptr[d_idx + 2] = (hdr ? (b < 0.0 ? 0.0 : b) : b.clamp(0.0, 1.0)).to_f32
              out_ptr[d_idx + 3] = a.clamp(0.0, 1.0).to_f32
              x += 1
            end
            dy += 1
          end
        end

        out
      end

      private def self.resample_channel_horizontal(src : Slice(Float32), src_w : Int32, h : Int32, dst_w : Int32, filter : Filter) : Slice(Float32)
        taps = build_taps(src_w, dst_w, filter)
        out = Slice(Float32).new(dst_w * h, 0.0_f32)
        src_ptr = src.to_unsafe
        out_ptr = out.to_unsafe
        min_rows = (src_w.to_i64 * h.to_i64 >= 262_144_i64 || dst_w.to_i64 * h.to_i64 >= 262_144_i64) ? 64 : Int32::MAX

        Parallel.each_row_chunk(h, min_rows: min_rows) do |y_start, y_end|
          y = y_start
          while y < y_end
            src_row = y * src_w
            dst_row = y * dst_w
            dx = 0
            while dx < dst_w
              tap = taps.unsafe_fetch(dx)
              tap_indices = tap.indices
              tap_weights = tap.weights
              tap_count = tap_indices.size

              sum = 0.0
              tap_idx = 0
              while tap_idx < tap_count
                sum += src_ptr[src_row + tap_indices.unsafe_fetch(tap_idx)].to_f64 * tap_weights.unsafe_fetch(tap_idx)
                tap_idx += 1
              end
              out_ptr[dst_row + dx] = sum.clamp(0.0, 1.0).to_f32
              dx += 1
            end
            y += 1
          end
        end

        out
      end

      private def self.resample_channel_vertical(src : Slice(Float32), w : Int32, src_h : Int32, dst_h : Int32, filter : Filter) : Slice(Float32)
        taps = build_taps(src_h, dst_h, filter)
        out = Slice(Float32).new(w * dst_h, 0.0_f32)
        src_ptr = src.to_unsafe
        out_ptr = out.to_unsafe
        min_rows = (w.to_i64 * src_h.to_i64 >= 262_144_i64 || w.to_i64 * dst_h.to_i64 >= 262_144_i64) ? 64 : Int32::MAX

        Parallel.each_row_chunk(dst_h, min_rows: min_rows) do |y_start, y_end|
          row_acc = Slice(Float64).new(w, 0.0)
          acc_ptr = row_acc.to_unsafe
          dy = y_start
          while dy < y_end
            row_acc.fill(0.0)
            tap = taps.unsafe_fetch(dy)
            tap_indices = tap.indices
            tap_weights = tap.weights
            tap_count = tap_indices.size

            tap_idx = 0
            while tap_idx < tap_count
              src_row = tap_indices.unsafe_fetch(tap_idx) * w
              weight = tap_weights.unsafe_fetch(tap_idx)
              x = 0
              while x < w
                acc_ptr[x] += src_ptr[src_row + x].to_f64 * weight
                x += 1
              end
              tap_idx += 1
            end

            dst_row = dy * w
            x = 0
            while x < w
              out_ptr[dst_row + x] = acc_ptr[x].clamp(0.0, 1.0).to_f32
              x += 1
            end
            dy += 1
          end
        end

        out
      end
    end
  end
end
