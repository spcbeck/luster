require "./spec_helper"

describe Luster::Transforms::Normal do
  it "makes flip_y an exact involution" do
    nrm = SpecFixtures.normal_field(4, 4, 0.2_f32, 0.6_f32, 0.7_f32)
    flipped_once = Luster::Transforms::Normal.flip_y(nrm)
    flipped_twice = Luster::Transforms::Normal.flip_y(flipped_once)

    _, g0, _, _ = nrm.pixel(1, 1)
    _, g1, _, _ = flipped_once.pixel(1, 1)
    _, g2, _, _ = flipped_twice.pixel(1, 1)

    g1.should be_close(1.0_f32 - g0, 1e-6_f32)
    g2.should be_close(g0, 1e-6_f32)
  end

  it "renormalizes arbitrary vectors to unit length" do
    unnorm = SpecFixtures.normal_field(4, 4, 2.0_f32, -1.0_f32, 2.0_f32, normalize: false)
    fixed = Luster::Transforms::Normal.renormalize(unnorm)

    4.times do |y|
      4.times do |x|
        r, g, b, _ = fixed.pixel(x, y)
        nx = r * 2.0_f32 - 1.0_f32
        ny = g * 2.0_f32 - 1.0_f32
        nz = b * 2.0_f32 - 1.0_f32
        Math.sqrt(nx * nx + ny * ny + nz * nz).should be_close(1.0_f32, 1e-5_f32)
      end
    end
  end

  it "generates OpenGL Y+ normal maps from height ramps with Sobel and Scharr" do
    ramp_x = SpecFixtures.height_ramp(8, 8, vertical: false)
    ramp_y = SpecFixtures.height_ramp(8, 8, vertical: true)

    [
      Luster::Transforms::Normal::HeightFilter::Sobel,
      Luster::Transforms::Normal::HeightFilter::Scharr,
    ].each do |filter|
      nx_map = Luster::Transforms::Normal.from_height(ramp_x, strength: 4.0_f32, filter: filter)
      r, g, b, _ = nx_map.pixel(4, 4)
      # Height increases to the right => OpenGL normal points left (nx < 0 => r < 0.5)
      r.should be < 0.5_f32
      g.should be_close(0.5_f32, 1e-4_f32)
      b.should be > 0.5_f32

      ny_map = Luster::Transforms::Normal.from_height(ramp_y, strength: 4.0_f32, filter: filter)
      rx, gy, _, _ = ny_map.pixel(4, 4)
      # Height increases downward => OpenGL Y+ normal tilts up (+Y in screen-upwards => gy > 0.5)
      rx.should be_close(0.5_f32, 1e-4_f32)
      gy.should be > 0.5_f32
    end
  end

  it "wraps seamlessly across boundaries when wrap: true" do
    height = SpecFixtures.periodic_height(16)
    nrm = Luster::Transforms::Normal.from_height(height, strength: 2.0_f32, filter: Luster::Transforms::Normal::HeightFilter::Scharr, wrap: true)
    # Leftmost column (x=0) should smoothly mirror gradient from x=15, producing non-zero continuous slope
    r0, g0, b0, _ = nrm.pixel(0, 8)
    r_prev, g_prev, b_prev, _ = nrm.pixel(15, 8)
    r0.should be < 0.5_f32 # cos(0)=1 -> positive dx at x=0 -> nx < 0
    r_prev.should be < 0.5_f32
    (g0 - g_prev).abs.should be < 0.05_f32
    (b0 - b_prev).abs.should be < 0.05_f32
  end

  it "blends detail normals with RNM and preserves identity for flat normals" do
    base = SpecFixtures.normal_field(4, 4, 0.3_f32, -0.2_f32, 0.9_f32)
    flat = SpecFixtures.normal_field(4, 4, 0.0_f32, 0.0_f32, 1.0_f32)

    # Flat detail leaves base unchanged
    blended1 = Luster::Transforms::Normal.blend_detail(base, flat)
    3.times do |ch|
      (blended1.pixel(1, 1)[ch] - base.pixel(1, 1)[ch]).abs.should be < 1e-5_f32
    end

    # Flat base adopts detail
    blended2 = Luster::Transforms::Normal.blend_detail(flat, base)
    3.times do |ch|
      (blended2.pixel(1, 1)[ch] - base.pixel(1, 1)[ch]).abs.should be < 1e-5_f32
    end
  end

  it "supports in-place flip_y! and renormalize! mutations" do
    nrm = SpecFixtures.normal_field(2, 2, 2.0_f32, 2.0_f32, 1.0_f32, normalize: false)
    ret = Luster::Transforms::Normal.renormalize!(nrm)
    ret.should be(nrm)
    r, g, b, _ = nrm.pixel(0, 0)
    nx = r * 2.0_f32 - 1.0_f32
    ny = g * 2.0_f32 - 1.0_f32
    nz = b * 2.0_f32 - 1.0_f32
    Math.sqrt(nx * nx + ny * ny + nz * nz).should be_close(1.0_f32, 1e-5_f32)

    orig_g = g
    Luster::Transforms::Normal.flip_y!(nrm)
    nrm.pixel(0, 0)[1].should be_close(1.0_f32 - orig_g, 1e-6_f32)
  end
end
