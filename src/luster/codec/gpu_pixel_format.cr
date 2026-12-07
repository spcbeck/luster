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
      when .hdr?  then RGBA16F
      when .srgb? then RGBA8SRGB
      else             RGBA8Unorm
      end
    end

    def self.from_vk_format?(vk : UInt32) : GPUPixelFormat?
      case vk
      when  37_u32 then RGBA8Unorm
      when  43_u32 then RGBA8SRGB
      when  97_u32 then RGBA16F
      when 109_u32 then RGBA32F
      else              nil
      end
    end

    def self.from_dxgi_format?(dxgi : UInt32) : GPUPixelFormat?
      case dxgi
      when 28_u32 then RGBA8Unorm
      when 29_u32 then RGBA8SRGB
      when 10_u32 then RGBA16F
      when  2_u32 then RGBA32F
      else             nil
      end
    end

    def bytes_per_pixel : Int32
      case self
      when RGBA8Unorm, RGBA8SRGB then 4
      when RGBA16F               then 8
      when RGBA32F               then 16
      else                            4
      end
    end

    def type_size : Int32
      case self
      when RGBA8Unorm, RGBA8SRGB then 1
      when RGBA16F               then 2
      when RGBA32F               then 4
      else                            1
      end
    end

    def bit_depth : Int32
      type_size * 8
    end

    def vk_format : UInt32
      case self
      when RGBA8Unorm then 37_u32  # VK_FORMAT_R8G8B8A8_UNORM
      when RGBA8SRGB  then 43_u32  # VK_FORMAT_R8G8B8A8_SRGB
      when RGBA16F    then 97_u32  # VK_FORMAT_R16G16B16A16_SFLOAT
      when RGBA32F    then 109_u32 # VK_FORMAT_R32G32B32A32_SFLOAT
      else                 37_u32
      end
    end

    def dxgi_format : UInt32
      case self
      when RGBA8Unorm then 28_u32 # DXGI_FORMAT_R8G8B8A8_UNORM
      when RGBA8SRGB  then 29_u32 # DXGI_FORMAT_R8G8B8A8_UNORM_SRGB
      when RGBA16F    then 10_u32 # DXGI_FORMAT_R16G16B16A16_FLOAT
      when RGBA32F    then 2_u32  # DXGI_FORMAT_R32G32B32A32_FLOAT
      else                 28_u32
      end
    end

    def color_space : ColorSpace
      case self
      when RGBA8SRGB        then ColorSpace::SRGB
      when RGBA16F, RGBA32F then ColorSpace::HDR
      else                       ColorSpace::Linear
      end
    end

    def label : String
      case self
      when RGBA8Unorm then "RGBA8_UNORM"
      when RGBA8SRGB  then "RGBA8_SRGB"
      when RGBA16F    then "RGBA16F"
      when RGBA32F    then "RGBA32F"
      else                 "RGBA8_UNORM"
      end
    end

    def image_to_raw(image : Image) : Bytes
      total = image.width * image.height
      pix = image.pixels
      raw = Bytes.new(total * bytes_per_pixel)

      case self
      when RGBA8Unorm, RGBA8SRGB
        srgb = self == RGBA8SRGB
        total.times do |i|
          idx = i * 4
          r = pix[idx].clamp(0.0_f32, 1.0_f32)
          g = pix[idx + 1].clamp(0.0_f32, 1.0_f32)
          b = pix[idx + 2].clamp(0.0_f32, 1.0_f32)
          a = pix[idx + 3].clamp(0.0_f32, 1.0_f32)
          if srgb
            r = ColorSpace.linear_to_srgb(r)
            g = ColorSpace.linear_to_srgb(g)
            b = ColorSpace.linear_to_srgb(b)
          end
          raw[idx] = (r * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
          raw[idx + 1] = (g * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
          raw[idx + 2] = (b * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
          raw[idx + 3] = (a * 255.0_f32).round.clamp(0.0_f32, 255.0_f32).to_u8
        end
      when RGBA16F
        total.times do |i|
          src = i * 4
          dst = i * 8
          4.times do |ch|
            h = Codec::Float16.encode(pix[src + ch])
            IO::ByteFormat::LittleEndian.encode(h, raw[dst + ch * 2, 2])
          end
        end
      when RGBA32F
        total.times do |i|
          src = i * 4
          dst = i * 16
          4.times do |ch|
            IO::ByteFormat::LittleEndian.encode(pix[src + ch], raw[dst + ch * 4, 4])
          end
        end
      end

      raw
    end

    def raw_to_image(raw : Bytes, width : Int32, height : Int32, cs_override : ColorSpace? = nil) : Image
      total = width * height
      expected = total * bytes_per_pixel
      raise FormatError.new("Truncated GPU texture payload (expected #{expected} bytes, got #{raw.size})") if raw.size < expected

      cs = cs_override || color_space
      pixels = Slice(Float32).new(total * 4, 0.0_f32)

      case self
      when RGBA8Unorm, RGBA8SRGB
        srgb = cs.srgb?
        total.times do |i|
          idx = i * 4
          r = raw[idx].to_f32 / 255.0_f32
          g = raw[idx + 1].to_f32 / 255.0_f32
          b = raw[idx + 2].to_f32 / 255.0_f32
          a = raw[idx + 3].to_f32 / 255.0_f32
          pixels[idx] = srgb ? ColorSpace.srgb_to_linear(r) : r
          pixels[idx + 1] = srgb ? ColorSpace.srgb_to_linear(g) : g
          pixels[idx + 2] = srgb ? ColorSpace.srgb_to_linear(b) : b
          pixels[idx + 3] = a
        end
      when RGBA16F
        total.times do |i|
          src = i * 8
          dst = i * 4
          4.times do |ch|
            h = IO::ByteFormat::LittleEndian.decode(UInt16, raw[src + ch * 2, 2])
            pixels[dst + ch] = Codec::Float16.decode(h)
          end
        end
      when RGBA32F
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
