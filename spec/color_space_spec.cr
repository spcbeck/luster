require "./spec_helper"

describe Luster::ColorSpace do
  it "round-trips sRGB <-> Linear within 1e-5 across [0, 1]" do
    0.upto(255) do |i|
      srgb = i.to_f32 / 255.0_f32
      lin = Luster::ColorSpace.srgb_to_linear(srgb)
      back = Luster::ColorSpace.linear_to_srgb(lin)
      (back - srgb).abs.should be < 1e-5_f32
    end
  end

  it "preserves boundary values 0.0 and 1.0" do
    Luster::ColorSpace.srgb_to_linear(0.0_f32).should eq(0.0_f32)
    Luster::ColorSpace.srgb_to_linear(1.0_f32).should eq(1.0_f32)
    Luster::ColorSpace.linear_to_srgb(0.0_f32).should eq(0.0_f32)
    Luster::ColorSpace.linear_to_srgb(1.0_f32).should eq(1.0_f32)
  end

  it "maps 0.5 linear to ~0.735 sRGB (~188/255)" do
    srgb = Luster::ColorSpace.linear_to_srgb(0.5_f32)
    (srgb * 255.0_f32).round.to_i32.should eq(188)
  end

  it "parses valid color space names and rejects unknown ones" do
    Luster::ColorSpace.parse("srgb").should eq(Luster::ColorSpace::SRGB)
    Luster::ColorSpace.parse("LINEAR").should eq(Luster::ColorSpace::Linear)
    Luster::ColorSpace.parse("hdr").should eq(Luster::ColorSpace::HDR)
    expect_raises(Luster::ValidationError) do
      Luster::ColorSpace.parse("cmyk")
    end
  end

  it "matches exact IEC 61966-2-1 math across all 256 8-bit LUT entries" do
    linear_lut = Luster::ColorSpace.u8_to_f32_lut(false)
    srgb_lut = Luster::ColorSpace.u8_to_f32_lut(true)

    0.upto(255) do |val|
      byte = val.to_u8
      expected_lin = val.to_f32 / 255.0_f32
      expected_srgb = Luster::ColorSpace.srgb_to_linear(expected_lin)

      Luster::ColorSpace.srgb_u8_to_linear(byte).should eq(expected_srgb)
      srgb_lut[val].should eq(expected_srgb)
      linear_lut[val].should eq(expected_lin)
      Luster::ColorSpace.linear_to_srgb_u8(expected_srgb).should eq(byte)
    end

    Luster::ColorSpace.linear_to_srgb_u8(-0.5_f32).should eq(0_u8)
    Luster::ColorSpace.linear_to_srgb_u8(1.5_f32).should eq(255_u8)
    Luster::ColorSpace.linear_to_srgb_u8(Float32::NAN).should eq(0_u8)
  end
end
