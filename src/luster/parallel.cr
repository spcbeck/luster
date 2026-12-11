class ::Fiber
  property luster_max_workers : Int32? = nil
end

module Luster
  # Cooperative/multi-threaded row-chunk (`each_row_chunk`) and work-stealing index (`each_index`) parallelization helper.
  #
  # Uses `Fiber::ExecutionContext.default_workers_count` when compiled with `-Dexecution_context`,
  # `System.cpu_count` under `-Dpreview_mt`, and falls back to `1` in single-threaded builds.
  module Parallel
    def self.runtime_workers : Int32
      {% if flag?(:execution_context) %}
        Math.max(1, Fiber::ExecutionContext.default_workers_count)
      {% elsif flag?(:preview_mt) %}
        Math.max(1, System.cpu_count.to_i32)
      {% else %}
        1
      {% end %}
    end

    def self.worker_count(max_chunks : Int32 = 8) : Int32
      cap = Math.max(1, max_chunks)
      if limit = Fiber.current.luster_max_workers
        cap = Math.min(cap, Math.max(1, limit))
      end
      runtime_workers.clamp(1, cap)
    end

    def self.inner_workers_for(outer_jobs : Int32) : Int32
      Math.max(1, runtime_workers // Math.max(1, outer_jobs))
    end

    def self.with_max_workers(limit : Int32, &)
      prev = Fiber.current.luster_max_workers
      Fiber.current.luster_max_workers = Math.max(1, limit)
      yield
    ensure
      Fiber.current.luster_max_workers = prev
    end

    def self.each_row_chunk(
      rows : Int32,
      min_rows : Int32 = 256,
      max_chunks : Int32 = 8,
      &block : Int32, Int32 -> Nil
    ) : Nil
      return if rows <= 0
      workers = worker_count(max_chunks)
      if workers <= 1 || rows < min_rows
        yield 0, rows
        return
      end

      chunks = Math.min(workers, rows)
      done = Channel(Exception?).new(chunks - 1)
      base_step = rows // chunks
      rem = rows % chunks

      offset = 0
      chunk_ranges = Array({Int32, Int32}).new(chunks) do |idx|
        size = base_step + (idx < rem ? 1 : 0)
        start_row = offset
        end_row = offset + size
        offset = end_row
        {start_row, end_row}
      end

      (1...chunks).each do |idx|
        start_row, end_row = chunk_ranges[idx]
        spawn do
          block.call(start_row, end_row)
          done.send(nil)
        rescue ex : Exception
          done.send(ex)
        end
      end

      first_err : Exception? = nil
      begin
        first_start, first_end = chunk_ranges[0]
        yield first_start, first_end
      rescue ex : Exception
        first_err = ex
      end

      (chunks - 1).times do
        err = done.receive
        first_err ||= err if err
      end

      if err = first_err
        raise err
      end
    end

    def self.each_index(
      count : Int32,
      max_chunks : Int32 = count,
      cap_inner : Bool = false,
      &block : Int32 -> Nil
    ) : Nil
      return if count <= 0
      workers = worker_count(Math.min(count, max_chunks))
      if workers <= 1 || count <= 1
        count.times { |idx| yield idx }
        return
      end

      budget = Fiber.current.luster_max_workers || runtime_workers
      inner_limit = Math.max(1, budget // workers)
      next_idx = Atomic(Int32).new(1)
      done = Channel(Exception?).new(workers - 1)

      drain = ->(first : Int32?) do
        block.call(first) if first
        while (idx = next_idx.add(1)) < count
          block.call(idx)
        end
      end
      run_worker = ->(first : Int32?) do
        if cap_inner
          with_max_workers(inner_limit) { drain.call(first) }
        else
          drain.call(first)
        end
      end

      (workers - 1).times do
        spawn do
          run_worker.call(nil)
          done.send(nil)
        rescue ex : Exception
          done.send(ex)
        end
      end

      first_err : Exception? = nil
      begin
        run_worker.call(0)
      rescue ex : Exception
        first_err = ex
      end

      (workers - 1).times do
        err = done.receive
        first_err ||= err if err
      end

      if err = first_err
        raise err
      end
    end
  end
end
