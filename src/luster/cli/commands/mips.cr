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
          slices_spec : String? = nil
          volume_depth : Int32? = nil
          toksvig_normal_path : String? = nil
          toksvig_channel_spec : String? = nil
          toksvig_strength = 1.0_f32
          pixel_format : GPUPixelFormat? = nil
          supercompression = Codec::KTX2::Supercompression::None
          ktx2_mode : Ktx2Mode? = nil
          no_rdo = false
          explicit_format : Format? = nil
          quality = 90
          lossless : Bool? = nil
          png_compression = PngCompression::Default
          decode_limits = Formatters::DecodeLimitArgs.new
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
            opt_parser.on("--slices COLSxROWS", "Treat input as a tiled 2D slice sheet and build a 3D KTX2 volume") { |v| slices_spec = v }
            opt_parser.on("--depth D", "Number of Z slices to extract from --slices sheet (default cols*rows)") { |v| volume_depth = v.to_i32 }
            opt_parser.on("--toksvig-normal FILE", "Bake Toksvig specular-AA roughness variance from normal map FILE") { |v| toksvig_normal_path = v }
            opt_parser.on("--toksvig-channel CH", "Target channel for Toksvig roughness: r, g, b, a, or luma (default g for ORM else luma)") { |v| toksvig_channel_spec = v }
            opt_parser.on("--toksvig-strength VAL", "Toksvig variance strength multiplier (default 1.0)") { |v| toksvig_strength = v.to_f32 }
            opt_parser.on("--pixel-format FMT", "GPU container pixel format: rgba8, rgba8_srgb, rgba16f, rgba32f, bc7, bc7_srgb, etc2, etc2_srgb, etc2_rgb8, etc2_rgb8_srgb") { |v| pixel_format = GPUPixelFormat.parse(v) }
            opt_parser.on("--supercompression MODE", "KTX2 supercompression: none (default), zlib, or zstd") { |v| supercompression = Codec::KTX2::Supercompression.parse(v) }
            opt_parser.on("--ktx2-mode MODE", "BasisU KTX2 encoding mode: auto, uastc, etc1s, xuastc[_WxH], uastc_hdr_4x4, or uastc_hdr_6x6i") { |v| ktx2_mode = Ktx2Mode.parse(v) }
            opt_parser.on("--no-rdo", "Disable BasisU UASTC RDO optimization for faster encoding") { no_rdo = true }
            opt_parser.on("--format FMT", "Output format: png, hdr, webp, jpg, tga, ktx2, dds") { |v| explicit_format = Format.parse(v) }
            opt_parser.on("--quality Q", "JPEG/WebP/BasisU quality 1-100 (default 90)") { |v| quality = v.to_i32 }
            opt_parser.on("--lossless", "Force lossless VP8L encoding for WebP output") { lossless = true }
            opt_parser.on("--lossy", "Force lossy VP8 encoding for WebP output") { lossless = false }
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

          out_target = output_path
          if out_target.nil? || out_target.empty?
            stderr.puts "Error: -o <out> is required"
            stderr.puts parser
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
            out_fmt = explicit_format || Format.from_extension?(out_target)

            if slice_str = slices_spec
              raise ValidationError.new("--slices cannot be combined with --strip") if strip
              raise ValidationError.new("--slices cannot be combined with --ktx2-mode") if ktx2_mode
              raise ValidationError.new("--slices cannot be combined with --normal") if normal_mode
              raise ValidationError.new("--slices cannot be combined with --bleed") if bleed
              raise ValidationError.new("--slices cannot be combined with --toksvig-normal") if toksvig_normal_path
              unless out_fmt && out_fmt.ktx2?
                raise ValidationError.new("--slices requires KTX2 output (.ktx2 or --format ktx2)")
              end
              parts = slice_str.downcase.split('x', 2)
              if parts.size != 2
                raise ValidationError.new("Invalid --slices value '#{slice_str}' (expected COLSxROWS, e.g. 8x8)")
              end
              cols = parts[0].to_i32? || raise ValidationError.new("Invalid --slices columns '#{parts[0]}'")
              rows = parts[1].to_i32? || raise ValidationError.new("Invalid --slices rows '#{parts[1]}'")

              vol = Volume.from_slice_sheet(img, cols, rows, depth: volume_depth)
              vol_mips = Transforms::Mips.generate_3d(vol, max_levels: max_levels, filter: filter)
              Luster.write_gpu_container(
                out_target,
                vol_mips,
                format: Format::KTX2,
                pixel_format: pixel_format,
                supercompression: supercompression
              )
              stdout.puts "Wrote 3D #{out_target} (#{vol.width}x#{vol.height}x#{vol.depth}, #{vol_mips.size} mip levels, ktx2)"
              return 0
            end

            if toksvig_normal_path && normal_mode
              raise ValidationError.new("--toksvig-normal cannot be combined with --normal")
            end
            if pf = pixel_format
              if ktx2_mode && pf.block_compressed?
                raise ValidationError.new("Cannot combine --ktx2-mode with block-compressed --pixel-format '#{pf.label}'")
              end
              if out_fmt && out_fmt.dds? && !pf.dds_supported?
                raise ValidationError.new("DDS containers do not support --pixel-format '#{pf.label}' (use ktx2 for ETC2 or bc7/rgba for dds)")
              end
            end

            if !strip && out_fmt && out_fmt.ktx2? && (km = ktx2_mode)
              if pf = pixel_format
                if pf == GPUPixelFormat::RGBA16F || pf == GPUPixelFormat::RGBA32F
                  raise ValidationError.new("BasisU --ktx2-mode '#{km.label}' does not support floating-point --pixel-format '#{pf.label}' (omit --pixel-format or use rgba8/rgba8_srgb)")
                end
              end
              if tn_path = toksvig_normal_path
                toksvig_ch = if ch_str = toksvig_channel_spec
                               Transforms::Pack::ChannelSelector.parse?(ch_str) ||
                                 raise ValidationError.new("Unsupported --toksvig-channel '#{ch_str}' (expected r, g, b, a, or luma)")
                             elsif detected_slot.orm?
                               Transforms::Pack::ChannelSelector::G
                             else
                               Transforms::Pack::ChannelSelector::Luma
                             end
                normal_img = Luster.read(tn_path, color_space: ColorSpace::Linear)
                levels = Transforms::Mips.generate_toksvig(
                  img,
                  normal_img,
                  channel: toksvig_ch,
                  strength: toksvig_strength,
                  max_levels: max_levels,
                  filter: filter,
                  bleed: bleed,
                  bleed_radius: bleed_radius
                )
                Luster.write_basisu_ktx2(
                  out_target,
                  levels,
                  mode: km,
                  is_data: true,
                  is_normal: false,
                  quality: quality,
                  rdo: !no_rdo
                )
                stdout.puts "Wrote #{out_target} (#{img.width}x#{img.height}, #{levels.size} mip levels, BasisU #{km.label}, ktx2)"
                return 0
              end
              src_img = bleed ? Transforms::Bleed.call(img, radius: bleed_radius) : img
              is_data = normal_mode || img.color_space.linear? || detected_slot.linear?
              Luster.write_basisu_ktx2(
                out_target,
                src_img,
                mode: km,
                is_data: is_data,
                is_normal: normal_mode,
                quality: quality,
                gen_mips: true,
                max_levels: max_levels,
                rdo: !no_rdo
              )
              stdout.puts "Wrote #{out_target} (#{img.width}x#{img.height}, BasisU #{km.label}, ktx2)"
              return 0
            end

            levels = if tn_path = toksvig_normal_path
                       toksvig_ch = if ch_str = toksvig_channel_spec
                                      Transforms::Pack::ChannelSelector.parse?(ch_str) ||
                                        raise ValidationError.new("Unsupported --toksvig-channel '#{ch_str}' (expected r, g, b, a, or luma)")
                                    elsif detected_slot.orm?
                                      Transforms::Pack::ChannelSelector::G
                                    else
                                      Transforms::Pack::ChannelSelector::Luma
                                    end
                       normal_img = Luster.read(tn_path, color_space: ColorSpace::Linear)
                       Transforms::Mips.generate_toksvig(
                         img,
                         normal_img,
                         channel: toksvig_ch,
                         strength: toksvig_strength,
                         max_levels: max_levels,
                         filter: filter,
                         bleed: bleed,
                         bleed_radius: bleed_radius
                       )
                     else
                       Transforms::Mips.generate(
                         img,
                         max_levels: max_levels,
                         filter: filter,
                         normal_map: normal_mode,
                         bleed: bleed,
                         bleed_radius: bleed_radius
                       )
                     end

            if strip
              fmt = out_fmt || Format::PNG
              strip_img = Transforms::Mips.to_strip(levels)
              Formatters.warn_ignored_container_flags(stderr, fmt, pixel_format, supercompression, ktx2_mode: ktx2_mode)
              if fmt.gpu_container?
                Luster.write_gpu_container(
                  out_target,
                  [[strip_img]],
                  format: fmt,
                  pixel_format: pixel_format,
                  supercompression: supercompression,
                  quality: quality
                )
              else
                Luster.write(out_target, strip_img, format: fmt, quality: quality, lossless: lossless, png_compression: png_compression)
              end
              stdout.puts "Wrote mip strip #{out_target} (#{strip_img.width}x#{strip_img.height}, #{levels.size} levels, #{fmt.label})"
              return 0
            end

            if out_fmt && out_fmt.gpu_container?
              Formatters.warn_ignored_container_flags(stderr, out_fmt, nil, supercompression, ktx2_mode: ktx2_mode)
              packed = levels.map { |lvl| [lvl] }
              Luster.write_gpu_container(
                out_target,
                packed,
                format: out_fmt,
                pixel_format: pixel_format,
                supercompression: supercompression,
                quality: quality
              )
              stdout.puts "Wrote #{out_target} (#{img.width}x#{img.height}, #{levels.size} mip levels, #{out_fmt.label})"
              return 0
            end

            # Individual mip files
            fmt = out_fmt || (img.color_space.hdr? ? Format::HDR : Format::PNG)
            Formatters.warn_ignored_container_flags(stderr, fmt, pixel_format, supercompression, ktx2_mode: ktx2_mode)
            in_stem = File.basename(in_path, File.extname(in_path))

            out_dir, stem = Formatters.resolve_out_dir_and_stem(out_target, in_stem)
            Luster.mkdir_p(out_dir)

            levels.each_with_index do |lvl, idx|
              mip_path = File.join(out_dir, "#{stem}_mip#{idx}#{fmt.extension}")
              Luster.write(mip_path, lvl, format: fmt, quality: quality, lossless: lossless, png_compression: png_compression)
            end

            stdout.puts "Wrote #{levels.size} mip levels to #{out_dir}/#{stem}_mip0..#{levels.size - 1}#{fmt.extension}"
          end
          0
        end
      end
    end
  end
end
