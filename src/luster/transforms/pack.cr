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
          end
        end
      end

      struct ChannelSource
        getter selector : ChannelSelector
        getter? invert : Bool

        def initialize(@source : Float32 | Image, @selector : ChannelSelector = ChannelSelector::Luma, @invert : Bool = false)
        end

        def constant : Float32?
          @source.as?(Float32)
        end

        def image : Image?
          @source.as?(Image)
        end

        def self.constant(value : Float32, invert : Bool = false) : ChannelSource
          clamped = value.clamp(0.0_f32, 1.0_f32)
          new(invert ? (1.0_f32 - clamped) : clamped, ChannelSelector::Luma, false)
        end

        def self.from_image(image : Image, selector : ChannelSelector = ChannelSelector::Luma, invert : Bool = false) : ChannelSource
          new(image, selector, invert)
        end

        def with_image(new_image : Image) : ChannelSource
          ChannelSource.new(new_image, @selector, @invert)
        end

        def sample(pixel_index : Int32) : Float32
          case src = @source
          when Float32
            src
          when Image
            pix = src.pixels
            idx = pixel_index * 4
            raw = case @selector
                  in ChannelSelector::R    then pix[idx]
                  in ChannelSelector::G    then pix[idx + 1]
                  in ChannelSelector::B    then pix[idx + 2]
                  in ChannelSelector::A    then pix[idx + 3]
                  in ChannelSelector::Luma then ColorSpace.luma(pix[idx], pix[idx + 1], pix[idx + 2])
                  end
            v = raw.clamp(0.0_f32, 1.0_f32)
            @invert ? (1.0_f32 - v) : v
          else
            0.0_f32
          end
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
        filter : Resize::Filter = Resize::Filter::Lanczos,
      ) : Image
        sources = [r, g, b, a]
        image_sources = sources.compact_map(&.image)

        target_w, target_h = resolve_target_size(image_sources, width, height, max_size, strict, warnings)

        reconciled = sources.map do |src|
          if img = src.image
            if img.width != target_w || img.height != target_h
              resized = Resize.call(img, width: target_w, height: target_h, filter: filter)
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

        fill_channel(pix, 0, rc, total)
        fill_channel(pix, 1, gc, total)
        fill_channel(pix, 2, bc, total)
        fill_channel(pix, 3, ac, total)

        out
      end

      private def self.fill_channel(pix : Slice(Float32), ch_offset : Int32, source : ChannelSource, total : Int32) : Nil
        if c = source.constant
          i = 0
          while i < total
            pix[i * 4 + ch_offset] = c
            i += 1
          end
          return
        end

        src_img = source.image
        return unless src_img
        src_pix = src_img.pixels
        invert = source.invert?

        if source.selector.luma?
          fill_luma_channel(pix, ch_offset, src_pix, total, invert)
        else
          src_off = case source.selector
                    in ChannelSelector::R    then 0
                    in ChannelSelector::G    then 1
                    in ChannelSelector::B    then 2
                    in ChannelSelector::A    then 3
                    in ChannelSelector::Luma then 0
                    end
          fill_single_channel(pix, ch_offset, src_pix, src_off, total, invert)
        end
      end

      private def self.fill_single_channel(
        dst_pix : Slice(Float32),
        dst_off : Int32,
        src_pix : Slice(Float32),
        src_off : Int32,
        total : Int32,
        invert : Bool,
      ) : Nil
        i = 0
        if invert
          while i < total
            base = i * 4
            v = src_pix[base + src_off].clamp(0.0_f32, 1.0_f32)
            dst_pix[base + dst_off] = 1.0_f32 - v
            i += 1
          end
        else
          while i < total
            base = i * 4
            dst_pix[base + dst_off] = src_pix[base + src_off].clamp(0.0_f32, 1.0_f32)
            i += 1
          end
        end
      end

      private def self.fill_luma_channel(
        dst_pix : Slice(Float32),
        dst_off : Int32,
        src_pix : Slice(Float32),
        total : Int32,
        invert : Bool,
      ) : Nil
        i = 0
        if invert
          while i < total
            base = i * 4
            v = ColorSpace.luma(src_pix[base], src_pix[base + 1], src_pix[base + 2]).clamp(0.0_f32, 1.0_f32)
            dst_pix[base + dst_off] = 1.0_f32 - v
            i += 1
          end
        else
          while i < total
            base = i * 4
            dst_pix[base + dst_off] = ColorSpace.luma(src_pix[base], src_pix[base + 1], src_pix[base + 2]).clamp(0.0_f32, 1.0_f32)
            i += 1
          end
        end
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
        filter : Resize::Filter = Resize::Filter::Lanczos,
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
          warnings: warnings,
          filter: filter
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
          dims = images.map { |img| "#{img.width}x#{img.height}" }.uniq!.join(", ")
          raise DimensionMismatchError.new("Mismatched input channel dimensions (#{dims})")
        end

        ref_w = images.max_of(&.width)
        ref_h = images.max_of(&.height)
        if mismatched && warnings
          dims = images.map { |img| "#{img.width}x#{img.height}" }.uniq!.join(", ")
          warnings << "Mismatched channel dimensions (#{dims}); reconciling to target size"
        end

        Resize.resolve_dimensions(ref_w, ref_h, width, height, max_size)
      end
    end
  end
end
