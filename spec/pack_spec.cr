require "./spec_helper"

describe Luster::Transforms::Pack do
  it "packs ORM channels accurately with glossiness auto-inversion and defaults" do
    ao = Luster::Image.solid(4, 4, 0.8_f32, 0.8_f32, 0.8_f32, 1.0_f32, Luster::ColorSpace::Linear)
    gloss = Luster::Image.solid(4, 4, 0.7_f32, 0.7_f32, 0.7_f32, 1.0_f32, Luster::ColorSpace::Linear)
    metal = Luster::Image.solid(4, 4, 0.2_f32, 0.2_f32, 0.2_f32, 1.0_f32, Luster::ColorSpace::Linear)

    orm = Luster::Transforms::Pack.orm(ao: ao, glossiness: gloss, metallic: metal)
    orm.color_space.should eq(Luster::ColorSpace::Linear)
    r, g, b, a = orm.pixel(0, 0)
    r.should be_close(0.8_f32, 1e-4_f32)
    g.should be_close(0.3_f32, 1e-4_f32)
    b.should be_close(0.2_f32, 1e-4_f32)
    a.should be_close(1.0_f32, 1e-4_f32)

    # Defaults: AO = 1.0, Roughness = 1.0, Metallic = 0.0
    defaults_orm = Luster::Transforms::Pack.orm
    dr, dg, db, da = defaults_orm.pixel(0, 0)
    dr.should eq(1.0_f32)
    dg.should eq(1.0_f32)
    db.should eq(0.0_f32)
    da.should eq(1.0_f32)
  end

  it "swizzles specific RGB/luma channels and handles constant fills" do
    src = Luster::Image.solid(4, 4, 0.2_f32, 0.6_f32, 0.9_f32, 0.4_f32, Luster::ColorSpace::Linear)
    packed = Luster::Transforms::Pack.call(
      r: Luster::Transforms::Pack::ChannelSource.from_image(src, Luster::Transforms::Pack::ChannelSelector::B),
      g: Luster::Transforms::Pack::ChannelSource.constant(0.5_f32),
      b: Luster::Transforms::Pack::ChannelSource.from_image(src, Luster::Transforms::Pack::ChannelSelector::R, invert: true),
      a: Luster::Transforms::Pack::ChannelSource.from_image(src, Luster::Transforms::Pack::ChannelSelector::A)
    )
    r, g, b, a = packed.pixel(2, 2)
    r.should be_close(0.9_f32, 1e-4_f32)
    g.should be_close(0.5_f32, 1e-4_f32)
    b.should be_close(0.8_f32, 1e-4_f32)
    a.should be_close(0.4_f32, 1e-4_f32)
  end

  it "warns and resamples on dimension mismatch, and raises in strict mode" do
    ao = Luster::Image.solid(8, 8, 0.5_f32, 0.5_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::Linear)
    rough = Luster::Image.solid(4, 4, 0.25_f32, 0.25_f32, 0.25_f32, 1.0_f32, Luster::ColorSpace::Linear)

    warnings = [] of String
    orm = Luster::Transforms::Pack.orm(ao: ao, roughness: rough, strict: false, warnings: warnings)
    orm.width.should eq(8)
    orm.height.should eq(8)
    warnings.should_not be_empty

    expect_raises(Luster::DimensionMismatchError) do
      Luster::Transforms::Pack.orm(ao: ao, roughness: rough, strict: true)
    end
  end

  it "allows max_size downscaling under strict: true when input dimensions match" do
    ao = Luster::Image.solid(16, 16, 0.8_f32, 0.8_f32, 0.8_f32, 1.0_f32, Luster::ColorSpace::Linear)
    rough = Luster::Image.solid(16, 16, 0.4_f32, 0.4_f32, 0.4_f32, 1.0_f32, Luster::ColorSpace::Linear)
    metal = Luster::Image.solid(16, 16, 0.1_f32, 0.1_f32, 0.1_f32, 1.0_f32, Luster::ColorSpace::Linear)

    orm = Luster::Transforms::Pack.orm(ao: ao, roughness: rough, metallic: metal, max_size: 8, strict: true)
    orm.width.should eq(8)
    orm.height.should eq(8)
  end

  it "streams file-based ORM and swizzle packs matching in-memory Pack.orm/call" do
    SpecFixtures.with_temp_dir do |dir|
      ao = Luster::Image.new(12, 10, Luster::ColorSpace::Linear)
      gloss = Luster::Image.new(12, 10, Luster::ColorSpace::Linear)
      metal = Luster::Image.new(6, 5, Luster::ColorSpace::Linear)

      10.times do |y|
        12.times do |x|
          v = (x + y * 2).to_f32 / 30.0_f32
          ao.set_pixel(x, y, v, v, v, 1.0_f32)
          g = 0.2_f32 + 0.6_f32 * (x.to_f32 / 11.0_f32)
          gloss.set_pixel(x, y, g, g, g, 1.0_f32)
        end
      end
      5.times do |y|
        6.times do |x|
          m = x.even? ? 0.85_f32 : 0.15_f32
          metal.set_pixel(x, y, m, m, m, 1.0_f32)
        end
      end

      ao_path = File.join(dir, "ao.png")
      gloss_path = File.join(dir, "gloss.png")
      metal_path = File.join(dir, "metal.png")
      Luster.write(ao_path, ao)
      Luster.write(gloss_path, gloss)
      Luster.write(metal_path, metal)

      expected = Luster::Transforms::Pack.orm(ao: ao, glossiness: gloss, metallic: metal)
      streamed = Luster::Transforms::Pack.orm_files(
        ao_path: ao_path,
        glossiness_path: gloss_path,
        metallic_path: metal_path
      )

      streamed.width.should eq(expected.width)
      streamed.height.should eq(expected.height)
      10.times do |y|
        12.times do |x|
          sr, sg, sb, sa = streamed.pixel(x, y)
          er, eg, eb, ea = expected.pixel(x, y)
          sr.should be_close(er, 0.005_f32)
          sg.should be_close(eg, 0.005_f32)
          sb.should be_close(eb, 0.005_f32)
          sa.should be_close(ea, 0.005_f32)
        end
      end

      expect_raises(Luster::DimensionMismatchError) do
        Luster::Transforms::Pack.orm_files(ao_path: ao_path, metallic_path: metal_path, strict: true)
      end

      # Shared file referenced across multiple channels
      multi = Luster::Image.new(4, 4, Luster::ColorSpace::Linear)
      4.times do |y|
        4.times do |x|
          multi.set_pixel(x, y, 0.2_f32, 0.5_f32, 0.8_f32, 0.6_f32)
        end
      end
      multi_path = File.join(dir, "multi.png")
      Luster.write(multi_path, multi)

      swizzled = Luster::Transforms::Pack.pack_files(
        r: Luster::Transforms::Pack::FileChannelSpec.from_file(multi_path, Luster::Transforms::Pack::ChannelSelector::B),
        g: Luster::Transforms::Pack::FileChannelSpec.constant(0.3_f32),
        b: Luster::Transforms::Pack::FileChannelSpec.from_file(multi_path, Luster::Transforms::Pack::ChannelSelector::R, invert: true),
        a: Luster::Transforms::Pack::FileChannelSpec.from_file(multi_path, Luster::Transforms::Pack::ChannelSelector::A)
      )
      r, g, b, a = swizzled.pixel(1, 2)
      r.should be_close(0.8_f32, 0.005_f32)
      g.should be_close(0.3_f32, 0.005_f32)
      b.should be_close(0.8_f32, 0.005_f32)
      a.should be_close(0.6_f32, 0.005_f32)
    end
  end
end
