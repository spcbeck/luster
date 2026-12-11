module Luster
  module PBR
    enum NormalConvention
      Auto
      GL
      DX

      def self.parse(str : String) : NormalConvention
        case str.strip.downcase
        when "auto" then Auto
        when "gl"   then GL
        when "dx"   then DX
        else
          raise ValidationError.new("Unsupported normal_convention '#{str}' (expected auto, gl, or dx)")
        end
      end
    end

    struct CookOptions
      property output_dir : String
      property target : Target?
      property res_root : String?
      property max_size : Int32?
      property color_max_size : Int32?
      property normal_max_size : Int32?
      property orm_max_size : Int32?
      property emissive_max_size : Int32?
      property data_max_size : Int32?
      property format : Format
      property quality : Int32
      property filter : Transforms::Resize::Filter
      property normal_convention : NormalConvention
      property? bleed : Bool
      property bleed_radius : Int32
      property? emit_material : Bool
      property? strict : Bool
      property? force : Bool
      property jobs : Int32
      property? mips : Bool
      property pixel_format : GPUPixelFormat?
      property supercompression : Codec::KTX2::Supercompression
      property ktx2_mode : Ktx2Mode?
      property? ktx2_rdo : Bool
      property bit_depth : Int32
      property lossless : Bool?
      property png_compression : PngCompression
      property? include_unmatched : Bool

      def initialize(
        @output_dir : String = ".",
        @target : Target? = nil,
        @res_root : String? = nil,
        @max_size : Int32? = nil,
        @color_max_size : Int32? = nil,
        @normal_max_size : Int32? = nil,
        @orm_max_size : Int32? = nil,
        @emissive_max_size : Int32? = nil,
        @data_max_size : Int32? = nil,
        @format : Format = Format::PNG,
        @quality : Int32 = 90,
        @filter : Transforms::Resize::Filter = Transforms::Resize::Filter::Lanczos,
        @normal_convention : NormalConvention = NormalConvention::Auto,
        @bleed : Bool = false,
        @bleed_radius : Int32 = 8,
        @emit_material : Bool = true,
        @strict : Bool = false,
        @force : Bool = false,
        @jobs : Int32 = 4,
        @mips : Bool = false,
        @pixel_format : GPUPixelFormat? = nil,
        @supercompression : Codec::KTX2::Supercompression = Codec::KTX2::Supercompression::None,
        @ktx2_mode : Ktx2Mode? = nil,
        @ktx2_rdo : Bool = true,
        @bit_depth : Int32 = 8,
        @lossless : Bool? = nil,
        @png_compression : PngCompression = PngCompression::Default,
        @include_unmatched : Bool = false,
      )
      end

      def effective_max_size(slot : Slot) : Int32?
        slot_cap = case slot
                   when Slot::Albedo
                     @color_max_size
                   when Slot::NormalGL, Slot::NormalDX, Slot::Height
                     @normal_max_size
                   when Slot::ORM, Slot::AO, Slot::Roughness, Slot::Glossiness, Slot::Metallic
                     @orm_max_size
                   when Slot::Emissive
                     @emissive_max_size
                   when Slot::Data, Slot::Unknown
                     @data_max_size
                   end
        slot_cap || @max_size
      end

      def validate! : Nil
        {
          {"max_size", @max_size},
          {"color_max_size", @color_max_size},
          {"normal_max_size", @normal_max_size},
          {"orm_max_size", @orm_max_size},
          {"emissive_max_size", @emissive_max_size},
          {"data_max_size", @data_max_size},
        }.each do |label, val|
          if px = val
            raise ValidationError.new("#{label} must be positive (got #{px})") if px <= 0
          end
        end
        if @quality < 1 || @quality > 100
          raise ValidationError.new("quality must be in 1..100 (got #{@quality})")
        end
        if @bleed_radius < 0
          raise ValidationError.new("bleed_radius must be >= 0 (got #{@bleed_radius})")
        end
        unless @bit_depth == 8 || @bit_depth == 16
          raise ValidationError.new("bit_depth must be 8 or 16 (got #{@bit_depth})")
        end
      end

      def options_signature : String
        String.build do |io|
          io << "target=" << (@target.try(&.label) || "")
          io << "|res_root=" << (@res_root || "")
          io << "|max_size=" << (@max_size || "")
          io << "|color_max_size=" << (@color_max_size || "")
          io << "|normal_max_size=" << (@normal_max_size || "")
          io << "|orm_max_size=" << (@orm_max_size || "")
          io << "|emissive_max_size=" << (@emissive_max_size || "")
          io << "|data_max_size=" << (@data_max_size || "")
          io << "|format=" << @format.label
          io << "|quality=" << @quality
          io << "|filter=" << @filter
          io << "|norm=" << @normal_convention
          io << "|bleed=" << @bleed
          io << "|radius=" << @bleed_radius
          io << "|emit=" << @emit_material
          io << "|strict=" << @strict
          io << "|mips=" << @mips
          io << "|pixel_format=" << (@pixel_format.try(&.label) || "")
          io << "|supercompression=" << @supercompression.label
          io << "|ktx2_mode=" << (@ktx2_mode.try(&.label) || "")
          io << "|ktx2_rdo=" << @ktx2_rdo
          io << "|bit_depth=" << @bit_depth
          io << "|lossless=" << (@lossless.nil? ? "" : @lossless)
          io << "|png_compression=" << @png_compression.label
          io << "|include_unmatched=" << @include_unmatched
        end
      end
    end

    # Optional overrides applied on top of manifest defaults/sets or directory cooking defaults.
    struct CookOverrides
      property target : Target?
      property res_root : String?
      property max_size : Int32?
      property color_max_size : Int32?
      property normal_max_size : Int32?
      property orm_max_size : Int32?
      property emissive_max_size : Int32?
      property data_max_size : Int32?
      property format : Format?
      property quality : Int32?
      property filter : Transforms::Resize::Filter?
      property normal_convention : NormalConvention?
      property bleed : Bool?
      property bleed_radius : Int32?
      property emit_material : Bool?
      property strict : Bool?
      property mips : Bool?
      property pixel_format : GPUPixelFormat?
      property supercompression : Codec::KTX2::Supercompression?
      property ktx2_mode : Ktx2Mode?
      property ktx2_rdo : Bool?
      property bit_depth : Int32?
      property lossless : Bool?
      property png_compression : PngCompression?
      property include_unmatched : Bool?

      def initialize(
        @target : Target? = nil,
        @res_root : String? = nil,
        @max_size : Int32? = nil,
        @color_max_size : Int32? = nil,
        @normal_max_size : Int32? = nil,
        @orm_max_size : Int32? = nil,
        @emissive_max_size : Int32? = nil,
        @data_max_size : Int32? = nil,
        @format : Format? = nil,
        @quality : Int32? = nil,
        @filter : Transforms::Resize::Filter? = nil,
        @normal_convention : NormalConvention? = nil,
        @bleed : Bool? = nil,
        @bleed_radius : Int32? = nil,
        @emit_material : Bool? = nil,
        @strict : Bool? = nil,
        @mips : Bool? = nil,
        @pixel_format : GPUPixelFormat? = nil,
        @supercompression : Codec::KTX2::Supercompression? = nil,
        @ktx2_mode : Ktx2Mode? = nil,
        @ktx2_rdo : Bool? = nil,
        @bit_depth : Int32? = nil,
        @lossless : Bool? = nil,
        @png_compression : PngCompression? = nil,
        @include_unmatched : Bool? = nil,
      )
      end

      def to_cook_options(output_dir : String, force : Bool = false, jobs : Int32 = 4) : CookOptions
        fmt = @format
        q = @quality
        flt = @filter
        norm = @normal_convention
        bld = @bleed
        rad = @bleed_radius
        emit = @emit_material
        str = @strict
        mps = @mips
        sc = @supercompression
        rdo = @ktx2_rdo
        bd = @bit_depth
        pc = @png_compression
        iu = @include_unmatched

        CookOptions.new(
          output_dir: output_dir,
          target: @target,
          res_root: @res_root,
          max_size: @max_size,
          color_max_size: @color_max_size,
          normal_max_size: @normal_max_size,
          orm_max_size: @orm_max_size,
          emissive_max_size: @emissive_max_size,
          data_max_size: @data_max_size,
          format: fmt.nil? ? Format::PNG : fmt,
          quality: q.nil? ? 90 : q,
          filter: flt.nil? ? Transforms::Resize::Filter::Lanczos : flt,
          normal_convention: norm.nil? ? NormalConvention::Auto : norm,
          bleed: bld.nil? ? false : bld,
          bleed_radius: rad.nil? ? 8 : rad,
          emit_material: emit.nil? ? true : emit,
          strict: str.nil? ? false : str,
          force: force,
          jobs: jobs,
          mips: mps.nil? ? false : mps,
          pixel_format: @pixel_format,
          supercompression: sc.nil? ? Codec::KTX2::Supercompression::None : sc,
          ktx2_mode: @ktx2_mode,
          ktx2_rdo: rdo.nil? ? true : rdo,
          bit_depth: bd.nil? ? 8 : bd,
          lossless: @lossless,
          png_compression: pc.nil? ? PngCompression::Default : pc,
          include_unmatched: iu.nil? ? false : iu
        )
      end
    end

    # A grouped PBR material texture set.
    struct Set
      getter name : String
      getter slots : Hash(Slot, String)
      getter shared_slots : ::Set(Slot)
      getter? preserve_filename : Bool

      def initialize(
        @name : String,
        @slots : Hash(Slot, String),
        @shared_slots : ::Set(Slot) = ::Set(Slot).new,
        @preserve_filename : Bool = false,
      )
      end

      def [](slot : Slot) : String?
        @slots[slot]?
      end

      def shared_slot?(slot : Slot) : Bool
        @shared_slots.includes?(slot)
      end

      def has_orm_inputs? : Bool
        @slots.has_key?(Slot::ORM) ||
          @slots.has_key?(Slot::AO) ||
          @slots.has_key?(Slot::Roughness) ||
          @slots.has_key?(Slot::Glossiness) ||
          @slots.has_key?(Slot::Metallic)
      end
    end

    struct CookResult
      getter name : String
      getter outputs : Array(String)
      getter warnings : Array(String)
      getter? skipped : Bool

      def initialize(@name : String, @outputs : Array(String), @warnings : Array(String) = [] of String, @skipped : Bool = false)
      end
    end

    # Compiles a `PBR::Set` into normalized textures (`_albedo`, `_orm`, `_normal`, `_emissive`, `_data`)
    # and optional Godot 4 `ORMMaterial3D` `.tres` materials.
    module Cooker
      def self.cook_set(
        set : Set,
        options : CookOptions,
        already_cooked_shared : ::Set(String)? = nil,
      ) : CookResult
        options.validate!
        set_out_dir = File.dirname(File.join(options.output_dir, "#{set.name}.tmp"))
        Luster.mkdir_p(set_out_dir)
        ext = options.format.extension
        warnings = [] of String
        outputs = [] of String

        if options.mips? && !options.format.gpu_container?
          warnings << "Ignoring mips option for '#{set.name}' (format '#{options.format.label}' is not a GPU container; use ktx2 or dds)"
        end
        if !options.format.gpu_container? && (options.pixel_format || !options.supercompression.none?)
          warnings << "Ignoring pixel_format/supercompression for '#{set.name}' (format '#{options.format.label}' is not a GPU container)"
        elsif options.format.dds? && !options.supercompression.none?
          warnings << "Ignoring supercompression '#{options.supercompression.label}' for '#{set.name}' (supercompression is only supported for ktx2)"
        end
        if options.ktx2_mode && !options.format.ktx2?
          warnings << "Ignoring ktx2_mode '#{options.ktx2_mode.try(&.label)}' for '#{set.name}' (format is '#{options.format.label}', expected ktx2)"
        end

        albedo_out = cook_albedo_slot(set, options, ext)
        outputs << albedo_out if albedo_out

        orm_out = cook_orm_slot(set, options, ext, warnings)
        outputs << orm_out if orm_out

        normal_out = cook_normal_slot(set, options, ext, set_out_dir, already_cooked_shared)
        outputs << normal_out if normal_out

        emissive_out = cook_emissive_slot(set, options, ext)
        outputs << emissive_out if emissive_out

        if data_out = cook_data_slot(set, options, ext)
          outputs << data_out
        end

        has_material_textures = !(albedo_out.nil? && orm_out.nil? && normal_out.nil? && emissive_out.nil?)
        if has_material_textures && options.target.try(&.godot4?) && options.emit_material?
          if res_root = options.res_root
            tres_path = File.join(options.output_dir, "#{set.name}.tres")
            Godot::MaterialEmitter.write(
              output_path: tres_path,
              res_root: res_root,
              albedo_path: albedo_out,
              orm_path: orm_out,
              normal_path: normal_out,
              emissive_path: emissive_out
            )
            outputs << tres_path
          else
            warnings << "Skipping .tres emission for '#{set.name}' (--res-root not specified)"
          end
        end

        CookResult.new(set.name, outputs, warnings, skipped: false)
      end

      private def self.cook_albedo_slot(set : Set, options : CookOptions, ext : String) : String?
        albedo_path = set[Slot::Albedo]
        return unless albedo_path

        img = Luster.read(albedo_path, color_space: ColorSpace::SRGB)
        processed = Transforms::Resize.call(
          img,
          max_size: options.effective_max_size(Slot::Albedo),
          filter: options.filter,
          bleed: options.bleed?,
          bleed_radius: options.bleed_radius
        )
        out_path = if set.preserve_filename? && set.slots.size == 1
                     File.join(options.output_dir, "#{set.name}#{ext}")
                   else
                     File.join(options.output_dir, "#{set.name}_albedo#{ext}")
                   end
        write_cooked_texture(out_path, processed, options)
        out_path
      end

      private def self.cook_orm_slot(set : Set, options : CookOptions, ext : String, warnings : Array(String)) : String?
        return unless set.has_orm_inputs?

        orm_cap = options.effective_max_size(Slot::ORM)
        orm_img = if existing_orm = set[Slot::ORM]
                    if set[Slot::AO] || set[Slot::Roughness] || set[Slot::Glossiness] || set[Slot::Metallic]
                      warnings << "Set '#{set.name}' has both an ORM map and individual AO/Roughness/Metallic maps; repacking from individual maps"
                      pack_orm_from_set(set, options, warnings, orm_cap)
                    else
                      raw_orm = Luster.read(existing_orm, color_space: ColorSpace::Linear)
                      Transforms::Resize.call(raw_orm, max_size: orm_cap, filter: options.filter)
                    end
                  else
                    pack_orm_from_set(set, options, warnings, orm_cap)
                  end
        out_path = if set.preserve_filename? && set.slots.size == 1
                     File.join(options.output_dir, "#{set.name}#{ext}")
                   else
                     File.join(options.output_dir, "#{set.name}_orm#{ext}")
                   end
        write_cooked_texture(out_path, orm_img, options, is_data: true)
        out_path
      end

      private def self.cook_normal_slot(
        set : Set,
        options : CookOptions,
        ext : String,
        set_out_dir : String,
        already_cooked_shared : ::Set(String)?,
      ) : String?
        return unless has_normal_input?(set)

        is_shared_normal = set.shared_slot?(Slot::NormalGL) || set.shared_slot?(Slot::NormalDX)
        out_path = if is_shared_normal
                     File.join(set_out_dir, "normal#{ext}")
                   elsif set.preserve_filename? && set.slots.size == 1
                     File.join(options.output_dir, "#{set.name}#{ext}")
                   else
                     File.join(options.output_dir, "#{set.name}_normal#{ext}")
                   end
        if is_shared_normal && already_cooked_shared && already_cooked_shared.includes?(out_path)
          return out_path
        end

        if normal_img = build_normal(set, options)
          write_cooked_texture(out_path, normal_img, options, normal_map: true, is_data: true, atomic: is_shared_normal)
          return out_path
        end
        nil
      end

      private def self.cook_emissive_slot(set : Set, options : CookOptions, ext : String) : String?
        emissive_path = set[Slot::Emissive]
        return unless emissive_path

        emissive_cs = Format.from_extension?(emissive_path) == Format::HDR ? ColorSpace::HDR : ColorSpace::SRGB
        img = Luster.read(emissive_path, color_space: emissive_cs)
        processed = Transforms::Resize.call(
          img,
          max_size: options.effective_max_size(Slot::Emissive),
          filter: options.filter
        )
        out_path = if set.preserve_filename? && set.slots.size == 1
                     File.join(options.output_dir, "#{set.name}#{ext}")
                   else
                     File.join(options.output_dir, "#{set.name}_emissive#{ext}")
                   end
        write_cooked_texture(out_path, processed, options)
        out_path
      end

      private def self.cook_data_slot(set : Set, options : CookOptions, ext : String) : String?
        data_path = set[Slot::Data]
        return unless data_path

        data_cs = Format.from_extension?(data_path) == Format::HDR ? ColorSpace::HDR : ColorSpace::Linear
        img = Luster.read(data_path, color_space: data_cs)
        processed = Transforms::Resize.call(
          img,
          max_size: options.effective_max_size(Slot::Data),
          filter: options.filter
        )
        out_path = if set.preserve_filename?
                     File.join(options.output_dir, "#{set.name}#{ext}")
                   else
                     File.join(options.output_dir, "#{set.name}_data#{ext}")
                   end
        write_cooked_texture(out_path, processed, options, is_data: true)
        out_path
      end

      def self.has_normal_input?(set : Set) : Bool
        !set[Slot::NormalGL].nil? || !set[Slot::NormalDX].nil? || !set[Slot::Height].nil?
      end

      def self.build_normal(set : Set, options : CookOptions) : Image?
        normal_cap = options.effective_max_size(Slot::NormalGL)
        if gl_path = set[Slot::NormalGL]
          img = Luster.read(gl_path, color_space: ColorSpace::Linear)
          Transforms::Normal.flip_y!(img) if options.normal_convention.dx?
          return Transforms::Resize.call(img, max_size: normal_cap, filter: options.filter, normal_map: true)
        end

        if dx_path = set[Slot::NormalDX]
          img = Luster.read(dx_path, color_space: ColorSpace::Linear)
          Transforms::Normal.flip_y!(img) unless options.normal_convention.gl?
          return Transforms::Resize.call(img, max_size: normal_cap, filter: options.filter, normal_map: true)
        end

        if height_path = set[Slot::Height]
          img = Luster.read(height_path, color_space: ColorSpace::Linear)
          norm = Transforms::Normal.from_height(img)
          return Transforms::Resize.call(norm, max_size: normal_cap, filter: options.filter, normal_map: true)
        end

        nil
      end

      def self.write_cooked_texture(
        path : String,
        image : Image,
        options : CookOptions,
        normal_map : Bool = false,
        is_data : Bool = false,
        atomic : Bool = true,
      ) : Nil
        if options.format.ktx2? && (km = options.ktx2_mode)
          if pf = options.pixel_format
            if pf == GPUPixelFormat::RGBA16F || pf == GPUPixelFormat::RGBA32F
              raise ValidationError.new("BasisU --ktx2-mode '#{km.label}' does not support floating-point pixel_format '#{pf.label}' (omit pixel_format or use rgba8/rgba8_srgb)")
            end
          end
          Luster.write_basisu_ktx2(
            path,
            image,
            mode: km,
            is_data: is_data || normal_map,
            is_normal: normal_map,
            quality: options.quality,
            gen_mips: options.mips?,
            atomic: atomic,
            rdo: options.ktx2_rdo?
          )
        elsif options.format.gpu_container?
          levels = if options.mips?
                     Transforms::Mips.generate(image, filter: options.filter, normal_map: normal_map).map { |lvl| [lvl] }
                   else
                     [[image]]
                   end
          effective_pf = if pf = options.pixel_format
                           if image.color_space.linear? && pf == GPUPixelFormat::RGBA8SRGB
                             GPUPixelFormat::RGBA8Unorm
                           elsif image.color_space.srgb? && pf == GPUPixelFormat::RGBA8Unorm
                             GPUPixelFormat::RGBA8SRGB
                           else
                             pf
                           end
                         end
          Luster.write_gpu_container(
            path,
            levels,
            format: options.format,
            pixel_format: effective_pf,
            supercompression: options.supercompression,
            atomic: atomic
          )
        else
          Luster.write(
            path,
            image,
            format: options.format,
            quality: options.quality,
            bit_depth: options.bit_depth,
            lossless: options.lossless,
            atomic: atomic,
            png_compression: options.png_compression
          )
        end
      end

      private def self.pack_orm_from_set(set : Set, options : CookOptions, warnings : Array(String), max_size : Int32?) : Image
        ao = set[Slot::AO]
        rough = set[Slot::Roughness]
        gloss = rough ? nil : set[Slot::Glossiness]
        if rough && set[Slot::Glossiness]
          warnings << "Set '#{set.name}' has both roughness and glossiness maps; using roughness"
        end
        metal = set[Slot::Metallic]

        Transforms::Pack.orm_files(
          ao_path: ao,
          roughness_path: rough,
          glossiness_path: gloss,
          metallic_path: metal,
          max_size: max_size,
          strict: options.strict?,
          warnings: warnings,
          filter: options.filter
        )
      end
    end
  end
end
