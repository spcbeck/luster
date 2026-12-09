require "option_parser"

module Luster
  module CLI
    module Commands
      module Cook
        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          output_dir : String? = nil
          overrides = PBR::CookOverrides.new
          recursive = false
          force = false
          jobs = 4
          show_help = false
          positionals = [] of String

          parser = OptionParser.new do |opt_parser|
            opt_parser.banner = "Usage: luster cook [dir_or_manifest] [options]"
            opt_parser.on("-o DIR", "--output DIR", "Output directory (folder mode)") { |v| output_dir = v }
            opt_parser.on("-r", "--recursive", "Recursively discover PBR sets in subdirectories (folder mode)") { recursive = true }
            opt_parser.on("--target TARGET", "Target preset (godot4)") { |v| overrides.target = Target.parse(v) }
            opt_parser.on("--res-root DIR", "Godot project root for res:// paths") { |v| overrides.res_root = v }
            opt_parser.on("--max-size PX", "Maximum texture dimension in pixels") { |v| overrides.max_size = v.to_i32 }
            opt_parser.on("--format FMT", "Output format: png (default), webp, jpg, tga, hdr, ktx2, dds") { |v| overrides.format = Format.parse(v) }
            opt_parser.on("--quality Q", "JPEG/WebP quality 1-100 (default 90)") { |v| overrides.quality = v.to_i32 }
            opt_parser.on("--filter NAME", "Resize filter: lanczos (default), bicubic, bilinear, box") { |v| overrides.filter = Transforms::Resize::Filter.parse(v) }
            opt_parser.on("--normal-convention MODE", "Normal map convention: auto (default), gl, dx") { |v| overrides.normal_convention = PBR::NormalConvention.parse(v) }
            opt_parser.on("--bleed", "Apply alpha-edge bleed to albedo textures") { overrides.bleed = true }
            opt_parser.on("--bleed-radius PX", "Alpha-edge bleed radius (default 8)") { |v| overrides.bleed_radius = v.to_i32 }
            opt_parser.on("--no-material", "Skip emitting Godot .tres material files") { overrides.emit_material = false }
            opt_parser.on("--strict", "Error on mismatched PBR channel dimensions") { overrides.strict = true }
            opt_parser.on("--mips", "Generate mipmap chains when outputting KTX2 or DDS containers") { overrides.mips = true }
            opt_parser.on("--pixel-format FMT", "GPU container pixel format: rgba8, rgba8_srgb, rgba16f, rgba32f") { |v| overrides.pixel_format = GPUPixelFormat.parse(v) }
            opt_parser.on("--supercompression MODE", "KTX2 supercompression: none (default) or zlib") { |v| overrides.supercompression = Codec::KTX2::Supercompression.parse(v) }
            opt_parser.on("--bit-depth BITS", "PNG bit depth: 8 (default) or 16") { |v| overrides.bit_depth = v.to_i32 }
            opt_parser.on("--force", "Ignore incremental build cache and recook all sets") { force = true }
            opt_parser.on("--jobs N", "Number of concurrent fiber workers (default 4)") { |v| jobs = Math.max(1, v.to_i32) }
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

          source = positionals[0]? || (File.file?("luster.yml") ? "luster.yml" : ".")
          if positionals.size > 1
            stderr.puts "Error: expected at most one directory or manifest path"
            return 1
          end

          results = if File.file?(source)
                      manifest = PBR::Manifest.load(source)
                      manifest.execute(source, overrides, force: force, jobs: jobs)
                    elsif Dir.exists?(source)
                      out_dir = output_dir
                      if out_dir.nil? || out_dir.empty?
                        stderr.puts "Error: -o <out_dir> is required when cooking a directory"
                        stderr.puts parser
                        return 1
                      end
                      options = overrides.to_cook_options(out_dir, force: force, jobs: jobs)
                      PBR::Runner.cook_directory(source, options, recursive: recursive)
                    else
                      stderr.puts "Error: '#{source}' does not exist"
                      return 1
                    end

          results.each do |res|
            res.warnings.each { |warning| stderr.puts "Warning: #{warning}" }
            status = res.skipped? ? "SKIP (cached)" : "COOKED"
            stdout.puts "#{status} #{res.name} -> #{res.outputs.join(", ")}"
          end

          0
        end
      end
    end
  end
end
