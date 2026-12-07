require "yaml"
require "json"
require "digest/sha256"

module Luster
  module PBR
    # Declarative `luster.yml` pipeline configuration + incremental SHA-256 build cache.
    class Manifest
      include YAML::Serializable

      class Defaults
        include YAML::Serializable

        getter max_size : Int32?
        getter format : String?
        getter quality : Int32?
        getter filter : String?
        getter normal_convention : String?
        getter bleed : Bool?
        getter bleed_radius : Int32?
        getter emit_material : Bool?
        getter strict : Bool?

        def initialize
        end
      end

      class SetEntry
        include YAML::Serializable

        getter name : String
        getter source : String
        getter output : String
        getter max_size : Int32?
        getter format : String?
        getter quality : Int32?
        getter filter : String?
        getter normal_convention : String?
        getter bleed : Bool?
        getter bleed_radius : Int32?
        getter emit_material : Bool?
        getter strict : Bool?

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
        manifest = from_yaml(File.read(path))
        raise ValidationError.new("Unsupported manifest version #{manifest.version} (expected 1)") unless manifest.version == 1
        manifest
      rescue ex : YAML::ParseException
        raise ValidationError.new("Invalid YAML in '#{path}': #{ex.message}")
      end

      # Executes all manifest sets (skipping unchanged sets via `.luster-cache.json` unless `force` is true).
      def execute(
        manifest_path : String,
        force : Bool = false,
        jobs : Int32 = 4,
        override_target : String? = nil,
        override_res_root : String? = nil,
        override_max_size : Int32? = nil,
        override_format : Format? = nil,
        override_strict : Bool? = nil,
      ) : Array(CookResult)
        base_dir = File.dirname(File.expand_path(manifest_path))
        cache_path = File.join(base_dir, ".luster-cache.json")
        cache = BuildCache.load(cache_path)

        effective_target = override_target || @target
        effective_res_root = if rr = (override_res_root || @res_root)
                               File.expand_path(rr, base_dir)
                             else
                               nil
                             end

        tasks = @sets.map do |entry|
          src_dir = File.expand_path(entry.source, base_dir)
          out_dir = File.expand_path(entry.output, base_dir)
          opts = build_options(
            entry: entry,
            out_dir: out_dir,
            target: effective_target,
            res_root: effective_res_root,
            override_max_size: override_max_size,
            override_format: override_format,
            override_strict: override_strict,
            force: force,
            jobs: jobs
          )
          discovered = Detector.discover_sets(src_dir)
          raise Error.new("No PBR textures found for set '#{entry.name}' in '#{src_dir}'") if discovered.empty?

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

        results = run_tasks(tasks, cache, force, jobs)
        cache.save(cache_path)
        results
      end

      # Executes ad-hoc folder cooking concurrently across discovered PBR sets.
      def self.cook_directory(dir : String, options : CookOptions, recursive : Bool = false) : Array(CookResult)
        sets = Detector.discover_sets(dir, recursive: recursive)
        raise Error.new("No PBR texture sets found in '#{dir}'") if sets.empty?

        cache_path = File.join(File.expand_path(options.output_dir), ".luster-cache.json")
        cache = BuildCache.load(cache_path)

        tasks = sets.map { |s| {s, options} }
        results = run_tasks_static(tasks, cache, options.force, options.jobs)
        cache.save(cache_path)
        results
      end

      private def run_tasks(tasks : Array({Set, CookOptions}), cache : BuildCache, force : Bool, jobs : Int32) : Array(CookResult)
        self.class.run_tasks_static(tasks, cache, force, jobs)
      end

      def self.run_tasks_static(tasks : Array({Set, CookOptions}), cache : BuildCache, force : Bool, jobs : Int32) : Array(CookResult)
        results = Array(CookResult?).new(tasks.size, nil)
        worker_count = Math.max(1, Math.min(jobs, tasks.size))

        # Check cache up front and only dispatch uncached tasks to fibers.
        work_items = [] of {Int32, Set, CookOptions, String}
        tasks.each_with_index do |(set, opts), idx|
          sig = BuildCache.compute_signature(set, opts)
          if !force && cache.up_to_date?(set.name, opts.output_dir, sig)
            cached_outputs = cache.outputs_for(set.name, opts.output_dir)
            results[idx] = CookResult.new(set.name, cached_outputs, skipped: true)
          else
            work_items << {idx, set, opts, sig}
          end
        end

        return results.compact if work_items.empty?

        if worker_count <= 1 || work_items.size <= 1
          work_items.each do |idx, set, opts, sig|
            res = Cooker.cook_set(set, opts)
            cache.record(set.name, opts.output_dir, sig, res.outputs)
            results[idx] = res
          end
          return results.compact
        end

        queue = Channel({Int32, Set, CookOptions, String}).new(work_items.size)
        done = Channel({Int32, String, String, CookResult?, Exception?}).new(work_items.size)

        work_items.each { |item| queue.send(item) }
        queue.close

        Math.min(worker_count, work_items.size).times do
          spawn do
            while item = queue.receive?
              idx, set, opts, sig = item
              begin
                res = Cooker.cook_set(set, opts)
                done.send({idx, opts.output_dir, sig, res, nil})
              rescue ex : Exception
                done.send({idx, opts.output_dir, sig, nil, ex})
              end
            end
          end
        end

        first_err : Exception? = nil
        work_items.size.times do
          idx, out_dir, sig, res, err = done.receive
          if err
            first_err ||= err
          elsif r = res
            cache.record(r.name, out_dir, sig, r.outputs)
            results[idx] = r
          end
        end

        if err = first_err
          raise err
        end

        results.compact
      end

      private def build_options(
        entry : SetEntry,
        out_dir : String,
        target : String?,
        res_root : String?,
        override_max_size : Int32?,
        override_format : Format?,
        override_strict : Bool?,
        force : Bool,
        jobs : Int32,
      ) : CookOptions
        d = @defaults
        fmt_str = entry.format || d.try(&.format)
        fmt = override_format || (fmt_str ? Format.parse(fmt_str) : Format::PNG)

        filter_str = entry.filter || d.try(&.filter)
        filter = filter_str ? Transforms::Resize::Filter.parse(filter_str) : Transforms::Resize::Filter::Lanczos

        norm_str = entry.normal_convention || d.try(&.normal_convention)
        norm = norm_str ? NormalConvention.parse(norm_str) : NormalConvention::Auto

        CookOptions.new(
          output_dir: out_dir,
          target: target,
          res_root: res_root,
          max_size: override_max_size || entry.max_size || d.try(&.max_size),
          format: fmt,
          quality: entry.quality || d.try(&.quality) || 90,
          filter: filter,
          normal_convention: norm,
          bleed: entry.bleed.nil? ? (d.try(&.bleed) || false) : entry.bleed.not_nil!,
          bleed_radius: entry.bleed_radius || d.try(&.bleed_radius) || 8,
          emit_material: entry.emit_material.nil? ? (d.try(&.emit_material).nil? ? true : d.not_nil!.emit_material.not_nil!) : entry.emit_material.not_nil!,
          strict: override_strict.nil? ? (entry.strict.nil? ? (d.try(&.strict) || false) : entry.strict.not_nil!) : override_strict.not_nil!,
          force: force,
          jobs: jobs
        )
      end

      # Lightweight `.luster-cache.json` tracking input file digests and output artifacts.
      class BuildCache
        class Entry
          include JSON::Serializable

          property signature : String
          property outputs : Array(String)

          def initialize(@signature : String, @outputs : Array(String))
          end
        end

        include JSON::Serializable

        property version : Int32
        property entries : Hash(String, Entry)

        def initialize(@version : Int32 = 1, @entries : Hash(String, Entry) = {} of String => Entry)
        end

        def self.load(path : String) : BuildCache
          return new unless File.file?(path)
          from_json(File.read(path))
        rescue
          new
        end

        def save(path : String) : Nil
          dir = File.dirname(path)
          Luster.mkdir_p(dir)
          File.write(path, to_pretty_json)
        end

        def up_to_date?(name : String, out_dir : String, sig : String) : Bool
          entry = @entries[cache_key(name, out_dir)]?
          return false unless entry
          return false unless entry.signature == sig
          return false if entry.outputs.empty?
          entry.outputs.all? { |p| File.file?(p) }
        end

        def outputs_for(name : String, out_dir : String) : Array(String)
          @entries[cache_key(name, out_dir)]?.try(&.outputs) || [] of String
        end

        def record(name : String, out_dir : String, sig : String, outputs : Array(String)) : Nil
          @entries[cache_key(name, out_dir)] = Entry.new(sig, outputs)
        end

        def self.compute_signature(set : Set, options : CookOptions) : String
          digest = Digest::SHA256.new
          digest.update(set.name)
          digest.update("\n")
          digest.update(options.options_signature)
          digest.update("\n")

          set.slots.keys.sort_by(&.label).each do |slot|
            path = set.slots[slot]
            digest.update(slot.label)
            digest.update(":")
            digest.update(File.basename(path))
            digest.update(":")
            digest.file(path)
            digest.update("\n")
          end

          digest.final.hexstring
        end

        private def cache_key(name : String, out_dir : String) : String
          "#{File.expand_path(out_dir)}::#{name}"
        end
      end
    end
  end
end
