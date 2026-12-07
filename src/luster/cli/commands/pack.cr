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
          strict = false
          show_help = false

          parser = OptionParser.new do |p|
            p.banner = "Usage: luster pack -o <out> [options]"
            p.on("-o FILE", "--output FILE", "Output image path") { |v| output_path = v }
            p.on("--r SRC", "Red channel source (file[:r|g|b|a|luma] or float)") { |v| r_spec = v }
            p.on("--g SRC", "Green channel source (file[:r|g|b|a|luma] or float)") { |v| g_spec = v }
            p.on("--b SRC", "Blue channel source (file[:r|g|b|a|luma] or float)") { |v| b_spec = v }
            p.on("--a SRC", "Alpha channel source (file[:r|g|b|a|luma] or float)") { |v| a_spec = v }
            p.on("--invert-r", "Invert red channel (1 - x)") { invert_r = true }
            p.on("--invert-g", "Invert green channel (1 - x)") { invert_g = true }
            p.on("--invert-b", "Invert blue channel (1 - x)") { invert_b = true }
            p.on("--invert-a", "Invert alpha channel (1 - x)") { invert_a = true }
            p.on("--orm", "Pack ORM texture (R=AO, G=Roughness, B=Metallic)") { orm_mode = true }
            p.on("--ao FILE", "Ambient Occlusion map (ORM mode)") { |v| ao_path = v }
            p.on("--rough FILE", "Roughness map (ORM mode)") { |v| rough_path = v }
            p.on("--gloss FILE", "Glossiness map, auto-inverted into Roughness (ORM mode)") { |v| gloss_path = v }
            p.on("--metal FILE", "Metallic map (ORM mode)") { |v| metal_path = v }
            p.on("--size SPEC", "Target size: WxH or max square/edge size") do |v|
              if v.downcase.includes?('x')
                parts = v.downcase.split('x', 2)
                width = parts[0].to_i32
                height = parts[1].to_i32
              else
                max_size = v.to_i32
              end
            end
            p.on("--format FMT", "Output format: png (default), webp, jpg, tga") { |v| explicit_format = Format.parse(v) }
            p.on("--quality Q", "JPEG quality 1-100 (default 90)") { |v| quality = v.to_i32 }
            p.on("--strict", "Error on mismatched input dimensions instead of resampling") { strict = true }
            p.on("-h", "--help", "Show help") { show_help = true }
          end

          parser.parse(args)
          if show_help
            stdout.puts parser
            return 0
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
                     r_src = r_spec ? Transforms::Pack::ChannelSource.parse_spec(r_spec.not_nil!, ColorSpace::Linear, invert_r) : Transforms::Pack::ChannelSource.constant(0.0_f32, invert_r)
                     g_src = g_spec ? Transforms::Pack::ChannelSource.parse_spec(g_spec.not_nil!, ColorSpace::Linear, invert_g) : Transforms::Pack::ChannelSource.constant(0.0_f32, invert_g)
                     b_src = b_spec ? Transforms::Pack::ChannelSource.parse_spec(b_spec.not_nil!, ColorSpace::Linear, invert_b) : Transforms::Pack::ChannelSource.constant(0.0_f32, invert_b)
                     a_src = a_spec ? Transforms::Pack::ChannelSource.parse_spec(a_spec.not_nil!, ColorSpace::Linear, invert_a) : Transforms::Pack::ChannelSource.constant(1.0_f32, invert_a)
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
          Luster.write(out_file, result, format: fmt, quality: quality)
          stdout.puts "Wrote #{out_file} (#{result.width}x#{result.height}, #{fmt.label})"
          0
        end
      end
    end
  end
end
