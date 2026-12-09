module CrImage::WEBP
  struct Options
    property quality : Int32 = 100

    def initialize(@use_extended_format : Bool = false, @quality : Int32 = 100)
      if @quality < 0 || @quality > 100
        raise ArgumentError.new("WebP quality must be between 0 and 100, got #{@quality}")
      end
    end
  end

  def self.write(path : String, image : CrImage::Image, quality : Int32) : Nil
    Encoder.write(path, image, quality)
  end

  def self.write(io : IO, image : CrImage::Image, quality : Int32) : Nil
    Encoder.write(io, image, quality)
  end

  module Encoder
    def self.write(path : String, img : CrImage::Image?, quality : Int32) : Nil
      write(path, img, Options.new(quality: quality))
    end

    def self.write(io : IO, img : CrImage::Image?, quality : Int32) : Nil
      write(io, img, Options.new(quality: quality))
    end

    def self.write(io : IO, img : CrImage::Image?, options : Options? = nil) : Nil
      raise ArgumentError.new("Image cannot be nil") if img.nil?

      validate_dimensions(img)
      opts = options || Options.new
      nrgba_img = convert_to_nrgba(img)
      bitstream_data, has_alpha = Writer.write_bitstream(nrgba_img, opts.quality)
      write_riff_container(io, bitstream_data, nrgba_img, has_alpha, opts)
    rescue ex : ArgumentError
      raise ex
    rescue ex : IO::Error
      raise IO::Error.new("Failed to write WebP data to stream: #{ex.message}")
    rescue ex : OverflowError
      raise IO::Error.new("Arithmetic overflow during WebP encoding: #{ex.message}\n#{ex.backtrace.join("\n")}")
    rescue ex
      raise IO::Error.new("Failed to encode WebP: #{ex.class}: #{ex.message}\n#{ex.backtrace.join("\n")}")
    end

    private def self.convert_to_nrgba(img : CrImage::Image) : CrImage::NRGBA
      return img if img.is_a?(CrImage::NRGBA)

      bounds = img.bounds
      width = bounds.width
      height = bounds.height
      nrgba = CrImage::NRGBA.new(bounds)
      dst_pix = nrgba.pix
      dst_stride = nrgba.stride

      if pal = img.as?(CrImage::Paletted)
        palette = pal.palette
        pal_nrgba = Array(CrImage::Color::NRGBA).new(palette.size) do |idx|
          color = palette[idx]
          case color
          when CrImage::Color::NRGBA
            color
          else
            CrImage::Color.nrgba_model.convert(color).as(CrImage::Color::NRGBA)
          end
        end

        src_pix = pal.pix
        src_stride = pal.stride
        pal_size = pal_nrgba.size
        fallback = CrImage::Color::NRGBA.new(0_u8, 0_u8, 0_u8, 255_u8)

        height.times do |y|
          src_row = y * src_stride
          dst_row = y * dst_stride
          width.times do |x|
            pal_idx = src_pix[src_row + x].to_i32
            color = pal_idx < pal_size ? pal_nrgba[pal_idx] : fallback
            dst = dst_row + x * 4
            dst_pix[dst] = color.r
            dst_pix[dst + 1] = color.g
            dst_pix[dst + 2] = color.b
            dst_pix[dst + 3] = color.a
          end
        end
        return nrgba
      end

      if rgba = img.as?(CrImage::RGBA)
        src_pix = rgba.pix
        src_stride = rgba.stride
        height.times do |y|
          src_row = y * src_stride
          dst_row = y * dst_stride
          width.times do |x|
            src = src_row + x * 4
            dst = dst_row + x * 4
            a_byte = src_pix[src + 3]
            if a_byte == 255_u8
              dst_pix[dst] = src_pix[src]
              dst_pix[dst + 1] = src_pix[src + 1]
              dst_pix[dst + 2] = src_pix[src + 2]
              dst_pix[dst + 3] = 255_u8
            elsif a_byte == 0_u8
              dst_pix[dst] = 0_u8
              dst_pix[dst + 1] = 0_u8
              dst_pix[dst + 2] = 0_u8
              dst_pix[dst + 3] = 0_u8
            else
              a32 = a_byte.to_u32
              r_val = (((src_pix[src].to_u32 * 0xffff_u32) // a32) >> 8).clamp(0_u32, 255_u32).to_u8
              g_val = (((src_pix[src + 1].to_u32 * 0xffff_u32) // a32) >> 8).clamp(0_u32, 255_u32).to_u8
              b_val = (((src_pix[src + 2].to_u32 * 0xffff_u32) // a32) >> 8).clamp(0_u32, 255_u32).to_u8
              dst_pix[dst] = r_val
              dst_pix[dst + 1] = g_val
              dst_pix[dst + 2] = b_val
              dst_pix[dst + 3] = a_byte
            end
          end
        end
        return nrgba
      end

      min_x = bounds.min.x
      min_y = bounds.min.y
      height.times do |y|
        dst_row = y * dst_stride
        width.times do |x|
          color = img.at(min_x + x, min_y + y)
          nrgba_color = CrImage::Color.nrgba_model.convert(color).as(CrImage::Color::NRGBA)
          dst = dst_row + x * 4
          dst_pix[dst] = nrgba_color.r
          dst_pix[dst + 1] = nrgba_color.g
          dst_pix[dst + 2] = nrgba_color.b
          dst_pix[dst + 3] = nrgba_color.a
        end
      end

      nrgba
    end
  end

  module HuffmanEncoder
    private def self.limit_depths(depths : Array(Int32), histogram : Array(Int32), max_depth : Int32) : Nil
      max_current_depth = depths.max? || 0
      return if max_current_depth <= max_depth

      depths.each_with_index do |depth, idx|
        depths[idx] = max_depth if depth > max_depth
      end

      max_kraft = 1_i64 << max_depth
      kraft = 0_i64
      depths.each do |depth|
        kraft += 1_i64 << (max_depth - depth) if depth > 0
      end

      while kraft > max_kraft
        best_sym = -1
        best_depth = -1
        best_freq = Int32::MAX

        depths.each_with_index do |depth, idx|
          next unless depth > 0 && depth < max_depth && histogram[idx] > 0
          freq = histogram[idx]
          if depth > best_depth || (depth == best_depth && freq < best_freq)
            best_sym = idx
            best_depth = depth
            best_freq = freq
          end
        end

        break if best_sym < 0
        depths[best_sym] += 1
        kraft -= 1_i64 << (max_depth - depths[best_sym])
      end

      while kraft < max_kraft
        deficit = max_kraft - kraft
        best_sym = -1
        best_depth = Int32::MAX
        best_freq = -1

        depths.each_with_index do |depth, idx|
          next unless depth > 1 && histogram[idx] > 0
          gain = 1_i64 << (max_depth - depth)
          next if gain > deficit
          freq = histogram[idx]
          if depth < best_depth || (depth == best_depth && freq > best_freq)
            best_sym = idx
            best_depth = depth
            best_freq = freq
          end
        end

        break if best_sym < 0
        gain = 1_i64 << (max_depth - depths[best_sym])
        depths[best_sym] -= 1
        kraft += gain
      end
    end

    def self.write_full_huffman_code(writer : BitWriter, codes : Array(HuffmanCode)) : Nil
      writer.write_bits(0_u64, 1)

      length_histogram = Array(Int32).new(19, 0)
      codes.each do |code|
        len = code.depth.clamp(0, 18)
        length_histogram[len] += 1
      end

      meta_codes = build_codes(length_histogram, 7)

      num_code_lengths = 4
      CODE_LENGTH_ORDER.each_with_index do |order, i|
        if order < length_histogram.size && length_histogram[order] > 0
          num_code_lengths = {i + 1, num_code_lengths}.max
        end
      end

      writer.write_bits((num_code_lengths - 4).to_u64, 4)

      num_code_lengths.times do |i|
        order = CODE_LENGTH_ORDER[i]
        depth = order < meta_codes.size ? meta_codes[order].depth : 0
        # Single-symbol meta-Huffman trees have depth == -1; VP8L encodes that as length 1.
        depth = 1 if depth < 0
        writer.write_bits(depth.to_u64, 3)
      end

      writer.write_bits(0_u64, 1)

      codes.each do |code|
        len = code.depth.clamp(0, 18)
        writer.write_code(meta_codes[len])
      end
    end
  end

  class TransformEncoder
    def self.extract_palette?(pixels : Array(CrImage::Color::NRGBA)) : Array(CrImage::Color::NRGBA)?
      return if pixels.empty?

      seen = Hash(UInt32, Int32).new
      palette = [] of CrImage::Color::NRGBA

      pixels.each do |pixel|
        key = pack_argb(pixel)
        next if seen.has_key?(key)
        return if palette.size >= 256
        seen[key] = palette.size
        palette << pixel
      end

      palette.sort_by! { |color| {color.a, color.g, color.r, color.b} }
      palette
    end

    def self.apply_palette(pixels : Array(CrImage::Color::NRGBA), width : Int32, height : Int32,
                           extracted_palette : Array(CrImage::Color::NRGBA)? = nil) : {Array(CrImage::Color::NRGBA), Int32}
      palette = extracted_palette ? extracted_palette.dup : extract_palette?(pixels)
      raise CrImage::FormatError.new("Palette exceeds 256 colors") if palette.nil?

      color_to_idx = Hash(UInt32, Int32).new(palette.size)
      palette.each_with_index do |color, idx|
        color_to_idx[pack_argb(color)] = idx
      end

      bundle = if palette.size <= 2
                 8
               elsif palette.size <= 4
                 4
               elsif palette.size <= 16
                 2
               else
                 1
               end
      bits_per_pixel = 8 // bundle
      pw = (width + bundle - 1) // bundle
      packed = Array(CrImage::Color::NRGBA).new(pw * height, CrImage::Color::NRGBA.new(0_u8, 0_u8, 0_u8, 255_u8))

      height.times do |y|
        src_row = y * width
        dst_row = y * pw
        pw.times do |x|
          pack = 0
          base_px = x * bundle
          bundle.times do |i|
            px = base_px + i
            break if px >= width
            idx = color_to_idx[pack_argb(pixels[src_row + px])]
            pack |= idx << (i * bits_per_pixel)
          end
          packed[dst_row + x] = CrImage::Color::NRGBA.new(0_u8, pack.to_u8, 0_u8, 255_u8)
        end
      end

      (palette.size - 1).downto(1) do |i|
        palette[i] = CrImage::Color::NRGBA.new(
          (palette[i].r &- palette[i - 1].r).to_u8,
          (palette[i].g &- palette[i - 1].g).to_u8,
          (palette[i].b &- palette[i - 1].b).to_u8,
          (palette[i].a &- palette[i - 1].a).to_u8
        )
      end

      pixels.replace(packed)
      {palette, pw}
    end

    @[AlwaysInline]
    private def self.pack_argb(color : CrImage::Color::NRGBA) : UInt32
      (color.a.to_u32 << 24) | (color.r.to_u32 << 16) | (color.g.to_u32 << 8) | color.b.to_u32
    end
  end

  module Writer
    def self.write_bitstream(img : CrImage::NRGBA, quality : Int32 = 100) : {Bytes, Bool}
      if quality < 0 || quality > 100
        raise ArgumentError.new("WebP quality must be between 0 and 100, got #{quality}")
      end

      pixels = flatten_image(img)
      apply_near_lossless!(pixels, quality) if quality < 100

      has_alpha = pixels.any? { |pixel| pixel.a != 255_u8 }

      writer = BitWriter.new
      write_vp8l_header(writer, img.bounds, has_alpha)

      width = img.bounds.width
      height = img.bounds.height

      if extracted_palette = CrImage::WEBP::TransformEncoder.extract_palette?(pixels)
        writer.write_bits(1_u64, 1)
        writer.write_bits(TRANSFORM_COLOR_INDEXING.to_u64, 2)

        palette, pw = CrImage::WEBP::TransformEncoder.apply_palette(pixels, width, height, extracted_palette)
        width = pw

        writer.write_bits((palette.size - 1).to_u64, 8)
        write_image_data(writer, palette, palette.size, 1, false, 0)

        writer.write_bits(0_u64, 1)
        write_image_data(writer, pixels, width, height, true, 0)
      else
        writer.write_bits(1_u64, 1)
        writer.write_bits(TRANSFORM_SUB_GREEN.to_u64, 2)
        CrImage::WEBP::TransformEncoder.apply_subtract_green(pixels)

        writer.write_bits(1_u64, 1)
        writer.write_bits(TRANSFORM_PREDICT.to_u64, 2)

        tile_bits, bw, bh, blocks = CrImage::WEBP::TransformEncoder.apply_predictor(pixels, width, height)
        writer.write_bits((tile_bits - 2).to_u64, 3)
        write_image_data(writer, blocks, bw, bh, false, 4)

        writer.write_bits(0_u64, 1)
        write_image_data(writer, pixels, width, height, true, 4)
      end

      writer.align_byte

      data = writer.to_slice
      if data.size.odd?
        padded = Bytes.new(data.size + 1)
        data.copy_to(padded)
        padded[data.size] = 0_u8
        data = padded
      end

      {data, has_alpha}
    end

    private def self.flatten_image(img : CrImage::NRGBA) : Array(CrImage::Color::NRGBA)
      width = img.bounds.width
      height = img.bounds.height
      pix = img.pix
      stride = img.stride
      pixels = Array(CrImage::Color::NRGBA).new(width * height)

      height.times do |y|
        row = y * stride
        width.times do |x|
          src = row + x * 4
          pixels << CrImage::Color::NRGBA.new(pix[src], pix[src + 1], pix[src + 2], pix[src + 3])
        end
      end

      pixels
    end

    private def self.apply_near_lossless!(pixels : Array(CrImage::Color::NRGBA), quality : Int32) : Nil
      delta = 100 - quality
      step = (1.0 + 0.14 * delta + 0.0042 * delta * delta).round.to_i32.clamp(2, 64)
      alpha_step = quality >= 80 ? 1 : (step // 2).clamp(1, 32)
      half_step = step >> 1
      half_alpha = alpha_step >> 1

      pixels.each_with_index do |pixel, idx|
        r = quantize_channel(pixel.r, step, half_step)
        g = quantize_channel(pixel.g, step, half_step)
        b = quantize_channel(pixel.b, step, half_step)
        a = alpha_step <= 1 ? pixel.a : quantize_channel(pixel.a, alpha_step, half_alpha)
        pixels[idx] = CrImage::Color::NRGBA.new(r, g, b, a)
      end
    end

    @[AlwaysInline]
    private def self.quantize_channel(value : UInt8, step : Int32, half : Int32) : UInt8
      return value if value == 0_u8 || value == 255_u8
      quantized = ((value.to_i32 + half) // step) * step
      quantized > 255 ? 255_u8 : quantized.to_u8
    end
  end
end
