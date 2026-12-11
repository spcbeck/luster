require "./spec_helper"

private def directional_equirect(width : Int32, height : Int32) : Luster::Image
  img = Luster::Image.new(width, height, Luster::ColorSpace::HDR)
  height.times do |y|
    v = (y.to_f64 + 0.5) / height.to_f64
    width.times do |x|
      u = (x.to_f64 + 0.5) / width.to_f64
      dx, dy, dz = Luster::Transforms::Sky.equirect_uv_to_dir(u, v)
      # Encode smooth 3D unit direction into positive radiance [0.2, 2.2]
      r = (dx * 0.5 + 1.2).to_f32
      g = (dy * 0.5 + 1.2).to_f32
      b = (dz * 0.5 + 1.2).to_f32
      img.set_pixel(x, y, r, g, b, 1.0_f32)
    end
  end
  img
end

describe Luster::Transforms::Sky do
  it "round-trips equirectangular <-> cubemap accurately across all directions" do
    equi = directional_equirect(128, 64)
    cmap = Luster::Transforms::Sky.equirect_to_cubemap(equi, face_size: 32)
    cmap.face_size.should eq(32)
    cmap.color_space.should eq(Luster::ColorSpace::HDR)

    # +X face center should map to dx=+1 -> r ~ 1.7, g ~ 1.2, b ~ 1.2
    px_c = cmap[0].pixel(16, 16)
    px_c[0].should be_close(1.7_f32, 0.05_f32)
    px_c[1].should be_close(1.2_f32, 0.05_f32)
    px_c[2].should be_close(1.2_f32, 0.05_f32)

    # +Y face center should map to dy=+1 -> r ~ 1.2, g ~ 1.7, b ~ 1.2
    py_c = cmap[2].pixel(16, 16)
    py_c[0].should be_close(1.2_f32, 0.05_f32)
    py_c[1].should be_close(1.7_f32, 0.05_f32)
    py_c[2].should be_close(1.2_f32, 0.05_f32)

    # Round-trip back to equirectangular (2:1)
    rebuilt = Luster::Transforms::Sky.cubemap_to_equirect(cmap, width: 128, height: 64)
    rebuilt.width.should eq(128)
    rebuilt.height.should eq(64)

    [16, 48, 80, 112].each do |x|
      [16, 32, 48].each do |y|
        p0 = equi.pixel(x, y)
        p1 = rebuilt.pixel(x, y)
        (p1[0] - p0[0]).abs.should be < 0.06_f32
        (p1[1] - p0[1]).abs.should be < 0.06_f32
        (p1[2] - p0[2]).abs.should be < 0.06_f32
      end
    end
  end

  it "round-trips cubemap <-> horizontal cross, vertical cross, and strip exactly" do
    faces = Array(Luster::Image).new(6) do |i|
      Luster::Image.solid(8, 8, (i + 1) * 0.1_f32, 0.2_f32, 0.8_f32 - i * 0.1_f32, 1.0_f32, Luster::ColorSpace::Linear)
    end
    cmap = Luster::Cubemap.new(faces)

    [
      {Luster::Transforms::Sky::CrossLayout::Horizontal, 32, 24},
      {Luster::Transforms::Sky::CrossLayout::Vertical, 24, 32},
      {Luster::Transforms::Sky::CrossLayout::Strip, 48, 8},
    ].each do |layout, expected_w, expected_h|
      cross = Luster::Transforms::Sky.cubemap_to_cross(cmap, layout: layout)
      cross.width.should eq(expected_w)
      cross.height.should eq(expected_h)

      extracted = Luster::Transforms::Sky.cross_to_cubemap(cross, layout: Luster::Transforms::Sky::CrossLayout::Auto)
      6.times do |face_idx|
        extracted[face_idx].pixel(3, 3)[0].should be_close(cmap[face_idx].pixel(3, 3)[0], 1e-6_f32)
        extracted[face_idx].pixel(3, 3)[2].should be_close(cmap[face_idx].pixel(3, 3)[2], 1e-6_f32)
      end
    end
  end

  it "adjusts exposure in EV stops and tonemaps bright HDR values into [0, 1] SRGB" do
    hdr = Luster::Image.solid(4, 4, 10.0_f32, 4.0_f32, 1.0_f32, 1.0_f32, Luster::ColorSpace::HDR)

    brighter = Luster::Transforms::Sky.adjust_exposure(hdr, 1.0_f32)
    brighter.pixel(0, 0)[0].should be_close(20.0_f32, 1e-4_f32)
    brighter.color_space.should eq(Luster::ColorSpace::HDR)

    dimmer = Luster::Transforms::Sky.adjust_exposure(hdr, -1.0_f32)
    dimmer.pixel(0, 0)[0].should be_close(5.0_f32, 1e-4_f32)

    [Luster::Transforms::Sky::ToneMap::ACES, Luster::Transforms::Sky::ToneMap::Reinhard].each do |mode|
      mapped = Luster::Transforms::Sky.tonemap(hdr, mode)
      mapped.color_space.should eq(Luster::ColorSpace::SRGB)
      r, g, b, _ = mapped.pixel(0, 0)
      r.should be <= 1.0_f32
      r.should be > g
      g.should be > b
      b.should be > 0.0_f32
    end
  end

  it "updates Cubemap color_space across all faces and samples wrapped coordinates" do
    faces = Array(Luster::Image).new(6) do
      Luster::Image.solid(4, 4, 0.2_f32, 0.4_f32, 0.6_f32, 1.0_f32, Luster::ColorSpace::Linear)
    end
    cmap = Luster::Cubemap.new(faces)
    cmap.color_space = Luster::ColorSpace::HDR
    cmap.faces.each(&.color_space.should(eq(Luster::ColorSpace::HDR)))

    img = Luster::Image.new(2, 2, Luster::ColorSpace::Linear)
    img.set_pixel(0, 0, 0.1_f32, 0.2_f32, 0.3_f32, 1.0_f32)
    img.set_pixel(1, 1, 0.9_f32, 0.8_f32, 0.7_f32, 1.0_f32)
    img.sample_wrapped(2, 2).should eq(img.pixel(0, 0))
    img.sample_wrapped(-1, -1).should eq(img.pixel(1, 1))
  end

  it "rotates -Z face by 180 degrees in standard 3x4 vertical cross layout" do
    faces = Array(Luster::Image).new(6) do
      Luster::Image.solid(2, 2, 0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32, Luster::ColorSpace::Linear)
    end
    # Distinguish corner (0,0) vs (1,1) on -Z (face 5)
    faces[5].set_pixel(0, 0, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32)
    faces[5].set_pixel(1, 1, 0.0_f32, 1.0_f32, 0.0_f32, 1.0_f32)
    cmap = Luster::Cubemap.new(faces)

    vcross = Luster::Transforms::Sky.cubemap_to_cross(cmap, layout: Luster::Transforms::Sky::CrossLayout::Vertical)
    # -Z sits at grid (1, 3) => origin (2, 6) in 2x2 tiles, rotated 180 deg so (0,0) lands at bottom-right (3, 7)
    vcross.pixel(3, 7)[0].should be_close(1.0_f32, 1e-6_f32)
    vcross.pixel(2, 6)[1].should be_close(1.0_f32, 1e-6_f32)

    roundtrip = Luster::Transforms::Sky.cross_to_cubemap(vcross, layout: Luster::Transforms::Sky::CrossLayout::Vertical)
    roundtrip[5].pixel(0, 0)[0].should be_close(1.0_f32, 1e-6_f32)
    roundtrip[5].pixel(1, 1)[1].should be_close(1.0_f32, 1e-6_f32)
  end

  it "supports in-place adjust_exposure! and tonemap!" do
    hdr = Luster::Image.solid(2, 2, 4.0_f32, 2.0_f32, 1.0_f32, 1.0_f32, Luster::ColorSpace::HDR)
    Luster::Transforms::Sky.adjust_exposure!(hdr, 1.0_f32)
    hdr.pixel(0, 0)[0].should be_close(8.0_f32, 1e-4_f32)
    Luster::Transforms::Sky.tonemap!(hdr, Luster::Transforms::Sky::ToneMap::Reinhard)
    hdr.color_space.should eq(Luster::ColorSpace::SRGB)
    hdr.pixel(0, 0)[0].should be_close(8.0_f32 / 9.0_f32, 1e-4_f32)
  end

  it "converts and mipmaps 64x64 cubemap faces accurately across parallel workers" do
    equi = directional_equirect(256, 128)
    cmap = Luster::Transforms::Sky.equirect_to_cubemap(equi, face_size: 64)
    cmap.face_size.should eq(64)

    mips = Luster::Transforms::Mips.generate_cubemap(cmap)
    mips.size.should eq(7)
    mips[0].size.should eq(6)
    mips[0][0].pixel(32, 32)[0].should be_close(1.7_f32, 0.05_f32)
    mips[0][2].pixel(32, 32)[1].should be_close(1.7_f32, 0.05_f32)
    mips[6][5].width.should eq(1)
  end
end
