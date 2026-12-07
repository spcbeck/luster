module Luster
  module Transforms
    # Channel swizzler and ORM (Occlusion / Roughness / Metallic) packer.
    module Pack
      enum ChannelSelector
        R
        G
        B
        A
        Luma

        def self.parse?(str : String) : ChannelSelector?
          case str.strip.downcase
          when "r"    then R
          when "g"    then G
          when "b"    then B
          when "a"    then A
          when "luma" then Luma
          else             nil
          end
        end
      end

      struct ChannelSource
        getter constant : Float32?
        getter image : Image?
        getter selector : ChannelSelector
        getter invert : Bool

        def initialize(@constant : Float32?, @image : Image?, @selector : ChannelSelector = ChannelSelector::Luma, @invert : Bool = false)
        end

        def self.constant(value : Float32, invert : Bool = false) : ChannelSource
          clamped = value.clamp(0.0_f32, 1.0_f32)
          new(invert ? (1.0_f32 - clamped) : clamped, nil, ChannelSelector::Luma, false)
        end

        def self.from_image(image : Image, selector : ChannelSelector = ChannelSelector::Luma, invert : Bool = false) : ChannelSource
          new(nil, image, selector, invert)
        end

        # Parses a CLI channel spec such as `"1.0"`, `"ao.png"`, `"mask.png:r"`, or `"rough.png:luma"`.
        def self.parse_spec(spec : String, color_space : ColorSpace = ColorSpace::Linear, invert : Bool = false) : ChannelSource
          trimmed = spec.strip
          if val = trimmed.to_f32?
            raise ValidationError.new("Channel constant '#{spec}' must be in [0.0, 1.0]") if val < 0.0_f32 || val > 1.0_f32
            return constant(val, invert)
          end

          path = trimmed
          selector = ChannelSelector::Luma
          if colon_idx = trimmed.rindex(':')
            suffix = trimmed[(colon_idx + 1)..]
            if parsed_sel = ChannelSelector.parse?(suffix)
              path = trimmed[0...colon_idx]
              selector = parsed_sel
            end
          end

          img = Luster.read(path, color_space: color_space)
          from_image(img, selector, invert)
        end

        def with_image(new_image : Image) : ChannelSource
          ChannelSource.new(nil, new_image, @selector, @invert)
        end

        def with_invert(flag : Bool) : ChannelSource
          if c = @constant
            ChannelSource.new(flag ? (1.0_f32 - c) : c, nil, @selector, false)
          else
            ChannelSource.new(nil, @image, @selector, flag)
          end
        end

        def sample(pixel_index : Int32) : Float32
          if c = @constant
            return c
          end
          img = @image.not_nil!
          pix = img.pixels
          idx = pixel_index * 4
          raw = case @selector
                when .r?    then pix[idx]
                when .g?    then pix[idx + 1]
                when .b?    then pix[idx + 2]
                when .a?    then pix[idx + 3]
                when .luma? then 0.2126_f32 * pix[idx] + 0.7152_f32 * pix[idx + 1] + 0.0722_f32 * pix[idx + 2]
                else             pix[idx]
                end
          v = raw.clamp(0.0_f32, 1.0_f32)
          @invert ? (1.0_f32 - v) : v
        end
      end

      def self.call(
        r : ChannelSource,
        g : ChannelSource,
        b : ChannelSource,
        a : ChannelSource = ChannelSource.constant(1.0_f32),
        width : Int32? = nil,
        height : Int32? = nil,
        max_size : Int32? = nil,
        strict : Bool = false,
        warnings : Array(String)? = nil,
      ) : Image
        sources = [r, g, b, a]
        image_sources = sources.compact_map(&.image)

        target_w, target_h = resolve_target_size(image_sources, width, height, max_size, strict, warnings)

        reconciled = sources.map do |src|
          if img = src.image
            if img.width != target_w || img.height != target_h
              if strict
                raise DimensionMismatchError.new("Input channel dimensions #{img.width}x#{img.height} do not match target #{target_w}x#{target_h}")
              end
              warnings << "Resampling channel input from #{img.width}x#{img.height} to #{target_w}x#{target_h}" if warnings
              resized = Resize.call(img, width: target_w, height: target_h, filter: Resize::Filter::Lanczos)
              src.with_image(resized)
            else
              src
            end
          else
            src
          end
        end

        rc, gc, bc, ac = reconciled[0], reconciled[1], reconciled[2], reconciled[3]
        out = Image.new(target_w, target_h, ColorSpace::Linear)
        pix = out.pixels
        total = target_w * target_h

        i = 0
        while i < total
          idx = i * 4
          pix[idx] = rc.sample(i)
          pix[idx + 1] = gc.sample(i)
          pix[idx + 2] = bc.sample(i)
          pix[idx + 3] = ac.sample(i)
          i += 1
        end

        out
      end

      # Packs an ORM texture following glTF 2.0 & Godot 4 `ORMMaterial3D` conventions:
      # `R = Ambient Occlusion` (default 1.0), `G = Roughness` (or `1 - Glossiness`, default 1.0),
      # `B = Metallic` (default 0.0), `A = 1.0`.
      def self.orm(
        ao : Image? = nil,
        roughness : Image? = nil,
        glossiness : Image? = nil,
        metallic : Image? = nil,
        width : Int32? = nil,
        height : Int32? = nil,
        max_size : Int32? = nil,
        strict : Bool = false,
        warnings : Array(String)? = nil,
      ) : Image
        if roughness && glossiness
          raise ValidationError.new("Cannot specify both roughness and glossiness for ORM packing")
        end

        r_src = ao ? ChannelSource.from_image(ao, ChannelSelector::Luma) : ChannelSource.constant(1.0_f32)
        g_src = if r_img = roughness
                  ChannelSource.from_image(r_img, ChannelSelector::Luma)
                elsif g_img = glossiness
                  ChannelSource.from_image(g_img, ChannelSelector::Luma, invert: true)
                else
                  ChannelSource.constant(1.0_f32)
                end
        b_src = metallic ? ChannelSource.from_image(metallic, ChannelSelector::Luma) : ChannelSource.constant(0.0_f32)

        call(
          r: r_src,
          g: g_src,
          b: b_src,
          a: ChannelSource.constant(1.0_f32),
          width: width,
          height: height,
          max_size: max_size,
          strict: strict,
          warnings: warnings
        )
      end

      private def self.resolve_target_size(
        images : Array(Image),
        width : Int32?,
        height : Int32?,
        max_size : Int32?,
        strict : Bool,
        warnings : Array(String)?,
      ) : {Int32, Int32}
        if images.empty?
          if w = width
            return {w, height || w}
          elsif h = height
            return {h, h}
          elsif max_px = max_size
            return {max_px, max_px}
          else
            return {1, 1}
          end
        end

        # Check whether input images themselves disagree before resizing
        first = images[0]
        mismatched = images.any? { |img| img.width != first.width || img.height != first.height }
        if mismatched && strict
          dims = images.map { |img| "#{img.width}x#{img.height}" }.uniq.join(", ")
          raise DimensionMismatchError.new("Mismatched input channel dimensions (#{dims})")
        end

        ref_w = images.max_of(&.width)
        ref_h = images.max_of(&.height)
        if mismatched && warnings
          dims = images.map { |img| "#{img.width}x#{img.height}" }.uniq.join(", ")
          warnings << "Mismatched channel dimensions (#{dims}); reconciling to target size"
        end

        Resize.resolve_dimensions(ref_w, ref_h, width, height, max_size)
      end
    end
  end
end
