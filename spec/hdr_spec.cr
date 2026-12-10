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

  it "sanitizes NaN and Infinity pixels in HDR.encode instead of crashing and preserves >1.0 HDR values on CLI resize" do
    img = Luster::Image.new(4, 2, Luster::ColorSpace::HDR)
    img.set_pixel(0, 0, Float32::NAN, 1.0_f32, 0.5_f32, 1.0_f32)
    img.set_pixel(1, 0, Float32::INFINITY, 2.0_f32, 0.25_f32, 1.0_f32)
    bytes = Luster.encode(img, format: Luster::Format::HDR)
    decoded = Luster.decode(bytes)
    decoded.width.should eq(4)
    decoded.pixel(0, 0).each(&.finite?.should(be_true))

    SpecFixtures.with_temp_dir do |dir|
      hdr_in = File.join(dir, "sky_emissive.hdr")
      hdr_out = File.join(dir, "sky_resized.hdr")
      bright = Luster::Image.solid(8, 8, 8.0_f32, 2.0_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::HDR)
      Luster.write(hdr_in, bright)

      Luster::CLI.run(["resize", hdr_in, "-o", hdr_out, "--max-size", "4"]).should eq(0)
      resized = Luster.read(hdr_out)
      resized.width.should eq(4)
      resized.pixel(0, 0)[0].should be > 5.0_f32
    end
  end
end
