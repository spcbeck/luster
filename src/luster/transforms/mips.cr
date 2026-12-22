module Luster
  module Transforms
    # Linear-space mipmap chain generator and horizontal mip-strip packer.
    module Mips
      # Returns the full mipmap chain length down to `1x1` for `width x height`.
      def self.level_count(width : Int32, height : Int32) : Int32
        max_dim = Math.max(width, height)
        count = 1
        while max_dim > 1
          max_dim = Math.max(1, max_dim // 2)
          count += 1
        end
        count
      end

      # Returns the full 3D mipmap chain length down to `1x1x1` for `width x height x depth`.
      def self.level_count_3d(width : Int32, height : Int32, depth : Int32) : Int32
        max_dim = Math.max(width, Math.max(height, depth))
        count = 1
        while max_dim > 1
          max_dim = Math.max(1, max_dim // 2)
          count += 1
        end
        count
      end

      # Generates a linear-space 3D mipmap chain starting with level 0.
      def self.generate_3d(
        volume : Volume,
        max_levels : Int32? = nil,
        filter : Resize::Filter = Resize::Filter::Box,
      ) : Array(Volume)
        if ml = max_levels
          raise ValidationError.new("max_levels must be positive (got #{ml})") if ml <= 0
        end

        level0 = Volume.new(volume.slices.map(&.clone))
        total_possible = level_count_3d(level0.width, level0.height, level0.depth)
        target_levels = max_levels ? Math.min(max_levels, total_possible) : total_possible

        levels = [level0]
        prev = level0
        while levels.size < target_levels
          next_w = Math.max(1, prev.width // 2)
          next_h = Math.max(1, prev.height // 2)
          next_d = Math.max(1, prev.depth // 2)

          # First 2D-downsample every slice at the previous depth.
          resized_slices = Array(Image?).new(prev.depth, nil)
          Parallel.each_index(prev.depth, cap_inner: true) do |z|
            resized_slices[z] = if prev.width == next_w && prev.height == next_h
                                  prev[z].clone
                                else
                                  Resize.call(prev[z], width: next_w, height: next_h, filter: filter)
                                end
          end
          src_slices = resized_slices.compact

          # Then combine along Z using exact overlap box weights.
          out_slices = if prev.depth == next_d
                         src_slices
                       else
                         downsample_z(src_slices, next_w, next_h, next_d, prev.color_space)
                       end

          next_vol = Volume.new(out_slices)
          levels << next_vol
          prev = next_vol
        end

        levels
      end

      private def self.downsample_z(
        src_slices : Array(Image),
        width : Int32,
        height : Int32,
        next_d : Int32,
        cs : ColorSpace,
      ) : Array(Image)
        src_d = src_slices.size
        elem_count = width * height * 4
        scale = src_d.to_f64 / next_d.to_f64

        Array(Image).new(next_d) do |dst_z|
          out_img = Image.new(width, height, cs)
          dst = out_img.pixels.to_unsafe

          z_start = dst_z.to_f64 * scale
          z_end = (dst_z + 1).to_f64 * scale
          first_sz = z_start.floor.to_i32.clamp(0, src_d - 1)
          last_sz = (z_end.ceil.to_i32 - 1).clamp(first_sz, src_d - 1)

          if src_d == next_d * 2
            s0 = src_slices[dst_z * 2].pixels.to_unsafe
            s1 = src_slices[dst_z * 2 + 1].pixels.to_unsafe
            i = 0
            while i < elem_count
              dst[i] = (s0[i] + s1[i]) * 0.5_f32
              i += 1
            end
          else
            # Accumulate weighted slices in Float32 and normalize by total overlap weight.
            weights = Array({Int32, Float32}).new(last_sz - first_sz + 1)
            weight_sum = 0.0
            (first_sz..last_sz).each do |src_z|
              overlap = Math.min(z_end, (src_z + 1).to_f64) - Math.max(z_start, src_z.to_f64)
              next if overlap <= 0.0
              weights << {src_z, overlap.to_f32}
              weight_sum += overlap
            end
            inv_w = weight_sum > 0.0 ? (1.0 / weight_sum).to_f32 : 1.0_f32

            i = 0
            while i < elem_count
              acc = 0.0_f32
              weights.each do |src_z, weight|
                acc += src_slices[src_z].pixels.unsafe_fetch(i) * weight
              end
              dst[i] = acc * inv_w
              i += 1
            end
          end

          out_img
        end
      end

      # Generates a linear-space mipmap chain starting with level 0.
      def self.generate(
        image : Image,
        max_levels : Int32? = nil,
        filter : Resize::Filter = Resize::Filter::Lanczos,
        normal_map : Bool = false,
        bleed : Bool = false,
        bleed_radius : Int32 = 8,
      ) : Array(Image)
        if ml = max_levels
          raise ValidationError.new("max_levels must be positive (got #{ml})") if ml <= 0
        end

        level0 = if bleed
                   Bleed.call(image, radius: bleed_radius)
                 else
                   image.clone
                 end

        if normal_map
          level0.color_space = ColorSpace::Linear
          Normal.renormalize!(level0)
        end

        total_possible = level_count(level0.width, level0.height)
        target_levels = max_levels ? Math.min(max_levels, total_possible) : total_possible

        levels = [level0]
        prev = level0
        while levels.size < target_levels
          next_w = Math.max(1, prev.width // 2)
          next_h = Math.max(1, prev.height // 2)
          down = Resize.call(
            prev,
            width: next_w,
            height: next_h,
            filter: filter,
            normal_map: normal_map
          )
          levels << down
          prev = down
        end

        levels
      end

      # Generates a linear-space mipmap chain for a roughness or ORM image with Toksvig
      # specular anti-aliasing variance baked from `normal` directly at every mip level.
      def self.generate_toksvig(
        roughness_or_orm : Image,
        normal : Image,
        channel : Pack::ChannelSelector = Pack::ChannelSelector::G,
        strength : Float32 = 1.0_f32,
        max_levels : Int32? = nil,
        filter : Resize::Filter = Resize::Filter::Box,
        bleed : Bool = false,
        bleed_radius : Int32 = 8,
      ) : Array(Image)
        if !strength.finite? || strength < 0.0_f32
          raise ValidationError.new("toksvig_strength must be >= 0 (got #{strength})")
        end

        base_mips = generate(
          roughness_or_orm,
          max_levels: max_levels,
          filter: filter,
          normal_map: false,
          bleed: bleed,
          bleed_radius: bleed_radius
        )
        return base_mips if strength == 0.0_f32

        unit_normal = normal.clone
        unit_normal.color_space = ColorSpace::Linear
        Normal.renormalize!(unit_normal)

        # Level 0: only fold variance if source normal is higher-resolution than target base image.
        lvl0 = base_mips[0]
        if unit_normal.width > lvl0.width || unit_normal.height > lvl0.height
          Normal.toksvig_apply!(lvl0, unit_normal, channel: channel, strength: strength, filter: Resize::Filter::Box)
        end

        # Higher mips: downsample directly from level-0 unit normals without renormalization
        # so vector length accurately measures sub-texel normal variance.
        (1...base_mips.size).each do |lvl_idx|
          lvl_img = base_mips[lvl_idx]
          avg_nrm = if unit_normal.width == lvl_img.width && unit_normal.height == lvl_img.height
                      unit_normal
                    else
                      Resize.call(unit_normal, width: lvl_img.width, height: lvl_img.height, filter: Resize::Filter::Box, normal_map: false)
                    end
          Normal.fold_toksvig_normals!(lvl_img, avg_nrm, channel: channel, strength: strength)
        end

        base_mips
      end

      # Generates mip levels `[level][face]` for a 6-face cubemap.
      # When `seam_aware` is true (default), pads each face with cross-face neighbor texels
      # before filtering so edges and corners remain continuous across mip levels.
      def self.generate_cubemap(
        cubemap : Cubemap,
        max_levels : Int32? = nil,
        filter : Resize::Filter = Resize::Filter::Lanczos,
        normal_map : Bool = false,
        seam_aware : Bool = true,
      ) : Array(Array(Image))
        if ml = max_levels
          raise ValidationError.new("max_levels must be positive (got #{ml})") if ml <= 0
        end

        unless seam_aware
          face_chains = Array(Array(Image)?).new(6, nil)
          Parallel.each_index(6, cap_inner: true) do |face_idx|
            face_chains[face_idx] = generate(cubemap.faces[face_idx], max_levels: max_levels, filter: filter, normal_map: normal_map)
          end
          resolved = face_chains.compact
          num_levels = resolved[0].size
          return Array(Array(Image)).new(num_levels) do |lvl|
            Array(Image).new(6) { |face_idx| resolved[face_idx][lvl] }
          end
        end

        level0 = cubemap.faces.map do |face|
          cloned = face.clone
          if normal_map
            cloned.color_space = ColorSpace::Linear
            Normal.renormalize!(cloned)
          end
          cloned
        end

        total_possible = level_count(cubemap.face_size, cubemap.face_size)
        target_levels = max_levels ? Math.min(max_levels, total_possible) : total_possible
        levels = [level0]
        prev_faces = level0

        while levels.size < target_levels
          s = prev_faces[0].width
          break if s <= 1
          next_s = Math.max(1, s // 2)
          scale = s.to_f64 / next_s.to_f64
          support = filter.radius * scale
          pad = Math.min(s, Math.max(1, support.ceil.to_i32))
          pw = s + pad * 2
          taps = build_padded_1d_taps(pw, next_s, pad, scale, support, filter)

          next_faces = Array(Image?).new(6, nil)
          Parallel.each_index(6, cap_inner: true) do |face_idx|
            padded = build_seam_padded_face(prev_faces, face_idx, s, pad)
            down = filter_padded_square(padded, pw, next_s, taps, prev_faces[face_idx].color_space)
            Normal.renormalize!(down) if normal_map
            next_faces[face_idx] = down
          end
          resolved_next = next_faces.compact
          levels << resolved_next
          prev_faces = resolved_next
        end

        levels
      end

      private def self.build_seam_padded_face(
        faces : Array(Image),
        face_idx : Int32,
        s : Int32,
        pad : Int32,
      ) : Image
        pw = s + pad * 2
        src_center = faces[face_idx]
        padded = Image.new(pw, pw, src_center.color_space)
        src_pix = src_center.pixels
        dst_pix = padded.pixels
        row_len = s * 4

        # Copy interior face directly.
        s.times do |y|
          src_pix[y * row_len, row_len].copy_to(dst_pix[((y + pad) * pw + pad) * 4, row_len])
        end

        inv_s = 1.0 / s.to_f64
        dst_ptr = dst_pix.to_unsafe

        # Populate border strips and corners via OpenGL cubemap face direction mapping.
        pw.times do |pad_y|
          in_y = pad_y >= pad && pad_y < pad + s
          v_ext = ((pad_y - pad).to_f64 + 0.5) * inv_s * 2.0 - 1.0
          pw.times do |pad_x|
            next if in_y && pad_x >= pad && pad_x < pad + s
            u_ext = ((pad_x - pad).to_f64 + 0.5) * inv_s * 2.0 - 1.0
            dx, dy, dz = Sky.face_uv_to_dir(face_idx, u_ext, v_ext)
            n_face, nu, nv = Sky.dir_to_face_uv(dx, dy, dz)
            r, g, b, a = Sky.sample_bilinear_clamped(faces[n_face], (nu + 1.0) * 0.5, (nv + 1.0) * 0.5)
            di = (pad_y * pw + pad_x) * 4
            dst_ptr[di] = r
            dst_ptr[di + 1] = g
            dst_ptr[di + 2] = b
            dst_ptr[di + 3] = a
          end
        end

        padded
      end

      private def self.build_padded_1d_taps(
        pw : Int32,
        out_size : Int32,
        pad : Int32,
        scale : Float64,
        support : Float64,
        filter : Resize::Filter,
      ) : Array({Int32, Array(Float32)})
        Array({Int32, Array(Float32)}).new(out_size) do |i|
          center = (i.to_f64 + 0.5) * scale + pad.to_f64
          start = (center - support).floor.to_i32.clamp(0, pw - 1)
          stop = (center + support).ceil.to_i32.clamp(start, pw - 1)
          count = stop - start + 1
          raw_w = Array(Float64).new(count)
          sum = 0.0
          count.times do |k|
            w = filter.weight(((start + k).to_f64 + 0.5 - center) / scale)
            raw_w << w
            sum += w
          end
          norm_w = if sum.abs > 1e-12
                     inv = 1.0 / sum
                     raw_w.map { |w| (w * inv).to_f32 }
                   else
                     Array(Float32).new(count) { |k| k == 0 ? 1.0_f32 : 0.0_f32 }
                   end
          {start, norm_w}
        end
      end

      private def self.filter_padded_square(
        padded : Image,
        pw : Int32,
        out_size : Int32,
        taps : Array({Int32, Array(Float32)}),
        cs : ColorSpace,
      ) : Image
        src = padded.pixels.to_unsafe
        horiz = Slice(Float32).new(pw * out_size * 4, 0.0_f32)
        h_ptr = horiz.to_unsafe

        # Horizontal pass: pw x pw -> out_size x pw
        pw.times do |y|
          s_row = y * pw * 4
          h_row = y * out_size * 4
          out_size.times do |out_x|
            start, weights = taps[out_x]
            r = 0.0_f32
            g = 0.0_f32
            b = 0.0_f32
            a = 0.0_f32
            weights.each_with_index do |w, k|
              si = s_row + (start + k) * 4
              r += src[si] * w
              g += src[si + 1] * w
              b += src[si + 2] * w
              a += src[si + 3] * w
            end
            hi = h_row + out_x * 4
            h_ptr[hi] = r
            h_ptr[hi + 1] = g
            h_ptr[hi + 2] = b
            h_ptr[hi + 3] = a
          end
        end

        is_hdr = cs.hdr?
        out_img = Image.new(out_size, out_size, cs)
        dst = out_img.pixels.to_unsafe

        # Vertical pass: out_size x pw -> out_size x out_size
        out_size.times do |out_y|
          start, weights = taps[out_y]
          d_row = out_y * out_size * 4
          out_size.times do |out_x|
            r = 0.0_f32
            g = 0.0_f32
            b = 0.0_f32
            a = 0.0_f32
            weights.each_with_index do |w, k|
              hi = ((start + k) * out_size + out_x) * 4
              r += h_ptr[hi] * w
              g += h_ptr[hi + 1] * w
              b += h_ptr[hi + 2] * w
              a += h_ptr[hi + 3] * w
            end
            di = d_row + out_x * 4
            if is_hdr
              dst[di] = Math.max(0.0_f32, r)
              dst[di + 1] = Math.max(0.0_f32, g)
              dst[di + 2] = Math.max(0.0_f32, b)
            else
              dst[di] = r.clamp(0.0_f32, 1.0_f32)
              dst[di + 1] = g.clamp(0.0_f32, 1.0_f32)
              dst[di + 2] = b.clamp(0.0_f32, 1.0_f32)
            end
            dst[di + 3] = a.clamp(0.0_f32, 1.0_f32)
          end
        end

        out_img
      end

      # Packs a mip chain side-by-side into a single horizontal strip (`sum(widths) x max(heights)`).
      def self.to_strip(levels : Array(Image)) : Image
        raise ValidationError.new("Cannot build mip strip from empty level list") if levels.empty?
        total_w = levels.sum(&.width)
        total_h = levels.max_of(&.height)
        cs = levels[0].color_space

        strip = Image.new(total_w, total_h, cs)
        dst = strip.pixels
        x_offset = 0

        levels.each do |lvl|
          src = lvl.pixels
          row_len = lvl.width * 4
          lvl.height.times do |y|
            src[y * row_len, row_len].copy_to(dst[(y * total_w + x_offset) * 4, row_len])
          end
          x_offset += lvl.width
        end

        strip
      end
    end
  end
end
