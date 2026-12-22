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

  it "filters cubemap mip chains across face seams and preserves uniform colors and HDR highlights" do
    # Uniform HDR cubemap must stay uniform and preserve values > 1.0
    hdr_faces = Array(Luster::Image).new(6) do
      Luster::Image.solid(8, 8, 2.5_f32, 1.25_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::HDR)
    end
    hdr_mips = Luster::Transforms::Mips.generate_cubemap(Luster::Cubemap.new(hdr_faces))
    hdr_mips.size.should eq(4)
    hdr_mips[2].each do |face|
      r, g, b, _ = face.pixel(0, 0)
      r.should be_close(2.5_f32, 1e-3_f32)
      g.should be_close(1.25_f32, 1e-3_f32)
      b.should be_close(0.5_f32, 1e-3_f32)
    end

    # Contrasting adjacent faces (+X = white, others = black) must blend across the +X/+Z edge
    # when seam_aware is true, reducing the border discontinuity vs seam_aware: false.
    faces = Array(Luster::Image).new(6) do |idx|
      v = idx == 0 ? 1.0_f32 : 0.0_f32
      Luster::Image.solid(8, 8, v, v, v, 1.0_f32, Luster::ColorSpace::Linear)
    end
    cmap = Luster::Cubemap.new(faces)

    independent = Luster::Transforms::Mips.generate_cubemap(cmap, filter: Luster::Transforms::Resize::Filter::Bilinear, seam_aware: false)
    seamless = Luster::Transforms::Mips.generate_cubemap(cmap, filter: Luster::Transforms::Resize::Filter::Bilinear, seam_aware: true)

    # Edge between +X (face 0, left column x=0) and +Z (face 4, right column x=width-1) at mip 1 (4x4)
    ind_diff = (independent[1][0].pixel(0, 1)[0] - independent[1][4].pixel(3, 1)[0]).abs
    sea_diff = (seamless[1][0].pixel(0, 1)[0] - seamless[1][4].pixel(3, 1)[0]).abs
    ind_diff.should be_close(1.0_f32, 1e-4_f32)
    sea_diff.should be < ind_diff
    # +X left edge pulls in black from +Z, and +Z right edge pulls in white from +X
    seamless[1][0].pixel(0, 1)[0].should be < 1.0_f32
    seamless[1][4].pixel(3, 1)[0].should be > 0.0_f32
  end
end
