require "./float16"

module Luster
  # GPU texture pixel formats supported for KTX2 and DDS containers.
  # Uncompressed formats (`RGBA8*`, `RGBA16F`, `RGBA32F`) are natively encoded and decoded in pure Crystal.
  # Block-compressed formats (`BC7*`, `ETC2*`) are encoded via `Codec::BlockEncoder` (using `basisu` or an
  # in-process hook) and header-inspected without pure-Crystal pixel decoding.
  enum GPUPixelFormat
    RGBA8Unorm
    RGBA8SRGB
    RGBA16F
    RGBA32F
    BC7Unorm
    BC7SRGB
    ETC2RGB8Unorm
    ETC2RGB8SRGB
    ETC2RGBA8Unorm
    ETC2RGBA8SRGB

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
      when "bc7", "bc7_unorm", "bptc"
        BC7Unorm
      when "bc7_srgb", "bptc_srgb"
        BC7SRGB
      when "etc2_rgb8", "etc2_rgb8_unorm", "etc2_rgb"
        ETC2RGB8Unorm
      when "etc2_rgb8_srgb", "etc2_rgb_srgb"
        ETC2RGB8SRGB
      when "etc2", "etc2_rgba8", "etc2_rgba8_unorm", "etc2_rgba"
        ETC2RGBA8Unorm
      when "etc2_srgb", "etc2_rgba8_srgb", "etc2_rgba_srgb"
        ETC2RGBA8SRGB
      else
        raise ValidationError.new(
          "Unsupported GPU pixel format '#{str}' (expected rgba8, rgba8_srgb, rgba16f, rgba32f, bc7, bc7_srgb, etc2, etc2_srgb, etc2_rgb8, or etc2_rgb8_srgb)"
        )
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
      when 145_u32 then BC7Unorm
      when 146_u32 then BC7SRGB
      when 147_u32 then ETC2RGB8Unorm
      when 148_u32 then ETC2RGB8SRGB
      when 151_u32 then ETC2RGBA8Unorm
      when 152_u32 then ETC2RGBA8SRGB
      end
    end

    def self.from_dxgi_format?(dxgi : UInt32) : GPUPixelFormat?
      case dxgi
      when 28_u32 then RGBA8Unorm
      when 29_u32 then RGBA8SRGB
      when 10_u32 then RGBA16F
      when  2_u32 then RGBA32F
      when 98_u32 then BC7Unorm
      when 99_u32 then BC7SRGB
      end
    end

    def block_compressed? : Bool
      case self
      when BC7Unorm, BC7SRGB, ETC2RGB8Unorm, ETC2RGB8SRGB, ETC2RGBA8Unorm, ETC2RGBA8SRGB
        true
      else
        false
      end
    end

    def bc7? : Bool
      self == BC7Unorm || self == BC7SRGB
    end

    def etc2? : Bool
      case self
      when ETC2RGB8Unorm, ETC2RGB8SRGB, ETC2RGBA8Unorm, ETC2RGBA8SRGB
        true
      else
        false
      end
    end

    def srgb? : Bool
      case self
      when RGBA8SRGB, BC7SRGB, ETC2RGB8SRGB, ETC2RGBA8SRGB
        true
      else
        false
      end
    end

    def dds_supported? : Bool
      !etc2?
    end

    def block_width : Int32
      block_compressed? ? 4 : 1
    end

    def block_height : Int32
      block_compressed? ? 4 : 1
    end

    def bytes_per_block : Int32
      case self
      when BC7Unorm, BC7SRGB, ETC2RGBA8Unorm, ETC2RGBA8SRGB
        16
      when ETC2RGB8Unorm, ETC2RGB8SRGB
        8
      else
        bytes_per_pixel
      end
    end

    def level_byte_size(width : Int32, height : Int32) : Int32
      if block_compressed?
        bx = (width + 3) // 4
        by = (height + 3) // 4
        Codec::Binary.checked_byte_size(bx, by, bytes_per_block)
      else
        Codec::Binary.checked_byte_size(width, height, bytes_per_pixel)
      end
    end

    def for_color_space_variant(cs : ColorSpace) : GPUPixelFormat
      if cs.linear?
        case self
        when RGBA8SRGB     then RGBA8Unorm
        when BC7SRGB       then BC7Unorm
        when ETC2RGB8SRGB  then ETC2RGB8Unorm
        when ETC2RGBA8SRGB then ETC2RGBA8Unorm
        else                    self
        end
      elsif cs.srgb?
        case self
        when RGBA8Unorm     then RGBA8SRGB
        when BC7Unorm       then BC7SRGB
        when ETC2RGB8Unorm  then ETC2RGB8SRGB
        when ETC2RGBA8Unorm then ETC2RGBA8SRGB
        else                     self
        end
      else
        self
      end
    end

    def bytes_per_pixel : Int32
      case self
      in RGBA8Unorm, RGBA8SRGB then 4
      in RGBA16F               then 8
      in RGBA32F               then 16
      in BC7Unorm, BC7SRGB, ETC2RGB8Unorm, ETC2RGB8SRGB, ETC2RGBA8Unorm, ETC2RGBA8SRGB
        1
      end
    end

    def type_size : Int32
      case self
      in RGBA8Unorm, RGBA8SRGB then 1
      in RGBA16F               then 2
      in RGBA32F               then 4
      in BC7Unorm, BC7SRGB, ETC2RGB8Unorm, ETC2RGB8SRGB, ETC2RGBA8Unorm, ETC2RGBA8SRGB
        1
      end
    end

    def bit_depth : Int32
      block_compressed? ? 8 : type_size * 8
    end

    def vk_format : UInt32
      case self
      in RGBA8Unorm     then 37_u32  # VK_FORMAT_R8G8B8A8_UNORM
      in RGBA8SRGB      then 43_u32  # VK_FORMAT_R8G8B8A8_SRGB
      in RGBA16F        then 97_u32  # VK_FORMAT_R16G16B16A16_SFLOAT
      in RGBA32F        then 109_u32 # VK_FORMAT_R32G32B32A32_SFLOAT
      in BC7Unorm       then 145_u32 # VK_FORMAT_BC7_UNORM_BLOCK
      in BC7SRGB        then 146_u32 # VK_FORMAT_BC7_SRGB_BLOCK
      in ETC2RGB8Unorm  then 147_u32 # VK_FORMAT_ETC2_R8G8B8_UNORM_BLOCK
      in ETC2RGB8SRGB   then 148_u32 # VK_FORMAT_ETC2_R8G8B8_SRGB_BLOCK
      in ETC2RGBA8Unorm then 151_u32 # VK_FORMAT_ETC2_R8G8B8A8_UNORM_BLOCK
      in ETC2RGBA8SRGB  then 152_u32 # VK_FORMAT_ETC2_R8G8B8A8_SRGB_BLOCK
      end
    end

    def dxgi_format? : UInt32?
      case self
      in RGBA8Unorm then 28_u32 # DXGI_FORMAT_R8G8B8A8_UNORM
      in RGBA8SRGB  then 29_u32 # DXGI_FORMAT_R8G8B8A8_UNORM_SRGB
      in RGBA16F    then 10_u32 # DXGI_FORMAT_R16G16B16A16_FLOAT
      in RGBA32F    then 2_u32  # DXGI_FORMAT_R32G32B32A32_FLOAT
      in BC7Unorm   then 98_u32 # DXGI_FORMAT_BC7_UNORM
      in BC7SRGB    then 99_u32 # DXGI_FORMAT_BC7_UNORM_SRGB
      in ETC2RGB8Unorm, ETC2RGB8SRGB, ETC2RGBA8Unorm, ETC2RGBA8SRGB
        nil
      end
    end

    def dxgi_format : UInt32
      dxgi_format? || raise ValidationError.new("DDS containers do not support #{label} (use KTX2 for ETC2 or BC7/RGBA for DDS)")
    end

    def color_space : ColorSpace
      if srgb?
        ColorSpace::SRGB
      elsif self == RGBA16F || self == RGBA32F
        ColorSpace::HDR
      else
        ColorSpace::Linear
      end
    end

    def label : String
      case self
      in RGBA8Unorm     then "RGBA8_UNORM"
      in RGBA8SRGB      then "RGBA8_SRGB"
      in RGBA16F        then "RGBA16F"
      in RGBA32F        then "RGBA32F"
      in BC7Unorm       then "BC7_UNORM"
      in BC7SRGB        then "BC7_SRGB"
      in ETC2RGB8Unorm  then "ETC2_RGB8_UNORM"
      in ETC2RGB8SRGB   then "ETC2_RGB8_SRGB"
      in ETC2RGBA8Unorm then "ETC2_RGBA8_UNORM"
      in ETC2RGBA8SRGB  then "ETC2_RGBA8_SRGB"
      end
    end

    def image_to_raw(image : Image) : Bytes
      if block_compressed?
        raise FormatError.new("Cannot convert image directly to raw pixels for block-compressed format #{label}; use Codec::BlockEncoder")
      end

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
      in BC7Unorm, BC7SRGB, ETC2RGB8Unorm, ETC2RGB8SRGB, ETC2RGBA8Unorm, ETC2RGBA8SRGB
        raise FormatError.new("Cannot convert image directly to raw pixels for block-compressed format #{label}")
      end

      raw
    end

    def raw_to_image(raw : Bytes, width : Int32, height : Int32, cs_override : ColorSpace? = nil) : Image
      if block_compressed?
        raise FormatError.new("Cannot decode block-compressed format #{label} in pure Crystal")
      end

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
      in BC7Unorm, BC7SRGB, ETC2RGB8Unorm, ETC2RGB8SRGB, ETC2RGBA8Unorm, ETC2RGBA8SRGB
        raise FormatError.new("Cannot decode block-compressed format #{label} in pure Crystal")
      end
    end
  end
end
