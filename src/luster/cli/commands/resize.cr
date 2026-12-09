require "option_parser"

module Luster
  module CLI
    module Commands
      module Resize
        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          output_path : String? = nil
          width : Int32? = nil
          height : Int32? = nil
          max_size : Int32? = nil
          color_space = ColorSpace::SRGB
          normal_mode = false
          filter = Transforms::Resize::Filter::Lanczos
          bleed = false
          bleed_radius = 8
          explicit_format : Format? = nil
          quality = 90
          bit_depth = 8
          show_help = false
          positionals = [] of String

          parser = OptionParser.new do |opt_parser|
            opt_parser.banner = "Usage: luster resize <input> -o <out> [options]"
            opt_parser.on("-o FILE", "--output FILE", "Output image path") { |v| output_path = v }
            opt_parser.on("--width PX", "Target width in pixels") { |v| width = v.to_i32 }
            opt_parser.on("--height PX", "Target height in pixels") { |v| height = v.to_i32 }
            opt_parser.on("--max-size PX", "Downscale largest edge to PX preserving aspect ratio") { |v| max_size = v.to_i32 }
            opt_parser.on("--color-space CS", "Input/output color space: srgb (default) or linear") { |v| color_space = ColorSpace.parse(v) }
            opt_parser.on("--normal", "Normal-map mode (forces linear + post-resize renormalization)") { normal_mode = true }
            opt_parser.on("--filter NAME", "Resampling filter: lanczos (default), bicubic, bilinear, box") { |v| filter = Transforms::Resize::Filter.parse(v) }
            opt_parser.on("--bleed", "Apply alpha-edge bleed before resizing") { bleed = true }
            opt_parser.on("--bleed-radius PX", "Alpha-edge bleed radius (default 8)") { |v| bleed_radius = v.to_i32 }
            opt_parser.on("--format FMT", "Output format: png (default), webp, jpg, tga, hdr, ktx2, dds") { |v| explicit_format = Format.parse(v) }
            opt_parser.on("--quality Q", "JPEG/WebP quality 1-100 (default 90)") { |v| quality = v.to_i32 }
            opt_parser.on("--bit-depth BITS", "PNG bit depth: 8 (default) or 16") { |v| bit_depth = v.to_i32 }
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

          cs = normal_mode ? ColorSpace::Linear : color_space
          img = Luster.read(positionals[0], color_space: cs)
          result = Transforms::Resize.call(
            img,
            width: width,
            height: height,
            max_size: max_size,
            filter: filter,
            normal_map: normal_mode,
            bleed: bleed,
            bleed_radius: bleed_radius
          )

          fmt = Formatters.resolve_output_format(out_file, explicit_format)
          Luster.write(out_file, result, format: fmt, quality: quality, bit_depth: bit_depth)
          stdout.puts "Wrote #{out_file} (#{result.width}x#{result.height}, #{fmt.label})"
          0
        end
      end
    end
  end
end
