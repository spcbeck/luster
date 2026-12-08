module Luster
  module PBR
    # Concurrent fiber-pool execution and incremental build caching for PBR cooking.
    module Runner
      # Executes ad-hoc folder cooking concurrently across discovered PBR sets.
      def self.cook_directory(dir : String, options : CookOptions, recursive : Bool = false) : Array(CookResult)
        sets = Detector.discover_sets(dir, recursive: recursive)
        raise Error.new("No PBR texture sets found in '#{dir}'") if sets.empty?

        cache_path = File.join(File.expand_path(options.output_dir), ".luster-cache.json")
        cache = BuildCache.load(cache_path)

        tasks = sets.map { |set| {set, options} }
        results = run_tasks(tasks, cache, options.force?, options.jobs)
        cache.save(cache_path)
        results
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
    end
  end
end
