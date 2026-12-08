require "option_parser"

module Luster
  module CLI
    module Commands
      module Cook
        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          output_dir : String? = nil
          target : Target? = nil
          res_root : String? = nil
          max_size : Int32? = nil
          explicit_format : Format? = nil
          quality : Int32? = nil
          filter : Transforms::Resize::Filter? = nil
          normal_convention : PBR::NormalConvention? = nil
          bleed : Bool? = nil
          bleed_radius : Int32? = nil
          emit_material : Bool? = nil
          strict : Bool? = nil
          mips : Bool? = nil
          pixel_format : GPUPixelFormat? = nil
          supercompression : Codec::KTX2::Supercompression? = nil
          bit_depth : Int32? = nil
          recursive = false
          force = false
          jobs = 4
          show_help = false
          positionals = [] of String

          parser = OptionParser.new do |opt_parser|
            opt_parser.banner = "Usage: luster cook [dir_or_manifest] [options]"
            opt_parser.on("-o DIR", "--output DIR", "Output directory (folder mode)") { |v| output_dir = v }
            opt_parser.on("-r", "--recursive", "Recursively discover PBR sets in subdirectories (folder mode)") { recursive = true }
            opt_parser.on("--target TARGET", "Target preset (godot4)") { |v| target = Target.parse(v) }
            opt_parser.on("--res-root DIR", "Godot project root for res:// paths") { |v| res_root = v }
            opt_parser.on("--max-size PX", "Maximum texture dimension in pixels") { |v| max_size = v.to_i32 }
            opt_parser.on("--format FMT", "Output format: png (default), webp, jpg, tga, hdr, ktx2, dds") { |v| explicit_format = Format.parse(v) }
            opt_parser.on("--quality Q", "JPEG quality 1-100 (default 90)") { |v| quality = v.to_i32 }
            opt_parser.on("--filter NAME", "Resize filter: lanczos (default), bicubic, bilinear, box") { |v| filter = Transforms::Resize::Filter.parse(v) }
            opt_parser.on("--normal-convention MODE", "Normal map convention: auto (default), gl, dx") { |v| normal_convention = PBR::NormalConvention.parse(v) }
            opt_parser.on("--bleed", "Apply alpha-edge bleed to albedo textures") { bleed = true }
            opt_parser.on("--bleed-radius PX", "Alpha-edge bleed radius (default 8)") { |v| bleed_radius = v.to_i32 }
            opt_parser.on("--no-material", "Skip emitting Godot .tres material files") { emit_material = false }
            opt_parser.on("--strict", "Error on mismatched PBR channel dimensions") { strict = true }
            opt_parser.on("--mips", "Generate mipmap chains when outputting KTX2 or DDS containers") { mips = true }
            opt_parser.on("--pixel-format FMT", "GPU container pixel format: rgba8, rgba8_srgb, rgba16f, rgba32f") { |v| pixel_format = GPUPixelFormat.parse(v) }
            opt_parser.on("--supercompression MODE", "KTX2 supercompression: none (default) or zlib") { |v| supercompression = Codec::KTX2::Supercompression.parse(v) }
            opt_parser.on("--bit-depth BITS", "PNG bit depth: 8 (default) or 16") { |v| bit_depth = v.to_i32 }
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
                      manifest.execute(
                        manifest_path: source,
                        force: force,
                        jobs: jobs,
                        override_target: target,
                        override_res_root: res_root,
                        override_max_size: max_size,
                        override_format: explicit_format,
                        override_quality: quality,
                        override_filter: filter,
                        override_normal_convention: normal_convention,
                        override_bleed: bleed,
                        override_bleed_radius: bleed_radius,
                        override_emit_material: emit_material,
                        override_strict: strict,
                        override_mips: mips,
                        override_pixel_format: pixel_format,
                        override_supercompression: supercompression,
                        override_bit_depth: bit_depth
                      )
                    elsif Dir.exists?(source)
                      out_dir = output_dir
                      if out_dir.nil? || out_dir.empty?
                        stderr.puts "Error: -o <out_dir> is required when cooking a directory"
                        stderr.puts parser
                        return 1
                      end
                      resolved_format = explicit_format
                      resolved_quality = quality
                      resolved_filter = filter
                      resolved_norm = normal_convention
                      resolved_bleed = bleed
                      resolved_bleed_radius = bleed_radius
                      resolved_emit = emit_material
                      resolved_strict = strict
                      resolved_mips = mips
                      resolved_pf = pixel_format
                      resolved_sc = supercompression
                      resolved_bit_depth = bit_depth
                      options = PBR::CookOptions.new(
                        output_dir: out_dir,
                        target: target,
                        res_root: res_root,
                        max_size: max_size,
                        format: resolved_format.nil? ? Format::PNG : resolved_format,
                        quality: resolved_quality.nil? ? 90 : resolved_quality,
                        filter: resolved_filter.nil? ? Transforms::Resize::Filter::Lanczos : resolved_filter,
                        normal_convention: resolved_norm.nil? ? PBR::NormalConvention::Auto : resolved_norm,
                        bleed: resolved_bleed.nil? ? false : resolved_bleed,
                        bleed_radius: resolved_bleed_radius.nil? ? 8 : resolved_bleed_radius,
                        emit_material: resolved_emit.nil? ? true : resolved_emit,
                        strict: resolved_strict.nil? ? false : resolved_strict,
                        force: force,
                        jobs: jobs,
                        mips: resolved_mips.nil? ? false : resolved_mips,
                        pixel_format: resolved_pf,
                        supercompression: resolved_sc.nil? ? Codec::KTX2::Supercompression::None : resolved_sc,
                        bit_depth: resolved_bit_depth.nil? ? 8 : resolved_bit_depth
                      )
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
