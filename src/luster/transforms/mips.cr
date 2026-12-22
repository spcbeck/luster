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

        Array(Image).new(next_d) do |dz|
          out_img = Image.new(width, height, cs)
          dst = out_img.pixels.to_unsafe

          z_start = dz.to_f64 * scale
          z_end = (dz + 1).to_f64 * scale
          first_sz = z_start.floor.to_i32.clamp(0, src_d - 1)
          last_sz = (z_end.ceil.to_i32 - 1).clamp(first_sz, src_d - 1)

          if src_d == next_d * 2
            s0 = src_slices[dz * 2].pixels.to_unsafe
            s1 = src_slices[dz * 2 + 1].pixels.to_unsafe
            i = 0
            while i < elem_count
              dst[i] = (s0[i] + s1[i]) * 0.5_f32
              i += 1
            end
          else
            # Accumulate weighted slices in Float32 and normalize by total overlap weight.
            weights = Array({Int32, Float32}).new(last_sz - first_sz + 1)
            weight_sum = 0.0
            (first_sz..last_sz).each do |sz|
              overlap = Math.min(z_end, (sz + 1).to_f64) - Math.max(z_start, sz.to_f64)
              next if overlap <= 0.0
              weights << {sz, overlap.to_f32}
              weight_sum += overlap
            end
            inv_w = weight_sum > 0.0 ? (1.0 / weight_sum).to_f32 : 1.0_f32

            i = 0
            while i < elem_count
              acc = 0.0_f32
              weights.each do |sz, w|
                acc += src_slices[sz].pixels.unsafe_fetch(i) * w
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

      # Generates mip levels `[level][face]` for a 6-face cubemap.
      def self.generate_cubemap(
        cubemap : Cubemap,
        max_levels : Int32? = nil,
        filter : Resize::Filter = Resize::Filter::Lanczos,
        normal_map : Bool = false,
      ) : Array(Array(Image))
        face_chains = Array(Array(Image)?).new(6, nil)
        Parallel.each_index(6, cap_inner: true) do |face_idx|
          face_chains[face_idx] = generate(cubemap.faces[face_idx], max_levels: max_levels, filter: filter, normal_map: normal_map)
        end
        resolved = face_chains.compact
        num_levels = resolved[0].size
        Array(Array(Image)).new(num_levels) do |lvl|
          Array(Image).new(6) { |face_idx| resolved[face_idx][lvl] }
        end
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
