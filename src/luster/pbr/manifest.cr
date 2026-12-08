require "yaml"

module Luster
  module PBR
    # Declarative `luster.yml` pipeline configuration.
    class Manifest
      include YAML::Serializable

      alias BuildCache = PBR::BuildCache

      module OptionFields
        getter max_size : Int32?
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
        getter bit_depth : Int32?

        def validate_options!(context : String) : Nil
          if ms = max_size
            raise ValidationError.new("#{context}: max_size must be positive (got #{ms})") if ms <= 0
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
          if bd = bit_depth
            raise ValidationError.new("#{context}: bit_depth must be 8 or 16 (got #{bd})") unless bd == 8 || bd == 16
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

      getter version : Int32
      getter target : String?
      getter res_root : String?
      getter defaults : Defaults?
      getter sets : Array(SetEntry)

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
        raise ValidationError.new("Invalid YAML in '#{path}': #{ex.message}")
      end

      def validate! : Nil
        raise ValidationError.new("Unsupported manifest version #{@version} (expected 1)") unless @version == 1
        if t = @target
          Target.parse(t)
        end
        @defaults.try(&.validate_options!("manifest defaults"))
        @sets.each do |entry|
          entry.validate_options!("manifest set '#{entry.name}'")
        end
      end

      # Executes all manifest sets (skipping unchanged sets via `.luster-cache.json` unless `force` is true).
      def execute(
        manifest_path : String,
        force : Bool = false,
        jobs : Int32 = 4,
        override_target : Target? = nil,
        override_res_root : String? = nil,
        override_max_size : Int32? = nil,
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
        override_bit_depth : Int32? = nil,
      ) : Array(CookResult)
        base_dir = File.dirname(File.expand_path(manifest_path))
        cache_path = File.join(base_dir, ".luster-cache.json")
        cache = BuildCache.load(cache_path)

        effective_target = override_target || @target.try { |target_str| Target.parse(target_str) }
        effective_res_root = if rr = (override_res_root || @res_root)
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
            override_max_size: override_max_size,
            override_format: override_format,
            override_quality: override_quality,
            override_filter: override_filter,
            override_normal_convention: override_normal_convention,
            override_bleed: override_bleed,
            override_bleed_radius: override_bleed_radius,
            override_emit_material: override_emit_material,
            override_strict: override_strict,
            override_mips: override_mips,
            override_pixel_format: override_pixel_format,
            override_supercompression: override_supercompression,
            override_bit_depth: override_bit_depth,
            force: force,
            jobs: jobs
          )
          discovered = Detector.discover_sets(src_dir)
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

      # Executes ad-hoc folder cooking concurrently across discovered PBR sets.
      def self.cook_directory(dir : String, options : CookOptions, recursive : Bool = false) : Array(CookResult)
        Runner.cook_directory(dir, options, recursive: recursive)
      end

      private def build_options(
        entry : SetEntry,
        out_dir : String,
        target : Target?,
        res_root : String?,
        override_max_size : Int32?,
        override_format : Format?,
        override_quality : Int32?,
        override_filter : Transforms::Resize::Filter?,
        override_normal_convention : NormalConvention?,
        override_bleed : Bool?,
        override_bleed_radius : Int32?,
        override_emit_material : Bool?,
        override_strict : Bool?,
        override_mips : Bool?,
        override_pixel_format : GPUPixelFormat?,
        override_supercompression : Codec::KTX2::Supercompression?,
        override_bit_depth : Int32?,
        force : Bool,
        jobs : Int32,
      ) : CookOptions
        d = @defaults
        fmt_str = entry.format || d.try(&.format)
        fmt = override_format || (fmt_str ? Format.parse(fmt_str) : Format::PNG)

        filter_str = entry.filter || d.try(&.filter)
        filter = override_filter || (filter_str ? Transforms::Resize::Filter.parse(filter_str) : Transforms::Resize::Filter::Lanczos)

        norm_str = entry.normal_convention || d.try(&.normal_convention)
        norm = override_normal_convention || (norm_str ? NormalConvention.parse(norm_str) : NormalConvention::Auto)

        pf_str = entry.pixel_format || d.try(&.pixel_format)
        pixel_format = override_pixel_format || (pf_str ? GPUPixelFormat.parse(pf_str) : nil)

        sc_str = entry.supercompression || d.try(&.supercompression)
        supercompression = override_supercompression || (sc_str ? Codec::KTX2::Supercompression.parse(sc_str) : Codec::KTX2::Supercompression::None)

        CookOptions.new(
          output_dir: out_dir,
          target: target,
          res_root: res_root,
          max_size: override_max_size || entry.max_size || d.try(&.max_size),
          format: fmt,
          quality: override_quality || entry.quality || d.try(&.quality) || 90,
          filter: filter,
          normal_convention: norm,
          bleed: coalesce_bool(override_bleed, entry.bleed?, d.try(&.bleed?), default: false),
          bleed_radius: override_bleed_radius || entry.bleed_radius || d.try(&.bleed_radius) || 8,
          emit_material: coalesce_bool(override_emit_material, entry.emit_material?, d.try(&.emit_material?), default: true),
          strict: coalesce_bool(override_strict, entry.strict?, d.try(&.strict?), default: false),
          force: force,
          jobs: jobs,
          mips: coalesce_bool(override_mips, entry.mips?, d.try(&.mips?), default: false),
          pixel_format: pixel_format,
          supercompression: supercompression,
          bit_depth: override_bit_depth || entry.bit_depth || d.try(&.bit_depth) || 8
        )
      end

      private def coalesce_bool(*values : Bool?, default : Bool) : Bool
        values.each do |val|
          return val unless val.nil?
        end
        default
      end
    end
  end
end
