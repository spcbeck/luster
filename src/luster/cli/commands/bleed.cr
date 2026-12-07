require "option_parser"

module Luster
  module CLI
    module Commands
      module Bleed
        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          output_path : String? = nil
          radius = 8
          color_space = ColorSpace::SRGB
          explicit_format : Format? = nil
          quality = 90
          show_help = false
          positionals = [] of String

          parser = OptionParser.new do |p|
            p.banner = "Usage: luster bleed <input> -o <out> [options]"
            p.on("-o FILE", "--output FILE", "Output image path") { |v| output_path = v }
            p.on("--radius PX", "Dilation radius in pixels (default 8)") { |v| radius = v.to_i32 }
            p.on("--color-space CS", "Input/output color space: srgb (default) or linear") { |v| color_space = ColorSpace.parse(v) }
            p.on("--format FMT", "Output format: png (default), webp, jpg, tga") { |v| explicit_format = Format.parse(v) }
            p.on("--quality Q", "JPEG quality 1-100 (default 90)") { |v| quality = v.to_i32 }
            p.on("-h", "--help", "Show help") { show_help = true }
            p.unknown_args do |remaining|
              positionals.concat(remaining)
            end
          end

          parser.parse(args)
          if show_help
            stdout.puts parser
            return 0
          end

          if positionals.size != 1
            stderr.puts "Error: provide exactly one input image"
            stderr.puts parser
            return 1
          end

          out_file = output_path
          if out_file.nil? || out_file.empty?
            stderr.puts "Error: -o <out> is required"
            stderr.puts parser
            return 1
          end

          img = Luster.read(positionals[0], color_space: color_space)
          result = Transforms::Bleed.call(img, radius: radius)
          fmt = Formatters.resolve_output_format(out_file, explicit_format)
          Luster.write(out_file, result, format: fmt, quality: quality)
          stdout.puts "Wrote #{out_file} (#{result.width}x#{result.height}, #{fmt.label})"
          0
        end
      end
    end
  end
end
