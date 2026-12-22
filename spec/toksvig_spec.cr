require "./spec_helper"

describe "Toksvig roughness" do
  it "preserves base roughness on flat normals and increases monotonically on high-frequency normals" do
    flat = Luster::Image.solid(16, 16, 0.5_f32, 0.5_f32, 1.0_f32, 1.0_f32, Luster::ColorSpace::Linear)
    orm = Luster::Image.solid(16, 16, 0.8_f32, 0.3_f32, 0.6_f32, 1.0_f32, Luster::ColorSpace::Linear)

    flat_mips = Luster::Transforms::Mips.generate_toksvig(orm, flat, channel: Luster::Transforms::Pack::ChannelSelector::G, strength: 1.0_f32)
    flat_mips.each do |lvl|
      r, g, b, _ = lvl.pixel(0, 0)
      r.should be_close(0.8_f32, 1e-4_f32)
      g.should be_close(0.3_f32, 1e-4_f32)
      b.should be_close(0.6_f32, 1e-4_f32)
    end

    # Alternating opposite tangent slopes cancel out when averaged across mip levels.
    noisy = Luster::Image.new(16, 16, Luster::ColorSpace::Linear)
    16.times do |y|
      16.times do |x|
        nx = ((x + y) % 2 == 0) ? 0.8_f32 : -0.8_f32
        nz = Math.sqrt(1.0_f32 - nx * nx)
        noisy.set_pixel(x, y, nx * 0.5_f32 + 0.5_f32, 0.5_f32, nz * 0.5_f32 + 0.5_f32, 1.0_f32)
      end
    end

    weak = Luster::Transforms::Mips.generate_toksvig(orm, noisy, channel: Luster::Transforms::Pack::ChannelSelector::G, strength: 0.25_f32)
    strong = Luster::Transforms::Mips.generate_toksvig(orm, noisy, channel: Luster::Transforms::Pack::ChannelSelector::G, strength: 1.0_f32)

    # Level 0 is untouched at matching resolution.
    strong[0].pixel(0, 0)[1].should be_close(0.3_f32, 1e-4_f32)
    # Higher mips raise roughness G while leaving AO (R) and Metallic (B) intact.
    strong[1].pixel(0, 0)[1].should be > 0.3_f32
    strong[1].pixel(0, 0)[1].should be > weak[1].pixel(0, 0)[1]
    strong[1].pixel(0, 0)[0].should be_close(0.8_f32, 1e-4_f32)
    strong[1].pixel(0, 0)[2].should be_close(0.6_f32, 1e-4_f32)
  end

  it "supports luster mips --toksvig-normal and luster cook --toksvig with cache invalidation" do
    SpecFixtures.with_temp_dir do |dir|
      noisy = Luster::Image.new(32, 32, Luster::ColorSpace::Linear)
      32.times do |y|
        32.times do |x|
          nx = ((x + y) % 2 == 0) ? 0.8_f32 : -0.8_f32
          nz = Math.sqrt(1.0_f32 - nx * nx)
          noisy.set_pixel(x, y, nx * 0.5_f32 + 0.5_f32, 0.5_f32, nz * 0.5_f32 + 0.5_f32, 1.0_f32)
        end
      end
      orm = Luster::Image.solid(32, 32, 0.9_f32, 0.25_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::Linear)

      src_dir = File.join(dir, "src")
      Dir.mkdir_p(src_dir)
      orm_path = File.join(src_dir, "hull_orm.png")
      nrm_path = File.join(src_dir, "hull_normal.png")
      Luster.write(orm_path, orm)
      Luster.write(nrm_path, noisy)

      # Direct CLI mips --toksvig-normal
      tok_ktx = File.join(dir, "hull_tok.ktx2")
      stdout_io = IO::Memory.new
      stderr_io = IO::Memory.new
      Luster::CLI.run(["mips", orm_path, "--toksvig-normal", nrm_path, "--toksvig-strength", "1.0", "-o", tok_ktx], stdout_io, stderr_io).should eq(0), stderr_io.to_s
      c = Luster.read_container(tok_ktx)
      c.mip_chain[0].pixel(0, 0)[1].should be_close(0.25_f32, 0.01_f32)
      c.mip_chain[1].pixel(0, 0)[1].should be > c.mip_chain[0].pixel(0, 0)[1]

      # Cook with downscale (32 -> 16) PNG: base roughness increases only with --toksvig
      out_plain = File.join(dir, "out_plain")
      Luster::CLI.run(["cook", src_dir, "-o", out_plain, "--orm-max-size", "16", "--no-material"], stdout_io, stderr_io).should eq(0), stderr_io.to_s
      plain_r = Luster.read(File.join(out_plain, "hull_orm.png"), color_space: Luster::ColorSpace::Linear).pixel(0, 0)[1]

      out_tok = File.join(dir, "out_tok")
      Luster::CLI.run(["cook", src_dir, "-o", out_tok, "--orm-max-size", "16", "--toksvig", "--no-material"], stdout_io, stderr_io).should eq(0), stderr_io.to_s
      tok_r = Luster.read(File.join(out_tok, "hull_orm.png"), color_space: Luster::ColorSpace::Linear).pixel(0, 0)[1]
      tok_r.should be > plain_r

      # Cache key changes when toggling --toksvig on the same output directory
      Luster::CLI.run(["cook", src_dir, "-o", out_plain, "--orm-max-size", "16", "--toksvig", "--no-material"], stdout_io, stderr_io).should eq(0), stderr_io.to_s
      recooked_r = Luster.read(File.join(out_plain, "hull_orm.png"), color_space: Luster::ColorSpace::Linear).pixel(0, 0)[1]
      recooked_r.should be_close(tok_r, 0.01_f32)

      # Cook with mipmapped KTX2 + --toksvig
      out_ktx = File.join(dir, "out_ktx")
      Luster::CLI.run(["cook", src_dir, "-o", out_ktx, "--format", "ktx2", "--mips", "--toksvig", "--no-material"], stdout_io, stderr_io).should eq(0), stderr_io.to_s
      ktx_c = Luster.read_container(File.join(out_ktx, "hull_orm.ktx2"))
      ktx_c.mip_chain[1].pixel(0, 0)[1].should be > ktx_c.mip_chain[0].pixel(0, 0)[1]
    end
  end
end
