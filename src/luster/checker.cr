require "json"

module Luster
  # Texture budget, Godot 4 hygiene, and semantic PBR content linter.
  module Checker
    alias Issue = AuditIssue

    struct Config
      property max_size : Int32?
      property color_max_size : Int32?
      property normal_max_size : Int32?
      property orm_max_size : Int32?
      property emissive_max_size : Int32?
      property data_max_size : Int32?
      property sky_max_size : Int32?
      property? require_pot : Bool
      property max_vram_bytes : Int64?
      property vram_format : VramFormat
      property target : Target?
      property? strict : Bool
      property? check_normal_maps : Bool
      property? check_pbr_channels : Bool
      property min_channel_std : Float64
      property? forbid_unused_alpha : Bool
      property? include_unmatched : Bool
      property jobs : Int32
      property manifest : PBR::Manifest?
      property cli_set : ::Set(String)

      def initialize(
        @max_size : Int32? = nil,
        @color_max_size : Int32? = nil,
        @normal_max_size : Int32? = nil,
        @orm_max_size : Int32? = nil,
        @emissive_max_size : Int32? = nil,
        @data_max_size : Int32? = nil,
        @sky_max_size : Int32? = nil,
        @require_pot : Bool = false,
        @max_vram_bytes : Int64? = nil,
        @vram_format : VramFormat = VramFormat::BC7,
        @target : Target? = nil,
        @strict : Bool = false,
        @check_normal_maps : Bool = false,
        @check_pbr_channels : Bool = false,
        @min_channel_std : Float64 = 0.005,
        @forbid_unused_alpha : Bool = false,
        @include_unmatched : Bool = false,
        @jobs : Int32 = 4,
        @manifest : PBR::Manifest? = nil,
        @cli_set : ::Set(String) = ::Set(String).new,
      )
      end

      def effective_max_size(slot : PBR::Slot) : Int32?
        slot_cap = case slot
                   when PBR::Slot::Albedo
                     @color_max_size
                   when PBR::Slot::NormalGL, PBR::Slot::NormalDX, PBR::Slot::Height
                     @normal_max_size
                   when PBR::Slot::ORM, PBR::Slot::AO, PBR::Slot::Roughness, PBR::Slot::Glossiness, PBR::Slot::Metallic
                     @orm_max_size
                   when PBR::Slot::Emissive
                     @emissive_max_size
                   when PBR::Slot::Data, PBR::Slot::Unknown
                     @data_max_size
                   when PBR::Slot::Skybox
                     @sky_max_size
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
          {"sky_max_size", @sky_max_size},
        }.each do |label, val|
          if px = val
            raise ValidationError.new("#{label} must be positive (got #{px})") if px <= 0
          end
        end
        if @min_channel_std < 0.0 || !@min_channel_std.finite?
          raise ValidationError.new("min_channel_std must be >= 0 (got #{@min_channel_std})")
        end
      end
    end

    struct Report
      include JSON::Serializable

      getter? passed : Bool
      getter files_checked : Int32
      getter total_vram_bytes : Int64
      getter vram_format : VramFormat
      getter issues : Array(AuditIssue)

      def initialize(
        @passed : Bool,
        @files_checked : Int32,
        @total_vram_bytes : Int64,
        @vram_format : VramFormat,
        @issues : Array(AuditIssue),
      )
      end
    end

    def self.parse_vram_budget(str : String) : Int64
      s = str.strip.downcase
      if s.ends_with?("gb")
        val = s[0...-2].strip.to_f64? || raise ValidationError.new("Invalid --max-vram value '#{str}'")
        (val * 1024.0 * 1024.0 * 1024.0).round.to_i64
      elsif s.ends_with?("mb")
        val = s[0...-2].strip.to_f64? || raise ValidationError.new("Invalid --max-vram value '#{str}'")
        (val * 1024.0 * 1024.0).round.to_i64
      elsif s.ends_with?("kb")
        val = s[0...-2].strip.to_f64? || raise ValidationError.new("Invalid --max-vram value '#{str}'")
        (val * 1024.0).round.to_i64
      elsif s.ends_with?("b")
        val = s[0...-1].strip.to_f64? || raise ValidationError.new("Invalid --max-vram value '#{str}'")
        val.round.to_i64
      else
        val = s.to_f64? || raise ValidationError.new("Invalid --max-vram value '#{str}'")
        (val * 1024.0 * 1024.0).round.to_i64
      end
    end

    def self.run(paths : Array(String), config : Config) : Report
      config.validate!
      files = Inspector.collect_files(paths)
      if manifest = config.manifest
        files = files.reject { |path| manifest.excluded?(path) }
      end
      raise Error.new("No supported image files found in #{paths.join(", ")}") if files.empty?

      per_file = Array({Int64, Array(AuditIssue)}?).new(files.size, nil)
      worker_count = Math.max(1, Math.min(config.jobs, files.size))

      if worker_count <= 1 || files.size <= 1
        files.each_with_index do |path, idx|
          per_file[idx] = check_single_file(path, config)
        end
      else
        queue = Channel({Int32, String}).new(files.size)
        done = Channel({Int32, Int64, Array(AuditIssue)?, Exception?}).new(files.size)
        files.each_with_index { |path, idx| queue.send({idx, path}) }
        queue.close

        inner_limit = Parallel.inner_workers_for(worker_count)
        worker_count.times do
          spawn do
            Parallel.with_max_workers(inner_limit) do
              while item = queue.receive?
                idx, path = item
                begin
                  vram_bytes, file_issues = check_single_file(path, config)
                  done.send({idx, vram_bytes, file_issues, nil})
                rescue ex : Exception
                  done.send({idx, 0_i64, nil, ex})
                end
              end
            end
          end
        end

        first_err : Exception? = nil
        files.size.times do
          idx, vram_bytes, file_issues, err = done.receive
          if err
            first_err ||= err
          elsif fi = file_issues
            per_file[idx] = {vram_bytes, fi}
          end
        end
        if err = first_err
          raise err
        end
      end

      issues = [] of AuditIssue
      total_vram = 0_i64
      per_file.each do |item|
        next unless item
        vram_bytes, file_issues = item
        total_vram += vram_bytes
        issues.concat(file_issues)
      end

      if max_vram = config.max_vram_bytes
        if total_vram > max_vram
          total_mb = (total_vram.to_f64 / (1024.0 * 1024.0)).round(2)
          budget_mb = (max_vram.to_f64 / (1024.0 * 1024.0)).round(2)
          issues << AuditIssue.new(
            path: paths.join(", "),
            rule: "budget.max_vram",
            severity: Severity::Error,
            message: "Estimated #{config.vram_format.label.upcase} VRAM #{total_mb} MB exceeds budget #{budget_mb} MB"
          )
        end
      end

      passed = issues.none?(&.severity.error?)
      Report.new(
        passed: passed,
        files_checked: files.size,
        total_vram_bytes: total_vram,
        vram_format: config.vram_format,
        issues: issues
      )
    end

    private def self.check_single_file(path : String, config : Config) : {Int64, Array(AuditIssue)}
      eff_cfg = if manifest = config.manifest
                  manifest.resolve_check_caps(path, config)
                else
                  config
                end

      info = Luster.inspect_file(path)
      vram = VramEstimate.from_image_info(info)
      vram_bytes = vram.bytes_for(eff_cfg.vram_format)

      _, raw_slot = PBR::Detector.classify(path)
      slot = (raw_slot.unknown? && eff_cfg.include_unmatched?) ? PBR::Slot::Data : raw_slot
      file_issues = [] of AuditIssue

      dims_label = info.depth > 1 ? "#{info.width}x#{info.height}x#{info.depth}" : "#{info.width}x#{info.height}"

      if max_px = eff_cfg.effective_max_size(slot)
        if info.width > max_px || info.height > max_px || info.depth > max_px
          file_issues << AuditIssue.new(
            path: path,
            rule: "budget.max_size",
            severity: Severity::Error,
            message: "Dimensions #{dims_label} exceed max-size #{max_px}"
          )
        end
      end

      if eff_cfg.require_pot? && !info.power_of_two?
        file_issues << AuditIssue.new(
          path: path,
          rule: "hygiene.power_of_two",
          severity: Severity::Error,
          message: "Dimensions #{dims_label} are not a power of two"
        )
      end

      if eff_cfg.target.try(&.godot4?)
        file_issues.concat(Godot::ImportAuditor.audit(path, info))
      end

      if eff_cfg.check_normal_maps? || eff_cfg.check_pbr_channels? || eff_cfg.forbid_unused_alpha?
        semantic_issues = PBR::SemanticLinter.audit(
          path: path,
          info: info,
          slot: slot,
          check_normal_maps: eff_cfg.check_normal_maps?,
          check_pbr_channels: eff_cfg.check_pbr_channels?,
          min_channel_std: eff_cfg.min_channel_std,
          forbid_unused_alpha: eff_cfg.forbid_unused_alpha?
        )
        file_issues.concat(semantic_issues)
      end

      if eff_cfg.strict?
        file_issues.map! do |issue|
          if issue.severity.warning?
            AuditIssue.new(issue.path, issue.rule, Severity::Error, issue.message)
          else
            issue
          end
        end
      end

      {vram_bytes, file_issues}
    end
  end
end
