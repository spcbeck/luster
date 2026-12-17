require "option_parser"

module Luster
  module CLI
    module Commands
      module Check
        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          config = Checker::Config.new
          cli_set = ::Set(String).new
          config_path : String? = nil
          json_output = false
          decode_limits = Formatters::DecodeLimitArgs.new
          show_help = false
          paths = [] of String

          parser = OptionParser.new do |opt_parser|
            opt_parser.banner = "Usage: luster check <path...> [options]"
            opt_parser.on("--config PATH", "YAML/JSON manifest config with check budgets and glob rules") { |v| config_path = v }
            opt_parser.on("--max-size PX", "Fail if width or height exceeds PX") do |v|
              config.max_size = v.to_i32
              cli_set << "max_size"
            end
            opt_parser.on("--color-max-size PX", "Cap color/albedo textures at PX") do |v|
              config.color_max_size = v.to_i32
              cli_set << "color_max_size"
            end
            opt_parser.on("--normal-max-size PX", "Cap normal/height textures at PX") do |v|
              config.normal_max_size = v.to_i32
              cli_set << "normal_max_size"
            end
            opt_parser.on("--orm-max-size PX", "Cap ORM/AO/roughness/metallic textures at PX") do |v|
              config.orm_max_size = v.to_i32
              cli_set << "orm_max_size"
            end
            opt_parser.on("--emissive-max-size PX", "Cap emissive textures at PX") do |v|
              config.emissive_max_size = v.to_i32
              cli_set << "emissive_max_size"
            end
            opt_parser.on("--data-max-size PX", "Cap *_data and unmatched data textures at PX") do |v|
              config.data_max_size = v.to_i32
              cli_set << "data_max_size"
            end
            opt_parser.on("--sky-max-size PX", "Cap skybox textures at PX") do |v|
              config.sky_max_size = v.to_i32
              cli_set << "sky_max_size"
            end
            opt_parser.on("--pot", "Require power-of-two dimensions") do
              config.require_pot = true
              cli_set << "pot"
            end
            opt_parser.on("--max-vram BUDGET", "Fail if total VRAM exceeds budget (default unit MB, e.g. 16 or 512KB)") do |v|
              config.max_vram_bytes = Formatters.parse_vram_budget(v)
              cli_set << "max_vram"
            end
            opt_parser.on("--vram-format FMT", "VRAM estimation format: bc7 (default), rgba8, etc2, astc") do |v|
              config.vram_format = VramFormat.parse(v)
              cli_set << "vram_format"
            end
            opt_parser.on("--target TARGET", "Target engine lint rules (e.g. godot4)") do |v|
              config.target = Target.parse(v)
              cli_set << "target"
            end
            opt_parser.on("--check-normal-maps", "Verify OpenGL Y+ normal orientation and unit vector lengths") do
              config.check_normal_maps = true
              cli_set << "check_normal_maps"
            end
            opt_parser.on("--check-pbr-channels", "Flag flat/degenerate ORM, AO, roughness, or blank basecolor bakes") do
              config.check_pbr_channels = true
              cli_set << "check_pbr_channels"
            end
            opt_parser.on("--check-orm", "Alias for --check-pbr-channels") do
              config.check_pbr_channels = true
              cli_set << "check_pbr_channels"
            end
            opt_parser.on("--min-channel-std VAL", "Minimum stddev threshold for --check-pbr-channels (default 0.005)") do |v|
              config.min_channel_std = v.to_f64
              cli_set << "min_channel_std"
            end
            opt_parser.on("--forbid-unused-alpha", "Fail when opaque PBR maps carry a wasted fully-opaque alpha channel") do
              config.forbid_unused_alpha = true
              cli_set << "forbid_unused_alpha"
            end
            opt_parser.on("--include-unmatched", "Include unrecognized raster files as generic linear data maps") do
              config.include_unmatched = true
              cli_set << "include_unmatched"
            end
            opt_parser.on("--strict", "Treat warnings as errors") do
              config.strict = true
              cli_set << "strict"
            end
            opt_parser.on("-j N", "--jobs N", "Number of concurrent fiber workers (default 4)") { |v| config.jobs = Math.max(1, v.to_i32) }
            decode_limits.register(opt_parser)
            opt_parser.on("--json", "Output machine-readable JSON") { json_output = true }
            opt_parser.on("-h", "--help", "Show help") { show_help = true }
            opt_parser.unknown_args do |remaining|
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

          config.cli_set = cli_set
          manifest : PBR::Manifest? = nil
          if cfg_path = config_path
            loaded_manifest = PBR::Manifest.load(cfg_path)
            manifest = loaded_manifest
            config = loaded_manifest.apply_check_defaults(config, cli_set)
          end

          report = decode_limits.with_limits(manifest.try(&.max_pixels), manifest.try(&.max_decoded_mb)) do
            Checker.run(paths, config)
          end

          if json_output
            stdout.puts report.to_pretty_json
          else
            if report.issues.empty?
              stdout.puts "OK: #{report.files_checked} file(s) checked (#{report.vram_format.label.upcase} VRAM: #{Formatters.format_bytes(report.total_vram_bytes)})"
            else
              report.issues.each do |issue|
                stdout.puts "[#{issue.severity.label.upcase}] #{issue.path} (#{issue.rule}): #{issue.message}"
              end
              status = report.passed? ? "PASS (with warnings)" : "FAIL"
              stdout.puts "#{status}: #{report.files_checked} file(s) checked, #{report.issues.size} issue(s)"
            end
          end

          report.passed? ? 0 : 2
        end
      end
    end
  end
end
