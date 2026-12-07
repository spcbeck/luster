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
          show_help = false
          positionals = [] of String

          parser = OptionParser.new do |p|
            p.banner = "Usage: luster normal <input> -o <out> [options]"
            p.on("-o FILE", "--output FILE", "Output image path") { |v| output_path = v }
            p.on("--flip-y", "Flip green channel (DirectX Y- <-> OpenGL Y+)") { flip_y = true }
            p.on("--renormalize", "Normalize normal vectors to unit length") { renormalize = true }
            p.on("--from-height", "Generate tangent-space OpenGL normal map from heightmap") { from_height = true }
            p.on("--strength VAL", "Height-to-normal slope strength (default 1.0)") { |v| strength = v.to_f32 }
            p.on("--filter NAME", "Height gradient filter: sobel (default) or scharr") { |v| height_filter = Transforms::Normal::HeightFilter.parse(v) }
            p.on("--wrap", "Wrap coordinates across image edges when computing height gradients") { wrap = true }
            p.on("--blend-detail FILE", "Blend a detail normal map onto input using RNM") { |v| blend_detail_path = v }
            p.on("--detail-strength VAL", "Detail normal blend strength (default 1.0)") { |v| detail_strength = v.to_f32 }
            p.on("--strict", "Error if detail normal dimensions differ from base") { strict = true }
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

          img = Luster.read(positionals[0], color_space: ColorSpace::Linear)
          warnings = [] of String

          if from_height
            img = Transforms::Normal.from_height(img, strength: strength, filter: height_filter, wrap: wrap)
          end
          if flip_y
            img = Transforms::Normal.flip_y(img)
          end
          if detail_path = blend_detail_path
            detail = Luster.read(detail_path, color_space: ColorSpace::Linear)
            img = Transforms::Normal.blend_detail(img, detail, strength: detail_strength, strict: strict, warnings: warnings)
          end
          if renormalize
            img = Transforms::Normal.renormalize(img)
          end

          warnings.each { |w| stderr.puts "Warning: #{w}" }
          fmt = Formatters.resolve_output_format(out_file, explicit_format)
          Luster.write(out_file, img, format: fmt, quality: quality)
          stdout.puts "Wrote #{out_file} (#{img.width}x#{img.height}, #{fmt.label})"
          0
        end
      end
    end
  end
end
