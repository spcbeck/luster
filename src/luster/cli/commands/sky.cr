require "option_parser"

module Luster
  module CLI
    module Commands
      module Sky
        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          output_path : String? = nil
          to_mode : String? = nil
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
          color_space : ColorSpace? = nil
          show_help = false
          positionals = [] of String

          parser = OptionParser.new do |p|
            p.banner = "Usage: luster sky <input> -o <out> [options]"
            p.on("-o PATH", "--output PATH", "Output file or directory") { |v| output_path = v }
            p.on("--to TARGET", "Target layout: cubemap, equirect, cross, vcross, strip") { |v| to_mode = v.strip.downcase }
            p.on("--face-size PX", "Cubemap face edge size in pixels") { |v| face_size = v.to_i32 }
            p.on("--width PX", "Equirectangular output width") { |v| width = v.to_i32 }
            p.on("--height PX", "Equirectangular output height") { |v| height = v.to_i32 }
            p.on("--exposure STOPS", "Adjust HDR exposure in EV stops (e.g. +1.5, -1.0)") { |v| exposure = v.to_f32 }
            p.on("--tonemap MODE", "Tone mapping: none (default), aces, reinhard") { |v| tonemap = Transforms::Sky::ToneMap.parse(v) }
            p.on("--mips", "Generate full mipmap chain (for .ktx2 / .dds cubemap output)") { gen_mips = true }
            p.on("--pixel-format FMT", "GPU container pixel format: rgba8, rgba8_srgb, rgba16f, rgba32f") { |v| pixel_format = GPUPixelFormat.parse(v) }
            p.on("--supercompression MODE", "KTX2 supercompression: none (default) or zlib") { |v| supercompression = Codec::KTX2::Supercompression.parse(v) }
            p.on("--format FMT", "Output format: hdr, png, webp, jpg, tga, ktx2, dds") { |v| explicit_format = Format.parse(v) }
            p.on("--color-space CS", "Override input color space: srgb, linear, hdr") { |v| color_space = ColorSpace.parse(v) }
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
          cs_override = color_space
          cubemap, equirect_img, default_stem = load_sky_input(in_path, cs_override)

          explicit_to = to_mode
          target_mode = explicit_to.nil? ? (cubemap ? "equirect" : "cubemap") : explicit_to
          resolved_format = explicit_format
          resolved_exposure = exposure

          # Ensure we have the intermediate representation needed by target_mode
          if target_mode == "equirect"
            cmap = cubemap || raise Error.new("Input '#{in_path}' is not a cubemap; cannot convert to equirectangular")
            out_img = Transforms::Sky.cubemap_to_equirect(cmap, width: width, height: height)
            out_img = apply_color_adjustments(out_img, resolved_exposure, tonemap)
            fmt = resolved_format || Format.from_extension?(out_target) || default_format_for(out_img)
            write_single_sky_output(out_img, out_target, fmt, pixel_format, supercompression, gen_mips, quality)
            stdout.puts "Wrote equirectangular #{out_target} (#{out_img.width}x#{out_img.height}, #{fmt.label})"
            return 0
          end

          cmap = cubemap || begin
            eq = equirect_img.not_nil!
            Transforms::Sky.equirect_to_cubemap(eq, face_size: face_size)
          end

          # Apply optional face resize when converting cubemap -> cubemap/cross
          if fs = face_size
            if cmap.face_size != fs
              resized_faces = cmap.faces.map { |f| Transforms::Resize.call(f, width: fs, height: fs) }
              cmap = Cubemap.new(resized_faces)
            end
          end

          adjusted_faces = cmap.faces.map { |f| apply_color_adjustments(f, resolved_exposure, tonemap) }
          cmap = Cubemap.new(adjusted_faces)

          case target_mode
          when "cubemap"
            out_fmt = resolved_format || Format.from_extension?(out_target)
            if out_fmt == Format::KTX2
              dir = File.dirname(out_target)
              Dir.mkdir_p(dir) unless dir.empty? || dir == "."
              levels = gen_mips ? Transforms::Mips.generate_cubemap(cmap) : [cmap.faces]
              File.open(out_target, "wb") do |file|
                Codec::KTX2.encode(levels, file, pixel_format: pixel_format, supercompression: supercompression)
              end
              stdout.puts "Wrote cubemap #{out_target} (#{cmap.face_size}x#{cmap.face_size} x6, #{levels.size} mip(s), ktx2)"
            elsif out_fmt == Format::DDS
              dir = File.dirname(out_target)
              Dir.mkdir_p(dir) unless dir.empty? || dir == "."
              levels = gen_mips ? Transforms::Mips.generate_cubemap(cmap) : [cmap.faces]
              File.open(out_target, "wb") do |file|
                Codec::DDS.encode(levels, file, pixel_format: pixel_format)
              end
              stdout.puts "Wrote cubemap #{out_target} (#{cmap.face_size}x#{cmap.face_size} x6, #{levels.size} mip(s), dds)"
            else
              fmt = out_fmt || default_format_for(cmap[0])
              out_dir, stem = if File.extname(out_target).empty?
                                {out_target, default_stem}
                              else
                                {File.dirname(out_target), File.basename(out_target, File.extname(out_target))}
                              end
              Dir.mkdir_p(out_dir) unless out_dir.empty? || out_dir == "."
              Cubemap::FACE_NAMES.each_with_index do |face_name, idx|
                face_path = File.join(out_dir, "#{stem}_#{face_name}#{fmt.extension}")
                Luster.write(face_path, cmap[idx], format: fmt, quality: quality)
              end
              stdout.puts "Wrote 6 cubemap faces to #{out_dir}/#{stem}_px..nz#{fmt.extension} (#{cmap.face_size}x#{cmap.face_size})"
            end
          when "cross", "hcross", "vcross", "strip"
            layout = Transforms::Sky::CrossLayout.parse(target_mode)
            out_img = Transforms::Sky.cubemap_to_cross(cmap, layout: layout)
            fmt = resolved_format || Format.from_extension?(out_target) || default_format_for(out_img)
            write_single_sky_output(out_img, out_target, fmt, pixel_format, supercompression, false, quality)
            stdout.puts "Wrote #{target_mode} #{out_target} (#{out_img.width}x#{out_img.height}, #{fmt.label})"
          else
            raise ValidationError.new("Unsupported --to target '#{target_mode}' (expected cubemap, equirect, cross, vcross, or strip)")
          end

          0
        end

        private def self.load_sky_input(path : String, cs_override : ColorSpace?) : {Cubemap?, Image?, String}
          if Dir.exists?(path)
            faces = load_cubemap_directory(path, cs_override)
            return {Cubemap.new(faces), nil, File.basename(File.expand_path(path))}
          end

          raise Error.new("Input '#{path}' not found") unless File.file?(path)
          stem = File.basename(path, File.extname(path))
          bytes = File.read(path).to_slice
          fmt = Format.detect(bytes, path)

          if fmt.ktx2?
            container = Codec::KTX2.decode(bytes, cs_override)
            if container.face_count == 6
              return {Cubemap.new(container.mip_levels[0]), nil, stem}
            end
            return {nil, container.mip_levels[0][0], stem}
          end

          if fmt.dds?
            container = Codec::DDS.decode(bytes, cs_override)
            if container.face_count == 6
              return {Cubemap.new(container.mip_levels[0]), nil, stem}
            end
            return {nil, container.mip_levels[0][0], stem}
          end

          img = Codec.decode(bytes, cs_override, fmt, path)
          # Auto-detect cross or strip cubemap layouts by aspect ratio
          if (img.width * 3 == img.height * 4) || (img.width * 4 == img.height * 3) || (img.width == img.height * 6)
            return {Transforms::Sky.cross_to_cubemap(img), nil, stem}
          end

          {nil, img, stem}
        end

        private def self.load_cubemap_directory(dir : String, cs_override : ColorSpace?) : Array(Image)
          entries = Dir.children(dir).sort
          found = Array(String?).new(6, nil)

          entries.each do |entry|
            full = File.join(dir, entry)
            next unless File.file?(full) && Format.from_extension?(full)
            base = File.basename(entry, File.extname(entry)).downcase
            Cubemap::FACE_NAMES.each_with_index do |face_name, idx|
              if base == face_name || base.ends_with?("_#{face_name}") || base.ends_with?("-#{face_name}")
                found[idx] ||= full
              end
            end
          end

          Cubemap::FACE_NAMES.each_with_index do |face_name, idx|
            unless found[idx]
              raise Error.new("Directory '#{dir}' missing cubemap face '*_#{face_name}.*'")
            end
          end

          found.map { |p| Luster.read(p.not_nil!, color_space: cs_override) }
        end

        private def self.apply_color_adjustments(img : Image, exposure : Float32?, tonemap : Transforms::Sky::ToneMap) : Image
          current = img
          if stops = exposure
            current = Transforms::Sky.adjust_exposure(current, stops)
          end
          if !tonemap.none?
            current = Transforms::Sky.tonemap(current, tonemap)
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
        ) : Nil
          dir = File.dirname(out_target)
          Dir.mkdir_p(dir) unless dir.empty? || dir == "."

          case fmt
          when .ktx2?
            levels = gen_mips ? Transforms::Mips.generate(img).map { |l| [l] } : [[img]]
            File.open(out_target, "wb") do |file|
              Codec::KTX2.encode(levels, file, pixel_format: pixel_format, supercompression: supercompression)
            end
          when .dds?
            levels = gen_mips ? Transforms::Mips.generate(img).map { |l| [l] } : [[img]]
            File.open(out_target, "wb") do |file|
              Codec::DDS.encode(levels, file, pixel_format: pixel_format)
            end
          else
            Luster.write(out_target, img, format: fmt, quality: quality)
          end
        end
      end
    end
  end
end
