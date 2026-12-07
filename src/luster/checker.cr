require "json"

module Luster
  # Texture budget & Godot 4 hygiene linter.
  module Checker
    struct Config
      property max_size : Int32?
      property require_pot : Bool
      property max_vram_bytes : Int64?
      property vram_format : VramFormat
      property target : String?
      property strict : Bool

      def initialize(
        @max_size : Int32? = nil,
        @require_pot : Bool = false,
        @max_vram_bytes : Int64? = nil,
        @vram_format : VramFormat = VramFormat::BC7,
        @target : String? = nil,
        @strict : Bool = false,
      )
      end
    end

    struct Issue
      include JSON::Serializable

      getter path : String
      getter rule : String
      getter severity : String
      getter message : String

      def initialize(@path : String, @rule : String, @severity : String, @message : String)
      end
    end

    struct Report
      include JSON::Serializable

      getter passed : Bool
      getter files_checked : Int32
      getter total_vram_bytes : Int64
      getter vram_format : String
      getter issues : Array(Issue)

      def initialize(
        @passed : Bool,
        @files_checked : Int32,
        @total_vram_bytes : Int64,
        @vram_format : String,
        @issues : Array(Issue),
      )
      end
    end

    def self.run(paths : Array(String), config : Config) : Report
      files = Inspector.collect_files(paths)
      raise Error.new("No supported image files found in #{paths.join(", ")}") if files.empty?

      issues = [] of Issue
      total_vram = 0_i64

      files.each do |path|
        info = Luster.inspect_file(path)
        vram = VramEstimate.from_dimensions(info.width, info.height, info.has_alpha, info.face_count)
        total_vram += vram.bytes_for(config.vram_format)

        if max_px = config.max_size
          if info.width > max_px || info.height > max_px
            issues << Issue.new(
              path: path,
              rule: "budget.max_size",
              severity: "error",
              message: "Dimensions #{info.width}x#{info.height} exceed max-size #{max_px}"
            )
          end
        end

        if config.require_pot && !info.power_of_two
          issues << Issue.new(
            path: path,
            rule: "hygiene.power_of_two",
            severity: "error",
            message: "Dimensions #{info.width}x#{info.height} are not a power of two"
          )
        end

        if config.target == "godot4"
          Godot::ImportAuditor.audit(path, info).each do |issue|
            if config.strict && issue.severity == "warning"
              issues << Issue.new(issue.path, issue.rule, "error", issue.message)
            else
              issues << issue
            end
          end
        end
      end

      if max_vram = config.max_vram_bytes
        if total_vram > max_vram
          total_mb = (total_vram.to_f64 / (1024.0 * 1024.0)).round(2)
          budget_mb = (max_vram.to_f64 / (1024.0 * 1024.0)).round(2)
          issues << Issue.new(
            path: paths.join(", "),
            rule: "budget.max_vram",
            severity: "error",
            message: "Estimated #{config.vram_format.label.upcase} VRAM #{total_mb} MB exceeds budget #{budget_mb} MB"
          )
        end
      end

      passed = issues.none? { |issue| issue.severity == "error" }
      Report.new(
        passed: passed,
        files_checked: files.size,
        total_vram_bytes: total_vram,
        vram_format: config.vram_format.label,
        issues: issues
      )
    end
  end
end
