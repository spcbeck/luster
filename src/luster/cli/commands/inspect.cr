require "option_parser"

module Luster
  module CLI
    module Commands
      module Inspect
        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          json_output = false
          include_unmatched = false
          jobs = 4
          show_help = false
          paths = [] of String

          parser = OptionParser.new do |opt_parser|
            opt_parser.banner = "Usage: luster inspect <file_or_dir>... [options]"
            opt_parser.on("--include-unmatched", "Classify unrecognized textures as generic linear data maps") { include_unmatched = true }
            opt_parser.on("-j N", "--jobs N", "Number of concurrent fiber workers (default 4)") { |v| jobs = Math.max(1, v.to_i32) }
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
            stderr.puts "Error: provide at least one image file or directory"
            stderr.puts parser
            return 1
          end

          report = Inspector.inspect_paths(paths, jobs: jobs, include_unmatched: include_unmatched)
          if report.files.empty?
            stderr.puts "Error: no supported image files found"
            return 1
          end

          if json_output
            stdout.puts report.to_pretty_json
          else
            headers = ["FILE", "FMT", "DIMENSIONS", "CH", "MIPS", "FACES", "POT", "DISK", "RGBA8 (MIP)", "BC7", "ETC2"]
            rows = report.files.map do |entry|
              fmt_label = if entry.gpu_format
                            "#{entry.format.label.upcase}(#{entry.gpu_format})"
                          elsif entry.format.png? && (cicp = entry.cicp)
                            "PNG(#{cicp.label})"
                          elsif entry.format.web_p?
                            entry.lossless? ? "WEBP(lossless)" : "WEBP(lossy)"
                          else
                            entry.format.label.upcase
                          end
              dims_label = entry.depth > 1 ? "#{entry.width}x#{entry.height}x#{entry.depth}" : "#{entry.width}x#{entry.height}"
              [
                entry.path,
                fmt_label,
                dims_label,
                entry.channels.to_s,
                entry.mip_levels.to_s,
                entry.face_count.to_s,
                entry.power_of_two? ? "yes" : "no",
                Formatters.format_bytes(entry.file_size),
                Formatters.format_bytes(entry.vram.rgba8_mipmapped_bytes),
                Formatters.format_bytes(entry.vram.bc7_bytes),
                Formatters.format_bytes(entry.vram.etc2_bytes),
              ]
            end
            Formatters.print_table(stdout, headers, rows)
            stdout.puts ""
            stdout.puts "Total (#{report.files.size} files): Disk #{Formatters.format_bytes(report.total_disk_bytes)} | RGBA8+Mips #{Formatters.format_bytes(report.total_vram.rgba8_mipmapped_bytes)} | BC7 #{Formatters.format_bytes(report.total_vram.bc7_bytes)} | ETC2 #{Formatters.format_bytes(report.total_vram.etc2_bytes)}"
          end

          0
        end
      end
    end
  end
end
