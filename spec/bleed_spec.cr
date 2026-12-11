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

  it "performs wave-synchronized multi-step BFS dilation, midpoint blending, and handles edge cases" do
    # Two-color gap: left pixel (0, 0) is red, center (1, 0) is transparent, right (2, 0) is blue
    gap = Luster::Image.new(3, 1, Luster::ColorSpace::Linear)
    gap.set_pixel(0, 0, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32)
    gap.set_pixel(1, 0, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32)
    gap.set_pixel(2, 0, 0.0_f32, 0.0_f32, 1.0_f32, 1.0_f32)

    bled_gap = Luster::Transforms::Bleed.call(gap, radius: 2)
    r, g, b, a = bled_gap.pixel(1, 0)
    r.should be_close(0.5_f32, 1e-5_f32)
    g.should be_close(0.0_f32, 1e-5_f32)
    b.should be_close(0.5_f32, 1e-5_f32)
    a.should eq(0.0_f32)

    # Distance-2 pixel (0, 0) on 8x8 cutout is untouched at radius=1, filled at radius=2
    cutout = SpecFixtures.alpha_cutout(8, 8, r: 0.2_f32, g: 0.8_f32, b: 0.4_f32)
    r1 = Luster::Transforms::Bleed.call(cutout, radius: 1)
    r1.pixel(0, 0)[1].should eq(0.0_f32)
    r2 = Luster::Transforms::Bleed.call(cutout, radius: 2)
    r2.pixel(0, 0)[1].should be_close(0.8_f32, 1e-4_f32)
    r2.pixel(0, 0)[3].should eq(0.0_f32)

    # radius=0 returns untouched clone
    r0 = Luster::Transforms::Bleed.call(cutout, radius: 0)
    r0.pixel(1, 2).should eq({0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32})

    # Fully opaque & fully transparent images are handled cleanly
    opaque = Luster::Image.solid(4, 4, 0.5_f32, 0.4_f32, 0.3_f32, 1.0_f32)
    Luster::Transforms::Bleed.call(opaque, radius: 8).pixel(2, 2).should eq({0.5_f32, 0.4_f32, 0.3_f32, 1.0_f32})
    Luster::Transforms::Bleed.call(opaque, radius: 8, copy_if_opaque: true).same?(opaque).should be_false
    Luster::Transforms::Bleed.call(opaque, radius: 8, copy_if_opaque: false).same?(opaque).should be_true

    empty = Luster::Image.solid(4, 4, 0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32)
    Luster::Transforms::Bleed.call(empty, radius: 8).pixel(2, 2).should eq({0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32})
  end
end
