require "yaml"

module Luster
  module PBR
    # Declarative `luster.yml` / JSON pipeline configuration supporting both
    # explicit `sets:` manifests and glob-based `rules:` for batch cooking and checking.
    class Manifest
      include YAML::Serializable

      alias BuildCache = PBR::BuildCache

      class HeightToNormalConfig
        include YAML::Serializable

        getter? enabled : Bool? = nil
        getter filter : String? = nil
        getter strength : Float32? = nil
        getter? wrap : Bool? = nil

        def initialize
        end

        def validate!(context : String) : Nil
          if f = @filter
            Transforms::Normal::HeightFilter.parse(f)
          end
          if s = @strength
            if !s.finite? || s < 0.0_f32
              raise ValidationError.new("#{context}: height_to_normal.strength must be >= 0 (got #{s})")
            end
          end
        end
      end

      class SkyboxConfig
        include YAML::Serializable

        getter? enabled : Bool? = nil
        getter max_size : Int32? = nil
        getter exposure : Float32? = nil
        getter tonemap : String? = nil
        getter format : String? = nil
        getter layout : String? = nil
        getter face_size : Int32? = nil

        def initialize
        end

        def validate!(context : String) : Nil
          if ms = @max_size
            raise ValidationError.new("#{context}: skybox.max_size must be positive (got #{ms})") if ms <= 0
          end
          if fs = @face_size
            raise ValidationError.new("#{context}: skybox.face_size must be positive (got #{fs})") if fs <= 0
          end
          if exp = @exposure
            raise ValidationError.new("#{context}: skybox.exposure must be finite (got #{exp})") unless exp.finite?
          end
          if tm = @tonemap
            Transforms::Sky::ToneMap.parse(tm)
          end
          if fmt = @format
            Format.parse(fmt)
          end
          if ly = @layout
            SkyLayout.parse(ly)
          end
        end
      end

      module OptionFields
        getter max_size : Int32?
        getter color_max_size : Int32?
        getter normal_max_size : Int32?
        getter orm_max_size : Int32?
        getter emissive_max_size : Int32?
        getter data_max_size : Int32?
        getter sky_max_size : Int32?
        getter sky_exposure : Float32?
        getter sky_tonemap : String?
        getter sky_format : String?
        getter sky_layout : String?
        getter sky_face_size : Int32?
        getter skybox : (Bool | SkyboxConfig)?
        getter format : String?
        getter quality : Int32?
        getter filter : String?
        getter normal_convention : String?
        getter? bleed : Bool?
        getter bleed_radius : Int32?
        getter? emit_material : Bool?
        getter? strict : Bool?
        getter? mips : Bool?
        getter pixel_format : String?
        getter supercompression : String?
        getter ktx2_mode : String?
        getter? ktx2_rdo : Bool?
        getter bit_depth : Int32?
        getter? lossless : Bool?
        getter png_compression : String?
        getter? include_unmatched : Bool?
        getter height_to_normal : (Bool | HeightToNormalConfig)?
        getter height_filter : String?
        getter height_strength : Float32?
        getter? height_wrap : Bool?
        getter? toksvig : Bool?
        getter toksvig_strength : Float32?

        def resolved_height_to_normal : Bool?
          case h = height_to_normal
          when Bool
            h
          when HeightToNormalConfig
            h.enabled?.nil? ? true : h.enabled?
          end
        end

        def resolved_height_filter : String?
          height_filter || height_to_normal.as?(HeightToNormalConfig).try(&.filter)
        end

        def resolved_height_strength : Float32?
          height_strength || height_to_normal.as?(HeightToNormalConfig).try(&.strength)
        end

        def resolved_height_wrap : Bool?
          val = height_wrap?
          val.nil? ? height_to_normal.as?(HeightToNormalConfig).try(&.wrap?) : val
        end

        def resolved_skybox_enabled : Bool?
          case sb = skybox
          when Bool
            sb
          when SkyboxConfig
            sb.enabled?.nil? ? true : sb.enabled?
          end
        end

        def resolved_sky_max_size : Int32?
          sky_max_size || skybox.as?(SkyboxConfig).try(&.max_size)
        end

        def resolved_sky_exposure : Float32?
          sky_exposure || skybox.as?(SkyboxConfig).try(&.exposure)
        end

        def resolved_sky_tonemap : String?
          sky_tonemap || skybox.as?(SkyboxConfig).try(&.tonemap)
        end

        def resolved_sky_format : String?
          sky_format || skybox.as?(SkyboxConfig).try(&.format)
        end

        def resolved_sky_layout : String?
          sky_layout || skybox.as?(SkyboxConfig).try(&.layout)
        end

        def resolved_sky_face_size : Int32?
          sky_face_size || skybox.as?(SkyboxConfig).try(&.face_size)
        end

        def validate_options!(context : String) : Nil
          {
            {"max_size", max_size},
            {"color_max_size", color_max_size},
            {"normal_max_size", normal_max_size},
            {"orm_max_size", orm_max_size},
            {"emissive_max_size", emissive_max_size},
            {"data_max_size", data_max_size},
            {"sky_max_size", sky_max_size},
            {"sky_face_size", sky_face_size},
          }.each do |label, val|
            if px = val
              raise ValidationError.new("#{context}: #{label} must be positive (got #{px})") if px <= 0
            end
          end
          if exp = sky_exposure
            raise ValidationError.new("#{context}: sky_exposure must be finite (got #{exp})") unless exp.finite?
          end
          if stm = sky_tonemap
            Transforms::Sky::ToneMap.parse(stm)
          end
          if sfmt = sky_format
            Format.parse(sfmt)
          end
          if sly = sky_layout
            SkyLayout.parse(sly)
          end
          if sb = skybox.as?(SkyboxConfig)
            sb.validate!(context)
          end
          if fmt = format
            Format.parse(fmt)
          end
          if q = quality
            raise ValidationError.new("#{context}: quality must be in 1..100 (got #{q})") if q < 1 || q > 100
          end
          if flt = filter
            Transforms::Resize::Filter.parse(flt)
          end
          if norm = normal_convention
            NormalConvention.parse(norm)
          end
          if br = bleed_radius
            raise ValidationError.new("#{context}: bleed_radius must be >= 0 (got #{br})") if br < 0
          end
          if pf = pixel_format
            GPUPixelFormat.parse(pf)
          end
          if sc = supercompression
            Codec::KTX2::Supercompression.parse(sc)
          end
          if km = ktx2_mode
            Ktx2Mode.parse(km)
          end
          if bd = bit_depth
            raise ValidationError.new("#{context}: bit_depth must be 8 or 16 (got #{bd})") unless bd == 8 || bd == 16
          end
          if pc = png_compression
            PngCompression.parse(pc)
          end
          if h2n = height_to_normal.as?(HeightToNormalConfig)
            h2n.validate!(context)
          end
          if hf = height_filter
            Transforms::Normal::HeightFilter.parse(hf)
          end
          if hs = height_strength
            if !hs.finite? || hs < 0.0_f32
              raise ValidationError.new("#{context}: height_strength must be >= 0 (got #{hs})")
            end
          end
          if tvs = toksvig_strength
            if !tvs.finite? || tvs < 0.0_f32
              raise ValidationError.new("#{context}: toksvig_strength must be >= 0 (got #{tvs})")
            end
          end
        end
      end

      class Defaults
        include YAML::Serializable
        include OptionFields

        def initialize
        end
      end

      class SetEntry
        include YAML::Serializable
        include OptionFields

        getter name : String
        getter source : String
        getter output : String

        def initialize(@name : String, @source : String, @output : String)
        end
      end

      class SkyboxEntry
        include YAML::Serializable
        include OptionFields

        getter name : String
        getter source : String
        getter output : String
        getter exposure : Float32? = nil
        getter tonemap : String? = nil
        getter layout : String? = nil
        getter face_size : Int32? = nil

        def initialize(@name : String, @source : String, @output : String)
        end

        def validate_skybox!(context : String) : Nil
          validate_options!(context)
          if exp = @exposure
            raise ValidationError.new("#{context}: exposure must be finite (got #{exp})") unless exp.finite?
          end
          if tm = @tonemap
            Transforms::Sky::ToneMap.parse(tm)
          end
          if ly = @layout
            SkyLayout.parse(ly)
          end
          if fs = @face_size
            raise ValidationError.new("#{context}: face_size must be positive (got #{fs})") if fs <= 0
          end
        end
      end

      class RuleEntry
        include YAML::Serializable
        include OptionFields

        getter match : String
        getter exclude : Array(String)? = nil

        def initialize(@match : String)
        end
      end

      class CheckSection
        include YAML::Serializable

        getter max_size : Int32?
        getter color_max_size : Int32?
        getter normal_max_size : Int32?
        getter orm_max_size : Int32?
        getter emissive_max_size : Int32?
        getter data_max_size : Int32?
        getter sky_max_size : Int32?
        getter? pot : Bool?
        getter max_vram : String?
        getter vram_format : String?
        getter? strict : Bool?
        getter? check_normal_maps : Bool?
        getter? check_pbr_channels : Bool?
        getter min_channel_std : Float64?
        getter? forbid_unused_alpha : Bool?
        getter? include_unmatched : Bool?

        def initialize
        end

        def validate! : Nil
          {
            {"max_size", @max_size},
            {"color_max_size", @color_max_size},
            {"normal_max_size", @normal_max_size},
            {"orm_max_size", @orm_max_size},
            {"emissive_max_size", @emissive_max_size},
            {"data_max_size", @data_max_size},
            {"sky_max_size", @sky_max_size},
          }.each do |label, val|
            if px = val
              raise ValidationError.new("manifest check: #{label} must be positive (got #{px})") if px <= 0
            end
          end
          if vf = @vram_format
            VramFormat.parse(vf)
          end
          if std = @min_channel_std
            raise ValidationError.new("manifest check: min_channel_std must be >= 0 (got #{std})") if std < 0.0
          end
        end
      end

      private struct MergedOptionValues
        property max_size : Int32? = nil
        property color_max_size : Int32? = nil
        property normal_max_size : Int32? = nil
        property orm_max_size : Int32? = nil
        property emissive_max_size : Int32? = nil
        property data_max_size : Int32? = nil
        property sky_max_size : Int32? = nil
        property sky_exposure : Float32? = nil
        property sky_tonemap : String? = nil
        property sky_format : String? = nil
        property sky_layout : String? = nil
        property sky_face_size : Int32? = nil
        property skybox_enabled : Bool? = nil
        property format : String? = nil
        property quality : Int32? = nil
        property filter : String? = nil
        property normal_convention : String? = nil
        property bleed : Bool? = nil
        property bleed_radius : Int32? = nil
        property emit_material : Bool? = nil
        property strict : Bool? = nil
        property mips : Bool? = nil
        property pixel_format : String? = nil
        property supercompression : String? = nil
        property ktx2_mode : String? = nil
        property ktx2_rdo : Bool? = nil
        property bit_depth : Int32? = nil
        property lossless : Bool? = nil
        property png_compression : String? = nil
        property include_unmatched : Bool? = nil
        property height_to_normal : Bool? = nil
        property height_filter : String? = nil
        property height_strength : Float32? = nil
        property height_wrap : Bool? = nil
        property toksvig : Bool? = nil
        property toksvig_strength : Float32? = nil

        def apply!(src : OptionFields) : Nil
          @max_size = src.max_size unless src.max_size.nil?
          @color_max_size = src.color_max_size unless src.color_max_size.nil?
          @normal_max_size = src.normal_max_size unless src.normal_max_size.nil?
          @orm_max_size = src.orm_max_size unless src.orm_max_size.nil?
          @emissive_max_size = src.emissive_max_size unless src.emissive_max_size.nil?
          @data_max_size = src.data_max_size unless src.data_max_size.nil?
          @format = src.format unless src.format.nil?
          @quality = src.quality unless src.quality.nil?
          @filter = src.filter unless src.filter.nil?
          @normal_convention = src.normal_convention unless src.normal_convention.nil?
          @bleed = src.bleed? unless src.bleed?.nil?
          @bleed_radius = src.bleed_radius unless src.bleed_radius.nil?
          @emit_material = src.emit_material? unless src.emit_material?.nil?
          @strict = src.strict? unless src.strict?.nil?
          @mips = src.mips? unless src.mips?.nil?
          @pixel_format = src.pixel_format unless src.pixel_format.nil?
          @supercompression = src.supercompression unless src.supercompression.nil?
          @ktx2_mode = src.ktx2_mode unless src.ktx2_mode.nil?
          @ktx2_rdo = src.ktx2_rdo? unless src.ktx2_rdo?.nil?
          @bit_depth = src.bit_depth unless src.bit_depth.nil?
          @lossless = src.lossless? unless src.lossless?.nil?
          @png_compression = src.png_compression unless src.png_compression.nil?
          @include_unmatched = src.include_unmatched? unless src.include_unmatched?.nil?
          h2n = src.resolved_height_to_normal
          @height_to_normal = h2n unless h2n.nil?
          hf = src.resolved_height_filter
          @height_filter = hf unless hf.nil?
          hs = src.resolved_height_strength
          @height_strength = hs unless hs.nil?
          hw = src.resolved_height_wrap
          @height_wrap = hw unless hw.nil?
          @toksvig = src.toksvig? unless src.toksvig?.nil?
          @toksvig_strength = src.toksvig_strength unless src.toksvig_strength.nil?
          sbe = src.resolved_skybox_enabled
          @skybox_enabled = sbe unless sbe.nil?
          sms = src.resolved_sky_max_size
          @sky_max_size = sms unless sms.nil?
          sexp = src.resolved_sky_exposure
          @sky_exposure = sexp unless sexp.nil?
          stm = src.resolved_sky_tonemap
          @sky_tonemap = stm unless stm.nil?
          sfmt = src.resolved_sky_format
          @sky_format = sfmt unless sfmt.nil?
          sly = src.resolved_sky_layout
          @sky_layout = sly unless sly.nil?
          sfs = src.resolved_sky_face_size
          @sky_face_size = sfs unless sfs.nil?
        end

        def overlay_on(base : CookOptions) : {CookOptions, Format?}
          explicit_fmt = @format.try { |fmt_str| Format.parse(fmt_str) }
          opts = base
          opts.max_size = @max_size unless @max_size.nil?
          opts.color_max_size = @color_max_size unless @color_max_size.nil?
          opts.normal_max_size = @normal_max_size unless @normal_max_size.nil?
          opts.orm_max_size = @orm_max_size unless @orm_max_size.nil?
          opts.emissive_max_size = @emissive_max_size unless @emissive_max_size.nil?
          opts.data_max_size = @data_max_size unless @data_max_size.nil?
          opts.sky_max_size = @sky_max_size unless @sky_max_size.nil?
          opts.sky_exposure = @sky_exposure unless @sky_exposure.nil?
          if stm = @sky_tonemap
            opts.sky_tonemap = Transforms::Sky::ToneMap.parse(stm)
          end
          if sfmt = @sky_format
            opts.sky_format = Format.parse(sfmt)
          end
          if sly = @sky_layout
            opts.sky_layout = SkyLayout.parse(sly)
          end
          opts.sky_face_size = @sky_face_size unless @sky_face_size.nil?
          if fmt = explicit_fmt
            opts.format = fmt
          end
          if q = @quality
            opts.quality = q
          end
          if flt_str = @filter
            opts.filter = Transforms::Resize::Filter.parse(flt_str)
          end
          if norm_str = @normal_convention
            opts.normal_convention = NormalConvention.parse(norm_str)
          end
          unless @bleed.nil?
            opts.bleed = @bleed == true
          end
          if br = @bleed_radius
            opts.bleed_radius = br
          end
          unless @emit_material.nil?
            opts.emit_material = @emit_material == true
          end
          unless @strict.nil?
            opts.strict = @strict == true
          end
          unless @mips.nil?
            opts.mips = @mips == true
          end
          if pf_str = @pixel_format
            opts.pixel_format = GPUPixelFormat.parse(pf_str)
          end
          if sc_str = @supercompression
            opts.supercompression = Codec::KTX2::Supercompression.parse(sc_str)
          end
          if km_str = @ktx2_mode
            opts.ktx2_mode = Ktx2Mode.parse(km_str)
          end
          unless @ktx2_rdo.nil?
            opts.ktx2_rdo = @ktx2_rdo == true
          end
          if bd = @bit_depth
            opts.bit_depth = bd
          end
          unless @lossless.nil?
            opts.lossless = @lossless
          end
          if pc_str = @png_compression
            opts.png_compression = PngCompression.parse(pc_str)
          end
          unless @include_unmatched.nil?
            opts.include_unmatched = @include_unmatched == true
          end
          unless @height_to_normal.nil?
            opts.height_to_normal = @height_to_normal == true
          end
          if hf_str = @height_filter
            opts.height_filter = Transforms::Normal::HeightFilter.parse(hf_str)
          end
          if hs = @height_strength
            opts.height_strength = hs
          end
          unless @height_wrap.nil?
            opts.height_wrap = @height_wrap == true
          end
          unless @toksvig.nil?
            opts.toksvig = @toksvig == true
          end
          if tvs = @toksvig_strength
            opts.toksvig_strength = tvs
          end
          {opts, explicit_fmt}
        end
      end

      # Per-folder `.luster.yml` / `luster.yml` override file discovered during directory cooking.
      class LocalConfig
        include YAML::Serializable
        include OptionFields

        getter version : Int32? = nil
        getter exclude : Array(String)? = nil
        getter defaults : Defaults? = nil
        getter rules : Array(RuleEntry)? = nil

        def initialize
        end

        def self.load(path : String) : LocalConfig
          raise Error.new("Local config '#{path}' not found") unless File.file?(path)
          raw = begin
            File.read(path)
          rescue ex : File::Error
            raise Error.new("Cannot read local config '#{path}': #{ex.message}")
          end
          cfg = from_yaml(raw)
          cfg.validate!(path)
          cfg
        rescue ex : YAML::ParseException
          raise ValidationError.new("Invalid local config YAML/JSON in '#{path}': #{ex.message}")
        end

        def validate!(path : String) : Nil
          if v = @version
            raise ValidationError.new("Unsupported config version #{v} in '#{path}' (expected 1)") unless v == 1
          end
          validate_options!("local config '#{path}'")
          @defaults.try(&.validate_options!("local config '#{path}' defaults"))
          @rules.try &.each_with_index do |rule, idx|
            rule.validate_options!("local config '#{path}' rule ##{idx + 1} ('#{rule.match}')")
          end
        end

        def excluded?(path : String) : Bool
          if ex_list = @exclude
            return ex_list.any? { |pat| Glob.match?(pat, path) }
          end
          false
        end

        def apply_to(base : CookOptions, path : String) : {CookOptions, Format?}
          merged = merge_for(path)
          merged.overlay_on(base)
        end

        def skybox_enabled_for?(path : String) : Bool
          merge_for(path).skybox_enabled == true
        end

        private def merge_for(path : String) : MergedOptionValues
          merged = MergedOptionValues.new
          if defs = @defaults
            merged.apply!(defs)
          end
          merged.apply!(self)
          if rule_list = @rules
            rule_list.each do |rule|
              next unless Glob.match?(rule.match, path)
              if rule_ex = rule.exclude
                next if rule_ex.any? { |pat| Glob.match?(pat, path) }
              end
              merged.apply!(rule)
            end
          end
          merged
        end
      end

      getter version : Int32 = 1
      getter target : String?
      getter res_root : String?
      getter max_pixels : Int64? = nil
      getter max_decoded_mb : Int32? = nil
      getter? include_unmatched : Bool? = nil
      getter exclude : Array(String)? = nil
      getter defaults : Defaults?
      getter rules : Array(RuleEntry)? = nil
      getter sets : Array(SetEntry) = [] of SetEntry
      getter skyboxes : Array(SkyboxEntry) = [] of SkyboxEntry
      getter check : CheckSection? = nil

      def self.load(path : String) : Manifest
        raise Error.new("Manifest '#{path}' not found") unless File.file?(path)
        raw = begin
          File.read(path)
        rescue ex : File::Error
          raise Error.new("Cannot read manifest '#{path}': #{ex.message}")
        end
        manifest = from_yaml(raw)
        manifest.validate!
        manifest
      rescue ex : YAML::ParseException
        raise ValidationError.new("Invalid manifest YAML/JSON in '#{path}': #{ex.message}")
      end

      def validate! : Nil
        raise ValidationError.new("Unsupported manifest version #{@version} (expected 1)") unless @version == 1
        if px = @max_pixels
          raise ValidationError.new("manifest max_pixels must be positive (got #{px})") if px <= 0_i64
        end
        if mb = @max_decoded_mb
          raise ValidationError.new("manifest max_decoded_mb must be positive (got #{mb})") if mb <= 0
        end
        if t = @target
          Target.parse(t)
        end
        @defaults.try(&.validate_options!("manifest defaults"))
        @rules.try &.each_with_index do |rule, idx|
          rule.validate_options!("manifest rule ##{idx + 1} ('#{rule.match}')")
        end
        @sets.each do |entry|
          entry.validate_options!("manifest set '#{entry.name}'")
        end
        @skyboxes.each do |entry|
          entry.validate_skybox!("manifest skybox '#{entry.name}'")
        end
        @check.try(&.validate!)
      end

      def excluded?(path : String) : Bool
        if ex_list = @exclude
          return ex_list.any? { |pat| Glob.match?(pat, path) }
        end
        false
      end

      def effective_include_unmatched?(override : Bool? = nil) : Bool
        coalesce_bool(override, @include_unmatched, @defaults.try(&.include_unmatched?), default: false)
      end

      # Resolves `CookOptions` and optional explicit `Format?` for `path` by merging
      # `defaults` -> matching `rules` -> CLI `overrides`.
      def resolve_options_for(
        path : String,
        overrides : CookOverrides,
        output_dir : String,
        force : Bool = false,
        jobs : Int32 = 4,
      ) : {CookOptions, Format?}
        merged = MergedOptionValues.new
        merged.include_unmatched = @include_unmatched unless @include_unmatched.nil?
        if defs = @defaults
          merged.apply!(defs)
        end
        if rule_list = @rules
          rule_list.each do |rule|
            next unless Glob.match?(rule.match, path)
            if rule_ex = rule.exclude
              next if rule_ex.any? { |pat| Glob.match?(pat, path) }
            end
            merged.apply!(rule)
          end
        end

        explicit_fmt = overrides.format || merged.format.try { |fmt_str| Format.parse(fmt_str) }
        filter = overrides.filter || merged.filter.try { |flt_str| Transforms::Resize::Filter.parse(flt_str) } || Transforms::Resize::Filter::Lanczos
        norm = overrides.normal_convention || merged.normal_convention.try { |norm_str| NormalConvention.parse(norm_str) } || NormalConvention::Auto
        pf = overrides.pixel_format || merged.pixel_format.try { |pf_str| GPUPixelFormat.parse(pf_str) }
        sc = overrides.supercompression || merged.supercompression.try { |sc_str| Codec::KTX2::Supercompression.parse(sc_str) } || Codec::KTX2::Supercompression::None
        km = overrides.ktx2_mode || merged.ktx2_mode.try { |km_str| Ktx2Mode.parse(km_str) }
        pc = overrides.png_compression || merged.png_compression.try { |pc_str| PngCompression.parse(pc_str) } || PngCompression::Default
        hf = overrides.height_filter || merged.height_filter.try { |hf_str| Transforms::Normal::HeightFilter.parse(hf_str) } || Transforms::Normal::HeightFilter::Sobel
        stm = overrides.sky_tonemap || merged.sky_tonemap.try { |tm_str| Transforms::Sky::ToneMap.parse(tm_str) } || Transforms::Sky::ToneMap::None
        sfmt = overrides.sky_format || merged.sky_format.try { |fmt_str| Format.parse(fmt_str) }
        sly = overrides.sky_layout || merged.sky_layout.try { |ly_str| SkyLayout.parse(ly_str) }
        effective_target = overrides.target || @target.try { |target_str| Target.parse(target_str) }

        opts = CookOptions.new(
          output_dir: output_dir,
          target: effective_target,
          res_root: overrides.res_root || @res_root,
          max_size: overrides.max_size || merged.max_size,
          color_max_size: overrides.color_max_size || merged.color_max_size,
          normal_max_size: overrides.normal_max_size || merged.normal_max_size,
          orm_max_size: overrides.orm_max_size || merged.orm_max_size,
          emissive_max_size: overrides.emissive_max_size || merged.emissive_max_size,
          data_max_size: overrides.data_max_size || merged.data_max_size,
          sky_max_size: overrides.sky_max_size || merged.sky_max_size,
          sky_exposure: overrides.sky_exposure || merged.sky_exposure,
          sky_tonemap: stm,
          sky_format: sfmt,
          sky_layout: sly,
          sky_face_size: overrides.sky_face_size || merged.sky_face_size,
          format: explicit_fmt || Format::PNG,
          quality: overrides.quality || merged.quality || 90,
          filter: filter,
          normal_convention: norm,
          bleed: coalesce_bool(overrides.bleed, merged.bleed, default: false),
          bleed_radius: overrides.bleed_radius || merged.bleed_radius || 8,
          emit_material: coalesce_bool(overrides.emit_material, merged.emit_material, default: true),
          strict: coalesce_bool(overrides.strict, merged.strict, default: false),
          force: force,
          jobs: jobs,
          mips: coalesce_bool(overrides.mips, merged.mips, default: false),
          pixel_format: pf,
          supercompression: sc,
          ktx2_mode: km,
          ktx2_rdo: coalesce_bool(overrides.ktx2_rdo, merged.ktx2_rdo, default: true),
          bit_depth: overrides.bit_depth || merged.bit_depth || 8,
          lossless: coalesce_optional_bool(overrides.lossless, merged.lossless),
          png_compression: pc,
          include_unmatched: coalesce_bool(overrides.include_unmatched, merged.include_unmatched, default: false),
          height_to_normal: coalesce_bool(overrides.height_to_normal, merged.height_to_normal, default: true),
          height_filter: hf,
          height_strength: overrides.height_strength || merged.height_strength || 1.0_f32,
          height_wrap: coalesce_bool(overrides.height_wrap, merged.height_wrap, default: false),
          toksvig: coalesce_bool(overrides.toksvig, merged.toksvig, default: false),
          toksvig_strength: overrides.toksvig_strength || merged.toksvig_strength || 1.0_f32
        )
        {opts, explicit_fmt}
      end

      def skybox_enabled_for?(path : String) : Bool
        enabled = false
        if defs = @defaults
          sbe = defs.resolved_skybox_enabled
          enabled = sbe unless sbe.nil?
        end
        if rule_list = @rules
          rule_list.each do |rule|
            next unless Glob.match?(rule.match, path)
            if rule_ex = rule.exclude
              next if rule_ex.any? { |pat| Glob.match?(pat, path) }
            end
            sbe = rule.resolved_skybox_enabled
            enabled = sbe unless sbe.nil?
          end
        end
        enabled
      end

      # Applies manifest `check:` / `defaults:` / `target:` settings to `Checker::Config`
      # while preserving any fields explicitly specified on the CLI (`cli_set`).
      def apply_check_defaults(base : Checker::Config, cli_set : ::Set(String)) : Checker::Config
        cfg = base
        chk = @check
        defs = @defaults

        unless cli_set.includes?("max_size")
          cfg.max_size = chk.try(&.max_size) || defs.try(&.max_size)
        end
        unless cli_set.includes?("color_max_size")
          cfg.color_max_size = chk.try(&.color_max_size) || defs.try(&.color_max_size)
        end
        unless cli_set.includes?("normal_max_size")
          cfg.normal_max_size = chk.try(&.normal_max_size) || defs.try(&.normal_max_size)
        end
        unless cli_set.includes?("orm_max_size")
          cfg.orm_max_size = chk.try(&.orm_max_size) || defs.try(&.orm_max_size)
        end
        unless cli_set.includes?("emissive_max_size")
          cfg.emissive_max_size = chk.try(&.emissive_max_size) || defs.try(&.emissive_max_size)
        end
        unless cli_set.includes?("data_max_size")
          cfg.data_max_size = chk.try(&.data_max_size) || defs.try(&.data_max_size)
        end
        unless cli_set.includes?("sky_max_size")
          cfg.sky_max_size = chk.try(&.sky_max_size) || defs.try(&.resolved_sky_max_size)
        end
        unless cli_set.includes?("pot")
          if pot = chk.try(&.pot?)
            cfg.require_pot = pot
          end
        end
        unless cli_set.includes?("max_vram")
          if mv = chk.try(&.max_vram)
            cfg.max_vram_bytes = Checker.parse_vram_budget(mv)
          end
        end
        unless cli_set.includes?("vram_format")
          if vf = chk.try(&.vram_format)
            cfg.vram_format = VramFormat.parse(vf)
          end
        end
        unless cli_set.includes?("target")
          if t = @target
            cfg.target = Target.parse(t)
          end
        end
        unless cli_set.includes?("strict")
          strict_val = coalesce_optional_bool(chk.try(&.strict?), defs.try(&.strict?))
          cfg.strict = strict_val unless strict_val.nil?
        end
        unless cli_set.includes?("check_normal_maps")
          if cnm = chk.try(&.check_normal_maps?)
            cfg.check_normal_maps = cnm
          end
        end
        unless cli_set.includes?("check_pbr_channels")
          if cpc = chk.try(&.check_pbr_channels?)
            cfg.check_pbr_channels = cpc
          end
        end
        unless cli_set.includes?("min_channel_std")
          if std = chk.try(&.min_channel_std)
            cfg.min_channel_std = std
          end
        end
        unless cli_set.includes?("forbid_unused_alpha")
          if fua = chk.try(&.forbid_unused_alpha?)
            cfg.forbid_unused_alpha = fua
          end
        end
        unless cli_set.includes?("include_unmatched")
          iu_val = coalesce_optional_bool(chk.try(&.include_unmatched?), @include_unmatched, defs.try(&.include_unmatched?))
          cfg.include_unmatched = iu_val unless iu_val.nil?
        end

        cfg.manifest = self
        cfg
      end

      # Resolves per-path check dimension caps by overlaying matching `rules:` entries
      # on top of `base` (unless overridden by `cli_set`).
      def resolve_check_caps(path : String, base : Checker::Config) : Checker::Config
        rule_list = @rules
        return base if rule_list.nil? || rule_list.empty?

        cfg = base
        cli_set = base.cli_set
        rule_list.each do |rule|
          next unless Glob.match?(rule.match, path)
          if rule_ex = rule.exclude
            next if rule_ex.any? { |pat| Glob.match?(pat, path) }
          end
          cfg.max_size = rule.max_size if !rule.max_size.nil? && !cli_set.includes?("max_size")
          cfg.color_max_size = rule.color_max_size if !rule.color_max_size.nil? && !cli_set.includes?("color_max_size")
          cfg.normal_max_size = rule.normal_max_size if !rule.normal_max_size.nil? && !cli_set.includes?("normal_max_size")
          cfg.orm_max_size = rule.orm_max_size if !rule.orm_max_size.nil? && !cli_set.includes?("orm_max_size")
          cfg.emissive_max_size = rule.emissive_max_size if !rule.emissive_max_size.nil? && !cli_set.includes?("emissive_max_size")
          cfg.data_max_size = rule.data_max_size if !rule.data_max_size.nil? && !cli_set.includes?("data_max_size")
          rule_sky_cap = rule.resolved_sky_max_size
          cfg.sky_max_size = rule_sky_cap if !rule_sky_cap.nil? && !cli_set.includes?("sky_max_size")
        end
        cfg
      end

      # Executes all manifest sets (skipping unchanged sets via `.luster-cache.json` unless `force` is true).
      def execute(
        manifest_path : String,
        overrides : CookOverrides,
        force : Bool = false,
        jobs : Int32 = 4,
      ) : Array(CookResult)
        base_dir = File.dirname(File.expand_path(manifest_path))
        cache_path = File.join(base_dir, ".luster-cache.json")
        cache = BuildCache.load(cache_path)

        effective_target = overrides.target || @target.try { |target_str| Target.parse(target_str) }
        effective_res_root = if rr = (overrides.res_root || @res_root)
                               File.expand_path(rr, base_dir)
                             end

        pending_warnings = Hash(Int32, Array(String)).new
        tasks = @sets.map_with_index do |entry, idx|
          src_dir = File.expand_path(entry.source, base_dir)
          out_dir = File.expand_path(entry.output, base_dir)
          opts = build_options(
            entry: entry,
            out_dir: out_dir,
            target: effective_target,
            res_root: effective_res_root,
            overrides: overrides,
            force: force,
            jobs: jobs,
            match_path: entry.source,
            src_dir: src_dir
          )
          discovered = Detector.discover_sets(src_dir, include_unmatched: opts.include_unmatched?)
          raise Error.new("No PBR textures found for set '#{entry.name}' in '#{src_dir}'") if discovered.empty?

          if discovered.size > 1
            names = discovered.map(&.name).join(", ")
            msg = "Set '#{entry.name}' source '#{src_dir}' contains multiple discovered sets (#{names}); merging slots"
            raise ValidationError.new(msg) if opts.strict?
            pending_warnings[idx] = [msg]
          end

          # Merge all discovered slots under the manifest entry's canonical name.
          merged_slots = {} of Slot => String
          discovered.each do |sub|
            sub.slots.each do |slot, path|
              merged_slots[slot] ||= path
            end
          end
          target_set = Set.new(name: entry.name, slots: merged_slots)
          {target_set, opts}
        end

        @skyboxes.each do |entry|
          src_path = File.expand_path(entry.source, base_dir)
          out_dir = File.expand_path(entry.output, base_dir)
          opts = build_skybox_options(
            entry: entry,
            out_dir: out_dir,
            target: effective_target,
            res_root: effective_res_root,
            overrides: overrides,
            force: force,
            jobs: jobs,
            match_path: entry.source,
            src_path: src_path
          )

          if File.file?(src_path)
            if File.extname(src_path).downcase == ".exr"
              raise FormatError.new("OpenEXR (.exr) skybox '#{src_path}' is not supported by pure-Crystal luster; convert to Radiance .hdr")
            end
            tasks << {Set.new(name: entry.name, slots: {Slot::Skybox => src_path}, preserve_filename: true), opts}
          elsif Dir.exists?(src_path)
            discovered = Detector.discover_sets(src_path, include_unmatched: true)
            sky_items = discovered.select(&.slots.has_key?(Slot::Skybox))
            if sky_items.empty? && discovered.size == 1 && discovered[0].slots.size == 1
              only_path = discovered[0].slots.values.first
              sky_items = [Set.new(name: entry.name, slots: {Slot::Skybox => only_path}, preserve_filename: true)]
            end
            if sky_items.empty?
              raise Error.new("No skybox textures found for skybox '#{entry.name}' in '#{src_path}'")
            end
            sky_items.each do |sub|
              item_name = sky_items.size == 1 ? entry.name : "#{entry.name}_#{sub.name}"
              sky_path = sub[Slot::Skybox] || sub.slots.values.first
              tasks << {Set.new(name: item_name, slots: {Slot::Skybox => sky_path}, preserve_filename: true), opts}
            end
          else
            raise Error.new("Skybox source '#{src_path}' not found for '#{entry.name}'")
          end
        end

        results = Runner.run_tasks(tasks, cache, force, jobs)
        pending_warnings.each do |idx, warns|
          res = results[idx]
          results[idx] = CookResult.new(res.name, res.outputs, warns + res.warnings, skipped: res.skipped?)
        end
        cache.save(cache_path)
        results
      end

      # Keyword-argument overload preserving backwards-compatible `Manifest#execute` calls.
      def execute(
        manifest_path : String,
        force : Bool = false,
        jobs : Int32 = 4,
        override_target : Target? = nil,
        override_res_root : String? = nil,
        override_max_size : Int32? = nil,
        override_color_max_size : Int32? = nil,
        override_normal_max_size : Int32? = nil,
        override_orm_max_size : Int32? = nil,
        override_emissive_max_size : Int32? = nil,
        override_data_max_size : Int32? = nil,
        override_format : Format? = nil,
        override_quality : Int32? = nil,
        override_filter : Transforms::Resize::Filter? = nil,
        override_normal_convention : NormalConvention? = nil,
        override_bleed : Bool? = nil,
        override_bleed_radius : Int32? = nil,
        override_emit_material : Bool? = nil,
        override_strict : Bool? = nil,
        override_mips : Bool? = nil,
        override_pixel_format : GPUPixelFormat? = nil,
        override_supercompression : Codec::KTX2::Supercompression? = nil,
        override_ktx2_mode : Ktx2Mode? = nil,
        override_bit_depth : Int32? = nil,
        override_lossless : Bool? = nil,
        override_include_unmatched : Bool? = nil,
      ) : Array(CookResult)
        overrides = CookOverrides.new(
          target: override_target,
          res_root: override_res_root,
          max_size: override_max_size,
          color_max_size: override_color_max_size,
          normal_max_size: override_normal_max_size,
          orm_max_size: override_orm_max_size,
          emissive_max_size: override_emissive_max_size,
          data_max_size: override_data_max_size,
          format: override_format,
          quality: override_quality,
          filter: override_filter,
          normal_convention: override_normal_convention,
          bleed: override_bleed,
          bleed_radius: override_bleed_radius,
          emit_material: override_emit_material,
          strict: override_strict,
          mips: override_mips,
          pixel_format: override_pixel_format,
          supercompression: override_supercompression,
          ktx2_mode: override_ktx2_mode,
          bit_depth: override_bit_depth,
          lossless: override_lossless,
          include_unmatched: override_include_unmatched
        )
        execute(manifest_path, overrides, force: force, jobs: jobs)
      end

      # Executes ad-hoc folder cooking concurrently across discovered PBR sets.
      def self.cook_directory(dir : String, options : CookOptions, recursive : Bool = false) : Array(CookResult)
        Runner.cook_directory(dir, options, recursive: recursive)
      end

      private def build_options(
        entry : SetEntry,
        out_dir : String,
        target : Target?,
        res_root : String?,
        overrides : CookOverrides,
        force : Bool,
        jobs : Int32,
        match_path : String? = nil,
        src_dir : String? = nil,
      ) : CookOptions
        merged = MergedOptionValues.new
        if d = @defaults
          merged.apply!(d)
        end
        if rule_list = @rules
          rule_list.each do |rule|
            matches = (match_path && Glob.match?(rule.match, match_path)) ||
                      (src_dir && Glob.match?(rule.match, src_dir))
            next unless matches
            if rule_ex = rule.exclude
              excluded = (match_path && rule_ex.any? { |pat| Glob.match?(pat, match_path) }) ||
                         (src_dir && rule_ex.any? { |pat| Glob.match?(pat, src_dir) })
              next if excluded
            end
            merged.apply!(rule)
          end
        end
        merged.apply!(entry)

        fmt_str = merged.format
        fmt = overrides.format || (fmt_str ? Format.parse(fmt_str) : Format::PNG)

        filter_str = merged.filter
        filter = overrides.filter || (filter_str ? Transforms::Resize::Filter.parse(filter_str) : Transforms::Resize::Filter::Lanczos)

        norm_str = merged.normal_convention
        norm = overrides.normal_convention || (norm_str ? NormalConvention.parse(norm_str) : NormalConvention::Auto)

        pf_str = merged.pixel_format
        pixel_format = overrides.pixel_format || (pf_str ? GPUPixelFormat.parse(pf_str) : nil)

        sc_str = merged.supercompression
        supercompression = overrides.supercompression || (sc_str ? Codec::KTX2::Supercompression.parse(sc_str) : Codec::KTX2::Supercompression::None)

        km_str = merged.ktx2_mode
        ktx2_mode = overrides.ktx2_mode || (km_str ? Ktx2Mode.parse(km_str) : nil)

        pc_str = merged.png_compression
        png_compression = overrides.png_compression || (pc_str ? PngCompression.parse(pc_str) : PngCompression::Default)

        hf_str = merged.height_filter
        height_filter = overrides.height_filter || (hf_str ? Transforms::Normal::HeightFilter.parse(hf_str) : Transforms::Normal::HeightFilter::Sobel)

        stm_str = merged.sky_tonemap
        sky_tonemap = overrides.sky_tonemap || (stm_str ? Transforms::Sky::ToneMap.parse(stm_str) : Transforms::Sky::ToneMap::None)
        sfmt_str = merged.sky_format
        sky_format = overrides.sky_format || (sfmt_str ? Format.parse(sfmt_str) : nil)
        sly_str = merged.sky_layout
        sky_layout = overrides.sky_layout || (sly_str ? SkyLayout.parse(sly_str) : nil)

        CookOptions.new(
          output_dir: out_dir,
          target: target,
          res_root: res_root,
          max_size: overrides.max_size || merged.max_size,
          color_max_size: overrides.color_max_size || merged.color_max_size,
          normal_max_size: overrides.normal_max_size || merged.normal_max_size,
          orm_max_size: overrides.orm_max_size || merged.orm_max_size,
          emissive_max_size: overrides.emissive_max_size || merged.emissive_max_size,
          data_max_size: overrides.data_max_size || merged.data_max_size,
          sky_max_size: overrides.sky_max_size || merged.sky_max_size,
          sky_exposure: overrides.sky_exposure || merged.sky_exposure,
          sky_tonemap: sky_tonemap,
          sky_format: sky_format,
          sky_layout: sky_layout,
          sky_face_size: overrides.sky_face_size || merged.sky_face_size,
          format: fmt,
          quality: overrides.quality || merged.quality || 90,
          filter: filter,
          normal_convention: norm,
          bleed: coalesce_bool(overrides.bleed, merged.bleed, default: false),
          bleed_radius: overrides.bleed_radius || merged.bleed_radius || 8,
          emit_material: coalesce_bool(overrides.emit_material, merged.emit_material, default: true),
          strict: coalesce_bool(overrides.strict, merged.strict, default: false),
          force: force,
          jobs: jobs,
          mips: coalesce_bool(overrides.mips, merged.mips, default: false),
          pixel_format: pixel_format,
          supercompression: supercompression,
          ktx2_mode: ktx2_mode,
          ktx2_rdo: coalesce_bool(overrides.ktx2_rdo, merged.ktx2_rdo, default: true),
          bit_depth: overrides.bit_depth || merged.bit_depth || 8,
          lossless: coalesce_optional_bool(overrides.lossless, merged.lossless),
          png_compression: png_compression,
          include_unmatched: coalesce_bool(overrides.include_unmatched, merged.include_unmatched, @include_unmatched, default: false),
          height_to_normal: coalesce_bool(overrides.height_to_normal, merged.height_to_normal, default: true),
          height_filter: height_filter,
          height_strength: overrides.height_strength || merged.height_strength || 1.0_f32,
          height_wrap: coalesce_bool(overrides.height_wrap, merged.height_wrap, default: false),
          toksvig: coalesce_bool(overrides.toksvig, merged.toksvig, default: false),
          toksvig_strength: overrides.toksvig_strength || merged.toksvig_strength || 1.0_f32
        )
      end

      private def build_skybox_options(
        entry : SkyboxEntry,
        out_dir : String,
        target : Target?,
        res_root : String?,
        overrides : CookOverrides,
        force : Bool,
        jobs : Int32,
        match_path : String? = nil,
        src_path : String? = nil,
      ) : CookOptions
        merged = MergedOptionValues.new
        if d = @defaults
          merged.apply!(d)
        end
        if rule_list = @rules
          rule_list.each do |rule|
            matches = (match_path && Glob.match?(rule.match, match_path)) ||
                      (src_path && Glob.match?(rule.match, src_path))
            next unless matches
            if rule_ex = rule.exclude
              excluded = (match_path && rule_ex.any? { |pat| Glob.match?(pat, match_path) }) ||
                         (src_path && rule_ex.any? { |pat| Glob.match?(pat, src_path) })
              next if excluded
            end
            merged.apply!(rule)
          end
        end
        merged.apply!(entry)

        fmt_str = merged.format
        fmt = overrides.format || (fmt_str ? Format.parse(fmt_str) : Format::HDR)

        filter_str = merged.filter
        filter = overrides.filter || (filter_str ? Transforms::Resize::Filter.parse(filter_str) : Transforms::Resize::Filter::Lanczos)

        pf_str = merged.pixel_format
        pixel_format = overrides.pixel_format || (pf_str ? GPUPixelFormat.parse(pf_str) : nil)

        sc_str = merged.supercompression
        supercompression = overrides.supercompression || (sc_str ? Codec::KTX2::Supercompression.parse(sc_str) : Codec::KTX2::Supercompression::None)

        km_str = merged.ktx2_mode
        ktx2_mode = overrides.ktx2_mode || (km_str ? Ktx2Mode.parse(km_str) : nil)

        pc_str = merged.png_compression
        png_compression = overrides.png_compression || (pc_str ? PngCompression.parse(pc_str) : PngCompression::Default)

        stm_str = entry.tonemap || merged.sky_tonemap
        sky_tonemap = overrides.sky_tonemap || (stm_str ? Transforms::Sky::ToneMap.parse(stm_str) : Transforms::Sky::ToneMap::None)

        sfmt_str = merged.sky_format || entry.format
        sky_format = overrides.sky_format || (sfmt_str ? Format.parse(sfmt_str) : nil)

        sly_str = entry.layout || merged.sky_layout
        sky_layout = overrides.sky_layout || (sly_str ? SkyLayout.parse(sly_str) : nil)

        CookOptions.new(
          output_dir: out_dir,
          target: target,
          res_root: res_root,
          max_size: overrides.max_size || merged.max_size,
          sky_max_size: overrides.sky_max_size || merged.sky_max_size,
          sky_exposure: overrides.sky_exposure || entry.exposure || merged.sky_exposure,
          sky_tonemap: sky_tonemap,
          sky_format: sky_format,
          sky_layout: sky_layout,
          sky_face_size: overrides.sky_face_size || entry.face_size || merged.sky_face_size,
          format: fmt,
          quality: overrides.quality || merged.quality || 90,
          filter: filter,
          emit_material: false,
          strict: coalesce_bool(overrides.strict, merged.strict, default: false),
          force: force,
          jobs: jobs,
          mips: coalesce_bool(overrides.mips, merged.mips, default: false),
          pixel_format: pixel_format,
          supercompression: supercompression,
          ktx2_mode: ktx2_mode,
          ktx2_rdo: coalesce_bool(overrides.ktx2_rdo, merged.ktx2_rdo, default: true),
          bit_depth: overrides.bit_depth || merged.bit_depth || 8,
          lossless: coalesce_optional_bool(overrides.lossless, merged.lossless),
          png_compression: png_compression
        )
      end

      private def coalesce_bool(*values : Bool?, default : Bool) : Bool
        values.each do |val|
          return val unless val.nil?
        end
        default
      end

      private def coalesce_optional_bool(*values : Bool?) : Bool?
        values.each do |val|
          return val unless val.nil?
        end
        nil
      end
    end
  end
end
