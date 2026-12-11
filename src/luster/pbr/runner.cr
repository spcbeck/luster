module Luster
  module PBR
    # Concurrent fiber-pool execution, in-place batch processing, and incremental build caching for PBR cooking.
    module Runner
      # Executes ad-hoc folder cooking concurrently across discovered PBR sets.
      def self.cook_directory(
        dir : String,
        options : CookOptions,
        recursive : Bool = false,
        config : Manifest? = nil,
        overrides : CookOverrides? = nil,
      ) : Array(CookResult)
        options.validate!
        eff_include_unmatched = if cfg = config
                                  cfg.effective_include_unmatched?(overrides.try(&.include_unmatched))
                                else
                                  options.include_unmatched?
                                end
        raw_sets = Detector.discover_sets(dir, recursive: recursive, include_unmatched: eff_include_unmatched)

        tasks = [] of {Set, CookOptions}
        raw_sets.each do |set|
          if cfg = config
            kept_slots = {} of Slot => String
            set.slots.each do |slot, path|
              kept_slots[slot] = path unless cfg.excluded?(path)
            end
            next if kept_slots.empty?
            filtered_set = Set.new(
              name: set.name,
              slots: kept_slots,
              shared_slots: set.shared_slots,
              preserve_filename: set.preserve_filename?
            )
            rep_path = kept_slots.values.first
            set_opts, _ = cfg.resolve_options_for(
              rep_path,
              overrides || CookOverrides.new,
              output_dir: options.output_dir,
              force: options.force?,
              jobs: options.jobs
            )
            set_opts.validate!
            tasks << {filtered_set, set_opts}
          else
            tasks << {set, options}
          end
        end

        raise Error.new("No PBR texture sets found in '#{dir}'") if tasks.empty?

        cache_path = File.join(File.expand_path(options.output_dir), ".luster-cache.json")
        cache = BuildCache.load(cache_path)

        results = run_tasks(tasks, cache, options.force?, options.jobs)
        cache.save(cache_path)
        results
      end

      # Processes discovered PBR textures in-place (atomic write via temp file + rename),
      # deduplicating shared files such as bare `normal.png` across multi-livery sets.
      def self.cook_in_place(
        dir : String,
        overrides : CookOverrides,
        recursive : Bool = false,
        force : Bool = false,
        jobs : Int32 = 4,
        config : Manifest? = nil,
      ) : Array(CookResult)
        eff_include_unmatched = if cfg = config
                                  cfg.effective_include_unmatched?(overrides.include_unmatched)
                                else
                                  overrides.include_unmatched || false
                                end
        sets = Detector.discover_sets(dir, recursive: recursive, include_unmatched: eff_include_unmatched)

        unique_files = {} of String => {String, Slot}
        sets.each do |set|
          set.slots.each do |slot, path|
            next if config.try(&.excluded?(path))
            abs = File.expand_path(path)
            unique_files[abs] ||= {path, slot}
          end
        end

        items = unique_files.values.sort_by!(&.[0])
        raise Error.new("No PBR texture files found in '#{dir}'") if items.empty?

        results = Array(CookResult?).new(items.size, nil)
        worker_count = Math.max(1, Math.min(jobs, items.size))

        if worker_count <= 1 || items.size <= 1
          items.each_with_index do |(path, slot), idx|
            results[idx] = process_in_place_file(path, slot, overrides, force, jobs, config)
          end
          return results.compact
        end

        queue = Channel({Int32, String, Slot}).new(items.size)
        done = Channel({Int32, CookResult?, Exception?}).new(items.size)

        items.each_with_index do |(path, slot), idx|
          queue.send({idx, path, slot})
        end
        queue.close

        inner_limit = Parallel.inner_workers_for(worker_count)
        worker_count.times do
          spawn do
            Parallel.with_max_workers(inner_limit) do
              while item = queue.receive?
                idx, path, slot = item
                begin
                  res = process_in_place_file(path, slot, overrides, force, jobs, config)
                  done.send({idx, res, nil})
                rescue ex : Exception
                  done.send({idx, nil, ex})
                end
              end
            end
          end
        end

        first_err : Exception? = nil
        items.size.times do
          idx, res, err = done.receive
          if err
            first_err ||= err
          else
            results[idx] = res
          end
        end

        if err = first_err
          raise err
        end

        results.compact
      end

      def self.run_tasks(tasks : Array({Set, CookOptions}), cache : BuildCache, force : Bool, jobs : Int32) : Array(CookResult)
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

        cooked_shared = precook_shared_normals(work_items, worker_count)

        if worker_count <= 1 || work_items.size <= 1
          work_items.each do |idx, set, opts, sig|
            res = Cooker.cook_set(set, opts, already_cooked_shared: cooked_shared)
            cache.record(set.name, opts.output_dir, sig, res.outputs)
            results[idx] = res
          end
          return results.compact
        end

        queue = Channel({Int32, Set, CookOptions, String}).new(work_items.size)
        done = Channel({Int32, String, String, CookResult?, Exception?}).new(work_items.size)

        work_items.each { |item| queue.send(item) }
        queue.close

        actual_workers = Math.min(worker_count, work_items.size)
        inner_limit = Parallel.inner_workers_for(actual_workers)
        actual_workers.times do
          spawn do
            Parallel.with_max_workers(inner_limit) do
              while item = queue.receive?
                idx, set, opts, sig = item
                begin
                  res = Cooker.cook_set(set, opts, already_cooked_shared: cooked_shared)
                  done.send({idx, opts.output_dir, sig, res, nil})
                rescue ex : Exception
                  done.send({idx, opts.output_dir, sig, nil, ex})
                end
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

      private def self.precook_shared_normals(
        work_items : Array({Int32, Set, CookOptions, String}),
        worker_count : Int32,
      ) : ::Set(String)
        shared_jobs = {} of String => {Set, CookOptions}
        work_items.each do |_idx, set, opts, _sig|
          next unless set.shared_slot?(Slot::NormalGL) || set.shared_slot?(Slot::NormalDX)
          set_out_dir = File.dirname(File.join(opts.output_dir, "#{set.name}.tmp"))
          out_path = File.join(set_out_dir, "normal#{opts.format.extension}")
          shared_jobs[out_path] ||= {set, opts}
        end

        cooked_shared = ::Set(String).new
        return cooked_shared if shared_jobs.empty?

        job_list = shared_jobs.to_a
        if worker_count <= 1 || job_list.size <= 1
          job_list.each do |out_path, (set, opts)|
            cook_shared_normal_job(out_path, set, opts)
            cooked_shared << out_path
          end
          return cooked_shared
        end

        queue = Channel({String, Set, CookOptions}).new(job_list.size)
        done = Channel({String, Exception?}).new(job_list.size)
        job_list.each { |out_path, (set, opts)| queue.send({out_path, set, opts}) }
        queue.close

        actual_workers = Math.min(worker_count, job_list.size)
        inner_limit = Parallel.inner_workers_for(actual_workers)
        actual_workers.times do
          spawn do
            Parallel.with_max_workers(inner_limit) do
              while job = queue.receive?
                out_path, set, opts = job
                begin
                  cook_shared_normal_job(out_path, set, opts)
                  done.send({out_path, nil})
                rescue ex : Exception
                  done.send({out_path, ex})
                end
              end
            end
          end
        end

        first_err : Exception? = nil
        job_list.size.times do
          out_path, err = done.receive
          if err
            first_err ||= err
          else
            cooked_shared << out_path
          end
        end
        if err = first_err
          raise err
        end

        cooked_shared
      end

      private def self.cook_shared_normal_job(out_path : String, set : Set, opts : CookOptions) : Nil
        Luster.mkdir_p(File.dirname(out_path))
        if normal_img = Cooker.build_normal(set, opts)
          Cooker.write_cooked_texture(out_path, normal_img, opts, normal_map: true, is_data: true, atomic: true)
        end
      end

      private def self.process_in_place_file(
        path : String,
        slot : Slot,
        overrides : CookOverrides,
        force : Bool,
        jobs : Int32,
        config : Manifest?,
      ) : CookResult
        opts, explicit_fmt = if cfg = config
                               cfg.resolve_options_for(path, overrides, File.dirname(path), force: force, jobs: jobs)
                             else
                               {overrides.to_cook_options(File.dirname(path), force: force, jobs: jobs), overrides.format}
                             end
        opts.validate!

        warnings = [] of String
        info = Luster.inspect_file(path)
        target_fmt = explicit_fmt || info.format
        if opts.ktx2_mode && !target_fmt.ktx2?
          warnings << "Ignoring ktx2_mode '#{opts.ktx2_mode.try(&.label)}' for '#{path}' (format is '#{target_fmt.label}', expected ktx2)"
        end

        max_px = opts.effective_max_size(slot)
        needs_resize = !max_px.nil? && (info.width > max_px || info.height > max_px)
        needs_flip = (slot.normal_dx? && !opts.normal_convention.gl?) || (slot.normal_gl? && opts.normal_convention.dx?)
        needs_bleed = opts.bleed? && slot == Slot::Albedo
        needs_fmt = target_fmt != info.format || (target_fmt.ktx2? && !opts.ktx2_mode.nil?)

        if !force && !needs_resize && !needs_flip && !needs_bleed && !needs_fmt
          return CookResult.new(path, [path], warnings, skipped: true)
        end

        cs = slot.srgb? ? ColorSpace::SRGB : ColorSpace::Linear
        img = Luster.read(path, color_space: cs)
        Transforms::Normal.flip_y!(img) if needs_flip

        processed = Transforms::Resize.call(
          img,
          max_size: max_px,
          filter: opts.filter,
          normal_map: slot.normal?,
          bleed: needs_bleed,
          bleed_radius: opts.bleed_radius
        )

        dest_path = if target_fmt == info.format
                      path
                    else
                      stem_path = path[0...(path.size - File.extname(path).size)]
                      "#{stem_path}#{target_fmt.extension}"
                    end

        effective_opts = opts
        effective_opts.format = target_fmt
        Cooker.write_cooked_texture(
          dest_path,
          processed,
          effective_opts,
          normal_map: slot.normal?,
          is_data: !slot.srgb?,
          atomic: true
        )

        if File.expand_path(dest_path) != File.expand_path(path)
          File.delete?(path)
        end

        CookResult.new(path, [dest_path], warnings, skipped: false)
      end
    end
  end
end
