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
          level0 = Normal.renormalize(level0)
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
        face_chains = cubemap.faces.map do |face|
          generate(face, max_levels: max_levels, filter: filter, normal_map: normal_map)
        end
        num_levels = face_chains[0].size
        Array(Array(Image)).new(num_levels) do |lvl|
          Array(Image).new(6) { |face_idx| face_chains[face_idx][lvl] }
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
          lvl.height.times do |y|
            lvl.width.times do |x|
              s_idx = (y * lvl.width + x) * 4
              d_idx = (y * total_w + (x_offset + x)) * 4
              dst[d_idx] = src[s_idx]
              dst[d_idx + 1] = src[s_idx + 1]
              dst[d_idx + 2] = src[s_idx + 2]
              dst[d_idx + 3] = src[s_idx + 3]
            end
          end
          x_offset += lvl.width
        end

        strip
      end
    end
  end
end
