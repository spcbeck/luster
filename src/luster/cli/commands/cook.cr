require "option_parser"

module Luster
  module CLI
    module Commands
      module Cook
        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          output_dir : String? = nil
          target : String? = nil
          res_root : String? = nil
          max_size : Int32? = nil
          explicit_format : Format? = nil
          quality = 90
          filter = Transforms::Resize::Filter::Lanczos
          normal_convention = PBR::NormalConvention::Auto
          bleed = false
          bleed_radius = 8
          emit_material = true
          strict : Bool? = nil
          force = false
          jobs = 4
          show_help = false
          positionals = [] of String

          parser = OptionParser.new do |p|
            p.banner = "Usage: luster cook [dir_or_manifest] [options]"
            p.on("-o DIR", "--output DIR", "Output directory (folder mode)") { |v| output_dir = v }
            p.on("--target TARGET", "Target preset (godot4)") do |v|
              t = v.strip.downcase
              raise ValidationError.new("Unsupported target '#{v}' (expected godot4)") unless t == "godot4"
              target = t
            end
            p.on("--res-root DIR", "Godot project root for res:// paths") { |v| res_root = v }
            p.on("--max-size PX", "Maximum texture dimension in pixels") { |v| max_size = v.to_i32 }
            p.on("--format FMT", "Output format: png (default), webp, jpg, tga") { |v| explicit_format = Format.parse(v) }
            p.on("--quality Q", "JPEG quality 1-100 (default 90)") { |v| quality = v.to_i32 }
            p.on("--filter NAME", "Resize filter: lanczos (default), bicubic, bilinear, box") { |v| filter = Transforms::Resize::Filter.parse(v) }
            p.on("--normal-convention MODE", "Normal map convention: auto (default), gl, dx") { |v| normal_convention = PBR::NormalConvention.parse(v) }
            p.on("--bleed", "Apply alpha-edge bleed to albedo textures") { bleed = true }
            p.on("--bleed-radius PX", "Alpha-edge bleed radius (default 8)") { |v| bleed_radius = v.to_i32 }
            p.on("--no-material", "Skip emitting Godot .tres material files") { emit_material = false }
            p.on("--strict", "Error on mismatched PBR channel dimensions") { strict = true }
            p.on("--force", "Ignore incremental build cache and recook all sets") { force = true }
            p.on("--jobs N", "Number of concurrent fiber workers (default 4)") { |v| jobs = Math.max(1, v.to_i32) }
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
                        override_strict: strict
                      )
                    elsif Dir.exists?(source)
                      out_dir = output_dir
                      if out_dir.nil? || out_dir.empty?
                        stderr.puts "Error: -o <out_dir> is required when cooking a directory"
                        stderr.puts parser
                        return 1
                      end
                      resolved_format = explicit_format
                      resolved_strict = strict
                      options = PBR::CookOptions.new(
                        output_dir: out_dir,
                        target: target,
                        res_root: res_root,
                        max_size: max_size,
                        format: resolved_format.nil? ? Format::PNG : resolved_format,
                        quality: quality,
                        filter: filter,
                        normal_convention: normal_convention,
                        bleed: bleed,
                        bleed_radius: bleed_radius,
                        emit_material: emit_material,
                        strict: resolved_strict.nil? ? false : resolved_strict,
                        force: force,
                        jobs: jobs
                      )
                      PBR::Manifest.cook_directory(source, options)
                    else
                      stderr.puts "Error: '#{source}' does not exist"
                      return 1
                    end

          results.each do |res|
            res.warnings.each { |w| stderr.puts "Warning: #{w}" }
            status = res.skipped ? "SKIP (cached)" : "COOKED"
            stdout.puts "#{status} #{res.name} -> #{res.outputs.join(", ")}"
          end

          0
        end
      end
    end
  end
end
