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
      end

      # Flips the green channel (`g = 1.0 - g`) to convert between DirectX (`Y-`)
      # and OpenGL (`Y+`) normal map conventions.
      def self.flip_y(image : Image) : Image
        out = image.clone
        out.color_space = ColorSpace::Linear
        pix = out.pixels
        total = out.width * out.height
        i = 0
        while i < total
          idx = i * 4
          pix[idx + 1] = 1.0_f32 - pix[idx + 1]
          i += 1
        end
        out
      end

      # Unpacks normal vectors from `[0, 1]` to `[-1, 1]`, normalizes to unit length,
      # and repacks back to `[0, 1]`.
      def self.renormalize(image : Image) : Image
        out = image.clone
        out.color_space = ColorSpace::Linear
        pix = out.pixels
        total = out.width * out.height
        i = 0
        while i < total
          idx = i * 4
          nx = pix[idx] * 2.0_f32 - 1.0_f32
          ny = pix[idx + 1] * 2.0_f32 - 1.0_f32
          nz = pix[idx + 2] * 2.0_f32 - 1.0_f32
          len = Math.sqrt(nx * nx + ny * ny + nz * nz)
          if len < 1e-6_f32
            nx = 0.0_f32
            ny = 0.0_f32
            nz = 1.0_f32
          else
            inv = 1.0_f32 / len
            nx *= inv
            ny *= inv
            nz *= inv
          end
          pix[idx] = nx * 0.5_f32 + 0.5_f32
          pix[idx + 1] = ny * 0.5_f32 + 0.5_f32
          pix[idx + 2] = nz * 0.5_f32 + 0.5_f32
          i += 1
        end
        out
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

        (w * h).times do |i|
          idx = i * 4
          heights[i] = 0.2126_f32 * src[idx] + 0.7152_f32 * src[idx + 1] + 0.0722_f32 * src[idx + 2]
        end

        out = Image.new(w, h, ColorSpace::Linear)
        dst = out.pixels

        h.times do |y|
          w.times do |x|
            tl = sample_height(heights, w, h, x - 1, y - 1, wrap)
            tm = sample_height(heights, w, h, x, y - 1, wrap)
            tr = sample_height(heights, w, h, x + 1, y - 1, wrap)
            ml = sample_height(heights, w, h, x - 1, y, wrap)
            mr = sample_height(heights, w, h, x + 1, y, wrap)
            bl = sample_height(heights, w, h, x - 1, y + 1, wrap)
            bm = sample_height(heights, w, h, x, y + 1, wrap)
            br = sample_height(heights, w, h, x + 1, y + 1, wrap)

            dx, dy = case filter
                     when .sobel?
                       {
                         ((tr + 2.0_f32 * mr + br) - (tl + 2.0_f32 * ml + bl)) / 8.0_f32,
                         ((bl + 2.0_f32 * bm + br) - (tl + 2.0_f32 * tm + tr)) / 8.0_f32,
                       }
                     else # Scharr
                       {
                         ((3.0_f32 * tr + 10.0_f32 * mr + 3.0_f32 * br) - (3.0_f32 * tl + 10.0_f32 * ml + 3.0_f32 * bl)) / 32.0_f32,
                         ((3.0_f32 * bl + 10.0_f32 * bm + 3.0_f32 * br) - (3.0_f32 * tl + 10.0_f32 * tm + 3.0_f32 * tr)) / 32.0_f32,
                       }
                     end

            # Image Y points down, while OpenGL normal Y points up.
            nx = -dx * strength
            ny = dy * strength
            nz = 1.0_f32
            inv = 1.0_f32 / Math.sqrt(nx * nx + ny * ny + nz * nz)

            idx = (y * w + x) * 4
            dst[idx] = nx * inv * 0.5_f32 + 0.5_f32
            dst[idx + 1] = ny * inv * 0.5_f32 + 0.5_f32
            dst[idx + 2] = nz * inv * 0.5_f32 + 0.5_f32
            dst[idx + 3] = 1.0_f32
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

        out = Image.new(base.width, base.height, ColorSpace::Linear)
        b_pix = base.pixels
        d_pix = detail_img.pixels
        o_pix = out.pixels
        total = base.width * base.height

        i = 0
        while i < total
          idx = i * 4

          n1x = b_pix[idx] * 2.0_f32 - 1.0_f32
          n1y = b_pix[idx + 1] * 2.0_f32 - 1.0_f32
          n1z = b_pix[idx + 2] * 2.0_f32 - 1.0_f32
          len1 = Math.sqrt(n1x * n1x + n1y * n1y + n1z * n1z)
          if len1 < 1e-6_f32
            n1x, n1y, n1z = 0.0_f32, 0.0_f32, 1.0_f32
          else
            inv1 = 1.0_f32 / len1
            n1x *= inv1
            n1y *= inv1
            n1z *= inv1
          end

          n2x = (d_pix[idx] * 2.0_f32 - 1.0_f32) * strength
          n2y = (d_pix[idx + 1] * 2.0_f32 - 1.0_f32) * strength
          n2z = d_pix[idx + 2] * 2.0_f32 - 1.0_f32
          len2 = Math.sqrt(n2x * n2x + n2y * n2y + n2z * n2z)
          if len2 < 1e-6_f32
            n2x, n2y, n2z = 0.0_f32, 0.0_f32, 1.0_f32
          else
            inv2 = 1.0_f32 / len2
            n2x *= inv2
            n2y *= inv2
            n2z *= inv2
          end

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

          o_pix[idx] = rx * 0.5_f32 + 0.5_f32
          o_pix[idx + 1] = ry * 0.5_f32 + 0.5_f32
          o_pix[idx + 2] = rz * 0.5_f32 + 0.5_f32
          o_pix[idx + 3] = b_pix[idx + 3]
          i += 1
        end

        out
      end

      private def self.sample_height(heights : Slice(Float32), w : Int32, h : Int32, x : Int32, y : Int32, wrap : Bool) : Float32
        sx = wrap ? (x % w) : x.clamp(0, w - 1)
        sy = wrap ? (y % h) : y.clamp(0, h - 1)
        heights[sy * w + sx]
      end
    end
  end
end
