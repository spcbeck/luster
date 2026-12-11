require "yaml"

module Luster
  module PBR
    # Declarative `luster.yml` / JSON pipeline configuration supporting both
    # explicit `sets:` manifests and glob-based `rules:` for batch cooking and checking.
    class Manifest
      include YAML::Serializable

      alias BuildCache = PBR::BuildCache

      module OptionFields
        getter max_size : Int32?
        getter color_max_size : Int32?
        getter normal_max_size : Int32?
        getter orm_max_size : Int32?
        getter emissive_max_size : Int32?
        getter data_max_size : Int32?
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

        def validate_options!(context : String) : Nil
          {
            {"max_size", max_size},
            {"color_max_size", color_max_size},
            {"normal_max_size", normal_max_size},
            {"orm_max_size", orm_max_size},
            {"emissive_max_size", emissive_max_size},
            {"data_max_size", data_max_size},
          }.each do |label, val|
            if px = val
              raise ValidationError.new("#{context}: #{label} must be positive (got #{px})") if px <= 0
            end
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
        end
      end

      getter version : Int32 = 1
      getter target : String?
      getter res_root : String?
      getter? include_unmatched : Bool? = nil
      getter exclude : Array(String)? = nil
      getter defaults : Defaults?
      getter rules : Array(RuleEntry)? = nil
      getter sets : Array(SetEntry) = [] of SetEntry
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
          include_unmatched: coalesce_bool(overrides.include_unmatched, merged.include_unmatched, default: false)
        )
        {opts, explicit_fmt}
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
            jobs: jobs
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
      ) : CookOptions
        d = @defaults
        fmt_str = entry.format || d.try(&.format)
        fmt = overrides.format || (fmt_str ? Format.parse(fmt_str) : Format::PNG)

        filter_str = entry.filter || d.try(&.filter)
        filter = overrides.filter || (filter_str ? Transforms::Resize::Filter.parse(filter_str) : Transforms::Resize::Filter::Lanczos)

        norm_str = entry.normal_convention || d.try(&.normal_convention)
        norm = overrides.normal_convention || (norm_str ? NormalConvention.parse(norm_str) : NormalConvention::Auto)

        pf_str = entry.pixel_format || d.try(&.pixel_format)
        pixel_format = overrides.pixel_format || (pf_str ? GPUPixelFormat.parse(pf_str) : nil)

        sc_str = entry.supercompression || d.try(&.supercompression)
        supercompression = overrides.supercompression || (sc_str ? Codec::KTX2::Supercompression.parse(sc_str) : Codec::KTX2::Supercompression::None)

        km_str = entry.ktx2_mode || d.try(&.ktx2_mode)
        ktx2_mode = overrides.ktx2_mode || (km_str ? Ktx2Mode.parse(km_str) : nil)

        CookOptions.new(
          output_dir: out_dir,
          target: target,
          res_root: res_root,
          max_size: overrides.max_size || entry.max_size || d.try(&.max_size),
          color_max_size: overrides.color_max_size || entry.color_max_size || d.try(&.color_max_size),
          normal_max_size: overrides.normal_max_size || entry.normal_max_size || d.try(&.normal_max_size),
          orm_max_size: overrides.orm_max_size || entry.orm_max_size || d.try(&.orm_max_size),
          emissive_max_size: overrides.emissive_max_size || entry.emissive_max_size || d.try(&.emissive_max_size),
          data_max_size: overrides.data_max_size || entry.data_max_size || d.try(&.data_max_size),
          format: fmt,
          quality: overrides.quality || entry.quality || d.try(&.quality) || 90,
          filter: filter,
          normal_convention: norm,
          bleed: coalesce_bool(overrides.bleed, entry.bleed?, d.try(&.bleed?), default: false),
          bleed_radius: overrides.bleed_radius || entry.bleed_radius || d.try(&.bleed_radius) || 8,
          emit_material: coalesce_bool(overrides.emit_material, entry.emit_material?, d.try(&.emit_material?), default: true),
          strict: coalesce_bool(overrides.strict, entry.strict?, d.try(&.strict?), default: false),
          force: force,
          jobs: jobs,
          mips: coalesce_bool(overrides.mips, entry.mips?, d.try(&.mips?), default: false),
          pixel_format: pixel_format,
          supercompression: supercompression,
          ktx2_mode: ktx2_mode,
          bit_depth: overrides.bit_depth || entry.bit_depth || d.try(&.bit_depth) || 8,
          lossless: coalesce_optional_bool(overrides.lossless, entry.lossless?, d.try(&.lossless?)),
          include_unmatched: coalesce_bool(overrides.include_unmatched, entry.include_unmatched?, d.try(&.include_unmatched?), @include_unmatched, default: false)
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
