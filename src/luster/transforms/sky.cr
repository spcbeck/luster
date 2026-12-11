module Luster
  module Transforms
    # Skybox, planet texture, and HDR exposure/tonemapping utilities.
    module Sky
      enum CrossLayout
        Auto
        Horizontal
        Vertical
        Strip

        def self.parse(str : String) : CrossLayout
          case str.strip.downcase
          when "auto"                          then Auto
          when "cross", "hcross", "horizontal" then Horizontal
          when "vcross", "vertical"            then Vertical
          when "strip"                         then Strip
          else
            raise ValidationError.new("Unsupported cross layout '#{str}' (expected cross, vcross, strip, or auto)")
          end
        end
      end

      enum ToneMap
        None
        Reinhard
        ACES

        def self.parse(str : String) : ToneMap
          case str.strip.downcase
          when "none"     then None
          when "reinhard" then Reinhard
          when "aces"     then ACES
          else
            raise ValidationError.new("Unsupported tonemap mode '#{str}' (expected aces, reinhard, or none)")
          end
        end
      end

      # Converts a 2:1 equirectangular panorama to a 6-face `Cubemap` using bilinear sampling.
      def self.equirect_to_cubemap(equirect : Image, face_size : Int32? = nil) : Cubemap
        size = face_size || Math.max(1, equirect.width // 4)
        raise ValidationError.new("Cubemap face_size must be positive (got #{size})") if size <= 0

        cs = equirect.color_space
        if size < 64 || Parallel.worker_count(6) <= 1
          faces = Array(Image).new(6) do |face_idx|
            sample_cubemap_face(equirect, face_idx, size, cs)
          end
          return Cubemap.new(faces)
        end

        parallel_faces = Array(Image?).new(6, nil)
        Parallel.each_index(6) do |face_idx|
          parallel_faces[face_idx] = sample_cubemap_face(equirect, face_idx, size, cs)
        end
        Cubemap.new(parallel_faces.compact)
      end

      private def self.sample_cubemap_face(equirect : Image, face_idx : Int32, size : Int32, cs : ColorSpace) : Image
        face = Image.new(size, size, cs)
        dst = face.pixels

        size.times do |y|
          v_face = ((y.to_f64 + 0.5) / size.to_f64) * 2.0 - 1.0
          size.times do |x|
            u_face = ((x.to_f64 + 0.5) / size.to_f64) * 2.0 - 1.0
            dx, dy, dz = face_uv_to_dir(face_idx, u_face, v_face)
            eu, ev = dir_to_equirect_uv(dx, dy, dz)

            r, g, b, a = sample_bilinear_equirect(equirect, eu, ev)
            d_idx = (y * size + x) * 4
            dst[d_idx] = r
            dst[d_idx + 1] = g
            dst[d_idx + 2] = b
            dst[d_idx + 3] = a
          end
        end

        face
      end

      # Converts a 6-face `Cubemap` to a 2:1 equirectangular panorama (ideal for Godot 4 `PanoramaSkyMaterial`).
      def self.cubemap_to_equirect(cubemap : Cubemap, width : Int32? = nil, height : Int32? = nil) : Image
        s = cubemap.face_size
        out_w, out_h = if w = width
                         raise ValidationError.new("Equirectangular width must be positive") if w <= 0
                         h = height || Math.max(1, w // 2)
                         {w, h}
                       elsif h = height
                         raise ValidationError.new("Equirectangular height must be positive") if h <= 0
                         {h * 2, h}
                       else
                         {s * 4, s * 2}
                       end

        out_img = Image.new(out_w, out_h, cubemap.color_space)
        dst = out_img.pixels
        inv_w = 1.0 / out_w.to_f64
        inv_h = 1.0 / out_h.to_f64

        cos_theta = Slice(Float64).new(out_w) do |x|
          u = (x.to_f64 + 0.5) * inv_w
          theta = (u - 0.5) * 2.0 * Math::PI
          Math.cos(theta)
        end
        sin_theta = Slice(Float64).new(out_w) do |x|
          u = (x.to_f64 + 0.5) * inv_w
          theta = (u - 0.5) * 2.0 * Math::PI
          Math.sin(theta)
        end

        out_h.times do |y|
          v = (y.to_f64 + 0.5) * inv_h
          phi = v * Math::PI
          sin_phi = Math.sin(phi)
          dy = Math.cos(phi)
          row_off = y * out_w * 4

          out_w.times do |x|
            dx = sin_phi * cos_theta.unsafe_fetch(x)
            dz = sin_phi * sin_theta.unsafe_fetch(x)
            face_idx, fu, fv = dir_to_face_uv(dx, dy, dz)
            r, g, b, a = sample_bilinear_clamped(cubemap[face_idx], (fu + 1.0) * 0.5, (fv + 1.0) * 0.5)
            d_idx = row_off + x * 4
            dst[d_idx] = r
            dst[d_idx + 1] = g
            dst[d_idx + 2] = b
            dst[d_idx + 3] = a
          end
        end

        out_img
      end

      # Packs a 6-face `Cubemap` into a Horizontal (4x3), Vertical (3x4), or Strip (6x1) image.
      def self.cubemap_to_cross(cubemap : Cubemap, layout : CrossLayout = CrossLayout::Horizontal) : Image
        s = cubemap.face_size
        cs = cubemap.color_space

        resolved = layout.auto? ? CrossLayout::Horizontal : layout
        cols, rows, placements = cross_grid(resolved)

        out_img = Image.new(cols * s, rows * s, cs)
        placements.each do |col, row, face_idx|
          rotate_180 = resolved.vertical? && face_idx == 5
          blit_face(cubemap[face_idx], out_img, col * s, row * s, rotate_180: rotate_180)
        end
        out_img
      end

      # Extracts a 6-face `Cubemap` from a Horizontal (4x3), Vertical (3x4), or Strip (6x1) layout.
      def self.cross_to_cubemap(image : Image, layout : CrossLayout = CrossLayout::Auto) : Cubemap
        resolved = layout.auto? ? detect_cross_layout(image.width, image.height) : layout
        cols, rows, placements = cross_grid(resolved)

        unless image.width % cols == 0 && image.height % rows == 0 && (image.width // cols) == (image.height // rows)
          raise ValidationError.new("Image dimensions #{image.width}x#{image.height} do not match #{resolved} cubemap grid (#{cols}x#{rows} square tiles)")
        end

        s = image.width // cols
        faces = Array(Image?).new(6, nil)
        placements.each do |col, row, face_idx|
          rotate_180 = resolved.vertical? && face_idx == 5
          faces[face_idx] = extract_face(image, col * s, row * s, s, rotate_180: rotate_180)
        end

        Cubemap.new(faces.compact)
      end

      def self.detect_cross_layout?(width : Int32, height : Int32) : CrossLayout?
        if width * 3 == height * 4
          CrossLayout::Horizontal
        elsif width * 4 == height * 3
          CrossLayout::Vertical
        elsif width == height * 6
          CrossLayout::Strip
        end
      end

      def self.detect_cross_layout(width : Int32, height : Int32) : CrossLayout
        detect_cross_layout?(width, height) ||
          raise ValidationError.new("Cannot auto-detect cubemap cross layout from #{width}x#{height} (expected 4:3, 3:4, or 6:1)")
      end

      private def self.cross_grid(layout : CrossLayout) : {Int32, Int32, Array({Int32, Int32, Int32})}
        case layout
        in CrossLayout::Auto, CrossLayout::Horizontal
          # Standard 4x3 horizontal cross:
          #       [+Y]
          # [-X]  [+Z]  [+X]  [-Z]
          #       [-Y]
          {4, 3, [{2, 1, 0}, {0, 1, 1}, {1, 0, 2}, {1, 2, 3}, {1, 1, 4}, {3, 1, 5}]}
        in CrossLayout::Vertical
          # Standard 3x4 vertical cross (bottom -Z):
          #       [+Y]
          # [-X]  [+Z]  [+X]
          #       [-Y]
          #       [-Z]
          {3, 4, [{2, 1, 0}, {0, 1, 1}, {1, 0, 2}, {1, 2, 3}, {1, 1, 4}, {1, 3, 5}]}
        in CrossLayout::Strip
          # 6x1 strip: +X, -X, +Y, -Y, +Z, -Z
          {6, 1, [{0, 0, 0}, {1, 0, 1}, {2, 0, 2}, {3, 0, 3}, {4, 0, 4}, {5, 0, 5}]}
        end
      end

      # Scales linear radiance in-place by `2^stops`, preserving alpha and HDR dynamic range.
      def self.adjust_exposure!(image : Image, stops : Float32) : Image
        scale = (2.0_f64 ** stops.to_f64).to_f32
        pix = image.pixels
        total = image.width * image.height
        i = 0
        while i < total
          idx = i * 4
          pix[idx] *= scale
          pix[idx + 1] *= scale
          pix[idx + 2] *= scale
          i += 1
        end
        image
      end

      # Scales linear radiance by `2^stops`, preserving alpha and HDR dynamic range.
      def self.adjust_exposure(image : Image, stops : Float32) : Image
        adjust_exposure!(image.clone, stops)
      end

      # Tone-maps linear/HDR values in-place into `[0, 1]` and sets output color space to `SRGB` (unless `ToneMap::None`).
      def self.tonemap!(image : Image, mode : ToneMap = ToneMap::ACES) : Image
        return image if mode.none?

        image.color_space = ColorSpace::SRGB
        pix = image.pixels
        total = image.width * image.height
        i = 0

        case mode
        in ToneMap::Reinhard
          while i < total
            idx = i * 4
            3.times do |ch|
              x = Math.max(0.0_f64, pix[idx + ch].to_f64)
              pix[idx + ch] = (x / (1.0 + x)).to_f32
            end
            i += 1
          end
        in ToneMap::ACES
          # Krzysztof Narkowicz ACES fitted curve
          while i < total
            idx = i * 4
            3.times do |ch|
              x = Math.max(0.0_f64, pix[idx + ch].to_f64)
              pix[idx + ch] = ((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14)).clamp(0.0, 1.0).to_f32
            end
            i += 1
          end
        in ToneMap::None
          # Handled above
        end

        image
      end

      # Tone-maps linear/HDR values into `[0, 1]` and sets output color space to `SRGB` (unless `ToneMap::None`).
      def self.tonemap(image : Image, mode : ToneMap = ToneMap::ACES) : Image
        tonemap!(image.clone, mode)
      end

      # Standard right-handed OpenGL/KTX2/DDS cubemap face direction mapping.
      def self.face_uv_to_dir(face : Int32, u : Float64, v : Float64) : {Float64, Float64, Float64}
        dx, dy, dz = case face
                     when 0 then {1.0, -v, -u}  # +X
                     when 1 then {-1.0, -v, u}  # -X
                     when 2 then {u, 1.0, v}    # +Y
                     when 3 then {u, -1.0, -v}  # -Y
                     when 4 then {u, -v, 1.0}   # +Z
                     when 5 then {-u, -v, -1.0} # -Z
                     else        {0.0, 0.0, 1.0}
                     end
        inv = 1.0 / Math.sqrt(dx * dx + dy * dy + dz * dz)
        {dx * inv, dy * inv, dz * inv}
      end

      # Inverse mapping: 3D unit direction -> `{face_index, u in [-1, 1], v in [-1, 1]}`.
      def self.dir_to_face_uv(dx : Float64, dy : Float64, dz : Float64) : {Int32, Float64, Float64}
        ax = dx.abs
        ay = dy.abs
        az = dz.abs

        if ax >= ay && ax >= az
          if dx > 0.0
            {0, -dz / ax, -dy / ax} # +X
          else
            {1, dz / ax, -dy / ax} # -X
          end
        elsif ay >= ax && ay >= az
          if dy > 0.0
            {2, dx / ay, dz / ay} # +Y
          else
            {3, dx / ay, -dz / ay} # -Y
          end
        else
          if dz > 0.0
            {4, dx / az, -dy / az} # +Z
          else
            {5, -dx / az, -dy / az} # -Z
          end
        end
      end

      def self.dir_to_equirect_uv(dx : Float64, dy : Float64, dz : Float64) : {Float64, Float64}
        theta = Math.atan2(dz, dx)           # [-pi, pi]
        phi = Math.acos(dy.clamp(-1.0, 1.0)) # [0, pi] from +Y down to -Y
        u = (theta / (2.0 * Math::PI)) + 0.5
        v = phi / Math::PI
        {u, v}
      end

      def self.equirect_uv_to_dir(u : Float64, v : Float64) : {Float64, Float64, Float64}
        theta = (u - 0.5) * 2.0 * Math::PI
        phi = v * Math::PI
        sin_phi = Math.sin(phi)
        dx = sin_phi * Math.cos(theta)
        dy = Math.cos(phi)
        dz = sin_phi * Math.sin(theta)
        {dx, dy, dz}
      end

      private def self.sample_bilinear_equirect(img : Image, u : Float64, v : Float64) : {Float32, Float32, Float32, Float32}
        w = img.width
        h = img.height
        pix = img.pixels
        fx = u * w.to_f64 - 0.5
        fy = v * h.to_f64 - 0.5

        x0 = fx.floor.to_i32
        y0 = fy.floor.to_i32
        tx = (fx - x0.to_f64).to_f32
        ty = (fy - y0.to_f64).to_f32

        x0_w = x0 % w
        x1_w = (x0 + 1) % w
        y0_c = y0.clamp(0, h - 1)
        y1_c = (y0 + 1).clamp(0, h - 1)

        r0 = y0_c * w
        r1 = y1_c * w
        bilerp_slices(pix, (r0 + x0_w) * 4, (r0 + x1_w) * 4, (r1 + x0_w) * 4, (r1 + x1_w) * 4, tx, ty)
      end

      private def self.sample_bilinear_clamped(img : Image, u : Float64, v : Float64) : {Float32, Float32, Float32, Float32}
        w = img.width
        h = img.height
        pix = img.pixels
        fx = u * w.to_f64 - 0.5
        fy = v * h.to_f64 - 0.5

        x0 = fx.floor.to_i32
        y0 = fy.floor.to_i32
        tx = (fx - x0.to_f64).to_f32
        ty = (fy - y0.to_f64).to_f32

        x0_c = x0.clamp(0, w - 1)
        x1_c = (x0 + 1).clamp(0, w - 1)
        y0_c = y0.clamp(0, h - 1)
        y1_c = (y0 + 1).clamp(0, h - 1)

        r0 = y0_c * w
        r1 = y1_c * w
        bilerp_slices(pix, (r0 + x0_c) * 4, (r0 + x1_c) * 4, (r1 + x0_c) * 4, (r1 + x1_c) * 4, tx, ty)
      end

      private def self.bilerp_slices(
        pix : Slice(Float32),
        i00 : Int32,
        i10 : Int32,
        i01 : Int32,
        i11 : Int32,
        tx : Float32,
        ty : Float32,
      ) : {Float32, Float32, Float32, Float32}
        itx = 1.0_f32 - tx
        ity = 1.0_f32 - ty
        w00 = itx * ity
        w10 = tx * ity
        w01 = itx * ty
        w11 = tx * ty
        {
          pix.unsafe_fetch(i00) * w00 + pix.unsafe_fetch(i10) * w10 + pix.unsafe_fetch(i01) * w01 + pix.unsafe_fetch(i11) * w11,
          pix.unsafe_fetch(i00 + 1) * w00 + pix.unsafe_fetch(i10 + 1) * w10 + pix.unsafe_fetch(i01 + 1) * w01 + pix.unsafe_fetch(i11 + 1) * w11,
          pix.unsafe_fetch(i00 + 2) * w00 + pix.unsafe_fetch(i10 + 2) * w10 + pix.unsafe_fetch(i01 + 2) * w01 + pix.unsafe_fetch(i11 + 2) * w11,
          pix.unsafe_fetch(i00 + 3) * w00 + pix.unsafe_fetch(i10 + 3) * w10 + pix.unsafe_fetch(i01 + 3) * w01 + pix.unsafe_fetch(i11 + 3) * w11,
        }
      end

      private def self.blit_face(src : Image, dst : Image, ox : Int32, oy : Int32, rotate_180 : Bool = false) : Nil
        s = src.width
        s_pix = src.pixels
        d_pix = dst.pixels
        dw = dst.width

        s.times do |y|
          s.times do |x|
            sx = rotate_180 ? (s - 1 - x) : x
            sy = rotate_180 ? (s - 1 - y) : y
            s_idx = (sy * s + sx) * 4
            d_idx = ((oy + y) * dw + (ox + x)) * 4
            d_pix[d_idx] = s_pix[s_idx]
            d_pix[d_idx + 1] = s_pix[s_idx + 1]
            d_pix[d_idx + 2] = s_pix[s_idx + 2]
            d_pix[d_idx + 3] = s_pix[s_idx + 3]
          end
        end
      end

      private def self.extract_face(src : Image, ox : Int32, oy : Int32, s : Int32, rotate_180 : Bool = false) : Image
        face = Image.new(s, s, src.color_space)
        s_pix = src.pixels
        d_pix = face.pixels
        sw = src.width

        s.times do |y|
          s.times do |x|
            dx = rotate_180 ? (s - 1 - x) : x
            dy = rotate_180 ? (s - 1 - y) : y
            s_idx = ((oy + y) * sw + (ox + x)) * 4
            d_idx = (dy * s + dx) * 4
            d_pix[d_idx] = s_pix[s_idx]
            d_pix[d_idx + 1] = s_pix[s_idx + 1]
            d_pix[d_idx + 2] = s_pix[s_idx + 2]
            d_pix[d_idx + 3] = s_pix[s_idx + 3]
          end
        end

        face
      end
    end
  end
end
