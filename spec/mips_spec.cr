require "./spec_helper"

describe Luster::Transforms::Mips do
  it "computes exact mip chain dimensions for POT and non-POT textures" do
    pot = Luster::Image.solid(64, 64, 0.5_f32, 0.5_f32, 0.5_f32)
    pot_mips = Luster::Transforms::Mips.generate(pot)
    pot_mips.map { |mip| {mip.width, mip.height} }.should eq([
      {64, 64}, {32, 32}, {16, 16}, {8, 8}, {4, 4}, {2, 2}, {1, 1},
    ])

    npot = Luster::Image.solid(24, 12, 0.5_f32, 0.5_f32, 0.5_f32)
    npot_mips = Luster::Transforms::Mips.generate(npot)
    npot_mips.map { |mip| {mip.width, mip.height} }.should eq([
      {24, 12}, {12, 6}, {6, 3}, {3, 1}, {1, 1},
    ])
  end

  it "preserves linear-space energy across all mip levels on a black/white checkerboard" do
    checker = SpecFixtures.checkerboard(32, 32, cell_size: 1, color_space: Luster::ColorSpace::SRGB)
    mips = Luster::Transforms::Mips.generate(checker, filter: Luster::Transforms::Resize::Filter::Box)

    mips[1..].each do |lvl|
      r, g, b, _ = lvl.pixel(0, 0)
      r.should be_close(0.5_f32, 1e-4_f32)
      g.should be_close(0.5_f32, 1e-4_f32)
      b.should be_close(0.5_f32, 1e-4_f32)
    end
  end

  it "renormalizes normal vectors at every mip level in normal_map mode" do
    nrm = Luster::Image.new(16, 16, Luster::ColorSpace::Linear)
    16.times do |y|
      16.times do |x|
        nrm.set_pixel(x, y, x < 8 ? 0.85_f32 : 0.15_f32, 0.6_f32, 0.8_f32, 1.0_f32)
      end
    end

    mips = Luster::Transforms::Mips.generate(nrm, normal_map: true)
    mips.each do |lvl|
      lvl.color_space.should eq(Luster::ColorSpace::Linear)
      lvl.height.times do |y|
        lvl.width.times do |x|
          r, g, b, _ = lvl.pixel(x, y)
          nx = r * 2.0_f32 - 1.0_f32
          ny = g * 2.0_f32 - 1.0_f32
          nz = b * 2.0_f32 - 1.0_f32
          Math.sqrt(nx * nx + ny * ny + nz * nz).should be_close(1.0_f32, 1e-4_f32)
        end
      end
    end
  end

  it "builds a horizontal mip strip with expected dimensions" do
    img = Luster::Image.solid(16, 16, 0.5_f32, 0.5_f32, 0.5_f32)
    mips = Luster::Transforms::Mips.generate(img)
    strip = Luster::Transforms::Mips.to_strip(mips)
    strip.width.should eq(16 + 8 + 4 + 2 + 1)
    strip.height.should eq(16)
  end
end
