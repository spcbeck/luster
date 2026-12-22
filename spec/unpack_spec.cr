require "./spec_helper"

describe Luster::Transforms::Unpack do
  it "round-trips pack and unpack for ORM channels and supports inversion" do
    ao = Luster::Image.solid(4, 4, 0.2_f32, 0.2_f32, 0.2_f32, 1.0_f32, Luster::ColorSpace::Linear)
    rough = Luster::Image.solid(4, 4, 0.6_f32, 0.6_f32, 0.6_f32, 1.0_f32, Luster::ColorSpace::Linear)
    metal = Luster::Image.solid(4, 4, 0.85_f32, 0.85_f32, 0.85_f32, 1.0_f32, Luster::ColorSpace::Linear)

    packed = Luster::Transforms::Pack.orm(ao: ao, roughness: rough, metallic: metal)
    out_ao, out_rough, out_metal = Luster::Transforms::Unpack.orm(packed)

    {out_ao, out_rough, out_metal}.each do |img|
      img.color_space.should eq(Luster::ColorSpace::Linear)
      img.width.should eq(4)
      img.height.should eq(4)
    end

    out_ao.pixel(1, 2)[0].should be_close(0.2_f32, 1e-5_f32)
    out_rough.pixel(1, 2)[0].should be_close(0.6_f32, 1e-5_f32)
    out_metal.pixel(1, 2)[0].should be_close(0.85_f32, 1e-5_f32)
    out_metal.pixel(1, 2)[3].should eq(1.0_f32)

    gloss = Luster::Transforms::Unpack.channel(packed, Luster::Transforms::Pack::ChannelSelector::G, invert: true)
    r, g, b, a = gloss.pixel(0, 0)
    r.should be_close(0.4_f32, 1e-5_f32)
    g.should be_close(0.4_f32, 1e-5_f32)
    b.should be_close(0.4_f32, 1e-5_f32)
    a.should be_close(1.0_f32, 1e-5_f32)
  end

  it "extracts ORM with stem stripping and explicit channel overrides via CLI" do
    SpecFixtures.with_temp_dir do |dir|
      orm = Luster::Image.solid(4, 4, 0.25_f32, 0.7_f32, 0.9_f32, 0.5_f32, Luster::ColorSpace::Linear)
      in_path = File.join(dir, "hull_orm.png")
      Luster.write(in_path, orm, format: Luster::Format::PNG)

      out_dir = File.join(dir, "split")
      stdout_io = IO::Memory.new
      stderr_io = IO::Memory.new
      code = Luster::CLI.run(["unpack", in_path, "--orm", "-o", out_dir], stdout_io, stderr_io)
      code.should eq(0), stderr_io.to_s

      ao_path = File.join(out_dir, "hull_ao.png")
      rough_path = File.join(out_dir, "hull_roughness.png")
      metal_path = File.join(out_dir, "hull_metallic.png")
      File.file?(ao_path).should be_true
      File.file?(rough_path).should be_true
      File.file?(metal_path).should be_true

      Luster.read(ao_path, color_space: Luster::ColorSpace::Linear).pixel(0, 0)[0].should be_close(0.25_f32, 0.01_f32)
      Luster.read(rough_path, color_space: Luster::ColorSpace::Linear).pixel(0, 0)[0].should be_close(0.7_f32, 0.01_f32)
      Luster.read(metal_path, color_space: Luster::ColorSpace::Linear).pixel(0, 0)[0].should be_close(0.9_f32, 0.01_f32)

      # Explicit channel extraction + inversion (roughness -> glossiness)
      gloss_path = File.join(dir, "hull_gloss.png")
      alpha_path = File.join(dir, "hull_alpha.png")
      code = Luster::CLI.run(["unpack", in_path, "--g", gloss_path, "--invert-g", "--a", alpha_path], stdout_io, stderr_io)
      code.should eq(0), stderr_io.to_s
      Luster.read(gloss_path, color_space: Luster::ColorSpace::Linear).pixel(0, 0)[0].should be_close(0.3_f32, 0.01_f32)
      Luster.read(alpha_path, color_space: Luster::ColorSpace::Linear).pixel(0, 0)[0].should be_close(0.5_f32, 0.01_f32)
    end
  end
end
