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

    # Converts a single 8-bit sRGB component `[0, 255]` to linear light via LUT.
    def self.srgb_u8_to_linear(byte : UInt8) : Float32
      ColorSpaceLUT::SRGB_U8.unsafe_fetch(byte.to_i32)
    end

    # Converts a single 16-bit sRGB component `[0, 65535]` to linear light via LUT.
    def self.srgb_u16_to_linear(val : UInt16) : Float32
      ColorSpaceLUT::SRGB_U16.unsafe_fetch(val.to_i32)
    end

    # Returns the 256-entry `UInt8 -> Float32` lookup table for sRGB or linear decoding.
    def self.u8_to_f32_lut(srgb : Bool) : Slice(Float32)
      srgb ? ColorSpaceLUT::SRGB_U8 : ColorSpaceLUT::LINEAR_U8
    end

    # Converts a single linear-light component `[0, 1]` directly to an 8-bit sRGB byte via LUT.
    def self.linear_to_srgb_u8(c : Float32) : UInt8
      return 0_u8 unless c > 0.0_f32
      return 255_u8 if c >= 1.0_f32
      ColorSpaceLUT::LINEAR_TO_SRGB_U8.unsafe_fetch((c * 65535.0_f32 + 0.5_f32).to_i32)
    end

    # Converts linear scene-referred light (`1.0 == sdr_white_nits`) to SMPTE ST 2084 PQ `[0, 1]`.
    def self.linear_to_pq(c : Float32, sdr_white_nits : Float64 = 100.0) : Float32
      y = (c.to_f64 * sdr_white_nits / 10000.0).clamp(0.0, 1.0)
      return 0.0_f32 if y <= 0.0
      m1 = 0.1593017578125
      m2 = 78.84375
      c1 = 0.8359375
      c2 = 18.8515625
      c3 = 18.6875
      ym1 = y ** m1
      (((c1 + c2 * ym1) / (1.0 + c3 * ym1)) ** m2).clamp(0.0, 1.0).to_f32
    end

    # Converts SMPTE ST 2084 PQ `[0, 1]` back to linear scene-referred light (`1.0 == sdr_white_nits`).
    def self.pq_to_linear(e : Float32, sdr_white_nits : Float64 = 100.0) : Float32
      v = e.to_f64.clamp(0.0, 1.0)
      return 0.0_f32 if v <= 0.0
      vm2 = v ** (1.0 / 78.84375)
      num = Math.max(vm2 - 0.8359375, 0.0)
      den = Math.max(18.8515625 - 18.6875 * vm2, 1e-12)
      y = (num / den) ** (1.0 / 0.1593017578125)
      (y * 10000.0 / sdr_white_nits).to_f32
    end

    # Converts normalized linear light `[0, 1]` to ARIB STD-B67 / Rec. 2100 HLG `[0, 1]`.
    def self.linear_to_hlg(c : Float32) : Float32
      e = c.to_f64.clamp(0.0, 1.0)
      if e <= 1.0 / 12.0
        Math.sqrt(3.0 * e).to_f32
      else
        (0.17883277 * Math.log(12.0 * e - 0.28466892) + 0.55991073).clamp(0.0, 1.0).to_f32
      end
    end

    # Converts HLG `[0, 1]` back to normalized linear light `[0, 1]`.
    def self.hlg_to_linear(e : Float32) : Float32
      v = e.to_f64.clamp(0.0, 1.0)
      if v <= 0.5
        ((v * v) / 3.0).to_f32
      else
        ((Math.exp((v - 0.55991073) / 0.17883277) + 0.28466892) / 12.0).to_f32
      end
    end
  end

  # Precomputed lookup tables for fast sRGB <-> linear channel conversion.
  module ColorSpaceLUT
    SRGB_U8           = Slice(Float32).new(256) { |i| ColorSpace.srgb_to_linear(i.to_f32 / 255.0_f32) }
    SRGB_U16          = Slice(Float32).new(65536) { |i| ColorSpace.srgb_to_linear(i.to_f32 / 65535.0_f32) }
    LINEAR_U8         = Slice(Float32).new(256) { |i| i.to_f32 / 255.0_f32 }
    LINEAR_TO_SRGB_U8 = Slice(UInt8).new(65536) do |i|
      (ColorSpace.linear_to_srgb(i.to_f32 / 65535.0_f32) * 255.0_f32).round.to_i32.clamp(0, 255).to_u8
    end
  end
end
