require "option_parser"

module Luster
  module CLI
    module Commands
      module Transform
        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          output_path : String? = nil
          crop_spec : String? = nil
          flip_spec : String? = nil
          rotate_deg : Int32? = nil
          pad_spec : String? = nil
          pad_pot = false
          pad_mode_spec = "transparent"
          anchor = Transforms::Geometry::Anchor::TopLeft
          normal_mode = false
          normal_convention = PBR::NormalConvention::GL
          color_space : ColorSpace? = nil
          explicit_format : Format? = nil
          quality = 90
          bit_depth = 8
          lossless : Bool? = nil
          png_compression = PngCompression::Default
          decode_limits = Formatters::DecodeLimitArgs.new
          show_help = false
          positionals = [] of String

          parser = OptionParser.new do |opt_parser|
            opt_parser.banner = "Usage: luster transform <input> -o <out> [options]"
            opt_parser.on("-o FILE", "--output FILE", "Output image path") { |v| output_path = v }
            opt_parser.on("--crop X,Y,W,H", "Crop rectangle (pixels)") { |v| crop_spec = v }
            opt_parser.on("--flip MODE", "Flip image: h/horizontal, v/vertical, or both") { |v| flip_spec = v }
            opt_parser.on("--rotate DEG", "Rotate clockwise by a multiple of 90 degrees") { |v| rotate_deg = v.to_i32 }
            opt_parser.on("--pad WxH", "Pad image up to WxH pixels") { |v| pad_spec = v }
            opt_parser.on("--pad-pot", "Pad image up to the next power-of-two dimensions") { pad_pot = true }
            opt_parser.on("--pad-mode MODE", "Pad fill: transparent (default), black, white, edge, or #RRGGBB[AA]") { |v| pad_mode_spec = v }
            opt_parser.on("--anchor MODE", "Pad anchor: top-left (default) or center") { |v| anchor = Transforms::Geometry::Anchor.parse(v) }
            opt_parser.on("--normal", "Fix tangent-space normal vectors on flip/rotate (forces linear)") { normal_mode = true }
            opt_parser.on("--normal-convention CONV", "Normal convention for 90/270 rotations: gl (default) or dx") do |v|
              normal_convention = PBR::NormalConvention.parse(v)
            end
            opt_parser.on("--color-space CS", "Input color space: srgb, linear, or hdr") { |v| color_space = ColorSpace.parse(v) }
            opt_parser.on("--format FMT", "Output format: png (default), webp, jpg, tga, hdr, ktx2, dds") { |v| explicit_format = Format.parse(v) }
            opt_parser.on("--quality Q", "JPEG/WebP quality 1-100 (default 90)") { |v| quality = v.to_i32 }
            opt_parser.on("--lossless", "Force lossless VP8L encoding for WebP output") { lossless = true }
            opt_parser.on("--lossy", "Force lossy VP8 encoding for WebP output") { lossless = false }
            opt_parser.on("--bit-depth BITS", "PNG bit depth: 8 (default) or 16") { |v| bit_depth = v.to_i32 }
            opt_parser.on("--png-compression MODE", "PNG compression: default, fast, best, or none") { |v| png_compression = PngCompression.parse(v) }
            decode_limits.register(opt_parser)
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

          out_file = output_path
          if out_file.nil? || out_file.empty?
            stderr.puts "Error: -o <out> is required"
            stderr.puts parser
            return 1
          end

          if crop_spec.nil? && flip_spec.nil? && rotate_deg.nil? && pad_spec.nil? && !pad_pot
            stderr.puts "Error: specify at least one transform (--crop, --flip, --rotate, --pad, or --pad-pot)"
            stderr.puts parser
            return 1
          end

          if pad_spec && pad_pot
            stderr.puts "Error: --pad and --pad-pot are mutually exclusive"
            return 1
          end

          in_path = positionals[0]
          decode_limits.with_limits do
            _, detected_slot = PBR::Detector.classify(in_path)
            cs = if normal_mode
                   ColorSpace::Linear
                 elsif explicit_cs = color_space
                   explicit_cs
                 elsif Format.from_extension?(in_path) == Format::HDR
                   ColorSpace::HDR
                 elsif detected_slot.linear?
                   ColorSpace::Linear
                 end

            img = Luster.read(in_path, color_space: cs)
            ops = [] of String

            # Deterministic pipeline order: crop -> flip -> rotate -> pad/pad-pot
            if cs_str = crop_spec
              cx, cy, cw, ch = parse_crop(cs_str)
              img = Transforms::Geometry.crop(img, cx, cy, cw, ch)
              ops << "crop(#{cx},#{cy},#{cw}x#{ch})"
            end

            if fs = flip_spec
              fh, fv = parse_flip(fs)
              img = Transforms::Geometry.flip(img, horizontal: fh, vertical: fv, normal_map: normal_mode)
              ops << "flip(#{fs.downcase})"
            end

            if deg = rotate_deg
              img = Transforms::Geometry.rotate(img, deg, normal_map: normal_mode, convention: normal_convention)
              ops << "rotate(#{deg})"
            end

            if pad_spec || pad_pot
              mode, color = parse_pad_mode(pad_mode_spec, img.color_space)
              if ps = pad_spec
                pw, ph = parse_size_pair(ps)
                img = Transforms::Geometry.pad(img, pw, ph, mode: mode, color: color, anchor: anchor)
                ops << "pad(#{pw}x#{ph})"
              else
                img = Transforms::Geometry.pad_pot(img, mode: mode, color: color, anchor: anchor)
                ops << "pad-pot(#{img.width}x#{img.height})"
              end
            end

            fmt = Formatters.resolve_output_format(out_file, explicit_format)
            Luster.write(
              out_file,
              img,
              format: fmt,
              quality: quality,
              bit_depth: bit_depth,
              lossless: lossless,
              png_compression: png_compression
            )
            stdout.puts "Wrote #{out_file} (#{img.width}x#{img.height}, #{ops.join(" -> ")}, #{fmt.label})"
          end

          0
        end

        private def self.parse_crop(spec : String) : {Int32, Int32, Int32, Int32}
          parts = spec.split(',').map(&.strip)
          unless parts.size == 4
            raise ValidationError.new("Invalid --crop value '#{spec}' (expected X,Y,W,H)")
          end
          x = parts[0].to_i32? || raise ValidationError.new("Invalid --crop x '#{parts[0]}'")
          y = parts[1].to_i32? || raise ValidationError.new("Invalid --crop y '#{parts[1]}'")
          w = parts[2].to_i32? || raise ValidationError.new("Invalid --crop width '#{parts[2]}'")
          h = parts[3].to_i32? || raise ValidationError.new("Invalid --crop height '#{parts[3]}'")
          {x, y, w, h}
        end

        private def self.parse_flip(spec : String) : {Bool, Bool}
          case spec.strip.downcase
          when "h", "x", "horizontal" then {true, false}
          when "v", "y", "vertical"   then {false, true}
          when "both", "hv", "xy"     then {true, true}
          else
            raise ValidationError.new("Unsupported --flip mode '#{spec}' (expected h, v, or both)")
          end
        end

        private def self.parse_size_pair(spec : String) : {Int32, Int32}
          parts = spec.downcase.split('x', 2)
          unless parts.size == 2
            raise ValidationError.new("Invalid --pad value '#{spec}' (expected WxH)")
          end
          w = parts[0].strip.to_i32? || raise ValidationError.new("Invalid --pad width '#{parts[0]}'")
          h = parts[1].strip.to_i32? || raise ValidationError.new("Invalid --pad height '#{parts[1]}'")
          {w, h}
        end

        private def self.parse_pad_mode(spec : String, cs : ColorSpace) : {Transforms::Geometry::PadMode, {Float32, Float32, Float32, Float32}?}
          trimmed = spec.strip
          if trimmed.starts_with?('#')
            hex = trimmed[1..]
            unless hex.size == 6 || hex.size == 8
              raise ValidationError.new("Invalid hex pad color '#{spec}' (expected #RRGGBB or #RRGGBBAA)")
            end
            r_u8 = hex[0, 2].to_u8?(16) || raise ValidationError.new("Invalid hex pad color '#{spec}'")
            g_u8 = hex[2, 2].to_u8?(16) || raise ValidationError.new("Invalid hex pad color '#{spec}'")
            b_u8 = hex[4, 2].to_u8?(16) || raise ValidationError.new("Invalid hex pad color '#{spec}'")
            a_u8 = hex.size == 8 ? (hex[6, 2].to_u8?(16) || raise ValidationError.new("Invalid hex pad color '#{spec}'")) : 255_u8
            srgb = cs.srgb?
            r = srgb ? ColorSpace.srgb_to_linear(r_u8 / 255.0_f32) : r_u8 / 255.0_f32
            g = srgb ? ColorSpace.srgb_to_linear(g_u8 / 255.0_f32) : g_u8 / 255.0_f32
            b = srgb ? ColorSpace.srgb_to_linear(b_u8 / 255.0_f32) : b_u8 / 255.0_f32
            a = a_u8 / 255.0_f32
            return {Transforms::Geometry::PadMode::Color, {r, g, b, a}}
          end
          {Transforms::Geometry::PadMode.parse(trimmed), nil}
        end
      end
    end
  end
end
