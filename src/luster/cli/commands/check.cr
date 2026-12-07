require "option_parser"

module Luster
  module CLI
    module Commands
      module Check
        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          config = Checker::Config.new
          json_output = false
          show_help = false
          paths = [] of String

          parser = OptionParser.new do |p|
            p.banner = "Usage: luster check <path...> [options]"
            p.on("--max-size PX", "Fail if width or height exceeds PX") { |v| config.max_size = v.to_i32 }
            p.on("--pot", "Require power-of-two dimensions") { config.require_pot = true }
            p.on("--max-vram BUDGET", "Fail if total VRAM exceeds budget (default unit MB, e.g. 16 or 512KB)") do |v|
              config.max_vram_bytes = Formatters.parse_vram_budget(v)
            end
            p.on("--vram-format FMT", "VRAM estimation format: bc7 (default), rgba8, etc2, astc") do |v|
              config.vram_format = VramFormat.parse(v)
            end
            p.on("--target TARGET", "Target engine lint rules (e.g. godot4)") do |v|
              t = v.strip.downcase
              raise ValidationError.new("Unsupported target '#{v}' (expected godot4)") unless t == "godot4"
              config.target = t
            end
            p.on("--strict", "Treat warnings as errors") { config.strict = true }
            p.on("--json", "Output machine-readable JSON") { json_output = true }
            p.on("-h", "--help", "Show help") { show_help = true }
            p.unknown_args do |remaining|
              paths.concat(remaining)
            end
          end

          parser.parse(args)
          if show_help
            stdout.puts parser
            return 0
          end

          if paths.empty?
            stderr.puts "Error: provide at least one file or directory to check"
            stderr.puts parser
            return 1
          end

          report = Checker.run(paths, config)

          if json_output
            stdout.puts report.to_pretty_json
          else
            if report.issues.empty?
              stdout.puts "OK: #{report.files_checked} file(s) checked (#{report.vram_format.upcase} VRAM: #{Formatters.format_bytes(report.total_vram_bytes)})"
            else
              report.issues.each do |issue|
                stdout.puts "[#{issue.severity.upcase}] #{issue.path} (#{issue.rule}): #{issue.message}"
              end
              status = report.passed ? "PASS (with warnings)" : "FAIL"
              stdout.puts "#{status}: #{report.files_checked} file(s) checked, #{report.issues.size} issue(s)"
            end
          end

          report.passed ? 0 : 2
        end
      end
    end
  end
end
