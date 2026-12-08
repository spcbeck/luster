module Luster
  # Color space metadata describing how pixel data was decoded and should be encoded.
  #
  # Internally, `Luster::Image` always stores linear-light RGBA `Float32` values.
  enum ColorSpace
    Linear
    SRGB
    HDR

    # Parses a color space string (`"linear"`, `"srgb"`, `"hdr"`).
    def self.parse(str : String) : ColorSpace
      case str.strip.downcase
      when "linear", "lin"
        Linear
      when "srgb"
        SRGB
      when "hdr"
        HDR
      else
        raise ValidationError.new("Unsupported color space '#{str}' (expected linear, srgb, or hdr)")
      end
    end

    # Converts a single sRGB-encoded component `[0, 1]` to linear light using
    # the exact IEC 61966-2-1 transfer function.
    def self.srgb_to_linear(c : Float32) : Float32
      v = c.to_f64
      return 0.0_f32 if v <= 0.0
      if v <= 0.04045
        (v / 12.92).to_f32
      else
        (((v + 0.055) / 1.055) ** 2.4).to_f32
      end
    end

    # Converts a single linear-light component `[0, 1]` to sRGB encoding using
    # the exact IEC 61966-2-1 transfer function.
    def self.linear_to_srgb(c : Float32) : Float32
      v = c.to_f64
      return 0.0_f32 if v <= 0.0
      return 1.0_f32 if v >= 1.0
      if v <= 0.0031308
        (v * 12.92).to_f32
      else
        (1.055 * (v ** (1.0 / 2.4)) - 0.055).to_f32
      end
    end

    # Computes Rec. 709 relative luminance from linear RGB components.
    def self.luma(r : Float32, g : Float32, b : Float32) : Float32
      0.2126_f32 * r + 0.7152_f32 * g + 0.0722_f32 * b
    end
  end
end
