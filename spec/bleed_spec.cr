require "./spec_helper"

describe Luster::Transforms::Bleed do
  it "dilates RGB into transparent neighbors while keeping alpha=0 and opaque pixels unchanged" do
    cutout = SpecFixtures.alpha_cutout(8, 8, r: 0.9_f32, g: 0.3_f32, b: 0.1_f32)
    # Opaque block spans x: [2, 5], y: [2, 5]
    bled = Luster::Transforms::Bleed.call(cutout, radius: 1)

    # Adjacent transparent pixel (1, 2) should adopt RGB while keeping a == 0
    r, g, b, a = bled.pixel(1, 2)
    r.should be_close(0.9_f32, 1e-4_f32)
    g.should be_close(0.3_f32, 1e-4_f32)
    b.should be_close(0.1_f32, 1e-4_f32)
    a.should eq(0.0_f32)

    # Far transparent pixel (0, 0) is distance 2 away, untouched at radius=1
    r0, g0, b0, a0 = bled.pixel(0, 0)
    r0.should eq(0.0_f32)
    g0.should eq(0.0_f32)
    b0.should eq(0.0_f32)
    a0.should eq(0.0_f32)

    # Opaque pixel unchanged
    ro, go, bo, ao = bled.pixel(3, 3)
    ro.should be_close(0.9_f32, 1e-4_f32)
    go.should be_close(0.3_f32, 1e-4_f32)
    bo.should be_close(0.1_f32, 1e-4_f32)
    ao.should eq(1.0_f32)
  end
end
