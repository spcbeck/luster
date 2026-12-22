require "option_parser"

module Luster
  module CLI
    module Commands
      module Unpack
        def self.run(args : Array(String), stdout : IO, stderr : IO) : Int32
          output_dir : String? = nil
          orm_mode = false
          r_out : String? = nil
          g_out : String? = nil
          b_out : String? = nil
          a_out : String? = nil
          invert_r = false
          invert_g = false
          invert_b = false
          invert_a = false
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
            opt_parser.banner = "Usage: luster unpack <input> [options]"
            opt_parser.on("-o DIR", "--output DIR", "Output directory for --orm extraction") { |v| output_dir = v }
            opt_parser.on("--orm", "Split packed ORM texture into <stem>_ao, _roughness, _metallic") { orm_mode = true }
            opt_parser.on("--r FILE", "Write extracted red channel to FILE") { |v| r_out = v }
            opt_parser.on("--g FILE", "Write extracted green channel to FILE") { |v| g_out = v }
            opt_parser.on("--b FILE", "Write extracted blue channel to FILE") { |v| b_out = v }
            opt_parser.on("--a FILE", "Write extracted alpha channel to FILE") { |v| a_out = v }
            opt_parser.on("--invert-r", "Invert red channel (1 - x)") { invert_r = true }
            opt_parser.on("--invert-g", "Invert green channel (1 - x)") { invert_g = true }
            opt_parser.on("--invert-b", "Invert blue channel (1 - x)") { invert_b = true }
            opt_parser.on("--invert-a", "Invert alpha channel (1 - x)") { invert_a = true }
            opt_parser.on("--color-space CS", "Input color space: linear (default for --orm), srgb, or hdr") { |v| color_space = ColorSpace.parse(v) }
            opt_parser.on("--format FMT", "Default output format for --orm: png (default), webp, jpg, tga, hdr, ktx2, dds") { |v| explicit_format = Format.parse(v) }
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

          unless orm_mode || r_out || g_out || b_out || a_out
            stderr.puts "Error: specify --orm or at least one channel output (--r/--g/--b/--a)"
            stderr.puts parser
            return 1
          end

          if orm_mode && (output_dir.nil? || output_dir.try(&.empty?))
            stderr.puts "Error: -o <dir> is required with --orm"
            stderr.puts parser
            return 1
          end

          in_path = positionals[0]
          resolved_format = explicit_format
          resolved_cs = color_space
          resolved_dir = output_dir
          resolved_r = r_out
          resolved_g = g_out
          resolved_b = b_out
          resolved_a = a_out
          decode_limits.with_limits do
            _, detected_slot = PBR::Detector.classify(in_path)
            cs = if explicit_cs = resolved_cs
                   explicit_cs
                 elsif orm_mode || detected_slot.linear?
                   ColorSpace::Linear
                 elsif Format.from_extension?(in_path) == Format::HDR
                   ColorSpace::HDR
                 else
                   ColorSpace::Linear
                 end
            img = Luster.read(in_path, color_space: cs)
            default_fmt = resolved_format || Format::PNG
            targets = [] of {Transforms::Pack::ChannelSelector, Bool, String}

            if orm_mode
              dir = resolved_dir || "."
              raw_stem = File.basename(in_path, File.extname(in_path))
              stem = raw_stem.sub(/_orm$/i, "")
              stem = raw_stem if stem.empty?
              ext = default_fmt.extension

              targets << {Transforms::Pack::ChannelSelector::R, invert_r, resolved_r || File.join(dir, "#{stem}_ao#{ext}")}
              targets << {Transforms::Pack::ChannelSelector::G, invert_g, resolved_g || File.join(dir, "#{stem}_roughness#{ext}")}
              targets << {Transforms::Pack::ChannelSelector::B, invert_b, resolved_b || File.join(dir, "#{stem}_metallic#{ext}")}
              targets << {Transforms::Pack::ChannelSelector::A, invert_a, resolved_a} if resolved_a
            else
              targets << {Transforms::Pack::ChannelSelector::R, invert_r, resolved_r} if resolved_r
              targets << {Transforms::Pack::ChannelSelector::G, invert_g, resolved_g} if resolved_g
              targets << {Transforms::Pack::ChannelSelector::B, invert_b, resolved_b} if resolved_b
              targets << {Transforms::Pack::ChannelSelector::A, invert_a, resolved_a} if resolved_a
            end

            written = [] of String
            targets.each do |selector, invert, path|
              ch_img = Transforms::Unpack.channel(img, selector, invert: invert)
              fmt = Formatters.resolve_output_format(path, resolved_format)
              Luster.write(
                path,
                ch_img,
                format: fmt,
                quality: quality,
                bit_depth: bit_depth,
                lossless: lossless,
                png_compression: png_compression
              )
              written << path
            end

            stdout.puts "Unpacked #{written.size} channel(s): #{written.join(", ")}"
          end

          0
        end
      end
    end
  end
end
