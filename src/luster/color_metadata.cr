require "json"

module Luster
  # PNG Third Edition / ITU-T H.273 Coding-Independent Code Points (`cICP` chunk).
  struct Cicp
    include JSON::Serializable

    getter colour_primaries : UInt8
    getter transfer_function : UInt8
    getter matrix_coefficients : UInt8
    getter? video_full_range : Bool

    SRGB          = new(1_u8, 13_u8, 0_u8, true)
    LINEAR_SRGB   = new(1_u8, 8_u8, 0_u8, true)
    DISPLAY_P3    = new(12_u8, 13_u8, 0_u8, true)
    BT2020_PQ     = new(9_u8, 16_u8, 0_u8, true)
    BT2020_HLG    = new(9_u8, 18_u8, 0_u8, true)
    BT2020_LINEAR = new(9_u8, 8_u8, 0_u8, true)

    def initialize(
      @colour_primaries : UInt8,
      @transfer_function : UInt8,
      @matrix_coefficients : UInt8 = 0_u8,
      @video_full_range : Bool = true,
    )
    end

    def self.parse(str : String) : Cicp
      norm = str.strip.downcase
      case norm
      when "srgb"
        SRGB
      when "linear", "linear_srgb", "lin"
        LINEAR_SRGB
      when "display_p3", "p3"
        DISPLAY_P3
      when "bt2020_pq", "hdr10", "pq"
        BT2020_PQ
      when "bt2020_hlg", "hlg"
        BT2020_HLG
      when "bt2020_linear"
        BT2020_LINEAR
      else
        parts = norm.split(',').map(&.strip)
        unless parts.size == 4
          raise ValidationError.new("Unsupported cICP value '#{str}' (expected srgb, linear_srgb, display_p3, bt2020_pq, bt2020_hlg, bt2020_linear, or P,T,M,R)")
        end
        p = parts[0].to_u8? || raise ValidationError.new("Invalid cICP primaries '#{parts[0]}'")
        t = parts[1].to_u8? || raise ValidationError.new("Invalid cICP transfer '#{parts[1]}'")
        m = parts[2].to_u8? || raise ValidationError.new("Invalid cICP matrix coefficients '#{parts[2]}'")
        r_flag = case parts[3]
                 when "1", "true"  then true
                 when "0", "false" then false
                 else
                   raise ValidationError.new("Invalid cICP full range flag '#{parts[3]}' (expected 0 or 1)")
                 end
        new(p, t, m, r_flag)
      end
    end

    def hdr? : Bool
      @transfer_function == 16_u8 || @transfer_function == 18_u8
    end

    def wide_gamut? : Bool
      @colour_primaries == 9_u8 || @colour_primaries == 12_u8
    end

    def label : String
      if @matrix_coefficients == 0_u8 && @video_full_range
        case {@colour_primaries, @transfer_function}
        when {9_u8, 16_u8}  then return "BT.2020/PQ"
        when {9_u8, 18_u8}  then return "BT.2020/HLG"
        when {9_u8, 8_u8}   then return "BT.2020/Linear"
        when {12_u8, 13_u8} then return "Display P3/sRGB"
        when {1_u8, 13_u8}  then return "BT.709/sRGB"
        when {1_u8, 8_u8}   then return "BT.709/Linear"
        end
      end
      "cICP(#{@colour_primaries},#{@transfer_function},#{@matrix_coefficients},#{@video_full_range ? 1 : 0})"
    end

    def to_bytes : Bytes
      Bytes[@colour_primaries, @transfer_function, @matrix_coefficients, @video_full_range ? 1_u8 : 0_u8]
    end

    def self.from_bytes(bytes : Bytes) : Cicp
      raise FormatError.new("Invalid PNG cICP chunk size #{bytes.size} (expected 4 bytes)") unless bytes.size == 4
      new(bytes[0], bytes[1], bytes[2], bytes[3] != 0_u8)
    end
  end

  # PNG Third Edition Mastering Display Color Volume (`mDCV` chunk, SMPTE ST 2086).
  struct Mdcv
    include JSON::Serializable

    getter red_x : Float64
    getter red_y : Float64
    getter green_x : Float64
    getter green_y : Float64
    getter blue_x : Float64
    getter blue_y : Float64
    getter white_x : Float64
    getter white_y : Float64
    getter max_luminance : Float64
    getter min_luminance : Float64

    def initialize(
      @red_x : Float64,
      @red_y : Float64,
      @green_x : Float64,
      @green_y : Float64,
      @blue_x : Float64,
      @blue_y : Float64,
      @white_x : Float64,
      @white_y : Float64,
      @max_luminance : Float64,
      @min_luminance : Float64,
    )
    end

    def self.bt2020_1000 : Mdcv
      new(
        red_x: 0.708, red_y: 0.292,
        green_x: 0.170, green_y: 0.797,
        blue_x: 0.131, blue_y: 0.046,
        white_x: 0.3127, white_y: 0.3290,
        max_luminance: 1000.0,
        min_luminance: 0.0001
      )
    end

    def self.display_p3_1000 : Mdcv
      new(
        red_x: 0.680, red_y: 0.320,
        green_x: 0.265, green_y: 0.690,
        blue_x: 0.150, blue_y: 0.060,
        white_x: 0.3127, white_y: 0.3290,
        max_luminance: 1000.0,
        min_luminance: 0.0001
      )
    end

    def to_bytes : Bytes
      buf = Bytes.new(24)
      coords = [
        @red_x, @red_y,
        @green_x, @green_y,
        @blue_x, @blue_y,
        @white_x, @white_y,
      ]
      coords.each_with_index do |val, idx|
        encoded = (val.clamp(0.0, 1.0) * 50000.0).round.to_u16
        IO::ByteFormat::BigEndian.encode(encoded, buf[idx * 2, 2])
      end
      max_u32 = (Math.max(0.0, @max_luminance) * 10000.0).round.to_u32
      min_u32 = (Math.max(0.0, @min_luminance) * 10000.0).round.to_u32
      IO::ByteFormat::BigEndian.encode(max_u32, buf[16, 4])
      IO::ByteFormat::BigEndian.encode(min_u32, buf[20, 4])
      buf
    end

    def self.from_bytes(bytes : Bytes) : Mdcv
      raise FormatError.new("Invalid PNG mDCV chunk size #{bytes.size} (expected 24 bytes)") unless bytes.size == 24
      coords = StaticArray(Float64, 8).new(0.0)
      8.times do |idx|
        raw = IO::ByteFormat::BigEndian.decode(UInt16, bytes[idx * 2, 2])
        coords[idx] = raw.to_f64 * 0.00002
      end
      max_lum = IO::ByteFormat::BigEndian.decode(UInt32, bytes[16, 4]).to_f64 * 0.0001
      min_lum = IO::ByteFormat::BigEndian.decode(UInt32, bytes[20, 4]).to_f64 * 0.0001
      new(
        red_x: coords[0], red_y: coords[1],
        green_x: coords[2], green_y: coords[3],
        blue_x: coords[4], blue_y: coords[5],
        white_x: coords[6], white_y: coords[7],
        max_luminance: max_lum,
        min_luminance: min_lum
      )
    end
  end

  # PNG Third Edition Content Light Level Information (`cLLI` chunk).
  struct Clli
    include JSON::Serializable

    getter max_cll : Float64
    getter max_fall : Float64

    def initialize(@max_cll : Float64, @max_fall : Float64)
    end

    def self.from_image(image : Image, sdr_white_nits : Float64 = 100.0) : Clli
      total = image.width * image.height
      return new(0.0, 0.0) if total <= 0

      pix = image.pixels
      peak = 0.0_f32
      sum = 0.0
      i = 0
      while i < total
        base = i * 4
        r = pix[base]
        g = pix[base + 1]
        b = pix[base + 2]
        r = 0.0_f32 unless r > 0.0_f32
        g = 0.0_f32 unless g > 0.0_f32
        b = 0.0_f32 unless b > 0.0_f32
        m = Math.max(r, Math.max(g, b))
        peak = m if m > peak
        sum += m.to_f64
        i += 1
      end

      new(
        max_cll: peak.to_f64 * sdr_white_nits,
        max_fall: (sum / total.to_f64) * sdr_white_nits
      )
    end

    def to_bytes : Bytes
      buf = Bytes.new(8)
      max_u32 = (Math.max(0.0, @max_cll) * 10000.0).round.to_u32
      avg_u32 = (Math.max(0.0, @max_fall) * 10000.0).round.to_u32
      IO::ByteFormat::BigEndian.encode(max_u32, buf[0, 4])
      IO::ByteFormat::BigEndian.encode(avg_u32, buf[4, 4])
      buf
    end

    def self.from_bytes(bytes : Bytes) : Clli
      raise FormatError.new("Invalid PNG cLLI chunk size #{bytes.size} (expected 8 bytes)") unless bytes.size == 8
      max_cll = IO::ByteFormat::BigEndian.decode(UInt32, bytes[0, 4]).to_f64 * 0.0001
      max_fall = IO::ByteFormat::BigEndian.decode(UInt32, bytes[4, 4]).to_f64 * 0.0001
      new(max_cll: max_cll, max_fall: max_fall)
    end
  end

  # Bundle of PNG Third Edition color metadata chunks to emit before IDAT.
  struct PngColorMetadata
    include JSON::Serializable

    @[JSON::Field(emit_null: false)]
    getter cicp : Cicp? = nil
    @[JSON::Field(emit_null: false)]
    getter mdcv : Mdcv? = nil
    @[JSON::Field(emit_null: false)]
    getter clli : Clli? = nil

    def initialize(@cicp : Cicp? = nil, @mdcv : Mdcv? = nil, @clli : Clli? = nil)
    end

    def empty? : Bool
      @cicp.nil? && @mdcv.nil? && @clli.nil?
    end
  end
end
