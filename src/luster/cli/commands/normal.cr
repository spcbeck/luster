require "option_parser"

module Luster
  module CLI
    module Commands
      module Normal
        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          output_path : String? = nil
          flip_y = false
          renormalize = false
          from_height = false
          strength = 1.0_f32
          height_filter = Transforms::Normal::HeightFilter::Sobel
          wrap = false
          blend_detail_path : String? = nil
          detail_strength = 1.0_f32
          strict = false
          explicit_format : Format? = nil
          quality = 90
          bit_depth = 8
          lossless : Bool? = nil
          png_compression = PngCompression::Default
          decode_limits = Formatters::DecodeLimitArgs.new
          show_help = false
          positionals = [] of String

          parser = OptionParser.new do |opt_parser|
            opt_parser.banner = "Usage: luster normal <input> -o <out> [options]"
            opt_parser.on("-o FILE", "--output FILE", "Output image path") { |v| output_path = v }
            opt_parser.on("--flip-y", "Flip green channel (DirectX Y- <-> OpenGL Y+)") { flip_y = true }
            opt_parser.on("--renormalize", "Normalize normal vectors to unit length") { renormalize = true }
            opt_parser.on("--from-height", "Generate tangent-space OpenGL normal map from heightmap") { from_height = true }
            opt_parser.on("--strength VAL", "Height-to-normal slope strength (default 1.0)") { |v| strength = v.to_f32 }
            opt_parser.on("--filter NAME", "Height gradient filter: sobel (default) or scharr") { |v| height_filter = Transforms::Normal::HeightFilter.parse(v) }
            opt_parser.on("--wrap", "Wrap coordinates across image edges when computing height gradients") { wrap = true }
            opt_parser.on("--blend-detail FILE", "Blend a detail normal map onto input using RNM") { |v| blend_detail_path = v }
            opt_parser.on("--detail-strength VAL", "Detail normal blend strength (default 1.0)") { |v| detail_strength = v.to_f32 }
            opt_parser.on("--strict", "Error if detail normal dimensions differ from base") { strict = true }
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
            img = Luster.read(positionals[0], color_space: ColorSpace::Linear)
            warnings = [] of String

            if from_height
              img = Transforms::Normal.from_height(img, strength: strength, filter: height_filter, wrap: wrap)
            end
            if flip_y
              Transforms::Normal.flip_y!(img)
            end
            if detail_path = blend_detail_path
              detail = Luster.read(detail_path, color_space: ColorSpace::Linear)
              img = Transforms::Normal.blend_detail(img, detail, strength: detail_strength, strict: strict, warnings: warnings)
            end
            if renormalize
              Transforms::Normal.renormalize!(img)
            end

            warnings.each { |w| stderr.puts "Warning: #{w}" }
            fmt = Formatters.resolve_output_format(out_file, explicit_format)
            Luster.write(out_file, img, format: fmt, quality: quality, bit_depth: bit_depth, lossless: lossless, png_compression: png_compression)
            stdout.puts "Wrote #{out_file} (#{img.width}x#{img.height}, #{fmt.label})"
          end
          0
        end
      end
    end
  end
end
