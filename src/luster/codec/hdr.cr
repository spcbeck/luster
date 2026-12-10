module Luster
  module Codec
    # Pure-Crystal Radiance RGBE (`.hdr`) decoder, encoder, and header inspector.
    #
    # Supports both new-style adaptive RLE scanlines and uncompressed RGBE scanlines.
    module HDR
      RADIANCE_MAGIC = "#?RADIANCE".to_slice
      RGBE_MAGIC     = "#?RGBE".to_slice

      struct HeaderInfo
        getter width : Int32
        getter height : Int32
        getter exposure : Float64
        getter? flip_x : Bool
        getter? flip_y : Bool
        getter data_offset : Int32

        def initialize(
          @width : Int32,
          @height : Int32,
          @exposure : Float64,
          @flip_x : Bool,
          @flip_y : Bool,
          @data_offset : Int32,
        )
        end
      end

      def self.looks_like_hdr?(bytes : Bytes) : Bool
        return true if bytes.size >= RADIANCE_MAGIC.size && bytes[0, RADIANCE_MAGIC.size] == RADIANCE_MAGIC
        return true if bytes.size >= RGBE_MAGIC.size && bytes[0, RGBE_MAGIC.size] == RGBE_MAGIC
        false
      end

      def self.inspect(bytes : Bytes) : HeaderInfo
        raise FormatError.new("Not a Radiance HDR file") unless looks_like_hdr?(bytes)

        pos = 0
        format_ok = false
        exposure = 1.0
        found_blank = false

        while pos < bytes.size
          line, next_pos = read_line(bytes, pos)
          pos = next_pos

          if line.empty?
            found_blank = true
            break
          end

          next if line.starts_with?('#')

          if line.starts_with?("FORMAT=")
            fmt = line[7..].strip
            raise FormatError.new("Unsupported Radiance HDR format '#{fmt}'") unless fmt == "32-bit_rle_rgbe"
            format_ok = true
          elsif line.starts_with?("EXPOSURE=")
            if val = line[9..].strip.to_f64?
              exposure *= val if val > 0.0
            end
          end
        end

        raise FormatError.new("Truncated Radiance HDR header") unless found_blank
        raise FormatError.new("Radiance HDR missing FORMAT=32-bit_rle_rgbe") unless format_ok

        res_line, data_offset = read_line(bytes, pos)
        parts = res_line.split(' ', remove_empty: true)
        raise FormatError.new("Invalid Radiance HDR resolution line '#{res_line}'") unless parts.size == 4

        y_axis = parts[0]
        h_val = parts[1].to_i32? || raise FormatError.new("Invalid HDR height '#{parts[1]}'")
        x_axis = parts[2]
        w_val = parts[3].to_i32? || raise FormatError.new("Invalid HDR width '#{parts[3]}'")

        raise FormatError.new("Unsupported HDR Y axis '#{y_axis}'") unless y_axis == "-Y" || y_axis == "+Y"
        raise FormatError.new("Unsupported HDR X axis '#{x_axis}'") unless x_axis == "+X" || x_axis == "-X"
        raise FormatError.new("Invalid HDR dimensions #{w_val}x#{h_val}") if w_val <= 0 || h_val <= 0

        HeaderInfo.new(
          width: w_val,
          height: h_val,
          exposure: exposure,
          flip_x: x_axis == "-X",
          flip_y: y_axis == "+Y",
          data_offset: data_offset
        )
      end

      def self.decode(bytes : Bytes, color_space : ColorSpace = ColorSpace::HDR) : Image
        info = inspect(bytes)
        w = info.width
        h = info.height
        pos = info.data_offset

        total_floats = Binary.checked_byte_size(w, h, 4)
        scanline_bytes = Binary.checked_byte_size(w, 1, 4)
        pixels = Slice(Float32).new(total_floats, 0.0_f32)
        scanline = Bytes.new(scanline_bytes)
        inv_exposure = (info.exposure > 0.0 && info.exposure != 1.0) ? (1.0 / info.exposure) : 1.0
        exp_scale = Slice(Float64).new(256) do |exp_idx|
          exp_idx == 0 ? 0.0 : Math.ldexp(1.0, exp_idx - 136) * inv_exposure
        end

        h.times do |src_y|
          pos = read_scanline(bytes, pos, w, scanline)
          dst_y = info.flip_y? ? (h - 1 - src_y) : src_y

          w.times do |src_x|
            dst_x = info.flip_x? ? (w - 1 - src_x) : src_x
            s_idx = src_x * 4
            d_idx = (dst_y * w + dst_x) * 4

            r_b = scanline[s_idx]
            g_b = scanline[s_idx + 1]
            b_b = scanline[s_idx + 2]
            e_b = scanline[s_idx + 3]

            if e_b == 0_u8
              pixels[d_idx] = 0.0_f32
              pixels[d_idx + 1] = 0.0_f32
              pixels[d_idx + 2] = 0.0_f32
              pixels[d_idx + 3] = 1.0_f32
            else
              scale = exp_scale.unsafe_fetch(e_b.to_i32)
              r = ((r_b.to_f64 + 0.5) * scale).to_f32
              g = ((g_b.to_f64 + 0.5) * scale).to_f32
              b = ((b_b.to_f64 + 0.5) * scale).to_f32
              pixels[d_idx] = r
              pixels[d_idx + 1] = g
              pixels[d_idx + 2] = b
              pixels[d_idx + 3] = 1.0_f32
            end
          end
        end

        Image.new(w, h, color_space, pixels)
      end

      def self.encode(image : Image, io : IO, rle : Bool = true) : Nil
        w = image.width
        h = image.height
        io << "#?RADIANCE\n"
        io << "FORMAT=32-bit_rle_rgbe\n\n"
        io << "-Y " << h << " +X " << w << "\n"

        use_rle = rle && w >= 8 && w <= 0x7FFF
        pix = image.pixels
        planes = Bytes.new(w * 4)

        h.times do |y|
          row_base = y * w * 4
          if use_rle
            # Planar order for RLE: all R, all G, all B, all E
            w.times do |x|
              idx = row_base + x * 4
              rgbe = float_to_rgbe(pix[idx], pix[idx + 1], pix[idx + 2])
              planes[x] = rgbe[0]
              planes[w + x] = rgbe[1]
              planes[2 * w + x] = rgbe[2]
              planes[3 * w + x] = rgbe[3]
            end

            io.write_byte(2_u8)
            io.write_byte(2_u8)
            io.write_byte(((w >> 8) & 0xFF).to_u8)
            io.write_byte((w & 0xFF).to_u8)

            4.times do |ch|
              write_rle_channel(io, planes[ch * w, w])
            end
          else
            w.times do |x|
              idx = row_base + x * 4
              rgbe = float_to_rgbe(pix[idx], pix[idx + 1], pix[idx + 2])
              io.write_byte(rgbe[0])
              io.write_byte(rgbe[1])
              io.write_byte(rgbe[2])
              io.write_byte(rgbe[3])
            end
          end
        end
      end

      private def self.read_line(bytes : Bytes, start : Int32) : {String, Int32}
        pos = start
        while pos < bytes.size && bytes[pos] != 0x0A_u8
          pos += 1
        end
        end_pos = pos
        end_pos -= 1 if end_pos > start && bytes[end_pos - 1] == 0x0D_u8
        line = String.new(bytes[start...end_pos])
        next_pos = pos < bytes.size ? pos + 1 : pos
        {line, next_pos}
      end

      private def self.read_scanline(bytes : Bytes, pos : Int32, width : Int32, scanline : Bytes) : Int32
        raise FormatError.new("Truncated Radiance HDR scanline") if pos + 4 > bytes.size

        b0 = bytes[pos]
        b1 = bytes[pos + 1]
        b2 = bytes[pos + 2]
        b3 = bytes[pos + 3]

        # Check new-style adaptive RLE marker: 2, 2, width_hi, width_lo
        if width >= 8 && width <= 0x7FFF && b0 == 2_u8 && b1 == 2_u8 && (b2 & 0x80_u8) == 0_u8
          encoded_width = (b2.to_i32 << 8) | b3.to_i32
          raise FormatError.new("HDR scanline width mismatch: expected #{width}, got #{encoded_width}") unless encoded_width == width

          cur = pos + 4
          4.times do |ch|
            x = 0
            while x < width
              raise FormatError.new("Truncated HDR RLE run") if cur >= bytes.size
              code = bytes[cur]
              cur += 1
              if code > 128_u8
                count = code.to_i32 - 128
                raise FormatError.new("HDR RLE run overflows scanline") if x + count > width
                raise FormatError.new("Truncated HDR RLE run value") if cur >= bytes.size
                val = bytes[cur]
                cur += 1
                count.times do
                  scanline[x * 4 + ch] = val
                  x += 1
                end
              else
                count = code.to_i32
                raise FormatError.new("Invalid HDR RLE count 0") if count == 0
                raise FormatError.new("HDR RLE literal overflows scanline") if x + count > width
                raise FormatError.new("Truncated HDR RLE literal data") if cur + count > bytes.size
                count.times do
                  scanline[x * 4 + ch] = bytes[cur]
                  cur += 1
                  x += 1
                end
              end
            end
          end
          return cur
        end

        # Fallback: uncompressed RGBE scanline
        needed = width * 4
        raise FormatError.new("Truncated uncompressed HDR scanline") if pos + needed > bytes.size
        bytes[pos, needed].copy_to(scanline)
        pos + needed
      end

      private def self.float_to_rgbe(r : Float32, g : Float32, b : Float32) : {UInt8, UInt8, UInt8, UInt8}
        rf = (r.finite? && r > 0.0_f32) ? r.to_f64 : 0.0
        gf = (g.finite? && g > 0.0_f32) ? g.to_f64 : 0.0
        bf = (b.finite? && b > 0.0_f32) ? b.to_f64 : 0.0

        max_v = Math.max(rf, Math.max(gf, bf))
        return {0_u8, 0_u8, 0_u8, 0_u8} if !max_v.finite? || max_v < 1e-32

        mant, exp = Math.frexp(max_v)
        scale = mant * 256.0 / max_v
        e_byte = (exp + 128).clamp(1, 255).to_u8
        {
          (rf * scale).clamp(0.0, 255.0).to_u8,
          (gf * scale).clamp(0.0, 255.0).to_u8,
          (bf * scale).clamp(0.0, 255.0).to_u8,
          e_byte,
        }
      end

      private def self.write_rle_channel(io : IO, data : Bytes) : Nil
        len = data.size
        i = 0
        while i < len
          run = 1
          while i + run < len && run < 127 && data[i + run] == data[i]
            run += 1
          end

          if run >= 4
            io.write_byte((128 + run).to_u8)
            io.write_byte(data[i])
            i += run
          else
            lit = 1
            while i + lit < len && lit < 128
              # Look ahead to break before a run of >= 4 identical bytes
              if i + lit + 3 < len &&
                 data[i + lit] == data[i + lit + 1] &&
                 data[i + lit] == data[i + lit + 2] &&
                 data[i + lit] == data[i + lit + 3]
                break
              end
              lit += 1
            end
            io.write_byte(lit.to_u8)
            io.write(data[i, lit])
            i += lit
          end
        end
      end
    end
  end
end
