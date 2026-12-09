module CrImage::JPEG
  # Fixed-point IEEE-1180 2D IDCT using 64-bit integer arithmetic so large
  # coefficients in high-contrast rgb24/pal8 inputs never trigger OverflowError.
  module IDCT
    private W1    = 2841_i64
    private W2    = 2676_i64
    private W3    = 2408_i64
    private W5    = 1609_i64
    private W6    = 1108_i64
    private W7    =  565_i64
    private W1PW7 = W1 + W7
    private W1MW7 = W1 - W7
    private W2PW6 = W2 + W6
    private W2MW6 = W2 - W6
    private W3PW5 = W3 + W5
    private W3MW5 = W3 - W5
    private R2    = 181_i64

    def self.transform(block : Indexable(Int32)) : Array(Int32)
      raise ArgumentError.new("Block must have 64 elements") unless block.size == 64

      src = StaticArray(Int64, 64).new(0_i64)
      64.times { |i| src[i] = block[i].to_i64 }
      dst = idct_2d(src)
      Array(Int32).new(64) { |i| (dst[i] + 128_i64).clamp(0_i64, 255_i64).to_i32 }
    end

    def self.dequantize_pixels_safe!(block : Indexable(Int32), quant : Indexable(UInt16), output : Bytes) : Nil
      raise ArgumentError.new("Output must have 64 elements") unless output.size == 64
      raise ArgumentError.new("Block must have 64 elements") unless block.size == 64
      raise ArgumentError.new("Quant table must have 64 elements") unless quant.size == 64

      src = StaticArray(Int64, 64).new(0_i64)
      64.times { |i| src[i] = block[i].to_i64 * quant[i].to_i64 }
      dst = idct_2d(src)
      64.times { |i| output[i] = (dst[i] + 128_i64).clamp(0_i64, 255_i64).to_u8 }
    end

    private def self.idct_2d(src : StaticArray(Int64, 64)) : StaticArray(Int64, 64)
      dst = StaticArray(Int64, 64).new(0_i64)

      # Horizontal pass
      8.times do |row|
        off = row * 8
        b0 = src[off]
        b1 = src[off + 1]
        b2 = src[off + 2]
        b3 = src[off + 3]
        b4 = src[off + 4]
        b5 = src[off + 5]
        b6 = src[off + 6]
        b7 = src[off + 7]

        if b1 == 0 && b2 == 0 && b3 == 0 && b4 == 0 && b5 == 0 && b6 == 0 && b7 == 0
          dc = b0 << 3
          8.times { |i| dst[off + i] = dc }
          next
        end

        x0 = (b0 << 11) + 128_i64
        x1 = b4 << 11
        x2 = b6
        x3 = b2
        x4 = b1
        x5 = b7
        x6 = b5
        x7 = b3

        x8 = W7 * (x4 + x5)
        x4 = x8 + W1MW7 * x4
        x5 = x8 - W1PW7 * x5
        x8 = W3 * (x6 + x7)
        x6 = x8 - W3MW5 * x6
        x7 = x8 - W3PW5 * x7

        x8 = x0 + x1
        x0 -= x1
        x1 = W6 * (x3 + x2)
        x2 = x1 - W2PW6 * x2
        x3 = x1 + W2MW6 * x3
        x1 = x4 + x6
        x4 -= x6
        x6 = x5 + x7
        x5 -= x7

        x7 = x8 + x3
        x8 -= x3
        x3 = x0 + x2
        x0 -= x2
        x2 = (R2 * (x4 + x5) + 128_i64) >> 8
        x4 = (R2 * (x4 - x5) + 128_i64) >> 8

        dst[off] = (x7 + x1) >> 8
        dst[off + 1] = (x3 + x2) >> 8
        dst[off + 2] = (x0 + x4) >> 8
        dst[off + 3] = (x8 + x6) >> 8
        dst[off + 4] = (x8 - x6) >> 8
        dst[off + 5] = (x0 - x4) >> 8
        dst[off + 6] = (x3 - x2) >> 8
        dst[off + 7] = (x7 - x1) >> 8
      end

      # Vertical pass
      8.times do |col|
        c0 = dst[col]
        c1 = dst[8 + col]
        c2 = dst[16 + col]
        c3 = dst[24 + col]
        c4 = dst[32 + col]
        c5 = dst[40 + col]
        c6 = dst[48 + col]
        c7 = dst[56 + col]

        if c1 == 0 && c2 == 0 && c3 == 0 && c4 == 0 && c5 == 0 && c6 == 0 && c7 == 0
          dc = (c0 + 32_i64) >> 6
          8.times { |i| dst[i * 8 + col] = dc }
          next
        end

        y0 = (c0 << 8) + 8192_i64
        y1 = c4 << 8
        y2 = c6
        y3 = c2
        y4 = c1
        y5 = c7
        y6 = c5
        y7 = c3

        y8 = W7 * (y4 + y5) + 4_i64
        y4 = (y8 + W1MW7 * y4) >> 3
        y5 = (y8 - W1PW7 * y5) >> 3
        y8 = W3 * (y6 + y7) + 4_i64
        y6 = (y8 - W3MW5 * y6) >> 3
        y7 = (y8 - W3PW5 * y7) >> 3

        y8 = y0 + y1
        y0 -= y1
        y1 = W6 * (y3 + y2) + 4_i64
        y2 = (y1 - W2PW6 * y2) >> 3
        y3 = (y1 + W2MW6 * y3) >> 3
        y1 = y4 + y6
        y4 -= y6
        y6 = y5 + y7
        y5 -= y7

        y7 = y8 + y3
        y8 -= y3
        y3 = y0 + y2
        y0 -= y2
        y2 = (R2 * (y4 + y5) + 128_i64) >> 8
        y4 = (R2 * (y4 - y5) + 128_i64) >> 8

        dst[col] = (y7 + y1) >> 14
        dst[8 + col] = (y3 + y2) >> 14
        dst[16 + col] = (y0 + y4) >> 14
        dst[24 + col] = (y8 + y6) >> 14
        dst[32 + col] = (y8 - y6) >> 14
        dst[40 + col] = (y0 - y4) >> 14
        dst[48 + col] = (y3 - y2) >> 14
        dst[56 + col] = (y7 - y1) >> 14
      end

      dst
    end
  end

  class BitReader
    @[AlwaysInline]
    private def ensure_bits(n : Int32) : Nil
      if @memory
        if @end_of_scan
          while @bits_left < n
            @buffer = (@buffer << 8) | 0xFF_u64
            @bits_left += 8
          end
          return
        end

        bytes = @mem_bytes
        pos = @mem_pos
        size = bytes.size

        while @bits_left < n && @bits_left <= 56 && pos < size
          byte = bytes[pos]
          pos += 1

          if byte == 0xFF
            if pos >= size
              @end_of_scan = true
              break
            end

            next_byte = bytes[pos]
            pos += 1

            if next_byte == 0x00
              byte = 0xFF_u8
            else
              @end_of_scan = true
              @saved_marker = next_byte
              break
            end
          end

          @buffer = (@buffer << 8) | byte
          @bits_left += 8
        end

        @mem_pos = pos
        @end_of_scan = true if pos >= size && @bits_left < n

        if @end_of_scan
          while @bits_left < n
            @buffer = (@buffer << 8) | 0xFF_u64
            @bits_left += 8
          end
        end
        return
      end

      while @bits_left < n
        fill_buffer
      end
    end

    def consume_restart_marker(expected_rst : UInt8) : Nil
      @bits_left = 0
      @buffer = 0_u64

      if saved = @saved_marker
        @saved_marker = nil
        @end_of_scan = false
        unless saved == expected_rst
          raise FormatError.new("JPEG: expected restart marker 0x#{expected_rst.to_s(16)}, got 0x#{saved.to_s(16)}")
        end
        return
      end

      @end_of_scan = false

      if @memory
        bytes = @mem_bytes
        size = bytes.size
        pos = @mem_pos

        while pos < size && bytes[pos] != 0xFF_u8
          pos += 1
        end
        while pos < size && bytes[pos] == 0xFF_u8
          pos += 1
        end
        raise FormatError.new("Unexpected end of file while reading restart marker") if pos >= size
        marker = bytes[pos]
        pos += 1
        @mem_pos = pos
        unless marker == expected_rst
          raise FormatError.new("JPEG: expected restart marker 0x#{expected_rst.to_s(16)}, got 0x#{marker.to_s(16)}")
        end
        return
      end

      loop do
        byte = @io.read_byte
        raise FormatError.new("Unexpected end of file while reading restart marker") if byte.nil?
        next if byte != 0xFF_u8
        marker = @io.read_byte
        raise FormatError.new("Unexpected end of file after 0xFF") if marker.nil?
        while marker == 0xFF_u8
          marker = @io.read_byte
          raise FormatError.new("Unexpected end of file after 0xFF") if marker.nil?
        end
        unless marker == expected_rst
          raise FormatError.new("JPEG: expected restart marker 0x#{expected_rst.to_s(16)}, got 0x#{marker.to_s(16)}")
        end
        return
      end
    end
  end

  class Reader
    @restart_interval : Int32 = 0

    protected def do_parse : CrImage::Image
      check_header

      loop do
        marker = read_marker

        case marker
        when Marker::SOF0.value
          @baseline = true
          @progressive = false
          parse_sof(marker)
        when Marker::SOF2.value
          @baseline = false
          @progressive = true
          parse_sof(marker)
        when Marker::DQT.value
          parse_dqt
        when Marker::DHT.value
          parse_dht
        when 0xDD_u8
          parse_dri
        when Marker::SOS.value
          parse_sos
          decode_scan
          break unless @progressive
        when Marker::APP0.value
          parse_app0
        when Marker::COM.value
          skip_marker
        when Marker::EOI.value
          break
        else
          if marker >= 0xE0 && marker <= 0xEF
            skip_marker
          elsif marker >= 0xC0 && marker <= 0xCF
            raise FormatError.new("Unsupported JPEG type (marker 0x#{marker.to_s(16)})")
          else
            skip_marker
          end
        end
      end

      if @progressive
        reconstruct_progressive_image
      end

      image = ycbcr_to_rgb

      begin
        read_marker
      rescue
        # End of file reached after scan, acceptable
      end

      image
    end

    private def parse_dri : Nil
      length_high = @io.read_byte
      length_low = @io.read_byte
      raise FormatError.new("Unexpected end of file in DRI") if length_high.nil? || length_low.nil?
      length = (length_high.to_u16 << 8) | length_low.to_u16
      raise FormatError.new("Invalid DRI length: #{length}") unless length == 4_u16

      ri_high = @io.read_byte
      ri_low = @io.read_byte
      raise FormatError.new("Unexpected end of file in DRI") if ri_high.nil? || ri_low.nil?
      @restart_interval = ((ri_high.to_u16 << 8) | ri_low.to_u16).to_i32
    end

    private def parse_dqt : Nil
      length_high = @io.read_byte
      length_low = @io.read_byte
      raise FormatError.new("Unexpected end of file in DQT") if length_high.nil? || length_low.nil?

      length = ((length_high.to_u16 << 8) | length_low.to_u16).to_i32 - 2
      raise FormatError.new("Invalid DQT length") if length < 0

      while length > 0
        info = @io.read_byte
        raise FormatError.new("Unexpected end of file in DQT") if info.nil?
        length -= 1

        precision = (info >> 4) & 0x0F
        table_index = info & 0x0F

        raise FormatError.new("Invalid quantization table index: #{table_index}") if table_index > 3
        raise FormatError.new("Invalid quantization table precision: #{precision}") if precision > 1

        needed = precision == 0 ? 64 : 128
        raise FormatError.new("Truncated DQT segment") if length < needed

        table = Array(UInt16).new(64, 0_u16)
        64.times do |i|
          if precision == 0
            byte = @io.read_byte
            raise FormatError.new("Unexpected end of file in DQT") if byte.nil?
            length -= 1
            table[ZIGZAG[i]] = byte.to_u16
          else
            hi = @io.read_byte
            lo = @io.read_byte
            raise FormatError.new("Unexpected end of file in DQT") if hi.nil? || lo.nil?
            length -= 2
            table[ZIGZAG[i]] = (hi.to_u16 << 8) | lo.to_u16
          end
        end

        @quant_tables[table_index] = QuantTable.new(table)
      end
    end

    private def parse_sof(marker : UInt8) : Nil
      length_high = @io.read_byte
      length_low = @io.read_byte
      raise FormatError.new("Unexpected end of file in SOF") if length_high.nil? || length_low.nil?

      precision = @io.read_byte
      raise FormatError.new("JPEG: unexpected end of file while reading SOF precision") if precision.nil?
      raise FormatError.new("JPEG: unsupported precision #{precision} bits, only 8-bit JPEG is supported") if precision != 8

      height_high = @io.read_byte
      height_low = @io.read_byte
      raise FormatError.new("Unexpected end of file in SOF") if height_high.nil? || height_low.nil?
      height = ((height_high.to_u16 << 8) | height_low.to_u16).to_i32

      width_high = @io.read_byte
      width_low = @io.read_byte
      raise FormatError.new("Unexpected end of file in SOF") if width_high.nil? || width_low.nil?
      width = ((width_high.to_u16 << 8) | width_low.to_u16).to_i32

      raise FormatError.new("JPEG: invalid image dimensions #{width}x#{height}, width and height must be positive") if width <= 0 || height <= 0

      num_components = @io.read_byte
      raise FormatError.new("JPEG: unexpected end of file while reading SOF component count") if num_components.nil?
      raise FormatError.new("JPEG: invalid number of components #{num_components}, must be 1 (grayscale), 3 (YCbCr), or 4 (CMYK)") if num_components < 1 || num_components > 4

      frame = FrameHeader.new(width, height, precision)
      @frame_header = frame

      num_components.times do
        id = @io.read_byte
        raise FormatError.new("Unexpected end of file in SOF") if id.nil?

        sampling = @io.read_byte
        raise FormatError.new("Unexpected end of file in SOF") if sampling.nil?
        h_samp = (sampling >> 4) & 0x0F
        v_samp = sampling & 0x0F
        raise FormatError.new("JPEG: invalid sampling factor #{h_samp}x#{v_samp}") if h_samp == 0 || v_samp == 0

        quant_table = @io.read_byte
        raise FormatError.new("JPEG: unexpected end of file while reading SOF quantization table index") if quant_table.nil?
        raise FormatError.new("JPEG: invalid quantization table index #{quant_table} for component #{id}, must be 0-3") if quant_table > 3

        frame.components << Component.new(id, h_samp, v_samp, quant_table)
      end
    end

    private def decode_scan : Nil
      frame = @frame_header
      raise FormatError.new("No frame header") if frame.nil?

      width = frame.width
      height = frame.height
      num_components = frame.components.size

      max_h_samp = frame.components.max_of(&.h_samp).to_i32
      max_v_samp = frame.components.max_of(&.v_samp).to_i32

      mcu_width = max_h_samp * 8
      mcu_height = max_v_samp * 8
      mcu_cols = (width + mcu_width - 1) // mcu_width
      mcu_rows = (height + mcu_height - 1) // mcu_height

      comp_widths = Array(Int32).new(num_components, 0)
      comp_heights = Array(Int32).new(num_components, 0)
      frame.components.each_with_index do |comp, i|
        comp_widths[i] = (width * comp.h_samp + max_h_samp - 1) // max_h_samp
        comp_heights[i] = (height * comp.v_samp + max_v_samp - 1) // max_v_samp
      end

      decoded_planes = @decoded_data
      if !@progressive && decoded_planes.nil?
        decoded_planes = Array.new(num_components) do |i|
          uninitialized_bytes(comp_widths[i] * comp_heights[i])
        end
        @decoded_data = decoded_planes
      end

      if @progressive
        frame.scan_components.each do |comp_idx|
          component = frame.components[comp_idx]
          if @prog_coeffs[comp_idx].nil?
            num_blocks = mcu_cols * mcu_rows * component.h_samp * component.v_samp
            @prog_coeffs[comp_idx] = Slice(Int32).new(num_blocks * 64, 0)
          end
        end
      end

      bit_reader = BitReader.new(@io)

      frame.scan_components.each do |comp_idx|
        frame.components[comp_idx].dc_pred = 0
      end
      @eob_run = 0_u16

      if @progressive && frame.num_scan_components == 1
        decode_progressive_single_scan_with_rst(bit_reader, frame, mcu_cols, mcu_rows, comp_widths, comp_heights)
        bit_reader.finish
        @saved_marker = bit_reader.saved_marker
        return
      end

      if @progressive && frame.num_scan_components > 1 && frame.ah == 0 && frame.zig_start == 0 && frame.zig_end == 0
        decode_progressive_interleaved_dc_scan_with_rst(bit_reader, frame, mcu_cols, mcu_rows)
        bit_reader.finish
        @saved_marker = bit_reader.saved_marker
        return
      end

      total_mcus = mcu_rows * mcu_cols
      mcus_remaining = total_mcus
      mcus_until_restart = @restart_interval
      next_rst = 0_u8

      mcu_rows.times do |mcu_y|
        mcu_cols.times do |mcu_x|
          frame.scan_components.each do |comp_idx|
            component = frame.components[comp_idx]
            hi = component.h_samp.to_i32
            vi = component.v_samp.to_i32
            dc_table = @dc_tables[component.dc_table]
            ac_table = @ac_tables[component.ac_table]
            quant_table = @quant_tables[component.quant_table]

            (hi * vi).times do |j|
              bx = hi * mcu_x + (j % hi)
              by = vi * mcu_y + (j // hi)

              if frame.num_scan_components == 1
                next if bx * 8 >= comp_widths[comp_idx] || by * 8 >= comp_heights[comp_idx]
              end

              if @progressive
                decode_progressive_block(bit_reader, component, comp_idx, bx, by, mcu_cols)
              else
                raise FormatError.new("DC Huffman table #{component.dc_table} not defined") if dc_table.nil?
                raise FormatError.new("AC Huffman table #{component.ac_table} not defined") if ac_table.nil?
                raise FormatError.new("Quantization table #{component.quant_table} not defined") if quant_table.nil?
                raise FormatError.new("Decoded buffer missing") if decoded_planes.nil?
                decode_mcu(bit_reader, component, bx, by, comp_widths[comp_idx], comp_heights[comp_idx],
                  dc_table, ac_table, quant_table, decoded_planes[comp_idx])
              end
            end
          end

          mcus_remaining -= 1
          if @restart_interval > 0 && mcus_remaining > 0
            mcus_until_restart -= 1
            if mcus_until_restart == 0
              bit_reader.consume_restart_marker(0xD0_u8 + next_rst)
              next_rst = (next_rst + 1_u8) & 7_u8
              frame.scan_components.each { |idx| frame.components[idx].dc_pred = 0 }
              @eob_run = 0_u16
              mcus_until_restart = @restart_interval
            end
          end
        end
      end

      bit_reader.finish
      @saved_marker = bit_reader.saved_marker
    end

    private def decode_progressive_interleaved_dc_scan_with_rst(bit_reader : BitReader, frame : FrameHeader,
                                                                mcu_cols : Int32, mcu_rows : Int32) : Nil
      total_mcus = mcu_rows * mcu_cols
      mcus_remaining = total_mcus
      mcus_until_restart = @restart_interval
      next_rst = 0_u8

      mcu_rows.times do |mcu_y|
        mcu_cols.times do |mcu_x|
          frame.scan_components.each do |comp_idx|
            component = frame.components[comp_idx]
            hi = component.h_samp.to_i32
            vi = component.v_samp.to_i32
            dc = @dc_tables[component.dc_table]
            raise FormatError.new("DC Huffman table #{component.dc_table} not defined") if dc.nil?
            coeffs = @prog_coeffs[comp_idx]
            raise FormatError.new("Progressive coefficients not allocated") if coeffs.nil?
            coeffs_ptr = coeffs.to_unsafe
            stride = mcu_cols * hi
            dc_pred = component.dc_pred

            (hi * vi).times do |j|
              bx = hi * mcu_x + (j % hi)
              by = vi * mcu_y + (j // hi)
              block = coeffs_ptr + ((by * stride + bx) * 64)

              dc_size = dc.decode(bit_reader)
              dc_diff = dc_size > 0 ? receive_and_extend(bit_reader, dc_size) : 0
              dc_pred += dc_diff
              block[0] = dc_pred << frame.al
            end

            component.dc_pred = dc_pred
          end

          mcus_remaining -= 1
          if @restart_interval > 0 && mcus_remaining > 0
            mcus_until_restart -= 1
            if mcus_until_restart == 0
              bit_reader.consume_restart_marker(0xD0_u8 + next_rst)
              next_rst = (next_rst + 1_u8) & 7_u8
              frame.scan_components.each { |idx| frame.components[idx].dc_pred = 0 }
              mcus_until_restart = @restart_interval
            end
          end
        end
      end
    end

    private def decode_progressive_single_scan_with_rst(bit_reader : BitReader, frame : FrameHeader,
                                                        mcu_cols : Int32, mcu_rows : Int32,
                                                        comp_widths : Array(Int32), comp_heights : Array(Int32)) : Nil
      if @restart_interval <= 0
        return decode_progressive_single_scan(bit_reader, frame, mcu_cols, mcu_rows, comp_widths, comp_heights)
      end

      comp_idx = frame.scan_components[0]
      component = frame.components[comp_idx]
      block_rows = (comp_heights[comp_idx] + 7) // 8
      block_cols = (comp_widths[comp_idx] + 7) // 8
      total_blocks = block_rows * block_cols
      blocks_remaining = total_blocks
      blocks_until_restart = @restart_interval
      next_rst = 0_u8

      block_rows.times do |block_y|
        block_cols.times do |block_x|
          decode_progressive_block(bit_reader, component, comp_idx, block_x, block_y, mcu_cols)
          blocks_remaining -= 1
          if blocks_remaining > 0
            blocks_until_restart -= 1
            if blocks_until_restart == 0
              bit_reader.consume_restart_marker(0xD0_u8 + next_rst)
              next_rst = (next_rst + 1_u8) & 7_u8
              component.dc_pred = 0
              @eob_run = 0_u16
              blocks_until_restart = @restart_interval
            end
          end
        end
      end
    end

    private def decode_mcu(bit_reader : BitReader, component : Component,
                           block_x : Int32, block_y : Int32,
                           comp_width : Int32, comp_height : Int32,
                           dc_table : HuffmanTable, ac_table : HuffmanTable,
                           quant_table : QuantTable, decoded : Bytes) : Nil
      dc_size = dc_table.decode(bit_reader)
      dc_diff = dc_size > 0 ? receive_and_extend(bit_reader, dc_size) : 0
      component.dc_pred += dc_diff

      block = @block_buf
      count = @block_nonzero_count
      count.times do |i|
        block[@block_nonzero[i]] = 0
      end
      @block_nonzero_count = 1
      @block_nonzero[0] = 0
      block[0] = component.dc_pred

      k = 1
      zigzag = ZIGZAG
      while k < 64
        rs = ac_table.decode(bit_reader)
        run = (rs >> 4) & 0x0F
        size = rs & 0x0F

        if size == 0
          if run == 15
            k += 16
          else
            break
          end
        else
          k += run
          break if k >= 64

          coeff = receive_and_extend(bit_reader, size)
          zigzag_idx = zigzag[k]
          block[zigzag_idx] = coeff
          @block_nonzero[@block_nonzero_count] = zigzag_idx
          @block_nonzero_count += 1
          k += 1
        end
      end

      pixels = @pixel_buf
      IDCT.dequantize_pixels_safe!(block, quant_table.table, pixels)

      base_x = block_x * 8
      base_y = block_y * 8

      if base_x + 8 <= comp_width && base_y + 8 <= comp_height
        decoded_ptr = decoded.to_unsafe
        pixels_ptr = pixels.to_unsafe
        8.times do |delta_y|
          src = delta_y * 8
          dst = (base_y + delta_y) * comp_width + base_x
          (decoded_ptr + dst).copy_from(pixels_ptr + src, 8)
        end
        return
      end

      8.times do |delta_y|
        8.times do |delta_x|
          x = base_x + delta_x
          y = base_y + delta_y
          next if x >= comp_width || y >= comp_height

          pixel_value = pixels[delta_y * 8 + delta_x]
          offset = y * comp_width + x
          decoded[offset] = pixel_value
        end
      end
    end

    private def reconstruct_progressive_image : Nil
      frame = @frame_header
      raise FormatError.new("No frame header") if frame.nil?

      width = frame.width
      height = frame.height
      num_components = frame.components.size

      max_h_samp = frame.components.max_of(&.h_samp).to_i32
      max_v_samp = frame.components.max_of(&.v_samp).to_i32
      mcu_cols = (width + max_h_samp * 8 - 1) // (max_h_samp * 8)

      decoded_planes = Array.new(num_components) do |i|
        comp = frame.components[i]
        comp_width = (width * comp.h_samp + max_h_samp - 1) // max_h_samp
        comp_height = (height * comp.v_samp + max_v_samp - 1) // max_v_samp
        uninitialized_bytes(comp_width * comp_height)
      end
      @decoded_data = decoded_planes

      frame.components.each_with_index do |component, comp_idx|
        coeffs = @prog_coeffs[comp_idx]
        next if coeffs.nil?

        quant_table = @quant_tables[component.quant_table]
        raise FormatError.new("Quantization table #{component.quant_table} not defined") if quant_table.nil?

        decoded = decoded_planes[comp_idx]
        comp_width = (width * component.h_samp + max_h_samp - 1) // max_h_samp
        comp_height = (height * component.v_samp + max_v_samp - 1) // max_v_samp

        v_scale = 8 * max_v_samp // component.v_samp
        h_scale = 8 * max_h_samp // component.h_samp
        stride = mcu_cols * component.h_samp

        block_y = 0
        while block_y * v_scale < height
          block_x = 0
          while block_x * h_scale < width
            block_idx = block_y * stride + block_x
            block_offset = block_idx * 64
            block = coeffs[block_offset, 64]

            pixels = @pixel_buf
            IDCT.dequantize_pixels_safe!(block, quant_table.table, pixels)

            base_x = block_x * 8
            base_y = block_y * 8

            if base_x + 8 <= comp_width && base_y + 8 <= comp_height
              decoded_ptr = decoded.to_unsafe
              pixels_ptr = pixels.to_unsafe
              8.times do |delta_y|
                src = delta_y * 8
                dst = (base_y + delta_y) * comp_width + base_x
                (decoded_ptr + dst).copy_from(pixels_ptr + src, 8)
              end
              block_x += 1
              next
            end

            8.times do |delta_y|
              8.times do |delta_x|
                x = base_x + delta_x
                y = base_y + delta_y
                next if x >= comp_width || y >= comp_height

                pixel_value = pixels[delta_y * 8 + delta_x]
                offset = y * comp_width + x
                decoded[offset] = pixel_value
              end
            end

            block_x += 1
          end
          block_y += 1
        end
      end
    end
  end

  class Writer
    private def write_dqt : Nil
      @quant_tables.each_with_index do |table, index|
        write_marker(Marker::DQT.value)
        write_uint16(67_u16)
        @io.write_byte(index.to_u8)

        64.times do |i|
          @io.write_byte(table.table[ZIGZAG[i]].to_u8)
        end
      end
    end

    private def prepare_color_data : Nil
      bounds = @image.bounds
      width = bounds.width
      height = bounds.height
      min_x = bounds.min.x
      min_y = bounds.min.y

      if gray = @image.as?(CrImage::Gray)
        @num_components = 1
        y_data = Bytes.new(width * height, 0_u8)
        @y_data = y_data
        src_offset = 0

        height.times do |y|
          dst_offset = y * width
          y_data[dst_offset, width].copy_from(gray.pix.to_unsafe + src_offset, width)
          src_offset += gray.stride
        end
      elsif @image.is_a?(CrImage::Gray16)
        @num_components = 1
        y_data = Bytes.new(width * height, 0_u8)
        @y_data = y_data

        height.times do |y|
          width.times do |x|
            color = @image.at(min_x + x, min_y + y)
            gray_color = CrImage::Color.gray_model.convert(color).as(CrImage::Color::Gray)
            y_data[y * width + x] = gray_color.y
          end
        end
      else
        @num_components = 3
        y_data = Bytes.new(width * height, 0_u8)
        @y_data = y_data

        cb_width = (width + 1) // 2
        cb_height = (height + 1) // 2
        cb_data = Bytes.new(cb_width * cb_height, 128_u8)
        cr_data = Bytes.new(cb_width * cb_height, 128_u8)
        @cb_data = cb_data
        @cr_data = cr_data

        cb_sums = Array(Int32).new(cb_width * cb_height, 0)
        cr_sums = Array(Int32).new(cb_width * cb_height, 0)
        sample_counts = Array(Int32).new(cb_width * cb_height, 0)

        if rgba = @image.as?(CrImage::RGBA)
          convert_rgba_like_to_ycbcr(rgba.pix, rgba.stride, width, height, cb_width, y_data, cb_sums, cr_sums, sample_counts)
        elsif nrgba = @image.as?(CrImage::NRGBA)
          convert_rgba_like_to_ycbcr(nrgba.pix, nrgba.stride, width, height, cb_width, y_data, cb_sums, cr_sums, sample_counts)
        elsif pal = @image.as?(CrImage::Paletted)
          convert_paletted_to_ycbcr(pal, width, height, cb_width, y_data, cb_sums, cr_sums, sample_counts)
        else
          height.times do |y|
            width.times do |x|
              color = @image.at(min_x + x, min_y + y)
              r32, g32, b32, _ = color.rgba
              r = (r32 >> 8).to_u8
              g = (g32 >> 8).to_u8
              b = (b32 >> 8).to_u8

              yy, cb, cr = CrImage::Color.rgb_to_ycbcr(r, g, b)
              y_data[y * width + x] = yy

              idx = (y // 2) * cb_width + (x // 2)
              cb_sums[idx] += cb
              cr_sums[idx] += cr
              sample_counts[idx] += 1
            end
          end
        end

        cb_data.size.times do |i|
          count = sample_counts[i]
          next if count == 0
          cb_data[i] = ((cb_sums[i] + (count >> 1)) // count).to_u8
          cr_data[i] = ((cr_sums[i] + (count >> 1)) // count).to_u8
        end
      end
    end

    private def convert_paletted_to_ycbcr(pal : CrImage::Paletted, width : Int32, height : Int32, cb_width : Int32,
                                          y_data : Bytes, cb_sums : Array(Int32), cr_sums : Array(Int32),
                                          sample_counts : Array(Int32)) : Nil
      palette = pal.palette
      pal_ycbcr = Array({UInt8, UInt8, UInt8}).new(palette.size) do |idx|
        color = palette[idx]
        case color
        when CrImage::Color::NRGBA
          CrImage::Color.rgb_to_ycbcr(color.r, color.g, color.b)
        else
          r32, g32, b32, _ = color.rgba
          CrImage::Color.rgb_to_ycbcr((r32 >> 8).to_u8, (g32 >> 8).to_u8, (b32 >> 8).to_u8)
        end
      end

      pix = pal.pix
      stride = pal.stride
      pal_size = pal_ycbcr.size
      src_offset = 0

      height.times do |y|
        dst_offset = y * width
        cb_row = (y // 2) * cb_width
        x = 0
        while x < width
          pal_idx = pix[src_offset + x].to_i32
          yy, cb, cr = pal_idx < pal_size ? pal_ycbcr[pal_idx] : {0_u8, 128_u8, 128_u8}
          y_data[dst_offset + x] = yy

          idx = cb_row + (x // 2)
          cb_sums[idx] += cb
          cr_sums[idx] += cr
          sample_counts[idx] += 1
          x += 1
        end
        src_offset += stride
      end
    end

    private def encode_mcu(bit_writer : BitWriter, data : Bytes,
                           data_width : Int32, data_height : Int32,
                           block_x : Int32, block_y : Int32,
                           quant_table : QuantTable,
                           dc_table : HuffmanTable, ac_table : HuffmanTable,
                           dc_predictors : Array(Int32), component_index : Int32) : Nil
      block = @block_buf
      dct_buf = @dct_buf

      base_x = block_x * 8
      base_y = block_y * 8

      if base_x + 8 <= data_width && base_y + 8 <= data_height
        8.times do |delta_y|
          src = (base_y + delta_y) * data_width + base_x
          dst = delta_y * 8
          8.times do |delta_x|
            block[dst + delta_x] = data[src + delta_x].to_i32
          end
        end
      else
        max_x = data_width - 1
        max_y = data_height - 1
        8.times do |delta_y|
          cy = base_y + delta_y
          cy = max_y if cy > max_y
          row_off = cy * data_width
          dst = delta_y * 8
          8.times do |delta_x|
            cx = base_x + delta_x
            cx = max_x if cx > max_x
            block[dst + delta_x] = data[row_off + cx].to_i32
          end
        end
      end

      DCT.transform_into(block, dct_buf)

      reciprocal = quant_table.reciprocal
      64.times do |i|
        dct_buf[i] = (dct_buf[i].to_f64 * reciprocal[i]).round.to_i32
      end

      # Standard JPEG baseline Huffman tables support DC differences up to 11 bits (-2047..2047)
      # and AC values up to 10 bits (-1023..1023).
      dct_buf[0] = dct_buf[0].clamp(-1023, 1023)
      1.upto(63) do |i|
        dct_buf[i] = dct_buf[i].clamp(-1023, 1023)
      end

      dc_value = dct_buf[0]
      dc_diff = dc_value - dc_predictors[component_index]
      dc_predictors[component_index] = dc_value

      encode_coefficient(bit_writer, dc_diff, dc_table)
      encode_ac_coefficients(bit_writer, dct_buf, ac_table)
    end
  end
end
