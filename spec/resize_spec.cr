require "./spec_helper"

describe Luster::Transforms::Resize do
  it "downsamples a black/white checkerboard in linear light (~0.5 linear, ~188 sRGB)" do
    checker = SpecFixtures.checkerboard(64, 64, cell_size: 1, color_space: Luster::ColorSpace::SRGB)

    [
      Luster::Transforms::Resize::Filter::Box,
      Luster::Transforms::Resize::Filter::Bilinear,
      Luster::Transforms::Resize::Filter::Bicubic,
      Luster::Transforms::Resize::Filter::Lanczos,
    ].each do |filter|
      down = Luster::Transforms::Resize.call(checker, width: 4, height: 4, filter: filter)
      r, g, b, a = down.pixel(1, 1)
      r.should be_close(0.5_f32, 0.05_f32)
      g.should be_close(0.5_f32, 0.05_f32)
      b.should be_close(0.5_f32, 0.05_f32)
      a.should be_close(1.0_f32, 1e-4_f32)

      encoded = Luster.encode(down, format: Luster::Format::PNG)
      cr_img = CrImage::PNG.read(IO::Memory.new(encoded))
      cr_r, _, _, _ = cr_img.at(1, 1).rgba
      (cr_r >> 8).to_i32.should be_close(188, 6)
    end
  end

  it "preserves aspect ratio for max_size and never upscales smaller images" do
    wide = Luster::Image.solid(200, 100, 0.5_f32, 0.5_f32, 0.5_f32, 1.0_f32)
    scaled = Luster::Transforms::Resize.call(wide, max_size: 100)
    scaled.width.should eq(100)
    scaled.height.should eq(50)

    unchanged = Luster::Transforms::Resize.call(wide, max_size: 512)
    unchanged.width.should eq(200)
    unchanged.height.should eq(100)
  end

  it "forces linear color space and unit-length vectors in normal_map mode" do
    nrm = Luster::Image.new(8, 8, Luster::ColorSpace::SRGB)
    8.times do |y|
      8.times do |x|
        nrm.set_pixel(x, y, x < 4 ? 0.8_f32 : 0.2_f32, 0.5_f32, 0.8_f32, 1.0_f32)
      end
    end

    resized = Luster::Transforms::Resize.call(nrm, width: 4, height: 4, normal_map: true)
    resized.color_space.should eq(Luster::ColorSpace::Linear)
    4.times do |y|
      4.times do |x|
        r, g, b, _ = resized.pixel(x, y)
        nx = r * 2.0_f32 - 1.0_f32
        ny = g * 2.0_f32 - 1.0_f32
        nz = b * 2.0_f32 - 1.0_f32
        len = Math.sqrt(nx * nx + ny * ny + nz * nz)
        len.should be_close(1.0_f32, 1e-4_f32)
      end
    end
  end
end
