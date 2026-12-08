require "./spec_helper"

describe Luster::Codec::Float16 do
  it "round-trips normal, subnormal, zero, and boundary values accurately" do
    [0.0_f32, 0.5_f32, 1.0_f32, -1.0_f32, 12.5_f32, 100.0_f32, 65504.0_f32, 0.0001_f32].each do |val|
      encoded = Luster::Codec::Float16.encode(val)
      decoded = Luster::Codec::Float16.decode(encoded)
      tol = Math.max(1e-4_f32, val.abs * 1e-3_f32)
      (decoded - val).abs.should be <= tol
    end
  end
end

describe Luster::Codec::HDR do
  it "round-trips RLE and uncompressed .hdr preserving HDR values > 1.0" do
    img = Luster::Image.new(16, 4, Luster::ColorSpace::HDR)
    4.times do |y|
      16.times do |x|
        if x < 8
          img.set_pixel(x, y, 10.0_f32, 2.5_f32, 0.5_f32, 1.0_f32)
        else
          img.set_pixel(x, y, 42.5_f32, 18.0_f32, 6.25_f32, 1.0_f32)
        end
      end
    end

    # RLE round-trip
    rle_bytes = Luster.encode(img, format: Luster::Format::HDR)
    info = Luster.inspect(rle_bytes)
    info.format.should eq(Luster::Format::HDR)
    info.width.should eq(16)
    info.height.should eq(4)
    info.bit_depth.should eq(32)

    decoded = Luster.decode(rle_bytes)
    decoded.color_space.should eq(Luster::ColorSpace::HDR)

    r0, g0, b0, a0 = decoded.pixel(0, 0)
    (r0 - 10.0_f32).abs.should be < 0.2_f32
    (g0 - 2.5_f32).abs.should be < 0.08_f32
    (b0 - 0.5_f32).abs.should be < 0.05_f32
    a0.should eq(1.0_f32)

    r1, g1, b1, _ = decoded.pixel(12, 2)
    (r1 - 42.5_f32).abs.should be < 0.85_f32
    (g1 - 18.0_f32).abs.should be < 0.4_f32
    (b1 - 6.25_f32).abs.should be < 0.2_f32

    # Uncompressed RGBE round-trip
    raw_io = IO::Memory.new
    Luster::Codec::HDR.encode(img, raw_io, rle: false)
    raw_decoded = Luster::Codec::HDR.decode(raw_io.to_slice)
    (raw_decoded.pixel(12, 2)[0] - 42.5_f32).abs.should be < 0.85_f32
  end
end
