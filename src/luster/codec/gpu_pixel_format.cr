require "./float16"

module Luster
  # Uncompressed GPU texture pixel formats supported for KTX2 and DDS read/write.
  enum GPUPixelFormat
    RGBA8Unorm
    RGBA8SRGB
    RGBA16F
    RGBA32F

    def self.parse(str : String) : GPUPixelFormat
      case str.strip.downcase
      when "rgba8", "rgba8_unorm", "unorm"
        RGBA8Unorm
      when "rgba8_srgb", "srgb"
        RGBA8SRGB
      when "rgba16f", "f16", "half"
        RGBA16F
      when "rgba32f", "f32", "float"
        RGBA32F
      else
        raise ValidationError.new("Unsupported GPU pixel format '#{str}' (expected rgba8, rgba8_srgb, rgba16f, or rgba32f)")
      end
    end

    def self.for_color_space(cs : ColorSpace) : GPUPixelFormat
      case cs
      in ColorSpace::HDR    then RGBA16F
      in ColorSpace::SRGB   then RGBA8SRGB
      in ColorSpace::Linear then RGBA8Unorm
      end
    end

    def self.from_vk_format?(vk : UInt32) : GPUPixelFormat?
      case vk
      when  37_u32 then RGBA8Unorm
      when  43_u32 then RGBA8SRGB
      when  97_u32 then RGBA16F
      when 109_u32 then RGBA32F
      end
    end

    def self.from_dxgi_format?(dxgi : UInt32) : GPUPixelFormat?
      case dxgi
      when 28_u32 then RGBA8Unorm
      when 29_u32 then RGBA8SRGB
      when 10_u32 then RGBA16F
      when  2_u32 then RGBA32F
      end
    end

    def bytes_per_pixel : Int32
      case self
      in RGBA8Unorm, RGBA8SRGB then 4
      in RGBA16F               then 8
      in RGBA32F               then 16
      end
    end

    def type_size : Int32
      case self
      in RGBA8Unorm, RGBA8SRGB then 1
      in RGBA16F               then 2
      in RGBA32F               then 4
      end
    end

    def bit_depth : Int32
      type_size * 8
    end

    def vk_format : UInt32
      case self
      in RGBA8Unorm then 37_u32  # VK_FORMAT_R8G8B8A8_UNORM
      in RGBA8SRGB  then 43_u32  # VK_FORMAT_R8G8B8A8_SRGB
      in RGBA16F    then 97_u32  # VK_FORMAT_R16G16B16A16_SFLOAT
      in RGBA32F    then 109_u32 # VK_FORMAT_R32G32B32A32_SFLOAT
      end
    end

    def dxgi_format : UInt32
      case self
      in RGBA8Unorm then 28_u32 # DXGI_FORMAT_R8G8B8A8_UNORM
      in RGBA8SRGB  then 29_u32 # DXGI_FORMAT_R8G8B8A8_UNORM_SRGB
      in RGBA16F    then 10_u32 # DXGI_FORMAT_R16G16B16A16_FLOAT
      in RGBA32F    then 2_u32  # DXGI_FORMAT_R32G32B32A32_FLOAT
      end
    end

    def color_space : ColorSpace
      case self
      in RGBA8SRGB        then ColorSpace::SRGB
      in RGBA16F, RGBA32F then ColorSpace::HDR
      in RGBA8Unorm       then ColorSpace::Linear
      end
    end

    def label : String
      case self
      in RGBA8Unorm then "RGBA8_UNORM"
      in RGBA8SRGB  then "RGBA8_SRGB"
      in RGBA16F    then "RGBA16F"
      in RGBA32F    then "RGBA32F"
      end
    end

    def image_to_raw(image : Image) : Bytes
      total = image.width * image.height
      pix = image.pixels
      raw_size = Codec::Binary.checked_byte_size(image.width, image.height, bytes_per_pixel)
      raw = Bytes.new(raw_size)

      case self
      in RGBA8Unorm, RGBA8SRGB
        Codec::Binary.encode_rgba8(image, raw, self == RGBA8SRGB)
      in RGBA16F
        total.times do |i|
          src = i * 4
          dst = i * 8
          4.times do |ch|
            h = Codec::Float16.encode(pix[src + ch])
            Codec::Binary.encode_u16(raw, dst + ch * 2, h)
          end
        end
      in RGBA32F
        if IO::ByteFormat::SystemEndian == IO::ByteFormat::LittleEndian
          raw.copy_from(pix.to_unsafe_bytes)
        else
          total.times do |i|
            src = i * 4
            dst = i * 16
            4.times do |ch|
              IO::ByteFormat::LittleEndian.encode(pix[src + ch], raw[dst + ch * 4, 4])
            end
          end
        end
      end

      raw
    end

    def raw_to_image(raw : Bytes, width : Int32, height : Int32, cs_override : ColorSpace? = nil) : Image
      expected = Codec::Binary.checked_byte_size(width, height, bytes_per_pixel)
      raise FormatError.new("Truncated GPU texture payload (expected #{expected} bytes, got #{raw.size})") if raw.size < expected

      cs = cs_override || color_space
      case self
      in RGBA8Unorm, RGBA8SRGB
        Codec::Binary.decode_rgba8(raw, width, height, cs)
      in RGBA16F
        total_floats = Codec::Binary.checked_byte_size(width, height, 4)
        pixels = Slice(Float32).new(total_floats, 0.0_f32)
        total = width * height
        total.times do |i|
          src = i * 8
          dst = i * 4
          4.times do |ch|
            h = Codec::Binary.read_u16(raw, src + ch * 2)
            pixels[dst + ch] = Codec::Float16.decode(h)
          end
        end
        Image.new(width, height, cs, pixels)
      in RGBA32F
        total_floats = Codec::Binary.checked_byte_size(width, height, 4)
        pixels = Slice(Float32).new(total_floats, 0.0_f32)
        if IO::ByteFormat::SystemEndian == IO::ByteFormat::LittleEndian
          pixels.to_unsafe_bytes.copy_from(raw[0, expected])
        else
          total = width * height
          total.times do |i|
            src = i * 16
            dst = i * 4
            4.times do |ch|
              pixels[dst + ch] = IO::ByteFormat::LittleEndian.decode(Float32, raw[src + ch * 4, 4])
            end
          end
        end
        Image.new(width, height, cs, pixels)
      end
    end
  end
end
