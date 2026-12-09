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
      property bit_depth : Int32

      def initialize(
        @output_dir : String = ".",
        @target : Target? = nil,
        @res_root : String? = nil,
        @max_size : Int32? = nil,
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
        @bit_depth : Int32 = 8,
      )
      end

      def options_signature : String
        String.build do |io|
          io << "target=" << (@target.try(&.label) || "")
          io << "|res_root=" << (@res_root || "")
          io << "|max_size=" << (@max_size || "")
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
          io << "|bit_depth=" << @bit_depth
        end
      end
    end

    # Optional overrides applied on top of manifest defaults/sets or directory cooking defaults.
    struct CookOverrides
      property target : Target?
      property res_root : String?
      property max_size : Int32?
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
      property bit_depth : Int32?

      def initialize(
        @target : Target? = nil,
        @res_root : String? = nil,
        @max_size : Int32? = nil,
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
        @bit_depth : Int32? = nil,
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
        bd = @bit_depth

        CookOptions.new(
          output_dir: output_dir,
          target: @target,
          res_root: @res_root,
          max_size: @max_size,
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
          bit_depth: bd.nil? ? 8 : bd
        )
      end
    end

    # A grouped PBR material texture set.
    struct Set
      getter name : String
      getter slots : Hash(Slot, String)

      def initialize(@name : String, @slots : Hash(Slot, String))
      end

      def [](slot : Slot) : String?
        @slots[slot]?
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

    # Compiles a `PBR::Set` into normalized textures (`_albedo`, `_orm`, `_normal`, `_emissive`)
    # and optional Godot 4 `ORMMaterial3D` `.tres` materials.
    module Cooker
      def self.cook_set(set : Set, options : CookOptions) : CookResult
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

        albedo_out : String? = nil
        orm_out : String? = nil
        normal_out : String? = nil
        emissive_out : String? = nil

        if albedo_path = set[Slot::Albedo]
          img = Luster.read(albedo_path, color_space: ColorSpace::SRGB)
          processed = Transforms::Resize.call(
            img,
            max_size: options.max_size,
            filter: options.filter,
            bleed: options.bleed?,
            bleed_radius: options.bleed_radius
          )
          out_path = File.join(options.output_dir, "#{set.name}_albedo#{ext}")
          write_cooked_texture(out_path, processed, options)
          albedo_out = out_path
          outputs << out_path
        end

        if set.has_orm_inputs?
          orm_img = if existing_orm = set[Slot::ORM]
                      if set[Slot::AO] || set[Slot::Roughness] || set[Slot::Glossiness] || set[Slot::Metallic]
                        warnings << "Set '#{set.name}' has both an ORM map and individual AO/Roughness/Metallic maps; repacking from individual maps"
                        pack_orm_from_set(set, options, warnings)
                      else
                        raw_orm = Luster.read(existing_orm, color_space: ColorSpace::Linear)
                        Transforms::Resize.call(raw_orm, max_size: options.max_size, filter: options.filter)
                      end
                    else
                      pack_orm_from_set(set, options, warnings)
                    end
          out_path = File.join(options.output_dir, "#{set.name}_orm#{ext}")
          write_cooked_texture(out_path, orm_img, options)
          orm_out = out_path
          outputs << out_path
        end

        if normal_img = build_normal(set, options)
          out_path = File.join(options.output_dir, "#{set.name}_normal#{ext}")
          write_cooked_texture(out_path, normal_img, options, normal_map: true)
          normal_out = out_path
          outputs << out_path
        end

        if emissive_path = set[Slot::Emissive]
          img = Luster.read(emissive_path, color_space: ColorSpace::SRGB)
          processed = Transforms::Resize.call(img, max_size: options.max_size, filter: options.filter)
          out_path = File.join(options.output_dir, "#{set.name}_emissive#{ext}")
          write_cooked_texture(out_path, processed, options)
          emissive_out = out_path
          outputs << out_path
        end

        if options.target.try(&.godot4?) && options.emit_material?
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

      private def self.pack_orm_from_set(set : Set, options : CookOptions, warnings : Array(String)) : Image
        ao = set[Slot::AO].try { |path| Luster.read(path, color_space: ColorSpace::Linear) }
        rough = set[Slot::Roughness].try { |path| Luster.read(path, color_space: ColorSpace::Linear) }
        gloss = rough ? nil : set[Slot::Glossiness].try { |path| Luster.read(path, color_space: ColorSpace::Linear) }
        if rough && set[Slot::Glossiness]
          warnings << "Set '#{set.name}' has both roughness and glossiness maps; using roughness"
        end
        metal = set[Slot::Metallic].try { |path| Luster.read(path, color_space: ColorSpace::Linear) }

        Transforms::Pack.orm(
          ao: ao,
          roughness: rough,
          glossiness: gloss,
          metallic: metal,
          max_size: options.max_size,
          strict: options.strict?,
          warnings: warnings,
          filter: options.filter
        )
      end

      private def self.build_normal(set : Set, options : CookOptions) : Image?
        if gl_path = set[Slot::NormalGL]
          img = Luster.read(gl_path, color_space: ColorSpace::Linear)
          Transforms::Normal.flip_y!(img) if options.normal_convention.dx?
          return Transforms::Resize.call(img, max_size: options.max_size, filter: options.filter, normal_map: true)
        end

        if dx_path = set[Slot::NormalDX]
          img = Luster.read(dx_path, color_space: ColorSpace::Linear)
          Transforms::Normal.flip_y!(img) unless options.normal_convention.gl?
          return Transforms::Resize.call(img, max_size: options.max_size, filter: options.filter, normal_map: true)
        end

        if height_path = set[Slot::Height]
          img = Luster.read(height_path, color_space: ColorSpace::Linear)
          norm = Transforms::Normal.from_height(img)
          return Transforms::Resize.call(norm, max_size: options.max_size, filter: options.filter, normal_map: true)
        end

        nil
      end

      private def self.write_cooked_texture(path : String, image : Image, options : CookOptions, normal_map : Bool = false) : Nil
        if options.format.gpu_container?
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
            supercompression: options.supercompression
          )
        else
          Luster.write(path, image, format: options.format, quality: options.quality, bit_depth: options.bit_depth)
        end
      end
    end
  end
end
