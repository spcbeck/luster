require "json"
require "option_parser"

module Luster
  module CLI
    module Commands
      module Resize
        private struct ResizeItemResult
          include JSON::Serializable

          getter input : String
          getter output : String
          getter role : String
          getter old_width : Int32
          getter old_height : Int32
          getter new_width : Int32
          getter new_height : Int32
          getter format : String
          getter? skipped : Bool

          def initialize(
            @input : String,
            @output : String,
            @role : String,
            @old_width : Int32,
            @old_height : Int32,
            @new_width : Int32,
            @new_height : Int32,
            @format : String,
            @skipped : Bool,
          )
          end
        end

        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          output_path : String? = nil
          config_path : String? = nil
          in_place = false
          recursive = false
          include_unmatched : Bool? = nil
          width : Int32? = nil
          height : Int32? = nil
          max_size : Int32? = nil
          color_max_size : Int32? = nil
          normal_max_size : Int32? = nil
          orm_max_size : Int32? = nil
          emissive_max_size : Int32? = nil
          data_max_size : Int32? = nil
          sky_max_size : Int32? = nil
          explicit_color_space : ColorSpace? = nil
          normal_mode = false
          filter : Transforms::Resize::Filter? = nil
          bleed : Bool? = nil
          bleed_radius : Int32? = nil
          explicit_format : Format? = nil
          quality : Int32? = nil
          bit_depth : Int32? = nil
          lossless : Bool? = nil
          png_compression : PngCompression? = nil
          ktx2_mode : Ktx2Mode? = nil
          ktx2_rdo : Bool? = nil
          jobs = 4
          json_output = false
          decode_limits = Formatters::DecodeLimitArgs.new
          show_help = false
          positionals = [] of String

          parser = OptionParser.new do |opt_parser|
            opt_parser.banner = "Usage: luster resize <input...> (-o <out> | --in-place) [options]"
            opt_parser.on("-o PATH", "--output PATH", "Output image path or directory") { |v| output_path = v }
            opt_parser.on("--in-place", "Overwrite textures in place atomically (deletes old file on format change)") { in_place = true }
            opt_parser.on("--config PATH", "YAML/JSON glob-rule pipeline config") { |v| config_path = v }
            opt_parser.on("-r", "--recursive", "Recursively traverse subdirectories (default when directory given with --in-place)") { recursive = true }
            opt_parser.on("--include-unmatched", "Classify unrecognized raster files as generic linear data maps") { include_unmatched = true }
            opt_parser.on("--width PX", "Target width in pixels (single-file mode)") { |v| width = v.to_i32 }
            opt_parser.on("--height PX", "Target height in pixels (single-file mode)") { |v| height = v.to_i32 }
            opt_parser.on("--max-size PX", "Downscale largest edge to PX preserving aspect ratio") { |v| max_size = v.to_i32 }
            opt_parser.on("--color-max-size PX", "Cap color/albedo textures at PX") { |v| color_max_size = v.to_i32 }
            opt_parser.on("--normal-max-size PX", "Cap normal/height textures at PX") { |v| normal_max_size = v.to_i32 }
            opt_parser.on("--orm-max-size PX", "Cap ORM/AO/roughness/metallic textures at PX") { |v| orm_max_size = v.to_i32 }
            opt_parser.on("--emissive-max-size PX", "Cap emissive textures at PX") { |v| emissive_max_size = v.to_i32 }
            opt_parser.on("--data-max-size PX", "Cap *_data and unmatched data textures at PX") { |v| data_max_size = v.to_i32 }
            opt_parser.on("--sky-max-size PX", "Cap skybox textures at PX") { |v| sky_max_size = v.to_i32 }
            opt_parser.on("--color-space CS", "Input/output color space: srgb or linear") { |v| explicit_color_space = ColorSpace.parse(v) }
            opt_parser.on("--normal", "Normal-map mode (forces linear + guarantees unit-length renormalization)") { normal_mode = true }
            opt_parser.on("--filter NAME", "Resampling filter: lanczos (default), bicubic, bilinear, box") { |v| filter = Transforms::Resize::Filter.parse(v) }
            opt_parser.on("--bleed", "Apply alpha-edge bleed before resizing") { bleed = true }
            opt_parser.on("--bleed-radius PX", "Alpha-edge bleed radius (default 8)") { |v| bleed_radius = v.to_i32 }
            opt_parser.on("--format FMT", "Output format: png, webp, jpg, tga, hdr, ktx2, dds") { |v| explicit_format = Format.parse(v) }
            opt_parser.on("--quality Q", "JPEG/WebP/BasisU quality 1-100 (default 90)") { |v| quality = v.to_i32 }
            opt_parser.on("--lossless", "Force lossless VP8L encoding for WebP output") { lossless = true }
            opt_parser.on("--lossy", "Force lossy VP8 encoding for WebP output") { lossless = false }
            opt_parser.on("--ktx2-mode MODE", "BasisU KTX2 encoding mode: auto, uastc, etc1s, xuastc[_WxH], uastc_hdr_4x4, or uastc_hdr_6x6i") { |v| ktx2_mode = Ktx2Mode.parse(v) }
            opt_parser.on("--no-rdo", "Disable BasisU UASTC RDO optimization for faster encoding") { ktx2_rdo = false }
            opt_parser.on("--bit-depth BITS", "PNG bit depth: 8 (default) or 16") { |v| bit_depth = v.to_i32 }
            opt_parser.on("--png-compression MODE", "PNG compression: default, fast, best, or none") { |v| png_compression = PngCompression.parse(v) }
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

          if positionals.empty?
            stderr.puts "Error: provide at least one input image or directory"
            stderr.puts parser
            return 1
          end

          if in_place && output_path
            stderr.puts "Error: cannot combine --in-place with -o/--output"
            return 1
          end

          if !in_place && (output_path.nil? || output_path.try(&.empty?))
            stderr.puts "Error: -o <out> or --in-place is required"
            stderr.puts parser
            return 1
          end

          has_slot_caps = !(color_max_size.nil? && normal_max_size.nil? && orm_max_size.nil? && emissive_max_size.nil? && data_max_size.nil? && sky_max_size.nil?)
          single_file_mode = positionals.size == 1 && File.file?(positionals[0]) && !in_place && config_path.nil? && !has_slot_caps

          if single_file_mode
            op = output_path
            out_file = op.nil? ? "" : op
            in_path = positionals[0]
            ecs = explicit_color_space
            cs = if normal_mode
                   ColorSpace::Linear
                 elsif ecs
                   ecs
                 elsif Format.from_extension?(in_path) == Format::HDR
                   ColorSpace::HDR
                 else
                   ColorSpace::SRGB
                 end
            decode_limits.with_limits do
              img = Luster.read(in_path, color_space: cs)
              flt = filter
              bld = bleed
              rad = bleed_radius
              q = quality
              bd = bit_depth
              pc = png_compression
              kr = ktx2_rdo
              eff_filter = flt.nil? ? Transforms::Resize::Filter::Lanczos : flt
              eff_bleed = bld.nil? ? false : bld
              eff_bleed_radius = rad.nil? ? 8 : rad
              eff_quality = q.nil? ? 90 : q
              eff_bit_depth = bd.nil? ? 8 : bd
              eff_png_comp = pc.nil? ? PngCompression::Default : pc
              eff_ktx2_rdo = kr.nil? ? true : kr
              result = Transforms::Resize.call(
                img,
                width: width,
                height: height,
                max_size: max_size,
                filter: eff_filter,
                normal_map: normal_mode,
                bleed: eff_bleed,
                bleed_radius: eff_bleed_radius
              )
              fmt = Formatters.resolve_output_format(out_file, explicit_format)
              write_resized_output(
                out_file,
                result,
                fmt: fmt,
                quality: eff_quality,
                bit_depth: eff_bit_depth,
                lossless: lossless,
                png_compression: eff_png_comp,
                ktx2_mode: ktx2_mode,
                ktx2_rdo: eff_ktx2_rdo,
                is_data: normal_mode || cs.linear?,
                is_normal: normal_mode,
                atomic: false
              )
              if json_output
                info = Luster.inspect_file(in_path)
                rep = ResizeItemResult.new(in_path, out_file, normal_mode ? "normal_gl" : "unknown", info.width, info.height, result.width, result.height, fmt.label, false)
                stdout.puts rep.to_pretty_json
              else
                stdout.puts "Wrote #{out_file} (#{result.width}x#{result.height}, #{fmt.label})"
              end
            end
            return 0
          end

          if width || height
            stderr.puts "Error: --width/--height are only supported in single-file resize mode; use --max-size or per-slot caps for batch mode"
            return 1
          end

          config = config_path.try { |cfg_path| PBR::Manifest.load(cfg_path) }
          eff_recursive = recursive || in_place || positionals.any? { |path| Dir.exists?(path) }
          files = collect_batch_files(positionals, eff_recursive, config)
          if files.empty?
            stderr.puts "Error: no supported image files found"
            return 1
          end

          overrides = PBR::CookOverrides.new(
            max_size: max_size,
            color_max_size: color_max_size,
            normal_max_size: normal_max_size,
            orm_max_size: orm_max_size,
            emissive_max_size: emissive_max_size,
            data_max_size: data_max_size,
            sky_max_size: sky_max_size,
            format: explicit_format,
            quality: quality,
            filter: filter,
            bleed: bleed,
            bleed_radius: bleed_radius,
            ktx2_mode: ktx2_mode,
            ktx2_rdo: ktx2_rdo,
            bit_depth: bit_depth,
            lossless: lossless,
            png_compression: png_compression,
            include_unmatched: include_unmatched
          )

          dir_roots = positionals.select { |path| Dir.exists?(path) }.map { |path| Path.new(File.expand_path(path)).normalize.to_s }
          pairs = files.map do |src|
            dest_base = if in_place
                          src
                        elsif files.size == 1 && (out_p = output_path) && !Dir.exists?(out_p) && !File.extname(out_p).empty?
                          out_p
                        else
                          op = output_path
                          out_dir = op.nil? ? "." : op
                          src_abs = Path.new(File.expand_path(src)).normalize.to_s
                          matched_root = dir_roots.find { |root| src_abs.starts_with?(root + "/") }
                          rel = matched_root ? Path.new(src_abs).relative_to(Path.new(matched_root)).to_s : File.basename(src)
                          File.join(out_dir, rel)
                        end
            {src, dest_base}
          end

          results = decode_limits.with_limits(config.try(&.max_pixels), config.try(&.max_decoded_mb)) do
            run_batch_resize(
              pairs: pairs,
              overrides: overrides,
              config: config,
              in_place: in_place,
              explicit_color_space: explicit_color_space,
              normal_mode: normal_mode,
              jobs: jobs
            )
          end

          if json_output
            changed_count = results.count { |r| !r.skipped? }
            json_str = JSON.build(indent: "  ") do |json|
              json.object do
                json.field "total", results.size
                json.field "resized", changed_count
                json.field "skipped", results.size - changed_count
                json.field "results", results
              end
            end
            stdout.puts json_str
          else
            results.each do |res|
              if res.skipped?
                stdout.puts "SKIP #{res.input} (#{res.old_width}x#{res.old_height})"
              else
                stdout.puts "RESIZED #{res.input} -> #{res.output} [#{res.role}] (#{res.old_width}x#{res.old_height} -> #{res.new_width}x#{res.new_height}, #{res.format})"
              end
            end
          end

          0
        end

        private def self.collect_batch_files(inputs : Array(String), recursive : Bool, config : PBR::Manifest?) : Array(String)
          collected = [] of String
          inputs.each do |path|
            if File.file?(path)
              collected << path
            elsif Dir.exists?(path)
              collected.concat(Inspector.collect_files([path], recursive: recursive))
            else
              raise Error.new("Path not found: '#{path}'")
            end
          end
          collected.uniq!
          if cfg = config
            collected.reject! { |path| cfg.excluded?(path) }
          end
          collected.sort!
        end

        private def self.run_batch_resize(
          pairs : Array({String, String}),
          overrides : PBR::CookOverrides,
          config : PBR::Manifest?,
          in_place : Bool,
          explicit_color_space : ColorSpace?,
          normal_mode : Bool,
          jobs : Int32,
        ) : Array(ResizeItemResult)
          results = Array(ResizeItemResult?).new(pairs.size, nil)
          worker_count = Math.max(1, Math.min(jobs, pairs.size))

          if worker_count <= 1 || pairs.size <= 1
            pairs.each_with_index do |(src, dest_base), idx|
              results[idx] = resize_batch_item(src, dest_base, overrides, config, in_place, explicit_color_space, normal_mode, jobs)
            end
            return results.compact
          end

          queue = Channel({Int32, String, String}).new(pairs.size)
          done = Channel({Int32, ResizeItemResult?, Exception?}).new(pairs.size)
          pairs.each_with_index { |(src, dest_base), idx| queue.send({idx, src, dest_base}) }
          queue.close

          inner_limit = Parallel.inner_workers_for(worker_count)
          worker_count.times do
            spawn do
              Parallel.with_max_workers(inner_limit) do
                while item = queue.receive?
                  idx, src, dest_base = item
                  begin
                    res = resize_batch_item(src, dest_base, overrides, config, in_place, explicit_color_space, normal_mode, jobs)
                    done.send({idx, res, nil})
                  rescue ex : Exception
                    done.send({idx, nil, ex})
                  end
                end
              end
            end
          end

          first_err : Exception? = nil
          pairs.size.times do
            idx, res, err = done.receive
            if err
              first_err ||= err
            else
              results[idx] = res
            end
          end
          if err = first_err
            raise err
          end

          results.compact
        end

        private def self.resize_batch_item(
          src : String,
          dest_base : String,
          overrides : PBR::CookOverrides,
          config : PBR::Manifest?,
          in_place : Bool,
          explicit_color_space : ColorSpace?,
          normal_mode : Bool,
          jobs : Int32,
        ) : ResizeItemResult
          opts, explicit_fmt = if cfg = config
                                 cfg.resolve_options_for(src, overrides, File.dirname(dest_base), force: false, jobs: jobs)
                               else
                                 {overrides.to_cook_options(File.dirname(dest_base), force: false, jobs: jobs), overrides.format}
                               end
          opts.validate!

          _, raw_slot = PBR::Detector.classify(src)
          slot = (raw_slot.unknown? && opts.include_unmatched?) ? PBR::Slot::Data : raw_slot

          info = Luster.inspect_file(src)
          target_fmt = explicit_fmt || (in_place ? info.format : Formatters.resolve_output_format(dest_base, nil))

          dest_path = if in_place
                        if target_fmt == info.format
                          src
                        else
                          stem_path = src[0...(src.size - File.extname(src).size)]
                          "#{stem_path}#{target_fmt.extension}"
                        end
                      else
                        if target_fmt == Format.from_extension?(dest_base)
                          dest_base
                        else
                          ext = File.extname(dest_base)
                          stem_path = ext.empty? ? dest_base : dest_base[0...(dest_base.size - ext.size)]
                          "#{stem_path}#{target_fmt.extension}"
                        end
                      end

          max_px = opts.effective_max_size(slot)
          needs_resize = !max_px.nil? && (info.width > max_px || info.height > max_px)
          is_normal = normal_mode || slot.normal?
          needs_renormalize = normal_mode
          needs_bleed = opts.bleed? && (slot == PBR::Slot::Albedo || (!is_normal && slot == PBR::Slot::Unknown))
          needs_fmt = target_fmt != info.format || (target_fmt.ktx2? && !opts.ktx2_mode.nil?)

          if !needs_resize && !needs_bleed && !needs_fmt && !needs_renormalize
            if !in_place && File.expand_path(src) != File.expand_path(dest_path)
              Luster.atomic_write(dest_path) do |file|
                file.write(Luster.read_file_bytes(src, action: "read"))
              end
            end
            return ResizeItemResult.new(src, dest_path, slot.label, info.width, info.height, info.width, info.height, target_fmt.label, skipped: in_place)
          end

          cs = if normal_mode || slot.normal?
                 ColorSpace::Linear
               elsif ecs = explicit_color_space
                 ecs
               elsif info.format.hdr?
                 ColorSpace::HDR
               elsif slot == PBR::Slot::Unknown
                 ColorSpace::SRGB
               else
                 slot.srgb? ? ColorSpace::SRGB : ColorSpace::Linear
               end

          img = Luster.read(src, color_space: cs)
          result = Transforms::Resize.call(
            img,
            max_size: max_px,
            filter: opts.filter,
            normal_map: is_normal,
            bleed: needs_bleed,
            bleed_radius: opts.bleed_radius
          )

          write_resized_output(
            dest_path,
            result,
            fmt: target_fmt,
            quality: opts.quality,
            bit_depth: opts.bit_depth,
            lossless: opts.lossless,
            png_compression: opts.png_compression,
            ktx2_mode: opts.ktx2_mode,
            ktx2_rdo: opts.ktx2_rdo?,
            is_data: is_normal || cs.linear?,
            is_normal: is_normal,
            atomic: in_place
          )

          if in_place && File.expand_path(dest_path) != File.expand_path(src)
            File.delete?(src)
          end

          ResizeItemResult.new(src, dest_path, slot.label, info.width, info.height, result.width, result.height, target_fmt.label, skipped: false)
        end

        private def self.write_resized_output(
          dest_path : String,
          image : Image,
          fmt : Format,
          quality : Int32,
          bit_depth : Int32,
          lossless : Bool?,
          png_compression : PngCompression,
          ktx2_mode : Ktx2Mode?,
          ktx2_rdo : Bool,
          is_data : Bool,
          is_normal : Bool,
          atomic : Bool,
        ) : Nil
          if fmt.ktx2? && (km = ktx2_mode)
            Luster.write_basisu_ktx2(
              dest_path,
              image,
              mode: km,
              is_data: is_data,
              is_normal: is_normal,
              quality: quality,
              gen_mips: true,
              atomic: atomic,
              rdo: ktx2_rdo
            )
          else
            Luster.write(dest_path, image, format: fmt, quality: quality, bit_depth: bit_depth, lossless: lossless, atomic: atomic, png_compression: png_compression)
          end
        end
      end
    end
  end
end
