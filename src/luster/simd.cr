module Luster
  # Portable SIMD kernels using Crystal `@[TargetFeature]` dispatch:
  # - `x86_64`: runtime CPUID + XGETBV detection for `+avx2,+fma` with scalar fallback
  # - `aarch64`: mandatory ARMv8-A `+neon`
  module SIMD
    {% if flag?(:x86_64) %}
      AVX2_FMA = detect_avx2_fma

      private def self.detect_avx2_fma : Bool
        max_leaf = 0_u32
        ebx = 0_u32
        ecx = 0_u32
        edx = 0_u32
        asm("cpuid" : "={eax}"(max_leaf), "={ebx}"(ebx), "={ecx}"(ecx), "={edx}"(edx) : "{eax}"(0_u32), "{ecx}"(0_u32))
        return false if max_leaf < 7_u32

        eax = 0_u32
        asm("cpuid" : "={eax}"(eax), "={ebx}"(ebx), "={ecx}"(ecx), "={edx}"(edx) : "{eax}"(1_u32), "{ecx}"(0_u32))
        # ECX bits: 12 = FMA, 27 = OSXSAVE, 28 = AVX
        return false unless (ecx & 0x1800_1000_u32) == 0x1800_1000_u32

        xcr0_lo = 0_u32
        xcr0_hi = 0_u32
        asm("xgetbv" : "={eax}"(xcr0_lo), "={edx}"(xcr0_hi) : "{ecx}"(0_u32))
        # XCR0 bits 1 (XMM) and 2 (YMM) must be enabled by OS
        return false unless (xcr0_lo & 0x6_u32) == 0x6_u32

        asm("cpuid" : "={eax}"(eax), "={ebx}"(ebx), "={ecx}"(ecx), "={edx}"(edx) : "{eax}"(7_u32), "{ecx}"(0_u32))
        # EBX bit 5 = AVX2
        (ebx & (1_u32 << 5)) != 0_u32
      end

      @[TargetFeature("+avx2,+fma")]
      private def self.accumulate_weighted_row_avx2(acc : Pointer(Float64), src : Pointer(Float32), len : Int32, weight : Float64) : Nil
        k = 0
        while k < len
          acc[k] += src[k].to_f64 * weight
          k += 1
        end
      end

      @[TargetFeature("+avx2,+fma")]
      private def self.flip_y_range_avx2(pix : Pointer(Float32), start_px : Int32, stop_px : Int32) : Nil
        i = start_px
        while i < stop_px
          idx = i * 4 + 1
          pix[idx] = 1.0_f32 - pix[idx]
          i += 1
        end
      end

      @[TargetFeature("+avx2,+fma")]
      private def self.rgb_to_luma_range_avx2(src : Pointer(Float32), dst : Pointer(Float32), start_px : Int32, stop_px : Int32) : Nil
        i = start_px
        while i < stop_px
          idx = i * 4
          dst[i] = 0.2126_f32 * src[idx] + 0.7152_f32 * src[idx + 1] + 0.0722_f32 * src[idx + 2]
          i += 1
        end
      end
    {% elsif flag?(:aarch64) %}
      @[TargetFeature("+neon")]
      private def self.accumulate_weighted_row_neon(acc : Pointer(Float64), src : Pointer(Float32), len : Int32, weight : Float64) : Nil
        k = 0
        while k < len
          acc[k] += src[k].to_f64 * weight
          k += 1
        end
      end

      @[TargetFeature("+neon")]
      private def self.flip_y_range_neon(pix : Pointer(Float32), start_px : Int32, stop_px : Int32) : Nil
        i = start_px
        while i < stop_px
          idx = i * 4 + 1
          pix[idx] = 1.0_f32 - pix[idx]
          i += 1
        end
      end

      @[TargetFeature("+neon")]
      private def self.rgb_to_luma_range_neon(src : Pointer(Float32), dst : Pointer(Float32), start_px : Int32, stop_px : Int32) : Nil
        i = start_px
        while i < stop_px
          idx = i * 4
          dst[i] = 0.2126_f32 * src[idx] + 0.7152_f32 * src[idx + 1] + 0.0722_f32 * src[idx + 2]
          i += 1
        end
      end
    {% end %}

    def self.backend : String
      {% if flag?(:x86_64) %}
        AVX2_FMA ? "avx2+fma" : "scalar"
      {% elsif flag?(:aarch64) %}
        "neon"
      {% else %}
        "scalar"
      {% end %}
    end

    def self.accumulate_weighted_row(acc : Pointer(Float64), src : Pointer(Float32), len : Int32, weight : Float64) : Nil
      {% if flag?(:x86_64) %}
        if AVX2_FMA
          accumulate_weighted_row_avx2(acc, src, len, weight)
          return
        end
      {% elsif flag?(:aarch64) %}
        accumulate_weighted_row_neon(acc, src, len, weight)
        return
      {% end %}
      k = 0
      while k < len
        acc[k] += src[k].to_f64 * weight
        k += 1
      end
    end

    def self.flip_y_range(pix : Pointer(Float32), start_px : Int32, stop_px : Int32) : Nil
      {% if flag?(:x86_64) %}
        if AVX2_FMA
          flip_y_range_avx2(pix, start_px, stop_px)
          return
        end
      {% elsif flag?(:aarch64) %}
        flip_y_range_neon(pix, start_px, stop_px)
        return
      {% end %}
      i = start_px
      while i < stop_px
        idx = i * 4 + 1
        pix[idx] = 1.0_f32 - pix[idx]
        i += 1
      end
    end

    def self.rgb_to_luma_range(src : Pointer(Float32), dst : Pointer(Float32), start_px : Int32, stop_px : Int32) : Nil
      {% if flag?(:x86_64) %}
        if AVX2_FMA
          rgb_to_luma_range_avx2(src, dst, start_px, stop_px)
          return
        end
      {% elsif flag?(:aarch64) %}
        rgb_to_luma_range_neon(src, dst, start_px, stop_px)
        return
      {% end %}
      i = start_px
      while i < stop_px
        idx = i * 4
        dst[i] = 0.2126_f32 * src[idx] + 0.7152_f32 * src[idx + 1] + 0.0722_f32 * src[idx + 2]
        i += 1
      end
    end
  end
end
