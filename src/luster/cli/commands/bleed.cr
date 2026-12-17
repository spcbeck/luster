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
          bit_depth = 8
          lossless : Bool? = nil
          png_compression = PngCompression::Default
          decode_limits = Formatters::DecodeLimitArgs.new
          show_help = false
          positionals = [] of String

          parser = OptionParser.new do |opt_parser|
            opt_parser.banner = "Usage: luster bleed <input> -o <out> [options]"
            opt_parser.on("-o FILE", "--output FILE", "Output image path") { |v| output_path = v }
            opt_parser.on("--radius PX", "Dilation radius in pixels (default 8)") { |v| radius = v.to_i32 }
            opt_parser.on("--color-space CS", "Input/output color space: srgb (default) or linear") { |v| color_space = ColorSpace.parse(v) }
            opt_parser.on("--format FMT", "Output format: png (default), webp, jpg, tga, hdr, ktx2, dds") { |v| explicit_format = Format.parse(v) }
            opt_parser.on("--quality Q", "JPEG/WebP quality 1-100 (default 90)") { |v| quality = v.to_i32 }
            opt_parser.on("--lossless", "Force lossless VP8L encoding for WebP output") { lossless = true }
            opt_parser.on("--lossy", "Force lossy VP8 encoding for WebP output") { lossless = false }
            opt_parser.on("--bit-depth BITS", "PNG bit depth: 8 (default) or 16") { |v| bit_depth = v.to_i32 }
            opt_parser.on("--png-compression MODE", "PNG compression: default, fast, best, or none") { |v| png_compression = PngCompression.parse(v) }
            decode_limits.register(opt_parser)
            opt_parser.on("-h", "--help", "Show help") { show_help = true }
            opt_parser.unknown_args do |remaining|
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

          decode_limits.with_limits do
            img = Luster.read(positionals[0], color_space: color_space)
            result = Transforms::Bleed.call(img, radius: radius)
            fmt = Formatters.resolve_output_format(out_file, explicit_format)
            Luster.write(out_file, result, format: fmt, quality: quality, bit_depth: bit_depth, lossless: lossless, png_compression: png_compression)
            stdout.puts "Wrote #{out_file} (#{result.width}x#{result.height}, #{fmt.label})"
          end
          0
        end
      end
    end
  end
end
