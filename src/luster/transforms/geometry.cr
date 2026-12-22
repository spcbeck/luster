module Luster
  module Transforms
    # Deterministic 2D pixel geometry operations: crop, flip, orthogonal rotate, and pad.
    module Geometry
      enum PadMode
        Transparent
        Black
        White
        Edge
        Color

        def self.parse(str : String) : PadMode
          case str.strip.downcase
          when "transparent", "clear", "alpha" then Transparent
          when "black"                         then Black
          when "white"                         then White
          when "edge", "clamp", "replicate"    then Edge
          when "color"                         then Color
          else
            raise ValidationError.new("Unsupported pad mode '#{str}' (expected transparent, black, white, edge, or #RRGGBB[AA])")
          end
        end
      end

      enum Anchor
        TopLeft
        Center

        def self.parse(str : String) : Anchor
          case str.strip.downcase
          when "top-left", "topleft", "tl" then TopLeft
          when "center", "centre", "mid"   then Center
          else
            raise ValidationError.new("Unsupported anchor '#{str}' (expected top-left or center)")
          end
        end
      end

      # Extracts a rectangular region `(x, y, width, height)` preserving `color_space`.
      def self.crop(image : Image, x : Int32, y : Int32, width : Int32, height : Int32) : Image
        if width <= 0 || height <= 0
          raise ValidationError.new("Crop dimensions must be positive (got #{width}x#{height})")
        end
        if x < 0 || y < 0 || x.to_i64 + width.to_i64 > image.width.to_i64 || y.to_i64 + height.to_i64 > image.height.to_i64
          raise ValidationError.new(
            "Crop region (#{x}, #{y}, #{width}x#{height}) exceeds image bounds #{image.width}x#{image.height}"
          )
        end

        out_img = Image.new(width, height, image.color_space)
        src = image.pixels
        dst = out_img.pixels
        src_w = image.width
        row_len = width * 4

        height.times do |dy|
          src_off = ((y + dy) * src_w + x) * 4
          src[src_off, row_len].copy_to(dst[dy * row_len, row_len])
        end

        out_img
      end

      # Mirrors an image horizontally and/or vertically.
      # When `normal_map` is true, forces Linear color space and negates tangent X / Y accordingly.
      def self.flip(
        image : Image,
        horizontal : Bool = false,
        vertical : Bool = false,
        normal_map : Bool = false,
      ) : Image
        cs = normal_map ? ColorSpace::Linear : image.color_space
        unless horizontal || vertical
          cloned = image.clone
          cloned.color_space = cs
          return cloned
        end

        w = image.width
        h = image.height
        out_img = Image.new(w, h, cs)
        src = image.pixels.to_unsafe
        dst = out_img.pixels.to_unsafe
        min_rows = (w.to_i64 * h.to_i64 >= 262_144_i64) ? 64 : Int32::MAX

        Parallel.each_row_chunk(h, min_rows: min_rows) do |y_start, y_end|
          dy = y_start
          while dy < y_end
            sy = vertical ? (h - 1 - dy) : dy
            dx = 0
            while dx < w
              sx = horizontal ? (w - 1 - dx) : dx
              si = (sy * w + sx) * 4
              di = (dy * w + dx) * 4
              r = src[si]
              g = src[si + 1]
              if normal_map
                r = 1.0_f32 - r if horizontal
                g = 1.0_f32 - g if vertical
              end
              dst[di] = r
              dst[di + 1] = g
              dst[di + 2] = src[si + 2]
              dst[di + 3] = src[si + 3]
              dx += 1
            end
            dy += 1
          end
        end

        out_img
      end

      # Rotates an image clockwise by an orthogonal angle (`0`, `90`, `180`, `270`).
      # When `normal_map` is true, forces Linear color space and rotates tangent-space `(X, Y)` vectors.
      def self.rotate(
        image : Image,
        degrees : Int32,
        normal_map : Bool = false,
        convention : PBR::NormalConvention = PBR::NormalConvention::GL,
      ) : Image
        deg = degrees % 360
        deg += 360 if deg < 0
        unless deg == 0 || deg == 90 || deg == 180 || deg == 270
          raise ValidationError.new("Rotation angle must be a multiple of 90 degrees (got #{degrees})")
        end

        cs = normal_map ? ColorSpace::Linear : image.color_space
        if deg == 0
          cloned = image.clone
          cloned.color_space = cs
          return cloned
        end

        sw = image.width
        sh = image.height
        dw, dh = deg == 180 ? {sw, sh} : {sh, sw}
        out_img = Image.new(dw, dh, cs)
        src = image.pixels.to_unsafe
        dst = out_img.pixels.to_unsafe
        is_dx = convention.dx?
        min_rows = (sw.to_i64 * sh.to_i64 >= 262_144_i64) ? 64 : Int32::MAX

        Parallel.each_row_chunk(sh, min_rows: min_rows) do |y_start, y_end|
          sy = y_start
          while sy < y_end
            sx = 0
            while sx < sw
              dx, dy = case deg
                       when  90 then {sh - 1 - sy, sx}
                       when 180 then {sw - 1 - sx, sh - 1 - sy}
                       else          {sy, sw - 1 - sx}
                       end
              si = (sy * sw + sx) * 4
              di = (dy * dw + dx) * 4
              r = src[si]
              g = src[si + 1]
              if normal_map
                nx = r * 2.0_f32 - 1.0_f32
                ny = g * 2.0_f32 - 1.0_f32
                rnx, rny = case deg
                           when 90
                             is_dx ? {-ny, nx} : {ny, -nx}
                           when 180
                             {-nx, -ny}
                           else
                             is_dx ? {ny, -nx} : {-ny, nx}
                           end
                r = (rnx * 0.5_f32 + 0.5_f32).clamp(0.0_f32, 1.0_f32)
                g = (rny * 0.5_f32 + 0.5_f32).clamp(0.0_f32, 1.0_f32)
              end
              dst[di] = r
              dst[di + 1] = g
              dst[di + 2] = src[si + 2]
              dst[di + 3] = src[si + 3]
              sx += 1
            end
            sy += 1
          end
        end

        out_img
      end

      # Pads an image up to `width x height` using the specified fill mode and anchor.
      def self.pad(
        image : Image,
        width : Int32,
        height : Int32,
        mode : PadMode = PadMode::Transparent,
        color : {Float32, Float32, Float32, Float32}? = nil,
        anchor : Anchor = Anchor::TopLeft,
      ) : Image
        sw = image.width
        sh = image.height
        if width < sw || height < sh
          raise ValidationError.new("Pad target #{width}x#{height} must be at least #{sw}x#{sh}")
        end
        return image.clone if width == sw && height == sh

        ox, oy = case anchor
                 in Anchor::TopLeft then {0, 0}
                 in Anchor::Center  then {(width - sw) // 2, (height - sh) // 2}
                 end

        out_img = Image.new(width, height, image.color_space)
        src = image.pixels.to_unsafe
        dst = out_img.pixels.to_unsafe

        if mode.edge?
          height.times do |dy|
            sy = (dy - oy).clamp(0, sh - 1)
            width.times do |dx|
              sx = (dx - ox).clamp(0, sw - 1)
              si = (sy * sw + sx) * 4
              di = (dy * width + dx) * 4
              dst[di] = src[si]
              dst[di + 1] = src[si + 1]
              dst[di + 2] = src[si + 2]
              dst[di + 3] = src[si + 3]
            end
          end
          return out_img
        end

        fill_r, fill_g, fill_b, fill_a = case mode
                                         in PadMode::Transparent then {0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32}
                                         in PadMode::Black       then {0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32}
                                         in PadMode::White       then {1.0_f32, 1.0_f32, 1.0_f32, 1.0_f32}
                                         in PadMode::Color
                                           color || raise ValidationError.new("PadMode::Color requires an RGBA color value")
                                         in PadMode::Edge
                                           {0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32}
                                         end

        total = width * height
        i = 0
        while i < total
          di = i * 4
          dst[di] = fill_r
          dst[di + 1] = fill_g
          dst[di + 2] = fill_b
          dst[di + 3] = fill_a
          i += 1
        end

        row_len = sw * 4
        src_slice = image.pixels
        dst_slice = out_img.pixels
        sh.times do |src_y|
          dst_off = ((oy + src_y) * width + ox) * 4
          src_slice[src_y * row_len, row_len].copy_to(dst_slice[dst_off, row_len])
        end

        out_img
      end

      # Returns the smallest power of two `>= n` (minimum 1).
      def self.next_pot(n : Int32) : Int32
        return 1 if n <= 1
        p = 1
        while p < n
          raise ValidationError.new("Next power of two for #{n} exceeds Int32::MAX") if p > (Int32::MAX // 2)
          p <<= 1
        end
        p
      end

      # Pads an image up to the next power of two in both width and height.
      def self.pad_pot(
        image : Image,
        mode : PadMode = PadMode::Transparent,
        color : {Float32, Float32, Float32, Float32}? = nil,
        anchor : Anchor = Anchor::TopLeft,
      ) : Image
        pad(image, next_pot(image.width), next_pot(image.height), mode: mode, color: color, anchor: anchor)
      end
    end
  end
end
