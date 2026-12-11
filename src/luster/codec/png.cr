require "compress/zlib"
require "digest/crc32"
require "json"

module Luster
  # PNG zlib/filter speed-vs-size compression preset.
  enum PngCompression
    Default
    Fast
    Best
    None

    def self.parse(str : String) : PngCompression
      case str.strip.downcase
      when "default" then Default
      when "fast"    then Fast
      when "best"    then Best
      when "none"    then None
      else
        raise ValidationError.new("Unsupported png_compression '#{str}' (expected default, fast, best, or none)")
      end
    end

    def label : String
      case self
      in Default then "default"
      in Fast    then "fast"
      in Best    then "best"
      in None    then "none"
      end
    end

    def to_json(json : JSON::Builder) : Nil
      json.string(label)
    end

    def self.new(pull : JSON::PullParser) : self
      parse(pull.read_string)
    end
  end

  module Codec
    # Pure-Crystal streaming PNG encoder with fast scanline filtering and zlib presets.
    #
    # Writes non-interlaced 8-bit or 16-bit RGB (`ColorType = 2`) when fully opaque or
    # RGBA (`ColorType = 6`) when transparent pixels exist, without intermediate `CrImage` buffers.
    module PNG
      private SIGNATURE   = Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
      private IHDR_TAG    = Bytes[0x49, 0x48, 0x44, 0x52] # "IHDR"
      private CICP_TAG    = Bytes[0x63, 0x49, 0x43, 0x50] # "cICP"
      private MDCV_TAG    = Bytes[0x6D, 0x44, 0x43, 0x56] # "mDCV"
      private CLLI_TAG    = Bytes[0x63, 0x4C, 0x4C, 0x49] # "cLLI"
      private IDAT_TAG    = Bytes[0x49, 0x44, 0x41, 0x54] # "IDAT"
      private IEND_TAG    = Bytes[0x49, 0x45, 0x4E, 0x44] # "IEND"
      private ABS8_LUT    = Slice(Int32).new(256) { |i| i < 128 ? i : 256 - i }
      private IDAT_BUF_SZ = 64 * 1024

      private class IDATChunkIO < IO
        @buf : Bytes
        @pos : Int32
        @header : Bytes
        @crc_buf : Bytes

        def initialize(@target : IO, chunk_size : Int32 = IDAT_BUF_SZ)
          @buf = Bytes.new(chunk_size)
          @pos = 0
          @header = Bytes.new(8)
          IDAT_TAG.copy_to(@header[4, 4])
          @crc_buf = Bytes.new(4)
        end

        def read(slice : Bytes) : Int32
          0
        end

        def write(slice : Bytes) : Nil
          src_off = 0
          rem = slice.size
          while rem > 0
            space = @buf.size - @pos
            take = rem < space ? rem : space
            slice[src_off, take].copy_to(@buf + @pos)
            @pos += take
            src_off += take
            rem -= take
            flush_chunk if @pos == @buf.size
          end
        end

        def close : Nil
          finish
        end

        def finish : Nil
          flush_chunk if @pos > 0
        end

        private def flush_chunk : Nil
          return if @pos <= 0
          data = @buf[0, @pos]
          IO::ByteFormat::BigEndian.encode(@pos.to_u32, @header[0, 4])
          crc = Digest::CRC32.update(IDAT_TAG, 0_u32)
          crc = Digest::CRC32.update(data, crc)
          IO::ByteFormat::BigEndian.encode(crc, @crc_buf)
          @target.write(@header)
          @target.write(data)
          @target.write(@crc_buf)
          @pos = 0
        end
      end

      def self.encode(
        image : Image,
        io : IO,
        bit_depth : Int32 = 8,
        compression : PngCompression = PngCompression::Default,
        color_metadata : PngColorMetadata? = nil,
      ) : Nil
        Codec.validate_bit_depth(Format::PNG, bit_depth)

        w = image.width
        h = image.height
        has_alpha = image.has_transparency?
        color_type = has_alpha ? 6_u8 : 2_u8
        channels = has_alpha ? 4 : 3
        bpp = channels * (bit_depth == 16 ? 2 : 1)
        row_bytes = w * bpp
        transfer = resolve_transfer(image, color_metadata.try(&.cicp))

        io.write(SIGNATURE)
        write_ihdr(io, w, h, bit_depth.to_u8, color_type)
        write_color_metadata(io, color_metadata)
        write_idat(io, image, w, h, has_alpha, bit_depth, bpp, row_bytes, compression, transfer)
        write_chunk(io, IEND_TAG, Bytes.empty)
      end

      private def self.resolve_transfer(image : Image, cicp : Cicp?) : Symbol
        if tag = cicp
          case tag.transfer_function
          when 16_u8 then :pq
          when 18_u8 then :hlg
          when  8_u8 then :linear
          when 13_u8 then :srgb
          else
            image.color_space.srgb? ? :srgb : :linear
          end
        else
          image.color_space.srgb? ? :srgb : :linear
        end
      end

      private def self.write_color_metadata(io : IO, metadata : PngColorMetadata?) : Nil
        return unless meta = metadata
        if cicp = meta.cicp
          unless cicp.matrix_coefficients == 0_u8
            raise ValidationError.new("PNG cICP matrix_coefficients must be 0 (Identity)")
          end
          write_chunk(io, CICP_TAG, cicp.to_bytes)
        end
        if mdcv = meta.mdcv
          write_chunk(io, MDCV_TAG, mdcv.to_bytes)
        end
        if clli = meta.clli
          write_chunk(io, CLLI_TAG, clli.to_bytes)
        end
      end

      private def self.write_ihdr(io : IO, w : Int32, h : Int32, bit_depth : UInt8, color_type : UInt8) : Nil
        buf = Bytes.new(13)
        IO::ByteFormat::BigEndian.encode(w.to_u32, buf[0, 4])
        IO::ByteFormat::BigEndian.encode(h.to_u32, buf[4, 4])
        buf[8] = bit_depth
        buf[9] = color_type
        buf[10] = 0_u8
        buf[11] = 0_u8
        buf[12] = 0_u8
        write_chunk(io, IHDR_TAG, buf)
      end

      private def self.write_chunk(io : IO, tag : Bytes, data : Bytes) : Nil
        len = data.size.to_u32
        header = Bytes.new(8)
        IO::ByteFormat::BigEndian.encode(len, header[0, 4])
        tag.copy_to(header + 4)
        crc = Digest::CRC32.update(tag, 0_u32)
        crc = Digest::CRC32.update(data, crc) unless data.empty?
        crc_buf = Bytes.new(4)
        IO::ByteFormat::BigEndian.encode(crc, crc_buf)
        io.write(header)
        io.write(data) unless data.empty?
        io.write(crc_buf)
      end

      private def self.zlib_level_for(compression : PngCompression) : Int32
        case compression
        in PngCompression::None    then Compress::Zlib::NO_COMPRESSION
        in PngCompression::Fast    then Compress::Zlib::BEST_SPEED
        in PngCompression::Default then 4
        in PngCompression::Best    then Compress::Zlib::DEFAULT_COMPRESSION
        end
      end

      private def self.write_idat(
        io : IO,
        image : Image,
        w : Int32,
        h : Int32,
        has_alpha : Bool,
        bit_depth : Int32,
        bpp : Int32,
        row_bytes : Int32,
        compression : PngCompression,
        transfer : Symbol,
      ) : Nil
        chunk_io = IDATChunkIO.new(io)
        pix_ptr = image.pixels.to_unsafe

        Compress::Zlib::Writer.open(chunk_io, level: zlib_level_for(compression)) do |zlib_writer|
          case compression
          when PngCompression::None
            row = Bytes.new(1 + row_bytes)
            row[0] = 0_u8
            raw_ptr = row.to_unsafe + 1
            h.times do |y|
              encode_row(pix_ptr, y * w * 4, w, has_alpha, transfer, bit_depth, raw_ptr)
              zlib_writer.write(row)
            end
          when PngCompression::Fast, PngCompression::Default
            raw = Bytes.new(row_bytes)
            out_row = Bytes.new(1 + row_bytes)
            out_row[0] = 1_u8
            raw_ptr = raw.to_unsafe
            out_ptr = out_row.to_unsafe + 1
            h.times do |y|
              encode_row(pix_ptr, y * w * 4, w, has_alpha, transfer, bit_depth, raw_ptr)
              apply_sub_filter(raw_ptr, out_ptr, row_bytes, bpp)
              zlib_writer.write(out_row)
            end
          when PngCompression::Best
            prev = Bytes.new(row_bytes)
            cand = Array(Bytes).new(5) do |filter_type|
              b = Bytes.new(1 + row_bytes)
              b[0] = filter_type.to_u8
              b
            end
            raw_ptr = cand[0].to_unsafe + 1
            prev_ptr = prev.to_unsafe
            h.times do |y|
              encode_row(pix_ptr, y * w * 4, w, has_alpha, transfer, bit_depth, raw_ptr)
              best_ft = select_best_filter(cand, prev_ptr, row_bytes, bpp)
              zlib_writer.write(cand[best_ft])
              cand[0][1, row_bytes].copy_to(prev)
            end
          end
        end
        chunk_io.finish
      end

      private def self.encode_row(
        pix_ptr : Pointer(Float32),
        row_start : Int32,
        w : Int32,
        has_alpha : Bool,
        transfer : Symbol,
        bit_depth : Int32,
        dst_ptr : Pointer(UInt8),
      ) : Nil
        if bit_depth == 16
          encode_row_16(pix_ptr, row_start, w, has_alpha, transfer, dst_ptr)
        elsif transfer == :srgb
          encode_row_8_srgb(pix_ptr, row_start, w, has_alpha, dst_ptr)
        elsif transfer == :linear
          encode_row_8_linear(pix_ptr, row_start, w, has_alpha, dst_ptr)
        else
          encode_row_8_transfer(pix_ptr, row_start, w, has_alpha, transfer, dst_ptr)
        end
      end

      private def self.encode_row_8_transfer(
        pix_ptr : Pointer(Float32),
        row_start : Int32,
        w : Int32,
        has_alpha : Bool,
        transfer : Symbol,
        dst_ptr : Pointer(UInt8),
      ) : Nil
        stride = has_alpha ? 4 : 3
        x = 0
        while x < w
          src = row_start + x * 4
          dst = x * stride
          r, g, b = encode_rgb_transfer(pix_ptr[src], pix_ptr[src + 1], pix_ptr[src + 2], transfer)
          dst_ptr[dst] = Binary.float_to_u8(r)
          dst_ptr[dst + 1] = Binary.float_to_u8(g)
          dst_ptr[dst + 2] = Binary.float_to_u8(b)
          dst_ptr[dst + 3] = Binary.float_to_u8(pix_ptr[src + 3]) if has_alpha
          x += 1
        end
      end

      @[AlwaysInline]
      private def self.encode_rgb_transfer(r : Float32, g : Float32, b : Float32, transfer : Symbol) : {Float32, Float32, Float32}
        case transfer
        when :srgb
          {
            ColorSpace.linear_to_srgb(r.clamp(0.0_f32, 1.0_f32)),
            ColorSpace.linear_to_srgb(g.clamp(0.0_f32, 1.0_f32)),
            ColorSpace.linear_to_srgb(b.clamp(0.0_f32, 1.0_f32)),
          }
        when :pq
          {
            ColorSpace.linear_to_pq(r),
            ColorSpace.linear_to_pq(g),
            ColorSpace.linear_to_pq(b),
          }
        when :hlg
          {
            ColorSpace.linear_to_hlg(r),
            ColorSpace.linear_to_hlg(g),
            ColorSpace.linear_to_hlg(b),
          }
        else
          {r.clamp(0.0_f32, 1.0_f32), g.clamp(0.0_f32, 1.0_f32), b.clamp(0.0_f32, 1.0_f32)}
        end
      end

      private def self.encode_row_8_srgb(
        pix_ptr : Pointer(Float32),
        row_start : Int32,
        w : Int32,
        has_alpha : Bool,
        dst_ptr : Pointer(UInt8),
      ) : Nil
        x = 0
        if has_alpha
          while x < w
            src = row_start + x * 4
            dst = x * 4
            dst_ptr[dst] = ColorSpace.linear_to_srgb_u8(pix_ptr[src])
            dst_ptr[dst + 1] = ColorSpace.linear_to_srgb_u8(pix_ptr[src + 1])
            dst_ptr[dst + 2] = ColorSpace.linear_to_srgb_u8(pix_ptr[src + 2])
            dst_ptr[dst + 3] = Binary.float_to_u8(pix_ptr[src + 3])
            x += 1
          end
        else
          while x < w
            src = row_start + x * 4
            dst = x * 3
            dst_ptr[dst] = ColorSpace.linear_to_srgb_u8(pix_ptr[src])
            dst_ptr[dst + 1] = ColorSpace.linear_to_srgb_u8(pix_ptr[src + 1])
            dst_ptr[dst + 2] = ColorSpace.linear_to_srgb_u8(pix_ptr[src + 2])
            x += 1
          end
        end
      end

      private def self.encode_row_8_linear(
        pix_ptr : Pointer(Float32),
        row_start : Int32,
        w : Int32,
        has_alpha : Bool,
        dst_ptr : Pointer(UInt8),
      ) : Nil
        x = 0
        if has_alpha
          while x < w
            src = row_start + x * 4
            dst = x * 4
            dst_ptr[dst] = Binary.float_to_u8(pix_ptr[src])
            dst_ptr[dst + 1] = Binary.float_to_u8(pix_ptr[src + 1])
            dst_ptr[dst + 2] = Binary.float_to_u8(pix_ptr[src + 2])
            dst_ptr[dst + 3] = Binary.float_to_u8(pix_ptr[src + 3])
            x += 1
          end
        else
          while x < w
            src = row_start + x * 4
            dst = x * 3
            dst_ptr[dst] = Binary.float_to_u8(pix_ptr[src])
            dst_ptr[dst + 1] = Binary.float_to_u8(pix_ptr[src + 1])
            dst_ptr[dst + 2] = Binary.float_to_u8(pix_ptr[src + 2])
            x += 1
          end
        end
      end

      private def self.encode_row_16(
        pix_ptr : Pointer(Float32),
        row_start : Int32,
        w : Int32,
        has_alpha : Bool,
        transfer : Symbol,
        dst_ptr : Pointer(UInt8),
      ) : Nil
        stride = has_alpha ? 8 : 6
        x = 0
        while x < w
          src = row_start + x * 4
          dst = x * stride
          r, g, b = encode_rgb_transfer(pix_ptr[src], pix_ptr[src + 1], pix_ptr[src + 2], transfer)
          ru = Binary.float_to_u16(r)
          gu = Binary.float_to_u16(g)
          bu = Binary.float_to_u16(b)
          dst_ptr[dst] = (ru >> 8).to_u8
          dst_ptr[dst + 1] = (ru & 0xFF_u16).to_u8
          dst_ptr[dst + 2] = (gu >> 8).to_u8
          dst_ptr[dst + 3] = (gu & 0xFF_u16).to_u8
          dst_ptr[dst + 4] = (bu >> 8).to_u8
          dst_ptr[dst + 5] = (bu & 0xFF_u16).to_u8
          if has_alpha
            au = Binary.float_to_u16(pix_ptr[src + 3])
            dst_ptr[dst + 6] = (au >> 8).to_u8
            dst_ptr[dst + 7] = (au & 0xFF_u16).to_u8
          end
          x += 1
        end
      end

      private def self.apply_sub_filter(raw_ptr : Pointer(UInt8), out_ptr : Pointer(UInt8), n : Int32, bpp : Int32) : Nil
        i = 0
        while i < bpp
          out_ptr[i] = raw_ptr[i]
          i += 1
        end
        while i < n
          out_ptr[i] = raw_ptr[i] &- raw_ptr[i - bpp]
          i += 1
        end
      end

      private def self.select_best_filter(
        cand : Array(Bytes),
        prev_ptr : Pointer(UInt8),
        n : Int32,
        bpp : Int32,
      ) : Int32
        abs_lut = ABS8_LUT.to_unsafe
        c0 = cand[0].to_unsafe + 1
        c1 = cand[1].to_unsafe + 1
        c2 = cand[2].to_unsafe + 1
        c3 = cand[3].to_unsafe + 1
        c4 = cand[4].to_unsafe + 1

        # 1. Up
        sum = 0
        i = 0
        while i < n
          d = c0[i] &- prev_ptr[i]
          c2[i] = d
          sum += abs_lut[d.to_i32]
          i += 1
        end
        best = sum
        filter = 2

        # 2. Paeth
        sum = 0
        i = 0
        while i < bpp
          d = c0[i] &- prev_ptr[i]
          c4[i] = d
          sum += abs_lut[d.to_i32]
          i += 1
        end
        while i < n && sum < best
          a = c0[i - bpp].to_i32
          b = prev_ptr[i].to_i32
          c = prev_ptr[i - bpp].to_i32
          p = a + b - c
          pa = (p - a).abs
          pb = (p - b).abs
          pc = (p - c).abs
          pred = (pa <= pb && pa <= pc) ? a : (pb <= pc ? b : c)
          d = c0[i] &- pred.to_u8
          c4[i] = d
          sum += abs_lut[d.to_i32]
          i += 1
        end
        if sum < best
          best = sum
          filter = 4
        end

        # 3. None
        sum = 0
        i = 0
        while i < n && sum < best
          sum += abs_lut[c0[i].to_i32]
          i += 1
        end
        if sum < best
          best = sum
          filter = 0
        end

        # 4. Sub
        sum = 0
        i = 0
        while i < bpp
          d = c0[i]
          c1[i] = d
          sum += abs_lut[d.to_i32]
          i += 1
        end
        while i < n && sum < best
          d = c0[i] &- c0[i - bpp]
          c1[i] = d
          sum += abs_lut[d.to_i32]
          i += 1
        end
        if sum < best
          best = sum
          filter = 1
        end

        # 5. Average
        sum = 0
        i = 0
        while i < bpp
          d = c0[i] &- (prev_ptr[i] >> 1)
          c3[i] = d
          sum += abs_lut[d.to_i32]
          i += 1
        end
        while i < n && sum < best
          avg = (c0[i - bpp].to_i32 + prev_ptr[i].to_i32) >> 1
          d = c0[i] &- avg.to_u8
          c3[i] = d
          sum += abs_lut[d.to_i32]
          i += 1
        end
        filter = 3 if sum < best

        filter
      end
    end
  end
end
