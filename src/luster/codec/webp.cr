module Luster
  module Codec
    # WebP encoder, decoder, and header inspector supporting both lossless VP8L
    # (pure Crystal via `crimage`) and true lossy VP8 (via `cwebp`/`dwebp` on `PATH`).
    module WebP
      alias NativeEncoder = Proc(Bytes, Int32, Int32, Int32, Bool, Bytes?)
      alias NativeDecoder = Proc(Bytes, {Bytes, Int32, Int32}?)

      @@native_encoder : NativeEncoder? = nil
      @@native_decoder : NativeDecoder? = nil
      @@warned_missing_cwebp = Atomic(Bool).new(false)
      @@exec_mutex = Sync::Mutex.new
      @@cached_path_env : String? = nil
      @@exec_cache = {} of String => String?

      def self.native_encoder : NativeEncoder?
        @@native_encoder
      end

      def self.native_encoder=(encoder : NativeEncoder?) : NativeEncoder?
        @@native_encoder = encoder
      end

      def self.native_decoder : NativeDecoder?
        @@native_decoder
      end

      def self.native_decoder=(decoder : NativeDecoder?) : NativeDecoder?
        @@native_decoder = decoder
      end

      private def self.cached_executable(name : String) : String?
        cur_path = ENV["PATH"]?
        @@exec_mutex.synchronize do
          if @@cached_path_env != cur_path
            @@cached_path_env = cur_path
            @@exec_cache.clear
          end
          if @@exec_cache.has_key?(name)
            return @@exec_cache[name]
          end
          found = Process.find_executable(name)
          @@exec_cache[name] = found
          found
        end
      end

      def self.cwebp_available? : Bool
        !cached_executable("cwebp").nil?
      end

      def self.dwebp_available? : Bool
        !cached_executable("dwebp").nil?
      end

      def self.encode(image : Image, io : IO, quality : Int32 = 90, lossless : Bool? = nil) : Nil
        q = quality.clamp(1, 100)

        if enc = @@native_encoder
          w = image.width
          h = image.height
          if w < 1 || h < 1 || w > 16383 || h > 16383
            raise ValidationError.new("WebP dimensions must be between 1 and 16383 pixels, got #{w}x#{h}")
          end
          is_lossless = lossless.nil? ? (q >= 100) : lossless
          rgba = Bytes.new(Binary.checked_byte_size(w, h, 4))
          Binary.encode_rgba8(image, rgba, image.color_space.srgb?)
          if encoded = enc.call(rgba, w, h, q, is_lossless)
            unless encoded.empty?
              io.write(encoded)
              return
            end
          end
        end

        case lossless
        when true
          encode_vp8l(image, io, 100)
        when false
          cwebp_bin = cached_executable("cwebp")
          unless cwebp_bin
            raise FormatError.new("Lossy WebP encoding requires 'cwebp' on PATH, but it was not found")
          end
          encode_cwebp(cwebp_bin, image, io, q)
        else
          if q >= 100
            encode_vp8l(image, io, 100)
          elsif cwebp_bin = cached_executable("cwebp")
            encode_cwebp(cwebp_bin, image, io, q)
          else
            warn_missing_cwebp_once
            encode_vp8l(image, io, q)
          end
        end
      rescue ex : Luster::Error
        raise ex
      rescue ex
        raise FormatError.new("Failed to encode WebP: #{ex.message}")
      end

      def self.decode(bytes : Bytes, color_space : ColorSpace) : Image
        if bytes.size < 20 || bytes[0, 4] != "RIFF".to_slice || bytes[8, 4] != "WEBP".to_slice
          raise FormatError.new("Invalid WebP signature")
        end

        if dec = @@native_decoder
          if decoded = dec.call(bytes)
            rgba, w, h = decoded
            expected = w.to_i64 * h.to_i64 * 4_i64
            if w > 0 && h > 0 && rgba.size.to_i64 == expected
              return Codec.image_from_rgba8(rgba, w, h, color_space)
            end
          end
        end

        chunk = bytes[12, 4]
        if chunk == "VP8L".to_slice
          cr_img = CrImage::WEBP.read(IO::Memory.new(bytes, writable: false))
          CrImageAdapter.from_crimage(cr_img, color_space)
        elsif chunk == "VP8 ".to_slice
          decode_with_dwebp(bytes, color_space)
        elsif chunk == "VP8X".to_slice
          if vp8l_payload = extract_pure_vp8l_payload?(bytes)
            cr_img = CrImage::WEBP::VP8L.decode(IO::Memory.new(vp8l_payload, writable: false))
            CrImageAdapter.from_crimage(cr_img, color_space)
          else
            decode_with_dwebp(bytes, color_space)
          end
        else
          raise FormatError.new("Unsupported WebP chunk")
        end
      rescue ex : Luster::Error
        raise ex
      rescue ex
        raise FormatError.new("Failed to decode WebP: #{ex.message}")
      end

      def self.inspect(bytes : Bytes, file_size : Int64, filename : String?) : ImageInfo
        if bytes.size < 20 || bytes[0, 4] != "RIFF".to_slice || bytes[8, 4] != "WEBP".to_slice
          raise FormatError.new("Invalid WebP signature")
        end

        chunk = bytes[12, 4]
        has_alpha = false
        lossless : Bool

        if chunk == "VP8 ".to_slice
          if bytes.size < 30 || bytes[23] != 0x9D_u8 || bytes[24] != 0x01_u8 || bytes[25] != 0x2A_u8
            raise FormatError.new("Invalid or truncated VP8 WebP header")
          end
          width = (IO::ByteFormat::LittleEndian.decode(UInt16, bytes[26, 2]) & 0x3FFF_u16).to_i32
          height = (IO::ByteFormat::LittleEndian.decode(UInt16, bytes[28, 2]) & 0x3FFF_u16).to_i32
          lossless = false
        elsif chunk == "VP8L".to_slice
          if bytes.size < 25 || bytes[20] != 0x2F_u8
            raise FormatError.new("Invalid or truncated VP8L WebP header")
          end
          bits = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[21, 4])
          width = (bits & 0x3FFF_u32).to_i32 + 1
          height = ((bits >> 14) & 0x3FFF_u32).to_i32 + 1
          has_alpha = ((bits >> 28) & 1_u32) == 1_u32
          lossless = true
        elsif chunk == "VP8X".to_slice
          raise FormatError.new("Truncated VP8X WebP header") if bytes.size < 30
          vp8x_len = Binary.read_u32(bytes, 16).to_i64
          raise FormatError.new("Invalid VP8X chunk size") if vp8x_len < 10_i64

          has_alpha = (bytes[20] & 0x10_u8) != 0_u8
          width = (bytes[24].to_i32 | (bytes[25].to_i32 << 8) | (bytes[26].to_i32 << 16)) + 1
          height = (bytes[27].to_i32 | (bytes[28].to_i32 << 8) | (bytes[29].to_i32 << 16)) + 1

          detected_lossless = detect_vp8x_lossless?(bytes, vp8x_len)
          if detected_lossless.nil?
            if bytes.size.to_i64 < file_size
              raise FormatError.new("Truncated VP8X WebP chunks before bitstream header")
            end
            lossless = false
          else
            lossless = detected_lossless
          end
        else
          raise FormatError.new("Unsupported WebP chunk")
        end

        raise FormatError.new("Invalid WebP dimensions") if width <= 0 || height <= 0
        channels = has_alpha ? 4 : 3

        ImageInfo.new(
          format: Format::WebP,
          width: width,
          height: height,
          channels: channels,
          bit_depth: 8,
          has_alpha: has_alpha,
          file_size: file_size,
          path: filename,
          lossless: lossless
        )
      end

      private def self.warn_missing_cwebp_once : Nil
        if @@warned_missing_cwebp.compare_and_set(false, true)[1]
          STDERR.puts "Warning: 'cwebp' not found on PATH; falling back to pure-Crystal VP8L WebP encoding"
        end
      end

      private def self.encode_vp8l(image : Image, io : IO, quality : Int32) : Nil
        CrImage::WEBP.write(io, CrImageAdapter.to_nrgba(image), CrImage::WEBP::Options.new(quality: quality))
      end

      private def self.encode_cwebp(cwebp_bin : String, image : Image, io : IO, quality : Int32) : Nil
        w = image.width
        h = image.height
        if w < 1 || h < 1 || w > 16383 || h > 16383
          raise ValidationError.new("WebP lossy dimensions must be between 1 and 16383 pixels, got #{w}x#{h}")
        end

        header = "P7\nWIDTH #{w}\nHEIGHT #{h}\nDEPTH 4\nMAXVAL 255\nTUPLTYPE RGB_ALPHA\nENDHDR\n"
        pixel_bytes = Binary.checked_byte_size(w, h, 4)
        pam_buf = Bytes.new(header.bytesize + pixel_bytes)
        header.to_slice.copy_to(pam_buf)
        Binary.encode_rgba8(image, pam_buf[header.bytesize..], image.color_space.srgb?)

        out_io = IO::Memory.new
        err_io = IO::Memory.new
        status = Process.run(
          cwebp_bin,
          args: ["-quiet", "-q", quality.to_s, "-sharp_yuv", "-m", "6", "-o", "-", "--", "-"],
          input: IO::Memory.new(pam_buf, writable: false),
          output: out_io,
          error: err_io
        )

        unless status.success?
          detail = err_io.to_s.strip
          raise FormatError.new("cwebp failed (exit #{status.exit_code})#{detail.empty? ? "" : ": #{detail}"}")
        end

        encoded = out_io.to_slice
        raise FormatError.new("cwebp produced empty output") if encoded.empty?
        io.write(encoded)
      end

      private def self.decode_with_dwebp(bytes : Bytes, color_space : ColorSpace) : Image
        dwebp_bin = cached_executable("dwebp")
        unless dwebp_bin
          raise FormatError.new("Lossy/VP8X WebP decoding requires 'dwebp' on PATH, but it was not found")
        end

        out_io = IO::Memory.new
        err_io = IO::Memory.new
        status = Process.run(
          dwebp_bin,
          args: ["-quiet", "-pam", "-o", "-", "--", "-"],
          input: IO::Memory.new(bytes, writable: false),
          output: out_io,
          error: err_io
        )

        unless status.success?
          detail = err_io.to_s.strip
          raise FormatError.new("dwebp failed (exit #{status.exit_code})#{detail.empty? ? "" : ": #{detail}"}")
        end

        decode_pam(out_io.to_slice, color_space)
      end

      private def self.decode_pam(pam : Bytes, color_space : ColorSpace) : Image
        raise FormatError.new("Invalid PAM header from dwebp") if pam.size < 16

        pos = 0
        limit = Math.min(pam.size, 4096)
        width = 0
        height = 0
        depth = 0
        maxval = 0
        saw_p7 = false
        data_offset = -1

        while pos < limit
          nl_idx = pos
          while nl_idx < limit && pam[nl_idx] != 0x0A_u8
            nl_idx += 1
          end
          break if nl_idx >= limit

          line = String.new(pam[pos...nl_idx]).strip
          pos = nl_idx + 1
          next if line.empty? || line.starts_with?('#')

          if !saw_p7
            raise FormatError.new("Unexpected PAM magic '#{line}'") unless line == "P7"
            saw_p7 = true
            next
          end

          if line == "ENDHDR"
            data_offset = pos
            break
          end

          key, _, val = line.partition(' ')
          val = val.strip
          case key
          when "WIDTH"
            width = val.to_i32? || raise FormatError.new("Invalid PAM WIDTH '#{val}'")
          when "HEIGHT"
            height = val.to_i32? || raise FormatError.new("Invalid PAM HEIGHT '#{val}'")
          when "DEPTH"
            depth = val.to_i32? || raise FormatError.new("Invalid PAM DEPTH '#{val}'")
          when "MAXVAL"
            maxval = val.to_i32? || raise FormatError.new("Invalid PAM MAXVAL '#{val}'")
          end
        end

        if data_offset < 0 || width <= 0 || height <= 0 || maxval != 255 || !depth.in?(1, 2, 3, 4)
          raise FormatError.new("Invalid PAM dimensions or format (w=#{width}, h=#{height}, depth=#{depth}, maxval=#{maxval})")
        end

        expected_bytes = Binary.checked_byte_size(width, height, depth)
        if pam.size - data_offset < expected_bytes
          raise FormatError.new("Truncated PAM pixel payload from dwebp")
        end

        total_floats = Binary.checked_byte_size(width, height, 4)
        pixels = Slice(Float32).new(total_floats, 0.0_f32)
        srgb = color_space.srgb?
        rgb_lut = ColorSpace.u8_to_f32_lut(srgb)
        alpha_lut = ColorSpace.u8_to_f32_lut(false)

        total = width * height
        raw = pam[data_offset, expected_bytes]

        case depth
        when 4
          total.times do |i|
            src = i * 4
            dst = i * 4
            pixels[dst] = rgb_lut.unsafe_fetch(raw[src].to_i32)
            pixels[dst + 1] = rgb_lut.unsafe_fetch(raw[src + 1].to_i32)
            pixels[dst + 2] = rgb_lut.unsafe_fetch(raw[src + 2].to_i32)
            pixels[dst + 3] = alpha_lut.unsafe_fetch(raw[src + 3].to_i32)
          end
        when 3
          total.times do |i|
            src = i * 3
            dst = i * 4
            pixels[dst] = rgb_lut.unsafe_fetch(raw[src].to_i32)
            pixels[dst + 1] = rgb_lut.unsafe_fetch(raw[src + 1].to_i32)
            pixels[dst + 2] = rgb_lut.unsafe_fetch(raw[src + 2].to_i32)
            pixels[dst + 3] = 1.0_f32
          end
        when 2
          total.times do |i|
            src = i * 2
            dst = i * 4
            lum = rgb_lut.unsafe_fetch(raw[src].to_i32)
            pixels[dst] = lum
            pixels[dst + 1] = lum
            pixels[dst + 2] = lum
            pixels[dst + 3] = alpha_lut.unsafe_fetch(raw[src + 1].to_i32)
          end
        else
          total.times do |i|
            dst = i * 4
            lum = rgb_lut.unsafe_fetch(raw[i].to_i32)
            pixels[dst] = lum
            pixels[dst + 1] = lum
            pixels[dst + 2] = lum
            pixels[dst + 3] = 1.0_f32
          end
        end

        Image.new(width, height, color_space, pixels)
      end

      private def self.detect_vp8x_lossless?(bytes : Bytes, vp8x_len : Int64) : Bool?
        pos = 20_i64 + vp8x_len + (vp8x_len & 1_i64)
        size64 = bytes.size.to_i64

        while pos + 8_i64 <= size64
          sub_id = bytes[pos.to_i32, 4]
          sub_len = Binary.read_u32(bytes, (pos + 4_i64).to_i32).to_i64
          payload_start = pos + 8_i64

          if sub_id == "VP8L".to_slice
            return true
          elsif sub_id == "VP8 ".to_slice || sub_id == "ALPH".to_slice
            return false
          elsif sub_id == "ANMF".to_slice
            if payload_start + 24_i64 <= size64
              frame_id = bytes[(payload_start + 16_i64).to_i32, 4]
              return true if frame_id == "VP8L".to_slice
              return false if frame_id == "VP8 ".to_slice || frame_id == "ALPH".to_slice
            end
          end

          next_pos = payload_start + sub_len + (sub_len & 1_i64)
          break if next_pos <= pos
          pos = next_pos
        end

        nil
      end

      private def self.extract_pure_vp8l_payload?(bytes : Bytes) : Bytes?
        return if bytes.size < 30
        vp8x_len = Binary.read_u32(bytes, 16).to_i64
        return if vp8x_len < 10_i64

        pos = 20_i64 + vp8x_len + (vp8x_len & 1_i64)
        size64 = bytes.size.to_i64
        vp8l_payload : Bytes? = nil

        while pos + 8_i64 <= size64
          sub_id = bytes[pos.to_i32, 4]
          sub_len = Binary.read_u32(bytes, (pos + 4_i64).to_i32).to_i64
          payload_start = pos + 8_i64
          return if payload_start + sub_len > size64

          if sub_id == "VP8 ".to_slice || sub_id == "ALPH".to_slice || sub_id == "ANIM".to_slice || sub_id == "ANMF".to_slice
            return
          elsif sub_id == "VP8L".to_slice
            vp8l_payload = bytes[payload_start.to_i32, sub_len.to_i32]
          end

          next_pos = payload_start + sub_len + (sub_len & 1_i64)
          break if next_pos <= pos
          pos = next_pos
        end

        vp8l_payload
      end
    end
  end
end
