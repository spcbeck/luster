require "json"
require "./binary"
require "./decode_limits"
require "./tga"
require "./crimage"
require "./png"
require "./webp"
require "./hdr"
require "./ktx2"
require "./basisu"
require "./dds"
require "./block_encoder"

module Luster
  # Supported image and GPU container formats.
  enum Format
    PNG
    JPEG
    WebP
    TGA
    HDR
    KTX2
    DDS

    def extension : String
      case self
      in PNG  then ".png"
      in JPEG then ".jpg"
      in WebP then ".webp"
      in TGA  then ".tga"
      in HDR  then ".hdr"
      in KTX2 then ".ktx2"
      in DDS  then ".dds"
      end
    end

    def label : String
      case self
      in PNG  then "png"
      in JPEG then "jpg"
      in WebP then "webp"
      in TGA  then "tga"
      in HDR  then "hdr"
      in KTX2 then "ktx2"
      in DDS  then "dds"
      end
    end

    def to_json(json : JSON::Builder) : Nil
      json.string(label)
    end

    def self.new(pull : JSON::PullParser) : self
      parse(pull.read_string)
    end

    def gpu_container? : Bool
      self == KTX2 || self == DDS
    end

    def self.parse(str : String) : Format
      case str.strip.downcase.lstrip('.')
      when "png"         then PNG
      when "jpg", "jpeg" then JPEG
      when "webp"        then WebP
      when "tga"         then TGA
      when "hdr", "rgbe" then HDR
      when "ktx2"        then KTX2
      when "dds"         then DDS
      else
        raise ValidationError.new("Unsupported format '#{str}' (expected png, jpg, webp, tga, hdr, ktx2, or dds)")
      end
    end

    def self.from_extension?(path : String) : Format?
      case File.extname(path).downcase
      when ".png"          then PNG
      when ".jpg", ".jpeg" then JPEG
      when ".webp"         then WebP
      when ".tga"          then TGA
      when ".hdr"          then HDR
      when ".ktx2"         then KTX2
      when ".dds"          then DDS
      end
    end

    def self.from_extension(path : String) : Format
      from_extension?(path) || raise FormatError.new("Unknown image file extension for '#{path}'")
    end

    # Detects image format from magic bytes, falling back to filename extension.
    def self.detect(bytes : Bytes, filename : String? = nil) : Format
      if bytes.size >= 8 && bytes[0, 8] == Codec::PNG_MAGIC
        return PNG
      end
      if bytes.size >= 3 && bytes[0] == 0xFF_u8 && bytes[1] == 0xD8_u8 && bytes[2] == 0xFF_u8
        return JPEG
      end
      if bytes.size >= 12 && bytes[0, 4] == "RIFF".to_slice && bytes[8, 4] == "WEBP".to_slice
        return WebP
      end
      if Codec::KTX2.looks_like_ktx2?(bytes)
        return KTX2
      end
      if Codec::DDS.looks_like_dds?(bytes)
        return DDS
      end
      if Codec::HDR.looks_like_hdr?(bytes)
        return HDR
      end
      if Codec::TGA.looks_like_tga?(bytes)
        return TGA
      end
      if fname = filename
        if ext_fmt = from_extension?(fname)
          return ext_fmt
        end
      end
      raise FormatError.new("Unable to detect image format#{filename ? " for '#{filename}'" : ""}")
    end
  end

  # Lightweight header-only metadata returned by `Luster.inspect`.
  struct ImageInfo
    include JSON::Serializable

    getter path : String?
    getter format : Format
    getter width : Int32
    getter height : Int32
    getter channels : Int32
    getter bit_depth : Int32
    getter? has_alpha : Bool
    getter? power_of_two : Bool
    getter? lossless : Bool
    getter file_size : Int64
    getter mip_levels : Int32
    getter face_count : Int32
    getter depth : Int32
    getter gpu_format : String?
    getter supercompression : String?
    @[JSON::Field(emit_null: false)]
    getter cicp : Cicp?
    @[JSON::Field(emit_null: false)]
    getter mdcv : Mdcv?
    @[JSON::Field(emit_null: false)]
    getter clli : Clli?

    def initialize(
      @format : Format,
      @width : Int32,
      @height : Int32,
      @channels : Int32,
      @bit_depth : Int32,
      @has_alpha : Bool,
      @file_size : Int64,
      @path : String? = nil,
      @mip_levels : Int32 = 1,
      @face_count : Int32 = 1,
      @gpu_format : String? = nil,
      @supercompression : String? = nil,
      @lossless : Bool = true,
      @cicp : Cicp? = nil,
      @mdcv : Mdcv? = nil,
      @clli : Clli? = nil,
      @depth : Int32 = 1,
    )
      @power_of_two = Image.power_of_two?(@width) &&
                      Image.power_of_two?(@height) &&
                      (@depth <= 1 || Image.power_of_two?(@depth))
    end
  end

  module Codec
    PNG_MAGIC = "\x89PNG\r\n\x1a\n".to_slice

    @@decode_limits : DecodeLimits = DecodeLimits.new

    def self.decode_limits : DecodeLimits
      @@decode_limits
    end

    def self.decode_limits=(limits : DecodeLimits) : DecodeLimits
      @@decode_limits = limits
      CrImage::DecompressionGuard.default_config = limits.to_crimage_guard_config
      limits
    end

    def self.with_decode_limits(limits : DecodeLimits, &)
      prev = @@decode_limits
      self.decode_limits = limits
      begin
        yield
      ensure
        self.decode_limits = prev
      end
    end

    def self.validate_decode_limits(bytes : Bytes, fmt : Format) : Nil
      limits = @@decode_limits
      case fmt
      when Format::PNG
        return unless bytes.size >= 29 && bytes[0, 8] == PNG_MAGIC && String.new(bytes[12, 4]) == "IHDR"
        width = Binary.checked_dimension(IO::ByteFormat::BigEndian.decode(UInt32, bytes[16, 4]), "PNG width")
        height = Binary.checked_dimension(IO::ByteFormat::BigEndian.decode(UInt32, bytes[20, 4]), "PNG height")
        bit_depth = Math.max(1, bytes[24].to_i32)
        color_type = bytes[25]
        channels = case color_type
                   when 0_u8, 3_u8 then 1
                   when 2_u8       then 3
                   when 4_u8       then 2
                   when 6_u8       then 4
                   else                 4
                   end
        row_bytes = (width.to_i64 * channels.to_i64 * bit_depth.to_i64 + 7_i64) // 8_i64
        decoded_bytes = height.to_i64 * (1_i64 + row_bytes)
        limits.check_decoded!(width, height, decoded_bytes, "PNG")
      when Format::JPEG, Format::WebP, Format::TGA, Format::HDR
        info = begin
          inspect(bytes, format: fmt)
        rescue FormatError
          return
        end
        bpp = fmt.hdr? ? 4 : Math.max(1, info.channels * ((info.bit_depth + 7) // 8))
        limits.check_dimensions!(info.width, info.height, bpp, fmt.label.upcase)
      when Format::KTX2
        k = begin
          KTX2.inspect(bytes)
        rescue FormatError
          return
        end
        eff_depth = k.depth > 0 ? k.depth : 1
        eff_faces = k.depth > 0 ? 1 : k.face_count
        bpp = GPUPixelFormat.from_vk_format?(k.vk_format).try(&.bytes_per_pixel) ||
              Math.max(1, k.channels * ((k.bit_depth + 7) // 8))
        limits.check_dimensions!(k.width, k.height, bpp, "KTX2", depth: eff_depth, faces: eff_faces)
      when Format::DDS
        # Handled by container decoders
      end
    end

    alias NativeRGBA8Decoder = Proc(Bytes, {Bytes, Int32, Int32}?)
    @@native_rgba8_decoder : NativeRGBA8Decoder? = nil

    def self.native_rgba8_decoder : NativeRGBA8Decoder?
      @@native_rgba8_decoder
    end

    def self.native_rgba8_decoder=(decoder : NativeRGBA8Decoder?) : NativeRGBA8Decoder?
      @@native_rgba8_decoder = decoder
    end

    def self.try_decode_native_rgba8(bytes : Bytes, fmt : Format) : {Bytes, Int32, Int32}?
      dec = @@native_rgba8_decoder
      return unless dec

      case fmt
      when Format::PNG
        # Preserve 16-bit PNG fidelity by routing >8-bit PNGs to CrImageAdapter.
        return unless bytes.size >= 25 && bytes[0, 8] == PNG_MAGIC && bytes[24] <= 8_u8
      when Format::JPEG
        # Supported directly by native RGBA8 decoder.
      else
        return
      end

      decoded = dec.call(bytes)
      return unless decoded
      rgba, w, h = decoded
      return unless w > 0 && h > 0 && rgba.size.to_i64 == w.to_i64 * h.to_i64 * 4_i64
      {rgba, w, h}
    end

    def self.image_from_rgba8(rgba : Bytes, w : Int32, h : Int32, color_space : ColorSpace) : Image
      total_floats = Binary.checked_byte_size(w, h, 4)
      pixels = Slice(Float32).new(total_floats, 0.0_f32)
      srgb = color_space.srgb?
      rgb_lut = ColorSpace.u8_to_f32_lut(srgb)
      alpha_lut = ColorSpace.u8_to_f32_lut(false)

      src_ptr = rgba.to_unsafe
      dst_ptr = pixels.to_unsafe
      rgb_ptr = rgb_lut.to_unsafe
      alpha_ptr = alpha_lut.to_unsafe
      count = w * h

      i = 0
      while i < count
        base = i * 4
        dst_ptr[base] = rgb_ptr[src_ptr[base].to_i32]
        dst_ptr[base + 1] = rgb_ptr[src_ptr[base + 1].to_i32]
        dst_ptr[base + 2] = rgb_ptr[src_ptr[base + 2].to_i32]
        dst_ptr[base + 3] = alpha_ptr[src_ptr[base + 3].to_i32]
        i += 1
      end

      Image.new(w, h, color_space, pixels)
    end

    def self.extract_channel_from_rgba8(
      rgba : Bytes,
      w : Int32,
      h : Int32,
      selector : Transforms::Pack::ChannelSelector,
      color_space : ColorSpace,
    ) : Slice(Float32)
      total = Binary.checked_byte_size(w, h, 1)
      buf = Slice(Float32).new(total, 0.0_f32)
      extract_rgba8_channel_strided(rgba, buf, 0, 1, selector, false, color_space)
      buf
    end

    def self.extract_channel_from_rgba8_into(
      rgba : Bytes,
      dst_pix : Slice(Float32),
      dst_offset : Int32,
      selector : Transforms::Pack::ChannelSelector,
      invert : Bool,
      color_space : ColorSpace,
    ) : Nil
      extract_rgba8_channel_strided(rgba, dst_pix, dst_offset, 4, selector, invert, color_space)
    end

    private def self.extract_rgba8_channel_strided(
      rgba : Bytes,
      dst : Slice(Float32),
      dst_offset : Int32,
      dst_stride : Int32,
      selector : Transforms::Pack::ChannelSelector,
      invert : Bool,
      color_space : ColorSpace,
    ) : Nil
      count = rgba.size // 4
      srgb = color_space.srgb?
      lut = selector.a? ? ColorSpace.u8_to_f32_lut(false) : ColorSpace.u8_to_f32_lut(srgb)
      src_ptr = rgba.to_unsafe
      dst_ptr = dst.to_unsafe
      lut_ptr = lut.to_unsafe

      i = 0
      case selector
      in Transforms::Pack::ChannelSelector::R
        while i < count
          v = lut_ptr[src_ptr[i * 4].to_i32]
          dst_ptr[i * dst_stride + dst_offset] = invert ? (1.0_f32 - v) : v
          i += 1
        end
      in Transforms::Pack::ChannelSelector::G
        while i < count
          v = lut_ptr[src_ptr[i * 4 + 1].to_i32]
          dst_ptr[i * dst_stride + dst_offset] = invert ? (1.0_f32 - v) : v
          i += 1
        end
      in Transforms::Pack::ChannelSelector::B
        while i < count
          v = lut_ptr[src_ptr[i * 4 + 2].to_i32]
          dst_ptr[i * dst_stride + dst_offset] = invert ? (1.0_f32 - v) : v
          i += 1
        end
      in Transforms::Pack::ChannelSelector::A
        while i < count
          v = lut_ptr[src_ptr[i * 4 + 3].to_i32]
          dst_ptr[i * dst_stride + dst_offset] = invert ? (1.0_f32 - v) : v
          i += 1
        end
      in Transforms::Pack::ChannelSelector::Luma
        while i < count
          base = i * 4
          v = ColorSpace.luma(
            lut_ptr[src_ptr[base].to_i32],
            lut_ptr[src_ptr[base + 1].to_i32],
            lut_ptr[src_ptr[base + 2].to_i32]
          )
          dst_ptr[i * dst_stride + dst_offset] = invert ? (1.0_f32 - v) : v
          i += 1
        end
      end
    end

    def self.decode(bytes : Bytes, color_space : ColorSpace? = nil, format : Format? = nil, filename : String? = nil) : Image
      fmt = format || Format.detect(bytes, filename)
      cs = color_space || ColorSpace::SRGB
      validate_decode_limits(bytes, fmt)
      case fmt
      in Format::TGA
        TGA.decode(bytes, cs)
      in Format::HDR
        HDR.decode(bytes, color_space || ColorSpace::HDR)
      in Format::KTX2
        container = KTX2.decode(bytes, color_space)
        container.mip_levels[0][0]
      in Format::DDS
        container = DDS.decode(bytes, color_space)
        container.mip_levels[0][0]
      in Format::PNG, Format::JPEG
        if decoded = try_decode_native_rgba8(bytes, fmt)
          rgba, w, h = decoded
          return image_from_rgba8(rgba, w, h, cs)
        end
        CrImageAdapter.decode(bytes, fmt, cs)
      in Format::WebP
        WebP.decode(bytes, cs)
      end
    end

    def self.decode_channel(
      bytes : Bytes,
      selector : Transforms::Pack::ChannelSelector,
      color_space : ColorSpace = ColorSpace::Linear,
      format : Format? = nil,
      filename : String? = nil,
    ) : {Int32, Int32, Slice(Float32)}
      fmt = format || Format.detect(bytes, filename)
      validate_decode_limits(bytes, fmt)
      if fmt.png? || fmt.jpeg?
        if decoded = try_decode_native_rgba8(bytes, fmt)
          rgba, w, h = decoded
          return {w, h, extract_channel_from_rgba8(rgba, w, h, selector, color_space)}
        end
        cr_img = CrImageAdapter.decode_raw(bytes, fmt)
        return CrImageAdapter.extract_channel(cr_img, selector, color_space)
      end

      img = decode(bytes, color_space, fmt, filename)
      total = img.width * img.height
      buf = Slice(Float32).new(total, 0.0_f32)
      pix_ptr = img.pixels.to_unsafe
      buf_ptr = buf.to_unsafe
      i = 0
      case selector
      in Transforms::Pack::ChannelSelector::R
        while i < total
          buf_ptr[i] = pix_ptr[i * 4].clamp(0.0_f32, 1.0_f32)
          i += 1
        end
      in Transforms::Pack::ChannelSelector::G
        while i < total
          buf_ptr[i] = pix_ptr[i * 4 + 1].clamp(0.0_f32, 1.0_f32)
          i += 1
        end
      in Transforms::Pack::ChannelSelector::B
        while i < total
          buf_ptr[i] = pix_ptr[i * 4 + 2].clamp(0.0_f32, 1.0_f32)
          i += 1
        end
      in Transforms::Pack::ChannelSelector::A
        while i < total
          buf_ptr[i] = pix_ptr[i * 4 + 3].clamp(0.0_f32, 1.0_f32)
          i += 1
        end
      in Transforms::Pack::ChannelSelector::Luma
        while i < total
          base = i * 4
          buf_ptr[i] = ColorSpace.luma(pix_ptr[base], pix_ptr[base + 1], pix_ptr[base + 2]).clamp(0.0_f32, 1.0_f32)
          i += 1
        end
      end
      {img.width, img.height, buf}
    end

    def self.decode_channel_into(
      bytes : Bytes,
      dst_pix : Slice(Float32),
      dst_offset : Int32,
      expected_w : Int32,
      expected_h : Int32,
      selector : Transforms::Pack::ChannelSelector,
      invert : Bool = false,
      color_space : ColorSpace = ColorSpace::Linear,
      format : Format? = nil,
      filename : String? = nil,
    ) : Bool
      fmt = format || Format.detect(bytes, filename)
      return false unless fmt.png? || fmt.jpeg?

      validate_decode_limits(bytes, fmt)
      cr_img = CrImageAdapter.decode_raw(bytes, fmt)
      bounds = cr_img.bounds
      return false unless bounds.width == expected_w && bounds.height == expected_h

      CrImageAdapter.extract_channel_into(cr_img, dst_pix, dst_offset, selector, invert, color_space)
      true
    end

    def self.decode(io : IO, color_space : ColorSpace? = nil, format : Format? = nil, filename : String? = nil) : Image
      bytes = io.getb_to_end
      decode(bytes, color_space, format, filename)
    end

    def self.validate_bit_depth(format : Format, bit_depth : Int32) : Nil
      unless bit_depth == 8 || bit_depth == 16
        raise ValidationError.new("Unsupported bit depth #{bit_depth} (expected 8 or 16)")
      end
      if bit_depth == 16 && !format.png?
        raise ValidationError.new("16-bit encoding is only supported for PNG format (got #{format.label})")
      end
    end

    def self.encode(
      image : Image,
      io : IO,
      format : Format = Format::PNG,
      quality : Int32 = 90,
      bit_depth : Int32 = 8,
      lossless : Bool? = nil,
      png_compression : PngCompression = PngCompression::Default,
      png_color_metadata : PngColorMetadata? = nil,
    ) : Nil
      validate_bit_depth(format, bit_depth)

      case format
      in Format::TGA
        TGA.encode(image, io)
      in Format::HDR
        HDR.encode(image, io)
      in Format::KTX2
        KTX2.encode(image, io)
      in Format::DDS
        DDS.encode(image, io)
      in Format::PNG
        PNG.encode(image, io, bit_depth: bit_depth, compression: png_compression, color_metadata: png_color_metadata)
      in Format::JPEG
        CrImageAdapter.encode(image, io, format, quality, bit_depth)
      in Format::WebP
        WebP.encode(image, io, quality, lossless)
      end
    end

    def self.encode(
      image : Image,
      format : Format = Format::PNG,
      quality : Int32 = 90,
      bit_depth : Int32 = 8,
      lossless : Bool? = nil,
      png_compression : PngCompression = PngCompression::Default,
      png_color_metadata : PngColorMetadata? = nil,
    ) : Bytes
      io = IO::Memory.new
      encode(image, io, format, quality, bit_depth, lossless, png_compression, png_color_metadata)
      io.to_slice
    end

    def self.decode_container(bytes : Bytes, color_space : ColorSpace? = nil, format : Format? = nil, filename : String? = nil) : TextureContainer
      fmt = format || Format.detect(bytes, filename)
      validate_decode_limits(bytes, fmt)
      case fmt
      in Format::KTX2
        KTX2.decode(bytes, color_space).to_texture_container
      in Format::DDS
        DDS.decode(bytes, color_space).to_texture_container
      in Format::PNG, Format::JPEG, Format::WebP, Format::TGA, Format::HDR
        raise FormatError.new("Format '#{fmt.label}' is not a GPU container format (expected ktx2 or dds)")
      end
    end

    def self.decode_container(io : IO, color_space : ColorSpace? = nil, format : Format? = nil, filename : String? = nil) : TextureContainer
      decode_container(io.getb_to_end, color_space, format, filename)
    end

    def self.encode_gpu_container(
      volumes : Array(Volume),
      io : IO,
      format : Format,
      pixel_format : GPUPixelFormat? = nil,
      supercompression : KTX2::Supercompression = KTX2::Supercompression::None,
    ) : Nil
      case format
      in Format::KTX2
        KTX2.encode(volumes, io, pixel_format: pixel_format, supercompression: supercompression)
      in Format::DDS
        raise ValidationError.new("3D volume encoding is only supported for KTX2 containers (got dds)")
      in Format::PNG, Format::JPEG, Format::WebP, Format::TGA, Format::HDR
        raise ValidationError.new("Format '#{format.label}' is not a GPU container format (expected ktx2 or dds)")
      end
    end

    def self.encode_gpu_container(
      volumes : Array(Volume),
      format : Format,
      pixel_format : GPUPixelFormat? = nil,
      supercompression : KTX2::Supercompression = KTX2::Supercompression::None,
    ) : Bytes
      io = IO::Memory.new
      encode_gpu_container(volumes, io, format, pixel_format, supercompression)
      io.to_slice
    end

    def self.encode_gpu_container(
      mip_levels : Array(Array(Image)),
      io : IO,
      format : Format,
      pixel_format : GPUPixelFormat? = nil,
      supercompression : KTX2::Supercompression = KTX2::Supercompression::None,
      quality : Int32 = 90,
      target : Target? = nil,
    ) : Nil
      case format
      in Format::KTX2
        KTX2.encode(mip_levels, io, pixel_format: pixel_format, supercompression: supercompression, quality: quality, target: target)
      in Format::DDS
        DDS.encode(mip_levels, io, pixel_format: pixel_format, quality: quality)
      in Format::PNG, Format::JPEG, Format::WebP, Format::TGA, Format::HDR
        raise ValidationError.new("Format '#{format.label}' is not a GPU container format (expected ktx2 or dds)")
      end
    end

    def self.encode_gpu_container(
      mip_levels : Array(Array(Image)),
      format : Format,
      pixel_format : GPUPixelFormat? = nil,
      supercompression : KTX2::Supercompression = KTX2::Supercompression::None,
      quality : Int32 = 90,
      target : Target? = nil,
    ) : Bytes
      io = IO::Memory.new
      encode_gpu_container(mip_levels, io, format, pixel_format, supercompression, quality: quality, target: target)
      io.to_slice
    end

    def self.inspect(bytes : Bytes, filename : String? = nil, format : Format? = nil, file_size : Int64? = nil) : ImageInfo
      fmt = format || Format.detect(bytes, filename)
      actual_size = file_size || bytes.size.to_i64

      case fmt
      in Format::PNG
        inspect_png(bytes, actual_size, filename)
      in Format::JPEG
        inspect_jpeg(bytes, actual_size, filename)
      in Format::WebP
        WebP.inspect(bytes, actual_size, filename)
      in Format::TGA
        tga = TGA.inspect(bytes)
        ImageInfo.new(
          format: fmt,
          width: tga.width,
          height: tga.height,
          channels: tga.channels,
          bit_depth: tga.bit_depth,
          has_alpha: tga.has_alpha?,
          file_size: actual_size,
          path: filename
        )
      in Format::HDR
        hdr = HDR.inspect(bytes)
        ImageInfo.new(
          format: fmt,
          width: hdr.width,
          height: hdr.height,
          channels: 3,
          bit_depth: 32,
          has_alpha: false,
          file_size: actual_size,
          path: filename
        )
      in Format::KTX2
        k = KTX2.inspect(bytes)
        ktx2_lossless = !compressed_gpu_format?(k.vk_format_name) &&
                        k.supercompression_raw != KTX2::Supercompression::BasisLZ.value
        ImageInfo.new(
          format: fmt,
          width: k.width,
          height: k.height,
          depth: Math.max(1, k.depth),
          channels: k.channels,
          bit_depth: k.bit_depth,
          has_alpha: k.has_alpha?,
          file_size: actual_size,
          path: filename,
          mip_levels: k.level_count,
          face_count: k.face_count,
          gpu_format: k.vk_format_name,
          supercompression: k.supercompression_name,
          lossless: ktx2_lossless
        )
      in Format::DDS
        d = DDS.inspect(bytes)
        ImageInfo.new(
          format: fmt,
          width: d.width,
          height: d.height,
          channels: d.channels,
          bit_depth: d.bit_depth,
          has_alpha: d.has_alpha?,
          file_size: actual_size,
          path: filename,
          mip_levels: d.level_count,
          face_count: d.face_count,
          gpu_format: d.format_name,
          lossless: !compressed_gpu_format?(d.format_name)
        )
      end
    end

    private def self.compressed_gpu_format?(name : String) : Bool
      upper = name.upcase
      upper.starts_with?("BC") ||
        upper.starts_with?("ETC") ||
        upper.starts_with?("EAC") ||
        upper.starts_with?("ASTC") ||
        upper.starts_with?("DXT") ||
        upper.starts_with?("PVRTC") ||
        upper.starts_with?("BASIS") ||
        upper.starts_with?("UASTC")
    end

    private def self.inspect_png(bytes : Bytes, file_size : Int64, filename : String?) : ImageInfo
      raise FormatError.new("Truncated PNG header") if bytes.size < 29
      raise FormatError.new("Invalid PNG signature") unless bytes[0, 8] == PNG_MAGIC
      chunk_type = String.new(bytes[12, 4])
      raise FormatError.new("PNG missing IHDR chunk") unless chunk_type == "IHDR"

      width = Binary.checked_dimension(IO::ByteFormat::BigEndian.decode(UInt32, bytes[16, 4]), "PNG width")
      height = Binary.checked_dimension(IO::ByteFormat::BigEndian.decode(UInt32, bytes[20, 4]), "PNG height")
      bit_depth = bytes[24].to_i32
      color_type = bytes[25]

      channels, has_alpha = case color_type
                            when 0_u8 then {1, false}
                            when 2_u8 then {3, false}
                            when 3_u8 then {3, false}
                            when 4_u8 then {2, true}
                            when 6_u8 then {4, true}
                            else           {4, true}
                            end

      cicp : Cicp? = nil
      mdcv : Mdcv? = nil
      clli : Clli? = nil
      check_trns = color_type == 0_u8 || color_type == 2_u8 || color_type == 3_u8

      pos = 33
      while pos + 12 <= bytes.size
        chunk_len = IO::ByteFormat::BigEndian.decode(UInt32, bytes[pos, 4])
        ctype = String.new(bytes[pos + 4, 4])
        break if ctype == "IDAT" || ctype == "IEND"

        data_end = pos.to_i64 + 8_i64 + chunk_len.to_i64
        next_pos = data_end + 4_i64
        break if next_pos <= pos.to_i64 || next_pos > bytes.size.to_i64

        if ctype == "tRNS" && check_trns && chunk_len > 0_u32
          has_trns_alpha = if color_type == 3_u8
                             bytes[pos + 8, chunk_len.to_i32].any? { |alpha| alpha < 255_u8 }
                           else
                             true
                           end
          if has_trns_alpha
            has_alpha = true
            channels = color_type == 0_u8 ? 2 : 4
          end
        elsif ctype == "cICP" && chunk_len == 4_u32
          cicp ||= Cicp.from_bytes(bytes[pos + 8, 4])
        elsif ctype == "mDCV" && chunk_len == 24_u32
          mdcv ||= Mdcv.from_bytes(bytes[pos + 8, 24])
        elsif ctype == "cLLI" && chunk_len == 8_u32
          clli ||= Clli.from_bytes(bytes[pos + 8, 8])
        end

        pos = next_pos.to_i32
      end

      ImageInfo.new(
        format: Format::PNG,
        width: width,
        height: height,
        channels: channels,
        bit_depth: bit_depth,
        has_alpha: has_alpha,
        file_size: file_size,
        path: filename,
        cicp: cicp,
        mdcv: mdcv,
        clli: clli
      )
    end

    private def self.inspect_jpeg(bytes : Bytes, file_size : Int64, filename : String?) : ImageInfo
      raise FormatError.new("Invalid JPEG signature") if bytes.size < 4 || bytes[0] != 0xFF_u8 || bytes[1] != 0xD8_u8

      pos = 2
      while pos + 1 < bytes.size
        while pos < bytes.size && bytes[pos] != 0xFF_u8
          pos += 1
        end
        while pos < bytes.size && bytes[pos] == 0xFF_u8
          pos += 1
        end
        break if pos >= bytes.size

        marker = bytes[pos]
        pos += 1

        next if marker == 0x00_u8 || (marker >= 0xD0_u8 && marker <= 0xD9_u8)
        break if marker == 0xDA_u8

        raise FormatError.new("Truncated JPEG marker segment") if pos + 2 > bytes.size
        seg_len = IO::ByteFormat::BigEndian.decode(UInt16, bytes[pos, 2]).to_i32
        raise FormatError.new("Invalid JPEG segment length") if seg_len < 2 || pos + seg_len > bytes.size

        # SOF0 (0xC0), SOF1 (0xC1), SOF2 (0xC2)
        if marker.in?(0xC0_u8, 0xC1_u8, 0xC2_u8)
          raise FormatError.new("Truncated JPEG SOF segment") if seg_len < 8
          bit_depth = bytes[pos + 2].to_i32
          height = IO::ByteFormat::BigEndian.decode(UInt16, bytes[pos + 3, 2]).to_i32
          width = IO::ByteFormat::BigEndian.decode(UInt16, bytes[pos + 5, 2]).to_i32
          channels = bytes[pos + 7].to_i32
          if width <= 0 || height <= 0 || channels <= 0
            raise FormatError.new("Invalid JPEG dimensions or channel count (#{width}x#{height}, #{channels}ch)")
          end
          return ImageInfo.new(
            format: Format::JPEG,
            width: width,
            height: height,
            channels: channels,
            bit_depth: bit_depth,
            has_alpha: false,
            file_size: file_size,
            path: filename,
            lossless: false
          )
        end

        pos += seg_len
      end

      raise FormatError.new("JPEG missing Start Of Frame (SOF) marker")
    end
  end
end
