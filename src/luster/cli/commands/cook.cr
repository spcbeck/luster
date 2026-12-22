require "json"
require "option_parser"

module Luster
  module CLI
    module Commands
      module Cook
        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          output_dir : String? = nil
          config_path : String? = nil
          overrides = PBR::CookOverrides.new
          in_place = false
          recursive = false
          force = false
          jobs = 4
          json_output = false
          decode_limits = Formatters::DecodeLimitArgs.new
          show_help = false
          positionals = [] of String

          parser = OptionParser.new do |opt_parser|
            opt_parser.banner = "Usage: luster cook [dir_or_manifest] [options]"
            opt_parser.on("-o DIR", "--output DIR", "Output directory (folder mode)") { |v| output_dir = v }
            opt_parser.on("--in-place", "Process discovered textures in place atomically (folder mode)") { in_place = true }
            opt_parser.on("--config PATH", "YAML/JSON glob-rule pipeline config (folder mode)") { |v| config_path = v }
            opt_parser.on("-r", "--recursive", "Recursively discover PBR sets in subdirectories (folder mode)") { recursive = true }
            opt_parser.on("--include-unmatched", "Discover unrecognized raster files as generic linear data maps") { overrides.include_unmatched = true }
            opt_parser.on("--target TARGET", "Target preset (godot4)") { |v| overrides.target = Target.parse(v) }
            opt_parser.on("--res-root DIR", "Godot project root for res:// paths") { |v| overrides.res_root = v }
            opt_parser.on("--max-size PX", "Maximum texture dimension in pixels") { |v| overrides.max_size = v.to_i32 }
            opt_parser.on("--color-max-size PX", "Cap color/albedo textures at PX") { |v| overrides.color_max_size = v.to_i32 }
            opt_parser.on("--normal-max-size PX", "Cap normal/height textures at PX") { |v| overrides.normal_max_size = v.to_i32 }
            opt_parser.on("--orm-max-size PX", "Cap ORM/AO/roughness/metallic textures at PX") { |v| overrides.orm_max_size = v.to_i32 }
            opt_parser.on("--emissive-max-size PX", "Cap emissive textures at PX") { |v| overrides.emissive_max_size = v.to_i32 }
            opt_parser.on("--data-max-size PX", "Cap *_data and unmatched data textures at PX") { |v| overrides.data_max_size = v.to_i32 }
            opt_parser.on("--sky-max-size PX", "Cap skybox textures at PX") { |v| overrides.sky_max_size = v.to_i32 }
            opt_parser.on("--sky-exposure STOPS", "Adjust skybox HDR exposure in EV stops (e.g. +1.5, -1.0)") { |v| overrides.sky_exposure = v.to_f32 }
            opt_parser.on("--sky-tonemap MODE", "Skybox tone mapping: none (default), aces, reinhard") { |v| overrides.sky_tonemap = Transforms::Sky::ToneMap.parse(v) }
            opt_parser.on("--sky-format FMT", "Skybox output format override: hdr, png, webp, jpg, tga, ktx2, dds") { |v| overrides.sky_format = Format.parse(v) }
            opt_parser.on("--sky-layout LAYOUT", "Skybox layout: equirect (default), cubemap, cross, vcross, strip") { |v| overrides.sky_layout = PBR::SkyLayout.parse(v) }
            opt_parser.on("--sky-face-size PX", "Cubemap face edge size in pixels for non-equirect skybox layouts") { |v| overrides.sky_face_size = v.to_i32 }
            opt_parser.on("--format FMT", "Output format: png (default), webp, jpg, tga, hdr, ktx2, dds") { |v| overrides.format = Format.parse(v) }
            opt_parser.on("--quality Q", "JPEG/WebP/BasisU quality 1-100 (default 90)") { |v| overrides.quality = v.to_i32 }
            opt_parser.on("--lossless", "Force lossless VP8L encoding for WebP output") { overrides.lossless = true }
            opt_parser.on("--lossy", "Force lossy VP8 encoding for WebP output") { overrides.lossless = false }
            opt_parser.on("--filter NAME", "Resize filter: lanczos (default), bicubic, bilinear, box") { |v| overrides.filter = Transforms::Resize::Filter.parse(v) }
            opt_parser.on("--normal-convention MODE", "Normal map convention: auto (default), gl, dx") { |v| overrides.normal_convention = PBR::NormalConvention.parse(v) }
            opt_parser.on("--height-to-normal", "Derive OpenGL normal map from *_height when no *_normal exists (default)") { overrides.height_to_normal = true }
            opt_parser.on("--no-height-to-normal", "Disable automatic height-to-normal derivation") { overrides.height_to_normal = false }
            opt_parser.on("--height-filter NAME", "Height-to-normal gradient filter: sobel (default) or scharr") { |v| overrides.height_filter = Transforms::Normal::HeightFilter.parse(v) }
            opt_parser.on("--height-strength VAL", "Height-to-normal slope strength (default 1.0)") { |v| overrides.height_strength = v.to_f32 }
            opt_parser.on("--height-wrap", "Wrap coordinates seamlessly when deriving normals from heightmaps") { overrides.height_wrap = true }
            opt_parser.on("--toksvig", "Bake Toksvig normal-variance roughness compensation into ORM textures") { overrides.toksvig = true }
            opt_parser.on("--toksvig-strength VAL", "Toksvig variance strength multiplier (default 1.0)") { |v| overrides.toksvig_strength = v.to_f32 }
            opt_parser.on("--bleed", "Apply alpha-edge bleed to albedo textures") { overrides.bleed = true }
            opt_parser.on("--bleed-radius PX", "Alpha-edge bleed radius (default 8)") { |v| overrides.bleed_radius = v.to_i32 }
            opt_parser.on("--no-material", "Skip emitting Godot .tres material files") { overrides.emit_material = false }
            opt_parser.on("--strict", "Error on mismatched PBR channel dimensions") { overrides.strict = true }
            opt_parser.on("--mips", "Generate mipmap chains when outputting KTX2 or DDS containers") { overrides.mips = true }
            opt_parser.on("--pixel-format FMT", "GPU container pixel format: rgba8, rgba8_srgb, rgba16f, rgba32f, bc7, bc7_srgb, etc2, etc2_srgb, etc2_rgb8, etc2_rgb8_srgb") { |v| overrides.pixel_format = GPUPixelFormat.parse(v) }
            opt_parser.on("--supercompression MODE", "KTX2 supercompression: none (default), zlib, or zstd") { |v| overrides.supercompression = Codec::KTX2::Supercompression.parse(v) }
            opt_parser.on("--ktx2-mode MODE", "BasisU KTX2 encoding mode: auto, uastc, etc1s, xuastc[_WxH], uastc_hdr_4x4, or uastc_hdr_6x6i") { |v| overrides.ktx2_mode = Ktx2Mode.parse(v) }
            opt_parser.on("--no-rdo", "Disable BasisU UASTC RDO optimization for faster encoding") { overrides.ktx2_rdo = false }
            opt_parser.on("--bit-depth BITS", "PNG bit depth: 8 (default) or 16") { |v| overrides.bit_depth = v.to_i32 }
            opt_parser.on("--png-compression MODE", "PNG compression: default, fast, best, or none") { |v| overrides.png_compression = PngCompression.parse(v) }
            opt_parser.on("--force", "Ignore incremental build cache and recook all sets") { force = true }
            opt_parser.on("-j N", "--jobs N", "Number of concurrent fiber workers (default 4)") { |v| jobs = Math.max(1, v.to_i32) }
            decode_limits.register(opt_parser)
            opt_parser.on("--json", "Output machine-readable JSON") { json_output = true }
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

          if in_place && output_dir
            stderr.puts "Error: cannot combine --in-place with -o/--output"
            return 1
          end

          source = positionals[0]? || (File.file?("luster.yml") ? "luster.yml" : ".")
          if positionals.size > 1
            stderr.puts "Error: expected at most one directory or manifest path"
            return 1
          end

          results = if File.file?(source)
                      if config_path
                        stderr.puts "Error: cannot combine a manifest file argument with --config"
                        return 1
                      end
                      if in_place
                        stderr.puts "Error: --in-place is only supported for directory inputs"
                        return 1
                      end
                      manifest = PBR::Manifest.load(source)
                      decode_limits.with_limits(manifest.max_pixels, manifest.max_decoded_mb) do
                        manifest.execute(source, overrides, force: force, jobs: jobs)
                      end
                    elsif Dir.exists?(source)
                      config = config_path.try { |cfg_path| PBR::Manifest.load(cfg_path) }
                      decode_limits.with_limits(config.try(&.max_pixels), config.try(&.max_decoded_mb)) do
                        if in_place
                          PBR::Runner.cook_in_place(
                            source,
                            overrides,
                            recursive: recursive,
                            force: force,
                            jobs: jobs,
                            config: config,
                            config_path: config_path
                          )
                        else
                          out_dir = output_dir
                          if out_dir.nil? || out_dir.empty?
                            stderr.puts "Error: -o <out_dir> or --in-place is required when cooking a directory"
                            stderr.puts parser
                            return 1
                          end
                          options = overrides.to_cook_options(out_dir, force: force, jobs: jobs)
                          PBR::Runner.cook_directory(
                            source,
                            options,
                            recursive: recursive,
                            config: config,
                            overrides: overrides,
                            config_path: config_path
                          )
                        end
                      end
                    else
                      stderr.puts "Error: '#{source}' does not exist"
                      return 1
                    end

          results.each do |res|
            res.warnings.each { |warning| stderr.puts "Warning: #{warning}" }
          end

          if json_output
            cooked_count = results.count { |r| !r.skipped? }
            skipped_count = results.count(&.skipped?)
            json_str = JSON.build(indent: "  ") do |json|
              json.object do
                json.field "total", results.size
                json.field "cooked", cooked_count
                json.field "skipped", skipped_count
                json.field "results" do
                  json.array do
                    results.each do |res|
                      json.object do
                        json.field "name", res.name
                        json.field "outputs", res.outputs
                        json.field "warnings", res.warnings
                        json.field "skipped", res.skipped?
                      end
                    end
                  end
                end
              end
            end
            stdout.puts json_str
          else
            results.each do |res|
              status = res.skipped? ? "SKIP (cached)" : "COOKED"
              stdout.puts "#{status} #{res.name} -> #{res.outputs.join(", ")}"
            end
          end

          0
        end
      end
    end
  end
end
