require "option_parser"

module Luster
  module CLI
    module Commands
      module Mips
        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          output_path : String? = nil
          max_levels : Int32? = nil
          filter = Transforms::Resize::Filter::Lanczos
          color_space : ColorSpace? = nil
          normal_mode = false
          bleed = false
          bleed_radius = 8
          strip = false
          pixel_format : GPUPixelFormat? = nil
          supercompression = Codec::KTX2::Supercompression::None
          explicit_format : Format? = nil
          quality = 90
          show_help = false
          positionals = [] of String

          parser = OptionParser.new do |opt_parser|
            opt_parser.banner = "Usage: luster mips <input> -o <out> [options]"
            opt_parser.on("-o PATH", "--output PATH", "Output file (.ktx2/.dds/strip) or directory/prefix") { |v| output_path = v }
            opt_parser.on("--levels N", "Maximum mipmap levels to generate") { |v| max_levels = v.to_i32 }
            opt_parser.on("--filter NAME", "Resampling filter: lanczos (default), bicubic, bilinear, box") { |v| filter = Transforms::Resize::Filter.parse(v) }
            opt_parser.on("--color-space CS", "Input color space: srgb, linear, or hdr") { |v| color_space = ColorSpace.parse(v) }
            opt_parser.on("--normal", "Normal-map mode (forces linear + renormalizes every mip)") { normal_mode = true }
            opt_parser.on("--bleed", "Apply alpha-edge bleed to level 0 before generating mips") { bleed = true }
            opt_parser.on("--bleed-radius PX", "Alpha-edge bleed radius (default 8)") { |v| bleed_radius = v.to_i32 }
            opt_parser.on("--strip", "Pack all mip levels side-by-side into a single horizontal strip image") { strip = true }
            opt_parser.on("--pixel-format FMT", "GPU container pixel format: rgba8, rgba8_srgb, rgba16f, rgba32f") { |v| pixel_format = GPUPixelFormat.parse(v) }
            opt_parser.on("--supercompression MODE", "KTX2 supercompression: none (default) or zlib") { |v| supercompression = Codec::KTX2::Supercompression.parse(v) }
            opt_parser.on("--format FMT", "Output format: png, hdr, webp, jpg, tga, ktx2, dds") { |v| explicit_format = Format.parse(v) }
            opt_parser.on("--quality Q", "JPEG quality 1-100 (default 90)") { |v| quality = v.to_i32 }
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

          out_target = output_path
          if out_target.nil? || out_target.empty?
            stderr.puts "Error: -o <out> is required"
            stderr.puts parser
            return 1
          end

          in_path = positionals[0]
          cs = normal_mode ? ColorSpace::Linear : color_space
          img = Luster.read(in_path, color_space: cs)

          levels = Transforms::Mips.generate(
            img,
            max_levels: max_levels,
            filter: filter,
            normal_map: normal_mode,
            bleed: bleed,
            bleed_radius: bleed_radius
          )

          out_fmt = explicit_format || Format.from_extension?(out_target)

          if strip
            fmt = out_fmt || Format::PNG
            strip_img = Transforms::Mips.to_strip(levels)
            if fmt.gpu_container?
              Luster.write_gpu_container(
                out_target,
                [[strip_img]],
                format: fmt,
                pixel_format: pixel_format,
                supercompression: supercompression
              )
            else
              if pixel_format || !supercompression.none?
                stderr.puts "Warning: --pixel-format/--supercompression are ignored for non-container format '#{fmt.label}'"
              end
              Luster.write(out_target, strip_img, format: fmt, quality: quality)
            end
            stdout.puts "Wrote mip strip #{out_target} (#{strip_img.width}x#{strip_img.height}, #{levels.size} levels, #{fmt.label})"
            return 0
          end

          if out_fmt && out_fmt.gpu_container?
            packed = levels.map { |lvl| [lvl] }
            Luster.write_gpu_container(
              out_target,
              packed,
              format: out_fmt,
              pixel_format: pixel_format,
              supercompression: supercompression
            )
            stdout.puts "Wrote #{out_target} (#{img.width}x#{img.height}, #{levels.size} mip levels, #{out_fmt.label})"
            return 0
          end

          # Individual mip files
          fmt = out_fmt || (img.color_space.hdr? ? Format::HDR : Format::PNG)
          if pixel_format || !supercompression.none?
            stderr.puts "Warning: --pixel-format/--supercompression are ignored for non-container format '#{fmt.label}'"
          end
          in_stem = File.basename(in_path, File.extname(in_path))

          out_dir, stem = if File.extname(out_target).empty?
                            {out_target, in_stem}
                          else
                            {File.dirname(out_target), File.basename(out_target, File.extname(out_target))}
                          end
          Luster.mkdir_p(out_dir)

          levels.each_with_index do |lvl, idx|
            mip_path = File.join(out_dir, "#{stem}_mip#{idx}#{fmt.extension}")
            Luster.write(mip_path, lvl, format: fmt, quality: quality)
          end

          stdout.puts "Wrote #{levels.size} mip levels to #{out_dir}/#{stem}_mip0..#{levels.size - 1}#{fmt.extension}"
          0
        end
      end
    end
  end
end
