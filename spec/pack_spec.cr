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
end
