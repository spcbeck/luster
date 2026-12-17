module Luster
  # Configurable limits for image decoding to guard against excessive pixel counts
  # and memory footprints without rejecting legitimate high-ratio sparse/flat PNGs.
  struct DecodeLimits
    DEFAULT_MAX_DECODED_MB    = 256
    DEFAULT_MAX_DECODED_BYTES = DEFAULT_MAX_DECODED_MB.to_i64 * 1024_i64 * 1024_i64
    DEFAULT_MAX_PIXELS        = 67_108_864_i64 # 8192 x 8192

    getter max_pixels : Int64
    getter max_decoded_bytes : Int64

    def initialize(
      @max_pixels : Int64 = DEFAULT_MAX_PIXELS,
      @max_decoded_bytes : Int64 = DEFAULT_MAX_DECODED_BYTES,
    )
      if @max_pixels <= 0_i64
        raise ValidationError.new("max_pixels must be positive (got #{@max_pixels})")
      end
      if @max_decoded_bytes <= 0_i64
        raise ValidationError.new("max_decoded_mb / max_decoded_bytes must be positive (got #{@max_decoded_bytes})")
      end
    end

    def max_decoded_mb : Float64
      @max_decoded_bytes.to_f64 / (1024.0 * 1024.0)
    end

    def self.from_mb(
      max_pixels : Int64? = nil,
      max_decoded_mb : Int32? = nil,
      base : DecodeLimits = Codec.decode_limits,
    ) : DecodeLimits
      if px = max_pixels
        raise ValidationError.new("max-pixels must be positive (got #{px})") if px <= 0_i64
      end
      if mb = max_decoded_mb
        raise ValidationError.new("max-decoded-mb must be positive (got #{mb})") if mb <= 0
      end
      new(
        max_pixels: max_pixels || base.max_pixels,
        max_decoded_bytes: max_decoded_mb ? max_decoded_mb.to_i64 * 1024_i64 * 1024_i64 : base.max_decoded_bytes
      )
    end

    def check_dimensions!(
      width : Int32,
      height : Int32,
      bytes_per_pixel : Int32,
      format_label : String = "image",
      extra_bytes : Int64 = 0_i64,
    ) : Nil
      pixels = width.to_i64 * height.to_i64
      decoded_bytes = pixels * bytes_per_pixel.to_i64 + extra_bytes
      check_decoded!(width, height, decoded_bytes, format_label)
    end

    def check_decoded!(
      width : Int32,
      height : Int32,
      decoded_bytes : Int64,
      format_label : String = "image",
    ) : Nil
      pixels = width.to_i64 * height.to_i64
      if pixels > @max_pixels
        raise FormatError.new(
          "#{format_label} dimensions #{width}x#{height} (#{pixels} pixels) exceed max-pixels limit of #{@max_pixels} (adjust with --max-pixels)"
        )
      end

      if decoded_bytes > @max_decoded_bytes
        decoded_mb = (decoded_bytes.to_f64 / (1024.0 * 1024.0)).round(2)
        limit_mb = max_decoded_mb.round(2)
        raise FormatError.new(
          "#{format_label} decoded size #{decoded_mb} MB (#{width}x#{height}) exceeds max-decoded-mb limit of #{limit_mb} MB (adjust with --max-decoded-mb)"
        )
      end
    end

    def to_crimage_guard_config : CrImage::DecompressionGuard::Config
      CrImage::DecompressionGuard::Config.new(
        max_expansion_ratio: Int64::MAX,
        max_decompressed_size: @max_decoded_bytes,
        min_compressed_size_for_check: Int64::MAX
      )
    end
  end
end
