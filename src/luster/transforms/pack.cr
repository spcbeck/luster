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

      struct FileChannelSpec
        getter path : String?
        getter constant : Float32
        getter selector : ChannelSelector
        getter? invert : Bool

        def initialize(
          @path : String? = nil,
          @constant : Float32 = 0.0_f32,
          @selector : ChannelSelector = ChannelSelector::Luma,
          @invert : Bool = false,
        )
        end

        def self.constant(value : Float32, invert : Bool = false) : FileChannelSpec
          clamped = value.clamp(0.0_f32, 1.0_f32)
          new(path: nil, constant: invert ? (1.0_f32 - clamped) : clamped, selector: ChannelSelector::Luma, invert: false)
        end

        def self.from_file(path : String, selector : ChannelSelector = ChannelSelector::Luma, invert : Bool = false) : FileChannelSpec
          new(path: path, constant: 0.0_f32, selector: selector, invert: invert)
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

      def self.pack_files(
        r : FileChannelSpec,
        g : FileChannelSpec,
        b : FileChannelSpec,
        a : FileChannelSpec = FileChannelSpec.constant(1.0_f32),
        width : Int32? = nil,
        height : Int32? = nil,
        max_size : Int32? = nil,
        strict : Bool = false,
        warnings : Array(String)? = nil,
        filter : Resize::Filter = Resize::Filter::Lanczos,
      ) : Image
        specs = [r, g, b, a]
        inspected = {} of String => ImageInfo
        dims = [] of {Int32, Int32}

        specs.each do |spec|
          if path = spec.path
            info = inspected[path] ||= Luster.inspect_file(path)
            dims << {info.width, info.height}
          end
        end

        target_w, target_h = resolve_target_dimensions(dims, width, height, max_size, strict, warnings)
        out = Image.new(target_w, target_h, ColorSpace::Linear)
        pix = out.pixels
        total = target_w * target_h

        # Group file-backed channels by expanded path so duplicate references decode only once.
        grouped = {} of String => Array({Int32, FileChannelSpec, ImageInfo})
        specs.each_with_index do |spec, ch_offset|
          if path = spec.path
            info = inspected[path]
            abs = File.expand_path(path)
            (grouped[abs] ||= [] of {Int32, FileChannelSpec, ImageInfo}) << {ch_offset, spec, info}
          else
            fill_constant_channel(pix, ch_offset, spec.constant, total)
          end
        end

        groups = grouped.values
        if groups.size == 1
          fill_grouped_file_channels(pix, groups[0], target_w, target_h, filter)
        elsif groups.size > 1
          Parallel.each_index(groups.size, cap_inner: true) do |idx|
            fill_grouped_file_channels(pix, groups[idx], target_w, target_h, filter)
          end
        end

        out
      end

      def self.orm_files(
        ao_path : String? = nil,
        roughness_path : String? = nil,
        glossiness_path : String? = nil,
        metallic_path : String? = nil,
        width : Int32? = nil,
        height : Int32? = nil,
        max_size : Int32? = nil,
        strict : Bool = false,
        warnings : Array(String)? = nil,
        filter : Resize::Filter = Resize::Filter::Lanczos,
      ) : Image
        if roughness_path && glossiness_path
          raise ValidationError.new("Cannot specify both roughness and glossiness for ORM packing")
        end

        r_src = ao_path ? FileChannelSpec.from_file(ao_path, ChannelSelector::Luma) : FileChannelSpec.constant(1.0_f32)
        g_src = if rp = roughness_path
                  FileChannelSpec.from_file(rp, ChannelSelector::Luma)
                elsif gp = glossiness_path
                  FileChannelSpec.from_file(gp, ChannelSelector::Luma, invert: true)
                else
                  FileChannelSpec.constant(1.0_f32)
                end
        b_src = metallic_path ? FileChannelSpec.from_file(metallic_path, ChannelSelector::Luma) : FileChannelSpec.constant(0.0_f32)

        pack_files(
          r: r_src,
          g: g_src,
          b: b_src,
          a: FileChannelSpec.constant(1.0_f32),
          width: width,
          height: height,
          max_size: max_size,
          strict: strict,
          warnings: warnings,
          filter: filter
        )
      end

      private def self.fill_constant_channel(pix : Slice(Float32), ch_offset : Int32, val : Float32, total : Int32) : Nil
        pix_ptr = pix.to_unsafe
        i = 0
        while i < total
          pix_ptr[i * 4 + ch_offset] = val
          i += 1
        end
      end

      private def self.write_scalar_channel(
        dst_pix : Slice(Float32),
        dst_offset : Int32,
        src_chan : Slice(Float32),
        total : Int32,
        invert : Bool,
      ) : Nil
        dst_ptr = dst_pix.to_unsafe
        src_ptr = src_chan.to_unsafe
        i = 0
        if invert
          while i < total
            dst_ptr[i * 4 + dst_offset] = 1.0_f32 - src_ptr[i].clamp(0.0_f32, 1.0_f32)
            i += 1
          end
        else
          while i < total
            dst_ptr[i * 4 + dst_offset] = src_ptr[i].clamp(0.0_f32, 1.0_f32)
            i += 1
          end
        end
      end

      private def self.fill_grouped_file_channels(
        pix : Slice(Float32),
        entries : Array({Int32, FileChannelSpec, ImageInfo}),
        target_w : Int32,
        target_h : Int32,
        filter : Resize::Filter,
      ) : Nil
        first_path = entries[0][1].path || return
        info = entries[0][2]
        bytes = Luster.read_file_bytes(first_path, action: "read")
        fmt = info.format
        total = target_w * target_h

        if fmt.png? || fmt.jpeg?
          if decoded = Codec.try_decode_native_rgba8(bytes, fmt)
            rgba, sw, sh = decoded
            if sw == target_w && sh == target_h
              entries.each do |(ch_offset, spec, _)|
                Codec.extract_channel_from_rgba8_into(rgba, pix, ch_offset, spec.selector, spec.invert?, ColorSpace::Linear)
              end
            else
              entries.each do |(ch_offset, spec, _)|
                chan = Codec.extract_channel_from_rgba8(rgba, sw, sh, spec.selector, ColorSpace::Linear)
                resized = Resize.resample_channel(chan, sw, sh, target_w, target_h, filter)
                write_scalar_channel(pix, ch_offset, resized, total, spec.invert?)
              end
            end
            return
          end

          cr_img = Codec::CrImageAdapter.decode_raw(bytes, fmt)
          bounds = cr_img.bounds
          if bounds.width == target_w && bounds.height == target_h
            entries.each do |(ch_offset, spec, _)|
              Codec::CrImageAdapter.extract_channel_into(cr_img, pix, ch_offset, spec.selector, spec.invert?, ColorSpace::Linear)
            end
          else
            entries.each do |(ch_offset, spec, _)|
              sw, sh, chan = Codec::CrImageAdapter.extract_channel(cr_img, spec.selector, ColorSpace::Linear)
              resized = Resize.resample_channel(chan, sw, sh, target_w, target_h, filter)
              write_scalar_channel(pix, ch_offset, resized, total, spec.invert?)
            end
          end
          return
        end

        img = Codec.decode(bytes, ColorSpace::Linear, fmt, first_path)
        if img.width != target_w || img.height != target_h
          img = Resize.call(img, width: target_w, height: target_h, filter: filter)
        end
        entries.each do |(ch_offset, spec, _)|
          fill_channel(pix, ch_offset, ChannelSource.from_image(img, spec.selector, spec.invert?), total)
        end
      end

      private def self.resolve_target_size(
        images : Array(Image),
        width : Int32?,
        height : Int32?,
        max_size : Int32?,
        strict : Bool,
        warnings : Array(String)?,
      ) : {Int32, Int32}
        dims = images.map { |img| {img.width, img.height} }
        resolve_target_dimensions(dims, width, height, max_size, strict, warnings)
      end

      private def self.resolve_target_dimensions(
        dims : Array({Int32, Int32}),
        width : Int32?,
        height : Int32?,
        max_size : Int32?,
        strict : Bool,
        warnings : Array(String)?,
      ) : {Int32, Int32}
        if dims.empty?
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

        first_w, first_h = dims[0]
        mismatched = dims.any? { |(w, h)| w != first_w || h != first_h }
        if mismatched && strict
          dim_labels = dims.map { |(w, h)| "#{w}x#{h}" }.uniq!.join(", ")
          raise DimensionMismatchError.new("Mismatched input channel dimensions (#{dim_labels})")
        end

        ref_w = dims.max_of(&.[0])
        ref_h = dims.max_of(&.[1])
        if mismatched && warnings
          dim_labels = dims.map { |(w, h)| "#{w}x#{h}" }.uniq!.join(", ")
          warnings << "Mismatched channel dimensions (#{dim_labels}); reconciling to target size"
        end

        Resize.resolve_dimensions(ref_w, ref_h, width, height, max_size)
      end
    end
  end
end
