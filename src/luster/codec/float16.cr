module Luster
  module Codec
    # Pure-Crystal IEEE 754 binary16 (half-float) encoder and decoder.
    module Float16
      def self.encode(value : Float32) : UInt16
        bits = value.unsafe_as(UInt32)
        sign = ((bits >> 16) & 0x8000_u32).to_u16
        exp = ((bits >> 23) & 0xFF_u32).to_i32
        mant = bits & 0x7FFFFF_u32

        # NaN or Infinity
        if exp == 255
          return (sign | 0x7C00_u16).to_u16 if mant == 0
          return (sign | 0x7E00_u16 | (mant >> 13).to_u16).to_u16
        end

        # Unbias float32 exponent (127) and rebias for float16 (15)
        unbiased = exp - 127
        h_exp = unbiased + 15

        if h_exp >= 31
          # Overflow -> Inf
          return (sign | 0x7C00_u16).to_u16
        end

        if h_exp <= 0
          # Subnormal or underflow to zero
          if h_exp < -10
            return sign
          end
          # Implicit leading 1 for normal float32
          mant_with_lead = mant | 0x800000_u32
          shift = 14 - h_exp
          half_mant = mant_with_lead >> shift
          # Round to nearest-even
          round_bit = (mant_with_lead >> (shift - 1)) & 1_u32
          sticky = mant_with_lead & ((1_u32 << (shift - 1)) - 1_u32)
          if round_bit != 0 && (sticky != 0 || (half_mant & 1_u32) != 0)
            half_mant += 1_u32
          end
          return (sign | half_mant.to_u16).to_u16
        end

        # Normal float16
        half_mant = mant >> 13
        round_bit = (mant >> 12) & 1_u32
        sticky = mant & 0xFFF_u32
        if round_bit != 0 && (sticky != 0 || (half_mant & 1_u32) != 0)
          half_mant += 1_u32
          if (half_mant & 0x400_u32) != 0
            half_mant = 0_u32
            h_exp += 1
            return (sign | 0x7C00_u16).to_u16 if h_exp >= 31
          end
        end

        (sign | (h_exp.to_u16 << 10) | half_mant.to_u16).to_u16
      end

      def self.decode(bits : UInt16) : Float32
        sign = (bits.to_u32 & 0x8000_u32) << 16
        exp = (bits.to_u32 >> 10) & 0x1F_u32
        mant = bits.to_u32 & 0x3FF_u32

        f_bits = if exp == 0
                   if mant == 0
                     sign
                   else
                     # Subnormal -> normalize
                     e = -1
                     m = mant
                     while (m & 0x400_u32) == 0
                       m <<= 1
                       e -= 1
                     end
                     m &= 0x3FF_u32
                     f_exp = (127 - 15 + 1 + e).to_u32
                     sign | (f_exp << 23) | (m << 13)
                   end
                 elsif exp == 31
                   sign | 0x7F800000_u32 | (mant << 13)
                 else
                   f_exp = (exp + (127 - 15)).to_u32
                   sign | (f_exp << 23) | (mant << 13)
                 end

        f_bits.unsafe_as(Float32)
      end
    end
  end
end
