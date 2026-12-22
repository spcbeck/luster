module Luster
  module Transforms
    # Tangent-space normal map utilities using OpenGL (`Y+`) conventions.
    module Normal
      enum HeightFilter
        Sobel
        Scharr

        def self.parse(str : String) : HeightFilter
          case str.strip.downcase
          when "sobel"  then Sobel
          when "scharr" then Scharr
          else
            raise ValidationError.new("Unsupported height filter '#{str}' (expected sobel or scharr)")
          end
        end

        def label : String
          case self
          in Sobel  then "sobel"
          in Scharr then "scharr"
          end
        end
      end

      # Flips the green channel (`g = 1.0 - g`) in-place and forces Linear color space.
      def self.flip_y!(image : Image) : Image
        image.color_space = ColorSpace::Linear
        pix = image.pixels
        w = image.width
        h = image.height
        pix_ptr = pix.to_unsafe
        min_rows = (w.to_i64 * h.to_i64 >= 262_144_i64) ? 64 : Int32::MAX

        Parallel.each_row_chunk(h, min_rows: min_rows) do |y_start, y_end|
          SIMD.flip_y_range(pix_ptr, y_start * w, y_end * w)
        end
        image
      end

      # Flips the green channel (`g = 1.0 - g`) to convert between DirectX (`Y-`)
      # and OpenGL (`Y+`) normal map conventions.
      def self.flip_y(image : Image) : Image
        flip_y!(image.clone)
      end

      # Unpacks normal vectors from `[0, 1]` to `[-1, 1]`, normalizes to unit length,
      # and repacks back to `[0, 1]` in-place, forcing Linear color space.
      def self.renormalize!(image : Image) : Image
        image.color_space = ColorSpace::Linear
        pix = image.pixels
        w = image.width
        h = image.height
        pix_ptr = pix.to_unsafe
        min_rows = (w.to_i64 * h.to_i64 >= 262_144_i64) ? 64 : Int32::MAX

        Parallel.each_row_chunk(h, min_rows: min_rows) do |y_start, y_end|
          i = y_start * w
          stop = y_end * w
          while i < stop
            idx = i * 4
            nx, ny, nz = unpack_and_normalize(pix_ptr[idx], pix_ptr[idx + 1], pix_ptr[idx + 2])
            pix_ptr[idx] = nx * 0.5_f32 + 0.5_f32
            pix_ptr[idx + 1] = ny * 0.5_f32 + 0.5_f32
            pix_ptr[idx + 2] = nz * 0.5_f32 + 0.5_f32
            i += 1
          end
        end
        image
      end

      # Unpacks normal vectors from `[0, 1]` to `[-1, 1]`, normalizes to unit length,
      # and repacks back to `[0, 1]`.
      def self.renormalize(image : Image) : Image
        renormalize!(image.clone)
      end

      # Generates an OpenGL (`Y+`) tangent-space normal map from a grayscale heightmap.
      def self.from_height(
        image : Image,
        strength : Float32 = 1.0_f32,
        filter : HeightFilter = HeightFilter::Sobel,
        wrap : Bool = false,
      ) : Image
        w = image.width
        h = image.height
        heights = Slice(Float32).new(w * h, 0.0_f32)
        src = image.pixels
        src_ptr = src.to_unsafe
        heights_ptr = heights.to_unsafe
        min_rows = (w.to_i64 * h.to_i64 >= 262_144_i64) ? 64 : Int32::MAX

        Parallel.each_row_chunk(h, min_rows: min_rows) do |y_start, y_end|
          SIMD.rgb_to_luma_range(src_ptr, heights_ptr, y_start * w, y_end * w)
        end

        out = Image.new(w, h, ColorSpace::Linear)
        dst = out.pixels
        scharr = filter.scharr?

        Parallel.each_row_chunk(h, min_rows: min_rows) do |y_start, y_end|
          y = y_start
          while y < y_end
            interior_y = y > 0 && y < h - 1
            if interior_y && w >= 3
              row_prev = (y - 1) * w
              row_curr = y * w
              row_next = (y + 1) * w

              write_sampled_height_normal(dst, heights, w, h, 0, y, strength, wrap, scharr)

              x = 1
              while x < w - 1
                tl = heights_ptr[row_prev + x - 1]
                tm = heights_ptr[row_prev + x]
                tr = heights_ptr[row_prev + x + 1]
                ml = heights_ptr[row_curr + x - 1]
                mr = heights_ptr[row_curr + x + 1]
                bl = heights_ptr[row_next + x - 1]
                bm = heights_ptr[row_next + x]
                br = heights_ptr[row_next + x + 1]
                write_height_normal(dst, row_curr + x, tl, tm, tr, ml, mr, bl, bm, br, strength, scharr)
                x += 1
              end

              write_sampled_height_normal(dst, heights, w, h, w - 1, y, strength, wrap, scharr)
            else
              w.times do |x|
                write_sampled_height_normal(dst, heights, w, h, x, y, strength, wrap, scharr)
              end
            end
            y += 1
          end
        end

        out
      end

      # Blends a detail normal map onto a base normal map using Reoriented Normal Mapping (RNM).
      def self.blend_detail(
        base : Image,
        detail : Image,
        strength : Float32 = 1.0_f32,
        strict : Bool = false,
        warnings : Array(String)? = nil,
      ) : Image
        detail_img = detail
        if detail_img.width != base.width || detail_img.height != base.height
          msg = "Detail normal dimensions #{detail_img.width}x#{detail_img.height} do not match base #{base.width}x#{base.height}"
          if strict
            raise DimensionMismatchError.new(msg)
          end
          warnings << "#{msg}; resampling detail normal" if warnings
          detail_img = Resize.call(detail_img, width: base.width, height: base.height, normal_map: true)
        end

        w = base.width
        h = base.height
        out = Image.new(w, h, ColorSpace::Linear)
        b_ptr = base.pixels.to_unsafe
        d_ptr = detail_img.pixels.to_unsafe
        o_ptr = out.pixels.to_unsafe
        min_rows = (w.to_i64 * h.to_i64 >= 262_144_i64) ? 64 : Int32::MAX

        Parallel.each_row_chunk(h, min_rows: min_rows) do |y_start, y_end|
          i = y_start * w
          stop = y_end * w
          while i < stop
            idx = i * 4

            n1x, n1y, n1z = unpack_and_normalize(b_ptr[idx], b_ptr[idx + 1], b_ptr[idx + 2])
            n2x, n2y, n2z = unpack_and_normalize(d_ptr[idx], d_ptr[idx + 1], d_ptr[idx + 2], xy_scale: strength)

            tx = n1x
            ty = n1y
            tz = n1z + 1.0_f32

            ux = -n2x
            uy = -n2y
            uz = n2z

            if tz.abs < 1e-6_f32
              rx, ry, rz = n1x, n1y, n1z
            else
              dot_tu = tx * ux + ty * uy + tz * uz
              scale = dot_tu / tz
              rx = tx * scale - ux
              ry = ty * scale - uy
              rz = tz * scale - uz
              r_len = Math.sqrt(rx * rx + ry * ry + rz * rz)
              if r_len < 1e-6_f32
                rx, ry, rz = 0.0_f32, 0.0_f32, 1.0_f32
              else
                r_inv = 1.0_f32 / r_len
                rx *= r_inv
                ry *= r_inv
                rz *= r_inv
              end
            end

            o_ptr[idx] = rx * 0.5_f32 + 0.5_f32
            o_ptr[idx + 1] = ry * 0.5_f32 + 0.5_f32
            o_ptr[idx + 2] = rz * 0.5_f32 + 0.5_f32
            o_ptr[idx + 3] = b_ptr[idx + 3]
            i += 1
          end
        end

        out
      end

      private def self.unpack_and_normalize(r : Float32, g : Float32, b : Float32, xy_scale : Float32 = 1.0_f32) : {Float32, Float32, Float32}
        nx = (r * 2.0_f32 - 1.0_f32) * xy_scale
        ny = (g * 2.0_f32 - 1.0_f32) * xy_scale
        nz = b * 2.0_f32 - 1.0_f32
        len = Math.sqrt(nx * nx + ny * ny + nz * nz)
        if !len.finite? || len < 1e-6_f32
          {0.0_f32, 0.0_f32, 1.0_f32}
        else
          inv = 1.0_f32 / len
          {nx * inv, ny * inv, nz * inv}
        end
      end

      private def self.write_sampled_height_normal(
        dst : Slice(Float32),
        heights : Slice(Float32),
        w : Int32,
        h : Int32,
        x : Int32,
        y : Int32,
        strength : Float32,
        wrap : Bool,
        scharr : Bool,
      ) : Nil
        tl = sample_height(heights, w, h, x - 1, y - 1, wrap)
        tm = sample_height(heights, w, h, x, y - 1, wrap)
        tr = sample_height(heights, w, h, x + 1, y - 1, wrap)
        ml = sample_height(heights, w, h, x - 1, y, wrap)
        mr = sample_height(heights, w, h, x + 1, y, wrap)
        bl = sample_height(heights, w, h, x - 1, y + 1, wrap)
        bm = sample_height(heights, w, h, x, y + 1, wrap)
        br = sample_height(heights, w, h, x + 1, y + 1, wrap)
        write_height_normal(dst, y * w + x, tl, tm, tr, ml, mr, bl, bm, br, strength, scharr)
      end

      private def self.write_height_normal(
        dst : Slice(Float32),
        pixel_index : Int32,
        tl : Float32,
        tm : Float32,
        tr : Float32,
        ml : Float32,
        mr : Float32,
        bl : Float32,
        bm : Float32,
        br : Float32,
        strength : Float32,
        scharr : Bool,
      ) : Nil
        dx, dy = if scharr
                   {
                     ((3.0_f32 * tr + 10.0_f32 * mr + 3.0_f32 * br) - (3.0_f32 * tl + 10.0_f32 * ml + 3.0_f32 * bl)) / 32.0_f32,
                     ((3.0_f32 * bl + 10.0_f32 * bm + 3.0_f32 * br) - (3.0_f32 * tl + 10.0_f32 * tm + 3.0_f32 * tr)) / 32.0_f32,
                   }
                 else
                   {
                     ((tr + 2.0_f32 * mr + br) - (tl + 2.0_f32 * ml + bl)) / 8.0_f32,
                     ((bl + 2.0_f32 * bm + br) - (tl + 2.0_f32 * tm + tr)) / 8.0_f32,
                   }
                 end

        # Image Y points down, while OpenGL normal Y points up.
        nx = -dx * strength
        ny = dy * strength
        nz = 1.0_f32
        inv = 1.0_f32 / Math.sqrt(nx * nx + ny * ny + nz * nz)

        idx = pixel_index * 4
        dst[idx] = nx * inv * 0.5_f32 + 0.5_f32
        dst[idx + 1] = ny * inv * 0.5_f32 + 0.5_f32
        dst[idx + 2] = nz * inv * 0.5_f32 + 0.5_f32
        dst[idx + 3] = 1.0_f32
      end

      # Folds downsampled normal-vector variance (`normal_length` in `(0, 1]`) into linear GGX roughness.
      # When `normal_length == 1.0` (flat normal), returns `base_roughness` unchanged.
      def self.toksvig_roughness(
        base_roughness : Float32,
        normal_length : Float32,
        strength : Float32 = 1.0_f32,
      ) : Float32
        r = base_roughness.clamp(0.0_f32, 1.0_f32)
        return r if strength <= 0.0_f32
        len = normal_length.clamp(1e-4_f32, 1.0_f32)
        variance = ((1.0_f32 - len) / len).clamp(0.0_f32, 1.0_f32) * strength
        return r if variance <= 0.0_f32
        alpha = r * r
        alpha2_new = (alpha * alpha + variance).clamp(0.0_f32, 1.0_f32)
        Math.sqrt(Math.sqrt(alpha2_new))
      end

      # Applies Toksvig normal-variance roughness compensation in-place from a higher-resolution
      # `source_normal` onto `target` (e.g., an ORM texture's `G` channel or a grayscale roughness map).
      # Leaves `target` untouched when `source_normal` already matches `target` dimensions.
      def self.toksvig_apply!(
        target : Image,
        source_normal : Image,
        channel : Pack::ChannelSelector = Pack::ChannelSelector::G,
        strength : Float32 = 1.0_f32,
        filter : Resize::Filter = Resize::Filter::Box,
      ) : Image
        if !strength.finite? || strength < 0.0_f32
          raise ValidationError.new("toksvig_strength must be >= 0 (got #{strength})")
        end
        return target if strength == 0.0_f32
        return target if source_normal.width == target.width && source_normal.height == target.height

        # Downsample WITHOUT renormalization so average vector length captures sub-texel normal variance.
        avg_normal = Resize.call(source_normal, width: target.width, height: target.height, filter: filter, normal_map: false)
        fold_toksvig_normals!(target, avg_normal, channel: channel, strength: strength)
      end

      # Folds unnormalized linear normals from `avg_normal` (must match `target` dimensions) into `target`.
      def self.fold_toksvig_normals!(
        target : Image,
        avg_normal : Image,
        channel : Pack::ChannelSelector = Pack::ChannelSelector::G,
        strength : Float32 = 1.0_f32,
      ) : Image
        unless target.width == avg_normal.width && target.height == avg_normal.height
          raise DimensionMismatchError.new(
            "Toksvig target #{target.width}x#{target.height} must match averaged normal #{avg_normal.width}x#{avg_normal.height}"
          )
        end
        target.color_space = ColorSpace::Linear
        total = target.width * target.height
        dst = target.pixels.to_unsafe
        nrm = avg_normal.pixels.to_unsafe
        i = 0

        while i < total
          idx = i * 4
          nx = nrm[idx] * 2.0_f32 - 1.0_f32
          ny = nrm[idx + 1] * 2.0_f32 - 1.0_f32
          nz = nrm[idx + 2] * 2.0_f32 - 1.0_f32
          len = Math.sqrt(nx * nx + ny * ny + nz * nz)

          case channel
          in Pack::ChannelSelector::R
            dst[idx] = toksvig_roughness(dst[idx], len, strength)
          in Pack::ChannelSelector::G
            dst[idx + 1] = toksvig_roughness(dst[idx + 1], len, strength)
          in Pack::ChannelSelector::B
            dst[idx + 2] = toksvig_roughness(dst[idx + 2], len, strength)
          in Pack::ChannelSelector::A
            dst[idx + 3] = toksvig_roughness(dst[idx + 3], len, strength)
          in Pack::ChannelSelector::Luma
            base = ColorSpace.luma(dst[idx], dst[idx + 1], dst[idx + 2])
            updated = toksvig_roughness(base, len, strength)
            dst[idx] = updated
            dst[idx + 1] = updated
            dst[idx + 2] = updated
          end
          i += 1
        end

        target
      end

      private def self.sample_height(heights : Slice(Float32), w : Int32, h : Int32, x : Int32, y : Int32, wrap : Bool) : Float32
        sx = wrap ? (x % w) : x.clamp(0, w - 1)
        sy = wrap ? (y % h) : y.clamp(0, h - 1)
        heights[sy * w + sx]
      end
    end
  end
end
