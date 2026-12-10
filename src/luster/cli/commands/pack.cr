require "option_parser"

module Luster
  module CLI
    module Commands
      module Pack
        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          output_path : String? = nil
          r_spec : String? = nil
          g_spec : String? = nil
          b_spec : String? = nil
          a_spec : String? = nil
          invert_r = false
          invert_g = false
          invert_b = false
          invert_a = false

          orm_mode = false
          ao_path : String? = nil
          rough_path : String? = nil
          gloss_path : String? = nil
          metal_path : String? = nil

          width : Int32? = nil
          height : Int32? = nil
          max_size : Int32? = nil
          explicit_format : Format? = nil
          quality = 90
          bit_depth = 8
          lossless : Bool? = nil
          strict = false
          show_help = false
          positionals = [] of String

          parser = OptionParser.new do |opt_parser|
            opt_parser.banner = "Usage: luster pack -o <out> [options]"
            opt_parser.on("-o FILE", "--output FILE", "Output image path") { |v| output_path = v }
            opt_parser.on("--r SRC", "Red channel source (file[:r|g|b|a|luma] or float)") { |v| r_spec = v }
            opt_parser.on("--g SRC", "Green channel source (file[:r|g|b|a|luma] or float)") { |v| g_spec = v }
            opt_parser.on("--b SRC", "Blue channel source (file[:r|g|b|a|luma] or float)") { |v| b_spec = v }
            opt_parser.on("--a SRC", "Alpha channel source (file[:r|g|b|a|luma] or float)") { |v| a_spec = v }
            opt_parser.on("--invert-r", "Invert red channel (1 - x)") { invert_r = true }
            opt_parser.on("--invert-g", "Invert green channel (1 - x)") { invert_g = true }
            opt_parser.on("--invert-b", "Invert blue channel (1 - x)") { invert_b = true }
            opt_parser.on("--invert-a", "Invert alpha channel (1 - x)") { invert_a = true }
            opt_parser.on("--orm", "Pack ORM texture (R=AO, G=Roughness, B=Metallic)") { orm_mode = true }
            opt_parser.on("--ao FILE", "Ambient Occlusion map (ORM mode)") { |v| ao_path = v }
            opt_parser.on("--rough FILE", "Roughness map (ORM mode)") { |v| rough_path = v }
            opt_parser.on("--gloss FILE", "Glossiness map, auto-inverted into Roughness (ORM mode)") { |v| gloss_path = v }
            opt_parser.on("--metal FILE", "Metallic map (ORM mode)") { |v| metal_path = v }
            opt_parser.on("--size SPEC", "Target size: WxH or max square/edge size") do |v|
              if v.downcase.includes?('x')
                parts = v.downcase.split('x', 2)
                width = parts[0].to_i32
                height = parts[1].to_i32
              else
                max_size = v.to_i32
              end
            end
            opt_parser.on("--format FMT", "Output format: png (default), webp, jpg, tga, hdr, ktx2, dds") { |v| explicit_format = Format.parse(v) }
            opt_parser.on("--quality Q", "JPEG/WebP quality 1-100 (default 90)") { |v| quality = v.to_i32 }
            opt_parser.on("--lossless", "Force lossless VP8L encoding for WebP output") { lossless = true }
            opt_parser.on("--lossy", "Force lossy VP8 encoding for WebP output") { lossless = false }
            opt_parser.on("--bit-depth BITS", "PNG bit depth: 8 (default) or 16") { |v| bit_depth = v.to_i32 }
            opt_parser.on("--strict", "Error on mismatched input dimensions instead of resampling") { strict = true }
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

          unless positionals.empty?
            stderr.puts "Error: unexpected positional argument(s): #{positionals.join(", ")}"
            stderr.puts parser
            return 1
          end

          out_file = output_path
          if out_file.nil? || out_file.empty?
            stderr.puts "Error: -o <out> is required"
            stderr.puts parser
            return 1
          end

          warnings = [] of String
          result = if orm_mode
                     ao_img = ao_path.try { |path| Luster.read(path, color_space: ColorSpace::Linear) }
                     rough_img = rough_path.try { |path| Luster.read(path, color_space: ColorSpace::Linear) }
                     gloss_img = gloss_path.try { |path| Luster.read(path, color_space: ColorSpace::Linear) }
                     metal_img = metal_path.try { |path| Luster.read(path, color_space: ColorSpace::Linear) }
                     Transforms::Pack.orm(
                       ao: ao_img,
                       roughness: rough_img,
                       glossiness: gloss_img,
                       metallic: metal_img,
                       width: width,
                       height: height,
                       max_size: max_size,
                       strict: strict,
                       warnings: warnings
                     )
                   else
                     if r_spec.nil? && g_spec.nil? && b_spec.nil? && a_spec.nil?
                       stderr.puts "Error: specify --orm or at least one channel source (--r/--g/--b/--a)"
                       return 1
                     end
                     decoded_cache = {} of {String, ColorSpace} => Image
                     r_src = resolve_channel_source(r_spec, 0.0_f32, invert_r, decoded_cache)
                     g_src = resolve_channel_source(g_spec, 0.0_f32, invert_g, decoded_cache)
                     b_src = resolve_channel_source(b_spec, 0.0_f32, invert_b, decoded_cache)
                     a_src = resolve_channel_source(a_spec, 1.0_f32, invert_a, decoded_cache)
                     Transforms::Pack.call(
                       r: r_src,
                       g: g_src,
                       b: b_src,
                       a: a_src,
                       width: width,
                       height: height,
                       max_size: max_size,
                       strict: strict,
                       warnings: warnings
                     )
                   end

          warnings.each { |w| stderr.puts "Warning: #{w}" }
          fmt = Formatters.resolve_output_format(out_file, explicit_format)
          Luster.write(out_file, result, format: fmt, quality: quality, bit_depth: bit_depth, lossless: lossless)
          stdout.puts "Wrote #{out_file} (#{result.width}x#{result.height}, #{fmt.label})"
          0
        end

        private def self.resolve_channel_source(
          spec : String?,
          default_constant : Float32,
          invert : Bool,
          decoded_cache : Hash({String, ColorSpace}, Image),
        ) : Transforms::Pack::ChannelSource
          if s = spec
            parse_channel_spec(s, ColorSpace::Linear, invert, decoded_cache)
          else
            Transforms::Pack::ChannelSource.constant(default_constant, invert)
          end
        end

        private def self.parse_channel_spec(
          spec : String,
          color_space : ColorSpace = ColorSpace::Linear,
          invert : Bool = false,
          decoded_cache : Hash({String, ColorSpace}, Image)? = nil,
        ) : Transforms::Pack::ChannelSource
          trimmed = spec.strip
          if val = trimmed.to_f32?
            raise ValidationError.new("Channel constant '#{spec}' must be in [0.0, 1.0]") if val < 0.0_f32 || val > 1.0_f32
            return Transforms::Pack::ChannelSource.constant(val, invert)
          end

          path = trimmed
          selector = Transforms::Pack::ChannelSelector::Luma
          if colon_idx = trimmed.rindex(':')
            suffix = trimmed[(colon_idx + 1)..]
            if parsed_sel = Transforms::Pack::ChannelSelector.parse?(suffix)
              path = trimmed[0...colon_idx]
              selector = parsed_sel
            end
          end

          img = if cache = decoded_cache
                  key = {File.expand_path(path), color_space}
                  cache[key] ||= Luster.read(path, color_space: color_space)
                else
                  Luster.read(path, color_space: color_space)
                end
          Transforms::Pack::ChannelSource.from_image(img, selector, invert)
        end
      end
    end
  end
end
