require "./spec_helper"

describe Luster::Transforms::Geometry do
  it "crops exact regions and validates bounds" do
    img = Luster::Image.new(4, 3, Luster::ColorSpace::SRGB)
    3.times do |y|
      4.times do |x|
        img.set_pixel(x, y, x / 4.0_f32, y / 3.0_f32, 0.5_f32, 1.0_f32)
      end
    end

    cropped = Luster::Transforms::Geometry.crop(img, 1, 1, 2, 2)
    cropped.width.should eq(2)
    cropped.height.should eq(2)
    cropped.color_space.should eq(Luster::ColorSpace::SRGB)
    cropped.pixel(0, 0).should eq(img.pixel(1, 1))
    cropped.pixel(1, 1).should eq(img.pixel(2, 2))

    expect_raises(Luster::ValidationError) { Luster::Transforms::Geometry.crop(img, 3, 0, 2, 1) }
    expect_raises(Luster::ValidationError) { Luster::Transforms::Geometry.crop(img, 0, 0, 0, 1) }
  end

  it "flips and rotates pixels orthogonally" do
    img = Luster::Image.new(2, 3, Luster::ColorSpace::Linear)
    # Row-major unique markers
    img.set_pixel(0, 0, 0.1_f32, 0.0_f32, 0.0_f32, 1.0_f32)
    img.set_pixel(1, 0, 0.2_f32, 0.0_f32, 0.0_f32, 1.0_f32)
    img.set_pixel(0, 2, 0.5_f32, 0.0_f32, 0.0_f32, 1.0_f32)
    img.set_pixel(1, 2, 0.6_f32, 0.0_f32, 0.0_f32, 1.0_f32)

    fh = Luster::Transforms::Geometry.flip(img, horizontal: true)
    fh.pixel(0, 0)[0].should be_close(0.2_f32, 1e-6_f32)
    fh.pixel(1, 2)[0].should be_close(0.5_f32, 1e-6_f32)

    fv = Luster::Transforms::Geometry.flip(img, vertical: true)
    fv.pixel(0, 0)[0].should be_close(0.5_f32, 1e-6_f32)
    fv.pixel(1, 2)[0].should be_close(0.2_f32, 1e-6_f32)

    r90 = Luster::Transforms::Geometry.rotate(img, 90)
    r90.width.should eq(3)
    r90.height.should eq(2)
    # (0,0) -> (2,0), (0,2) -> (0,0)
    r90.pixel(2, 0)[0].should be_close(0.1_f32, 1e-6_f32)
    r90.pixel(0, 0)[0].should be_close(0.5_f32, 1e-6_f32)

    r180 = Luster::Transforms::Geometry.rotate(img, 180)
    r180.pixel(1, 2)[0].should be_close(0.1_f32, 1e-6_f32)
    r180.pixel(0, 0)[0].should be_close(0.6_f32, 1e-6_f32)

    r270 = Luster::Transforms::Geometry.rotate(img, -90)
    r270.width.should eq(3)
    r270.height.should eq(2)
    r270.pixel(0, 1)[0].should be_close(0.1_f32, 1e-6_f32)
    r270.pixel(2, 0)[0].should be_close(0.6_f32, 1e-6_f32)

    expect_raises(Luster::ValidationError) { Luster::Transforms::Geometry.rotate(img, 45) }
  end

  it "transforms GL and DX tangent-space normal vectors consistently on flip and rotate" do
    # Normal vector (nx=0.6, ny=0.2, nz=0.7746) packed into [0,1]
    nx = 0.6_f32
    ny = 0.2_f32
    nz = 0.7746_f32
    nrm = Luster::Image.solid(2, 2, nx * 0.5_f32 + 0.5_f32, ny * 0.5_f32 + 0.5_f32, nz, 1.0_f32, Luster::ColorSpace::SRGB)

    fh = Luster::Transforms::Geometry.flip(nrm, horizontal: true, normal_map: true)
    fh.color_space.should eq(Luster::ColorSpace::Linear)
    (fh.pixel(0, 0)[0] * 2.0_f32 - 1.0_f32).should be_close(-nx, 1e-5_f32)
    (fh.pixel(0, 0)[1] * 2.0_f32 - 1.0_f32).should be_close(ny, 1e-5_f32)

    fv = Luster::Transforms::Geometry.flip(nrm, vertical: true, normal_map: true)
    (fv.pixel(0, 0)[0] * 2.0_f32 - 1.0_f32).should be_close(nx, 1e-5_f32)
    (fv.pixel(0, 0)[1] * 2.0_f32 - 1.0_f32).should be_close(-ny, 1e-5_f32)

    # GL 90 CW: (nx, ny) -> (ny, -nx)
    gl90 = Luster::Transforms::Geometry.rotate(nrm, 90, normal_map: true, convention: Luster::PBR::NormalConvention::GL)
    (gl90.pixel(0, 0)[0] * 2.0_f32 - 1.0_f32).should be_close(ny, 1e-5_f32)
    (gl90.pixel(0, 0)[1] * 2.0_f32 - 1.0_f32).should be_close(-nx, 1e-5_f32)

    # DX 90 CW: (nx, ny) -> (-ny, nx)
    dx90 = Luster::Transforms::Geometry.rotate(nrm, 90, normal_map: true, convention: Luster::PBR::NormalConvention::DX)
    (dx90.pixel(0, 0)[0] * 2.0_f32 - 1.0_f32).should be_close(-ny, 1e-5_f32)
    (dx90.pixel(0, 0)[1] * 2.0_f32 - 1.0_f32).should be_close(nx, 1e-5_f32)

    # 4 x 90 CW is identity
    cur = nrm
    4.times do
      cur = Luster::Transforms::Geometry.rotate(cur, 90, normal_map: true, convention: Luster::PBR::NormalConvention::GL)
    end
    (cur.pixel(0, 0)[0] * 2.0_f32 - 1.0_f32).should be_close(nx, 1e-5_f32)
    (cur.pixel(0, 0)[1] * 2.0_f32 - 1.0_f32).should be_close(ny, 1e-5_f32)
  end

  it "pads images with transparent, edge, color, center anchor, and pad_pot" do
    img = Luster::Image.new(3, 2, Luster::ColorSpace::Linear)
    img.set_pixel(0, 0, 0.2_f32, 0.3_f32, 0.4_f32, 1.0_f32)
    img.set_pixel(2, 1, 0.8_f32, 0.7_f32, 0.6_f32, 1.0_f32)

    edge = Luster::Transforms::Geometry.pad(img, 5, 4, mode: Luster::Transforms::Geometry::PadMode::Edge, anchor: Luster::Transforms::Geometry::Anchor::Center)
    edge.width.should eq(5)
    edge.height.should eq(4)
    # Center offset is (1, 1), so (0,0) clamps to src(0,0) and (4,3) clamps to src(2,1)
    edge.pixel(0, 0).should eq(img.pixel(0, 0))
    edge.pixel(4, 3).should eq(img.pixel(2, 1))

    pot = Luster::Transforms::Geometry.pad_pot(img, mode: Luster::Transforms::Geometry::PadMode::Transparent)
    pot.width.should eq(4)
    pot.height.should eq(2)
    pot.pixel(3, 0)[3].should eq(0.0_f32)
    pot.pixel(0, 0).should eq(img.pixel(0, 0))

    expect_raises(Luster::ValidationError) { Luster::Transforms::Geometry.pad(img, 2, 2) }
  end

  it "runs chained crop -> flip -> rotate -> pad-pot via luster transform CLI" do
    SpecFixtures.with_temp_dir do |dir|
      nrm = Luster::Image.solid(6, 5, 0.8_f32, 0.6_f32, 0.8_f32, 1.0_f32, Luster::ColorSpace::Linear)
      in_path = File.join(dir, "in_normal.png")
      Luster.write(in_path, nrm, format: Luster::Format::PNG)

      out_path = File.join(dir, "out_normal.png")
      stdout_io = IO::Memory.new
      stderr_io = IO::Memory.new
      code = Luster::CLI.run(
        ["transform", in_path, "--crop", "0,0,5,4", "--flip", "h", "--rotate", "90", "--pad-pot", "--pad-mode", "edge", "--normal", "-o", out_path],
        stdout_io,
        stderr_io
      )
      code.should eq(0), stderr_io.to_s
      out_img = Luster.read(out_path, color_space: Luster::ColorSpace::Linear)
      out_img.width.should eq(4)
      out_img.height.should eq(8)
      # Start (nx=0.6, ny=0.2) -> flip h (-0.6, 0.2) -> GL rot 90 CW (0.2, 0.6)
      (out_img.pixel(0, 0)[0] * 2.0_f32 - 1.0_f32).should be_close(0.2_f32, 0.02_f32)
      (out_img.pixel(0, 0)[1] * 2.0_f32 - 1.0_f32).should be_close(0.6_f32, 0.02_f32)
    end
  end
end
