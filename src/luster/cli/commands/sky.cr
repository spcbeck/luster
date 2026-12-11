require "option_parser"

module Luster
  module CLI
    module Commands
      module Sky
        enum TargetMode
          Cubemap
          Equirect
          Cross
          VCross
          Strip

          def self.parse(str : String) : TargetMode
            case str.strip.downcase
            when "cubemap"         then Cubemap
            when "equirect"        then Equirect
            when "cross", "hcross" then Cross
            when "vcross"          then VCross
            when "strip"           then Strip
            else
              raise ValidationError.new("Unsupported --to target '#{str}' (expected cubemap, equirect, cross, vcross, or strip)")
            end
          end

          def label : String
            case self
            in Cubemap  then "cubemap"
            in Equirect then "equirect"
            in Cross    then "cross"
            in VCross   then "vcross"
            in Strip    then "strip"
            end
          end

          def to_cross_layout : Transforms::Sky::CrossLayout
            case self
            when Cross  then Transforms::Sky::CrossLayout::Horizontal
            when VCross then Transforms::Sky::CrossLayout::Vertical
            when Strip  then Transforms::Sky::CrossLayout::Strip
            else
              raise ValidationError.new("Target mode '#{label}' is not a cross/strip layout")
            end
          end
        end

        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          output_path : String? = nil
          to_mode : TargetMode? = nil
          face_size : Int32? = nil
          width : Int32? = nil
          height : Int32? = nil
          exposure : Float32? = nil
          tonemap = Transforms::Sky::ToneMap::None
          gen_mips = false
          pixel_format : GPUPixelFormat? = nil
          supercompression = Codec::KTX2::Supercompression::None
          explicit_format : Format? = nil
          quality = 90
          lossless : Bool? = nil
          png_compression = PngCompression::Default
          color_space : ColorSpace? = nil
          show_help = false
          positionals = [] of String

          parser = OptionParser.new do |opt_parser|
            opt_parser.banner = "Usage: luster sky <input> -o <out> [options]"
            opt_parser.on("-o PATH", "--output PATH", "Output file or directory") { |v| output_path = v }
            opt_parser.on("--to TARGET", "Target layout: cubemap, equirect, cross, vcross, strip") { |v| to_mode = TargetMode.parse(v) }
            opt_parser.on("--face-size PX", "Cubemap face edge size in pixels") { |v| face_size = v.to_i32 }
            opt_parser.on("--width PX", "Equirectangular output width") { |v| width = v.to_i32 }
            opt_parser.on("--height PX", "Equirectangular output height") { |v| height = v.to_i32 }
            opt_parser.on("--exposure STOPS", "Adjust HDR exposure in EV stops (e.g. +1.5, -1.0)") { |v| exposure = v.to_f32 }
            opt_parser.on("--tonemap MODE", "Tone mapping: none (default), aces, reinhard") { |v| tonemap = Transforms::Sky::ToneMap.parse(v) }
            opt_parser.on("--mips", "Generate full mipmap chain (for .ktx2 / .dds cubemap output)") { gen_mips = true }
            opt_parser.on("--pixel-format FMT", "GPU container pixel format: rgba8, rgba8_srgb, rgba16f, rgba32f") { |v| pixel_format = GPUPixelFormat.parse(v) }
            opt_parser.on("--supercompression MODE", "KTX2 supercompression: none (default), zlib, or zstd") { |v| supercompression = Codec::KTX2::Supercompression.parse(v) }
            opt_parser.on("--format FMT", "Output format: hdr, png, webp, jpg, tga, ktx2, dds") { |v| explicit_format = Format.parse(v) }
            opt_parser.on("--color-space CS", "Override input color space: srgb, linear, hdr") { |v| color_space = ColorSpace.parse(v) }
            opt_parser.on("--quality Q", "JPEG/WebP quality 1-100 (default 90)") { |v| quality = v.to_i32 }
            opt_parser.on("--lossless", "Force lossless VP8L encoding for WebP output") { lossless = true }
            opt_parser.on("--lossy", "Force lossy VP8 encoding for WebP output") { lossless = false }
            opt_parser.on("--png-compression MODE", "PNG compression: default, fast, best, or none") { |v| png_compression = PngCompression.parse(v) }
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
            stderr.puts "Error: provide exactly one input file or cubemap directory"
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
          input_data, default_stem = load_sky_input(in_path, color_space)
          explicit_to = to_mode
          target_mode = explicit_to.nil? ? (input_data.is_a?(Luster::Cubemap) ? TargetMode::Equirect : TargetMode::Cubemap) : explicit_to
          resolved_format = explicit_format
          resolved_exposure = exposure

          if target_mode.equirect?
            cmap = input_data.as?(Luster::Cubemap) || raise Error.new("Input '#{in_path}' is not a cubemap; cannot convert to equirectangular")
            out_img = Transforms::Sky.cubemap_to_equirect(cmap, width: width, height: height)
            out_img = apply_color_adjustments(out_img, resolved_exposure, tonemap)
            fmt = resolved_format || Format.from_extension?(out_target) || default_format_for(out_img)
            write_single_sky_output(out_img, out_target, fmt, pixel_format, supercompression, gen_mips, quality, lossless, png_compression, stderr)
            stdout.puts "Wrote equirectangular #{out_target} (#{out_img.width}x#{out_img.height}, #{fmt.label})"
            return 0
          end

          cmap = case input_data
                 in Luster::Cubemap
                   input_data
                 in Image
                   Transforms::Sky.equirect_to_cubemap(input_data, face_size: face_size)
                 end

          if fs = face_size
            if cmap.face_size != fs
              resized_faces = cmap.faces.map { |face| Transforms::Resize.call(face, width: fs, height: fs) }
              cmap = Luster::Cubemap.new(resized_faces)
            end
          end

          adjusted_faces = cmap.faces.map { |face| apply_color_adjustments(face, resolved_exposure, tonemap) }
          cmap = Luster::Cubemap.new(adjusted_faces)

          case target_mode
          in .cubemap?
            out_fmt = resolved_format || Format.from_extension?(out_target)
            if out_fmt && out_fmt.gpu_container?
              Formatters.warn_ignored_container_flags(stderr, out_fmt, nil, supercompression)
              levels = gen_mips ? Transforms::Mips.generate_cubemap(cmap) : [cmap.faces]
              Luster.write_gpu_container(
                out_target,
                levels,
                format: out_fmt,
                pixel_format: pixel_format,
                supercompression: supercompression
              )
              stdout.puts "Wrote cubemap #{out_target} (#{cmap.face_size}x#{cmap.face_size} x6, #{levels.size} mip(s), #{out_fmt.label})"
            else
              fmt = out_fmt || default_format_for(cmap[0])
              Formatters.warn_ignored_container_flags(stderr, fmt, pixel_format, supercompression, gen_mips: gen_mips)
              out_dir, stem = Formatters.resolve_out_dir_and_stem(out_target, default_stem)
              Luster.mkdir_p(out_dir)
              Luster::Cubemap::FACE_NAMES.each_with_index do |face_name, idx|
                face_path = File.join(out_dir, "#{stem}_#{face_name}#{fmt.extension}")
                Luster.write(face_path, cmap[idx], format: fmt, quality: quality, lossless: lossless, png_compression: png_compression)
              end
              stdout.puts "Wrote 6 cubemap faces to #{out_dir}/#{stem}_px..nz#{fmt.extension} (#{cmap.face_size}x#{cmap.face_size})"
            end
          in .cross?, .v_cross?, .strip?
            layout = target_mode.to_cross_layout
            out_img = Transforms::Sky.cubemap_to_cross(cmap, layout: layout)
            fmt = resolved_format || Format.from_extension?(out_target) || default_format_for(out_img)
            if gen_mips
              stderr.puts "Warning: --mips is ignored for '#{target_mode.label}' layout"
            end
            write_single_sky_output(out_img, out_target, fmt, pixel_format, supercompression, false, quality, lossless, png_compression, stderr)
            stdout.puts "Wrote #{target_mode.label} #{out_target} (#{out_img.width}x#{out_img.height}, #{fmt.label})"
          in .equirect?
            # Handled above
          end

          0
        end

        private def self.load_sky_input(path : String, cs_override : ColorSpace?) : {Luster::Cubemap | Image, String}
          if Dir.exists?(path)
            faces = load_cubemap_directory(path, cs_override)
            return {Luster::Cubemap.new(faces), File.basename(File.expand_path(path))}
          end

          raise Error.new("Input '#{path}' not found") unless File.file?(path)
          stem = File.basename(path, File.extname(path))
          bytes = Luster.read_file_bytes(path, action: "read")
          fmt = Format.detect(bytes, path)

          if fmt.gpu_container?
            container = Luster.decode_container(bytes, cs_override, fmt, path)
            return {container.cubemap? ? container.cubemap : container.base_image, stem}
          end

          img = Codec.decode(bytes, cs_override, fmt, path)
          if layout = Transforms::Sky.detect_cross_layout?(img.width, img.height)
            return {Transforms::Sky.cross_to_cubemap(img, layout: layout), stem}
          end

          {img, stem}
        end

        private def self.load_cubemap_directory(dir : String, cs_override : ColorSpace?) : Array(Image)
          entries = Dir.children(dir).sort
          found = Array(String?).new(6, nil)

          entries.each do |entry|
            full = File.join(dir, entry)
            next unless File.file?(full) && Format.from_extension?(full)
            base = File.basename(entry, File.extname(entry)).downcase
            Luster::Cubemap::FACE_NAMES.each_with_index do |face_name, idx|
              if base == face_name || base.ends_with?("_#{face_name}") || base.ends_with?("-#{face_name}")
                found[idx] ||= full
              end
            end
          end

          face_paths = [] of String
          Luster::Cubemap::FACE_NAMES.each_with_index do |face_name, idx|
            face_path = found[idx] || raise Error.new("Directory '#{dir}' missing cubemap face '*_#{face_name}.*'")
            face_paths << face_path
          end

          face_paths.map { |face_path| Luster.read(face_path, color_space: cs_override) }
        end

        private def self.apply_color_adjustments(img : Image, exposure : Float32?, tonemap : Transforms::Sky::ToneMap) : Image
          current = img
          cloned = false
          if stops = exposure
            current = Transforms::Sky.adjust_exposure(current, stops)
            cloned = true
          end
          if !tonemap.none?
            current = cloned ? Transforms::Sky.tonemap!(current, tonemap) : Transforms::Sky.tonemap(current, tonemap)
          end
          current
        end

        private def self.default_format_for(img : Image) : Format
          img.color_space.hdr? ? Format::HDR : Format::PNG
        end

        private def self.write_single_sky_output(
          img : Image,
          out_target : String,
          fmt : Format,
          pixel_format : GPUPixelFormat?,
          supercompression : Codec::KTX2::Supercompression,
          gen_mips : Bool,
          quality : Int32,
          lossless : Bool?,
          png_compression : PngCompression,
          stderr : IO,
        ) : Nil
          Formatters.warn_ignored_container_flags(stderr, fmt, pixel_format, supercompression, gen_mips: gen_mips)
          if fmt.gpu_container?
            levels = gen_mips ? Transforms::Mips.generate(img).map { |lvl| [lvl] } : [[img]]
            Luster.write_gpu_container(
              out_target,
              levels,
              format: fmt,
              pixel_format: pixel_format,
              supercompression: supercompression
            )
          else
            Luster.write(out_target, img, format: fmt, quality: quality, lossless: lossless, png_compression: png_compression)
          end
        end
      end
    end
  end
end
