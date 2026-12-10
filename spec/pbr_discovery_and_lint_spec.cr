require "./spec_helper"
require "json"

private def run_luster_bin(bin_path : String, args : Array(String)) : {Int32, String, String}
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(bin_path, args: args, output: stdout, error: stderr)
  {status.exit_code, stdout.to_s, stderr.to_s}
end

describe "Multi-livery PBR discovery, per-slot caps, glob configs, semantic linting, and BasisU KTX2" do
  bin_path = File.expand_path("../bin/luster", __DIR__)

  it "discovers *_basecolor, *_orm, shared bare normal.png, *_data, and --include-unmatched sets" do
    SpecFixtures.with_temp_dir do |dir|
      ship_dir = File.join(dir, "ships", "freighter")
      bare_dir = File.join(dir, "props", "crate")
      tex_dir = File.join(dir, "textures")
      Dir.mkdir_p(ship_dir)
      Dir.mkdir_p(bare_dir)
      Dir.mkdir_p(tex_dir)

      # Multi-livery ship folder with shared bare normal.png
      Luster.write(File.join(ship_dir, "rebel_blockade_basecolor.png"), Luster::Image.solid(16, 16, 0.7_f32, 0.2_f32, 0.2_f32))
      Luster.write(File.join(ship_dir, "rebel_blockade_orm.png"), Luster::Image.solid(16, 16, 0.9_f32, 0.5_f32, 0.2_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(ship_dir, "corellian_smuggler_basecolor.png"), Luster::Image.solid(16, 16, 0.2_f32, 0.4_f32, 0.7_f32))
      Luster.write(File.join(ship_dir, "corellian_smuggler_orm.png"), Luster::Image.solid(16, 16, 0.8_f32, 0.4_f32, 0.8_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(ship_dir, "normal.png"), SpecFixtures.normal_field(16, 16, 0.0_f32, 0.0_f32, 1.0_f32))

      # Bare-only folder (no prefix on any map)
      Luster.write(File.join(bare_dir, "basecolor.png"), Luster::Image.solid(8, 8, 0.5_f32, 0.5_f32, 0.5_f32))
      Luster.write(File.join(bare_dir, "orm.png"), Luster::Image.solid(8, 8, 1.0_f32, 0.5_f32, 0.0_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(bare_dir, "normal.png"), SpecFixtures.normal_field(8, 8, 0.0_f32, 0.0_f32, 1.0_f32))

      # Custom *_data.png + unmatched mask file
      Luster.write(File.join(tex_dir, "megastructure_greeble_data.png"), Luster::Image.solid(16, 16, 0.4_f32, 0.6_f32, 0.8_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(tex_dir, "custom_mask.png"), Luster::Image.solid(16, 16, 0.3_f32, 0.3_f32, 0.3_f32, 1.0_f32, Luster::ColorSpace::Linear))

      sets_default = Luster::PBR::Detector.discover_sets(dir, recursive: true, include_unmatched: false)
      names_default = sets_default.map(&.name)
      names_default.should eq([
        "props/crate/crate",
        "ships/freighter/corellian_smuggler",
        "ships/freighter/rebel_blockade",
        "textures/megastructure_greeble",
      ])
      names_default.should_not contain("ships/freighter/normal")
      names_default.should_not contain("textures/custom_mask")

      rebel = sets_default.find! { |set| set.name == "ships/freighter/rebel_blockade" }
      smuggler = sets_default.find! { |set| set.name == "ships/freighter/corellian_smuggler" }
      rebel[Luster::PBR::Slot::NormalGL].should eq(File.join(ship_dir, "normal.png"))
      smuggler[Luster::PBR::Slot::NormalGL].should eq(File.join(ship_dir, "normal.png"))
      rebel.shared_slot?(Luster::PBR::Slot::NormalGL).should be_true
      smuggler.shared_slot?(Luster::PBR::Slot::NormalGL).should be_true

      crate = sets_default.find! { |set| set.name == "props/crate/crate" }
      crate[Luster::PBR::Slot::Albedo].should eq(File.join(bare_dir, "basecolor.png"))
      crate[Luster::PBR::Slot::ORM].should eq(File.join(bare_dir, "orm.png"))
      crate[Luster::PBR::Slot::NormalGL].should eq(File.join(bare_dir, "normal.png"))

      greeble = sets_default.find! { |set| set.name == "textures/megastructure_greeble" }
      greeble[Luster::PBR::Slot::Data].should eq(File.join(tex_dir, "megastructure_greeble_data.png"))

      sets_unmatched = Luster::PBR::Detector.discover_sets(dir, recursive: true, include_unmatched: true)
      sets_unmatched.map(&.name).should contain("textures/custom_mask")
      mask_set = sets_unmatched.find! { |set| set.name == "textures/custom_mask" }
      mask_set[Luster::PBR::Slot::Data].should eq(File.join(tex_dir, "custom_mask.png"))
      mask_set.preserve_filename?.should be_true

      # Cook with --target godot4 and --include-unmatched: emits one shared normal.png and valid .tres
      godot_root = File.join(dir, "godot")
      out_dir = File.join(godot_root, "assets")
      opts = Luster::PBR::CookOptions.new(
        output_dir: out_dir,
        target: Luster::Target::Godot4,
        res_root: godot_root,
        color_max_size: 8,
        normal_max_size: 8,
        orm_max_size: 4,
        data_max_size: 8,
        include_unmatched: true
      )
      results = Luster::PBR::Runner.cook_directory(dir, opts, recursive: true)
      results.size.should eq(5)

      File.file?(File.join(out_dir, "ships", "freighter", "normal.png")).should be_true
      File.file?(File.join(out_dir, "ships", "freighter", "rebel_blockade_albedo.png")).should be_true
      File.file?(File.join(out_dir, "ships", "freighter", "rebel_blockade_orm.png")).should be_true
      File.file?(File.join(out_dir, "textures", "megastructure_greeble_data.png")).should be_true
      File.file?(File.join(out_dir, "textures", "custom_mask.png")).should be_true
      File.file?(File.join(out_dir, "textures", "custom_mask.tres")).should be_false

      Luster.inspect_file(File.join(out_dir, "ships", "freighter", "rebel_blockade_albedo.png")).width.should eq(8)
      Luster.inspect_file(File.join(out_dir, "ships", "freighter", "rebel_blockade_orm.png")).width.should eq(4)
      Luster.inspect_file(File.join(out_dir, "ships", "freighter", "normal.png")).width.should eq(8)

      tres = File.read(File.join(out_dir, "ships", "freighter", "rebel_blockade.tres"))
      tres.should contain("path=\"res://assets/ships/freighter/normal.png\"")
      tres.should contain("path=\"res://assets/ships/freighter/rebel_blockade_albedo.png\"")
    end
  end

  it "runs --in-place per-slot downscaling with glob-rule --config in cook and resize" do
    SpecFixtures.with_temp_dir do |dir|
      ships_dir = File.join(dir, "assets", "ships", "fighter")
      stations_dir = File.join(dir, "assets", "stations", "outpost")
      ui_dir = File.join(dir, "assets", "ui")
      Dir.mkdir_p(ships_dir)
      Dir.mkdir_p(stations_dir)
      Dir.mkdir_p(ui_dir)

      # Ship textures (32x32)
      Luster.write(File.join(ships_dir, "red_basecolor.png"), Luster::Image.solid(32, 32, 0.8_f32, 0.2_f32, 0.2_f32))
      Luster.write(File.join(ships_dir, "red_orm.png"), Luster::Image.solid(32, 32, 0.9_f32, 0.4_f32, 0.1_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(ships_dir, "blue_basecolor.png"), Luster::Image.solid(32, 32, 0.2_f32, 0.3_f32, 0.8_f32))
      Luster.write(File.join(ships_dir, "blue_orm.png"), Luster::Image.solid(32, 32, 0.9_f32, 0.4_f32, 0.1_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(ships_dir, "normal.png"), SpecFixtures.normal_field(32, 32, 0.3_f32, 0.2_f32, 0.9_f32))

      # Station textures (32x32) + emissive + data
      Luster.write(File.join(stations_dir, "hub_basecolor.png"), Luster::Image.solid(32, 32, 0.5_f32, 0.5_f32, 0.5_f32))
      Luster.write(File.join(stations_dir, "hub_emissive.png"), Luster::Image.solid(32, 32, 0.1_f32, 0.8_f32, 1.0_f32))
      Luster.write(File.join(stations_dir, "hub_data.png"), Luster::Image.solid(32, 32, 0.4_f32, 0.5_f32, 0.6_f32, 1.0_f32, Luster::ColorSpace::Linear))

      # Excluded UI texture (should remain 32x32)
      Luster.write(File.join(ui_dir, "hud_albedo.png"), Luster::Image.solid(32, 32, 1.0_f32, 1.0_f32, 1.0_f32))

      config_path = File.join(dir, "rules.yml")
      File.write(config_path, <<-YAML)
        version: 1
        include_unmatched: true
        exclude:
          - "**/ui/**"
        defaults:
          color_max_size: 16
          normal_max_size: 16
          orm_max_size: 8
          emissive_max_size: 8
          data_max_size: 8
        rules:
          - match: "**/ships/**"
            color_max_size: 8
            normal_max_size: 8
            orm_max_size: 4
        YAML

      code, out_s, err_s = run_luster_bin(bin_path, [
        "cook", File.join(dir, "assets"),
        "--in-place", "-r", "--config", config_path, "--jobs", "4", "--json",
      ])
      code.should eq(0), "stderr: #{err_s}"
      parsed = JSON.parse(out_s)
      parsed["cooked"].as_i.should eq(8)

      # Original filenames preserved, dimensions downscaled per glob rule + per-slot cap
      Luster.inspect_file(File.join(ships_dir, "red_basecolor.png")).width.should eq(8)
      Luster.inspect_file(File.join(ships_dir, "red_orm.png")).width.should eq(4)
      Luster.inspect_file(File.join(ships_dir, "blue_basecolor.png")).width.should eq(8)
      Luster.inspect_file(File.join(ships_dir, "normal.png")).width.should eq(8)

      # Renormalized normal vectors remain unit length after downscale
      nrm = Luster.read(File.join(ships_dir, "normal.png"), color_space: Luster::ColorSpace::Linear)
      r, g, b, _ = nrm.pixel(4, 4)
      nx = r * 2.0_f32 - 1.0_f32
      ny = g * 2.0_f32 - 1.0_f32
      nz = b * 2.0_f32 - 1.0_f32
      Math.sqrt(nx * nx + ny * ny + nz * nz).should be_close(1.0_f32, 0.02_f32)

      # Stations used defaults (16 for color, 8 for emissive & data)
      Luster.inspect_file(File.join(stations_dir, "hub_basecolor.png")).width.should eq(16)
      Luster.inspect_file(File.join(stations_dir, "hub_emissive.png")).width.should eq(8)
      Luster.inspect_file(File.join(stations_dir, "hub_data.png")).width.should eq(8)

      # UI was excluded
      Luster.inspect_file(File.join(ui_dir, "hud_albedo.png")).width.should eq(32)

      # Zero stray temporary files or .luster-cache.json in source tree
      Dir.glob(File.join(dir, "assets", "**", "*luster_tmp*"), match: File::MatchOptions::DotFiles).should be_empty
      File.file?(File.join(dir, "assets", ".luster-cache.json")).should be_false

      # Second run skips already-downscaled textures
      code2, out_s2, _ = run_luster_bin(bin_path, [
        "cook", File.join(dir, "assets"),
        "--in-place", "-r", "--config", config_path, "--json",
      ])
      code2.should eq(0)
      JSON.parse(out_s2)["skipped"].as_i.should eq(8)

      # `luster resize --in-place` with JSON config further caps stations/hub_basecolor.png to 8px
      json_cfg = File.join(dir, "resize_rules.json")
      File.write(json_cfg, <<-JSON)
        {
          "exclude": ["**/ui/**"],
          "rules": [
            { "match": "**/stations/**", "color_max_size": 8 }
          ]
        }
        JSON
      rc, r_out, r_err = run_luster_bin(bin_path, [
        "resize", File.join(dir, "assets"),
        "--in-place", "-r", "--config", json_cfg, "--jobs", "4", "--json",
      ])
      rc.should eq(0), "stderr: #{r_err}"
      r_parsed = JSON.parse(r_out)
      r_parsed["resized"].as_i.should eq(1)
      Luster.inspect_file(File.join(stations_dir, "hub_basecolor.png")).width.should eq(8)
    end
  end

  it "lints normal map orientation/unit-length, PBR channel degeneracy, and unused alpha" do
    SpecFixtures.with_temp_dir do |dir|
      # 1. Valid OpenGL normal map from Gaussian bump + valid ORM + valid albedo
      valid_dir = File.join(dir, "valid")
      Dir.mkdir_p(valid_dir)
      bump = SpecFixtures.gaussian_bump_height(32)
      gl_nrm = Luster::Transforms::Normal.from_height(bump, strength: 3.0_f32, filter: Luster::Transforms::Normal::HeightFilter::Scharr)
      Luster.write(File.join(valid_dir, "normal.png"), gl_nrm)

      # Textured ORM with constant 0.0 metallic (valid dielectric material!)
      orm_ok = Luster::Image.new(16, 16, Luster::ColorSpace::Linear)
      16.times do |y|
        16.times do |x|
          ao = 0.7_f32 + 0.3_f32 * (x / 15.0_f32)
          rough = 0.3_f32 + 0.4_f32 * (y / 15.0_f32)
          orm_ok.set_pixel(x, y, ao, rough, 0.0_f32, 1.0_f32)
        end
      end
      Luster.write(File.join(valid_dir, "hull_orm.png"), orm_ok)
      albedo_ok = SpecFixtures.alpha_cutout(16, 16, 0.8_f32, 0.3_f32, 0.2_f32)
      (4...12).each do |y|
        (4...12).each do |x|
          albedo_ok.set_pixel(x, y, 0.3_f32 + 0.5_f32 * ((x - 4) / 7.0_f32), 0.2_f32 + 0.4_f32 * ((y - 4) / 7.0_f32), 0.25_f32, 1.0_f32)
        end
      end
      Luster.write(File.join(valid_dir, "hull_basecolor.png"), albedo_ok)

      ok_code, ok_out, ok_err = run_luster_bin(bin_path, [
        "check", valid_dir,
        "--check-normal-maps", "--check-pbr-channels", "--forbid-unused-alpha", "--strict", "--jobs", "4",
      ])
      ok_code.should eq(0), "unexpected check failure: #{ok_out}\n#{ok_err}"

      # 2. Inverted DirectX Y- normal map (flipped Gaussian bump) + non-unit black normal
      bad_nrm_dir = File.join(dir, "bad_normals")
      Dir.mkdir_p(bad_nrm_dir)
      dx_nrm = Luster::Transforms::Normal.flip_y(gl_nrm)
      Luster.write(File.join(bad_nrm_dir, "inverted_normal.png"), dx_nrm)
      Luster.write(File.join(bad_nrm_dir, "flat_zero_normal.png"), Luster::Image.solid(16, 16, 0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(bad_nrm_dir, "explicit_normal_dx.png"), gl_nrm)

      nrm_code, nrm_out, _ = run_luster_bin(bin_path, ["check", bad_nrm_dir, "--check-normal-maps", "--json"])
      nrm_code.should eq(2)
      nrm_issues = JSON.parse(nrm_out)["issues"].as_a
      nrm_issues.any? { |iss| iss["path"].as_s.ends_with?("inverted_normal.png") && iss["rule"].as_s == "pbr.normal_directx_y" }.should be_true
      nrm_issues.any? { |iss| iss["path"].as_s.ends_with?("flat_zero_normal.png") && iss["rule"].as_s == "pbr.normal_non_unit" }.should be_true
      nrm_issues.any? { |iss| iss["path"].as_s.ends_with?("explicit_normal_dx.png") && iss["rule"].as_s == "pbr.normal_directx_y" }.should be_true

      # 3. Degenerate PBR channels (zero AO, zero roughness, blank basecolor, flat warning, unused alpha)
      bad_pbr_dir = File.join(dir, "bad_pbr")
      Dir.mkdir_p(bad_pbr_dir)
      Luster.write(File.join(bad_pbr_dir, "zero_ao_orm.png"), Luster::Image.solid(8, 8, 0.0_f32, 0.5_f32, 0.0_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(bad_pbr_dir, "zero_rough_orm.png"), Luster::Image.solid(8, 8, 0.8_f32, 0.0_f32, 0.0_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(bad_pbr_dir, "blank_basecolor.png"), Luster::Image.solid(8, 8, 0.0_f32, 0.0_f32, 0.0_f32))
      Luster.write(File.join(bad_pbr_dir, "blank_data.png"), Luster::Image.solid(8, 8, 0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32, Luster::ColorSpace::Linear))
      SpecFixtures.write_rgba_png(File.join(bad_pbr_dir, "opaque_rgba_basecolor.png"), 8, 8, 128_u8, 128_u8, 128_u8, 255_u8)

      pbr_code, pbr_out, _ = run_luster_bin(bin_path, [
        "check", bad_pbr_dir, "--check-orm", "--forbid-unused-alpha", "--include-unmatched", "--jobs", "4", "--json",
      ])
      pbr_code.should eq(2)
      pbr_parsed = JSON.parse(pbr_out)
      pbr_parsed["passed"].as_bool.should be_false
      pbr_parsed["files_checked"].as_i.should eq(5)
      pbr_rules = pbr_parsed["issues"].as_a.map(&.["rule"].as_s)
      pbr_rules.should contain("pbr.orm_zero_ao")
      pbr_rules.should contain("pbr.orm_zero_roughness")
      pbr_rules.should contain("pbr.blank_basecolor")
      pbr_rules.should contain("pbr.blank_data")
      pbr_rules.should contain("pbr.unused_alpha")
    end
  end

  it "preserves stable JSON output across parallel --jobs on inspect and check" do
    SpecFixtures.with_temp_dir do |dir|
      Luster.write(File.join(dir, "hull_basecolor.png"), Luster::Image.solid(16, 16, 0.6_f32, 0.3_f32, 0.2_f32))
      Luster.write(File.join(dir, "hull_orm.png"), Luster::Image.solid(16, 16, 0.9_f32, 0.5_f32, 0.1_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(dir, "normal.png"), SpecFixtures.normal_field(16, 16, 0.0_f32, 0.0_f32, 1.0_f32))
      Luster.write(File.join(dir, "custom_mask.png"), Luster::Image.solid(16, 16, 0.5_f32, 0.5_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::Linear))

      c1, out1, _ = run_luster_bin(bin_path, ["inspect", dir, "--include-unmatched", "--jobs", "1", "--json"])
      c4, out4, _ = run_luster_bin(bin_path, ["inspect", dir, "--include-unmatched", "--jobs", "4", "--json"])
      c1.should eq(0)
      c4.should eq(0)
      out4.should eq(out1)

      parsed = JSON.parse(out4)
      parsed["files"].as_a.size.should eq(4)
      parsed["total_disk_bytes"].as_i64.should be > 0_i64
      parsed["total_vram"]["bc7_bytes"].as_i64.should be > 0_i64
      roles = parsed["files"].as_a.map { |entry| {File.basename(entry["path"].as_s), entry["role"].as_s} }.to_h
      roles["hull_basecolor.png"].should eq("albedo")
      roles["hull_orm.png"].should eq("orm")
      roles["normal.png"].should eq("normal_gl")
      roles["custom_mask.png"].should eq("data")

      chk1_c, chk1_o, _ = run_luster_bin(bin_path, ["check", dir, "--check-normal-maps", "--jobs", "1", "--json"])
      chk4_c, chk4_o, _ = run_luster_bin(bin_path, ["check", dir, "--check-normal-maps", "--jobs", "4", "--json"])
      chk1_c.should eq(0)
      chk4_c.should eq(0)
      chk4_o.should eq(chk1_o)
      chk_parsed = JSON.parse(chk4_o)
      chk_parsed["passed"].as_bool.should be_true
      chk_parsed["files_checked"].as_i.should eq(4)
      chk_parsed["vram_format"].as_s.should eq("bc7")
      chk_parsed["issues"].as_a.should be_empty
    end
  end

  it "supports Ktx2Mode parsing, manifest validation, DFD inspection, and BasisU KTX2 encoding" do
    Luster::Ktx2Mode.parse("auto").uastc?(false).should be_false
    Luster::Ktx2Mode.parse("auto").uastc?(true).should be_true
    Luster::Ktx2Mode.parse("uastc").uastc?(false).should be_true
    Luster::Ktx2Mode.parse("etc1s").uastc?(true).should be_false
    expect_raises(Luster::ValidationError) { Luster::Ktx2Mode.parse("bc7") }

    # Inspect BasisU DFD color models (163 = ETC1S, 166 = UASTC)
    { {163_u8, "BASIS_ETC1S"}, {166_u8, "BASIS_UASTC"} }.each do |model_byte, expected_name|
      buf = Bytes.new(96, 0_u8)
      Luster::Codec::KTX2::MAGIC.copy_to(buf)
      IO::ByteFormat::LittleEndian.encode(0_u32, buf[12, 4])  # VK_FORMAT_UNDEFINED
      IO::ByteFormat::LittleEndian.encode(16_u32, buf[20, 4]) # width
      IO::ByteFormat::LittleEndian.encode(16_u32, buf[24, 4]) # height
      IO::ByteFormat::LittleEndian.encode(1_u32, buf[36, 4])  # faceCount
      IO::ByteFormat::LittleEndian.encode(5_u32, buf[40, 4])  # levelCount
      IO::ByteFormat::LittleEndian.encode(80_u32, buf[48, 4]) # dfdByteOffset
      IO::ByteFormat::LittleEndian.encode(16_u32, buf[52, 4]) # dfdByteLength
      buf[80 + 12] = model_byte

      info = Luster.inspect(buf, filename: "tex.ktx2")
      info.gpu_format.should eq(expected_name)
      info.lossless?.should be_false
    end

    if Luster::Codec::BasisU.available?
      SpecFixtures.with_temp_dir do |dir|
        raw_dir = File.join(dir, "raw")
        out_dir = File.join(dir, "cooked")
        Dir.mkdir_p(raw_dir)

        albedo_in = File.join(raw_dir, "ship_basecolor.png")
        orm_in = File.join(raw_dir, "ship_orm.png")
        normal_in = File.join(raw_dir, "normal.png")
        data_in = File.join(raw_dir, "hull_data.png")
        Luster.write(albedo_in, Luster::Image.solid(32, 32, 0.7_f32, 0.3_f32, 0.2_f32))
        Luster.write(orm_in, Luster::Image.solid(32, 32, 0.9_f32, 0.5_f32, 0.1_f32, 1.0_f32, Luster::ColorSpace::Linear))
        Luster.write(normal_in, SpecFixtures.normal_field(32, 32, 0.0_f32, 0.0_f32, 1.0_f32))
        Luster.write(data_in, Luster::Image.solid(32, 32, 0.4_f32, 0.5_f32, 0.6_f32, 1.0_f32, Luster::ColorSpace::Linear))

        # luster mips --ktx2-mode uastc / etc1s / auto
        uastc_out = File.join(dir, "mips_uastc.ktx2")
        etc1s_out = File.join(dir, "mips_etc1s.ktx2")
        auto_orm_out = File.join(dir, "mips_auto_orm.ktx2")
        c1, _, e1 = run_luster_bin(bin_path, ["mips", albedo_in, "-o", uastc_out, "--ktx2-mode", "uastc"])
        c1.should eq(0), e1
        Luster.inspect_file(uastc_out).gpu_format.should eq("BASIS_UASTC")

        c2, _, e2 = run_luster_bin(bin_path, ["mips", albedo_in, "-o", etc1s_out, "--ktx2-mode", "etc1s"])
        c2.should eq(0), e2
        Luster.inspect_file(etc1s_out).gpu_format.should eq("BASIS_ETC1S")

        c3, _, e3 = run_luster_bin(bin_path, ["mips", orm_in, "-o", auto_orm_out, "--ktx2-mode", "auto"])
        c3.should eq(0), e3
        Luster.inspect_file(auto_orm_out).gpu_format.should eq("BASIS_UASTC")

        # luster cook --format ktx2 --ktx2-mode auto: color -> ETC1S, normal/ORM/data -> UASTC
        cc, _, ce = run_luster_bin(bin_path, ["cook", raw_dir, "-o", out_dir, "--format", "ktx2", "--ktx2-mode", "auto", "--mips"])
        cc.should eq(0), ce
        Luster.inspect_file(File.join(out_dir, "ship_albedo.ktx2")).gpu_format.should eq("BASIS_ETC1S")
        Luster.inspect_file(File.join(out_dir, "ship_orm.ktx2")).gpu_format.should eq("BASIS_UASTC")
        Luster.inspect_file(File.join(out_dir, "normal.ktx2")).gpu_format.should eq("BASIS_UASTC")
        Luster.inspect_file(File.join(out_dir, "hull_data.ktx2")).gpu_format.should eq("BASIS_UASTC")
      end
    end
  end

  it "validates config check sections, strict warning escalation, cache invalidation, and --help flags" do
    SpecFixtures.with_temp_dir do |dir|
      # Flat non-zero AO/roughness warns without --strict and fails with --strict
      flat_orm = File.join(dir, "ships", "flat_orm.png")
      Dir.mkdir_p(File.dirname(flat_orm))
      Luster.write(flat_orm, Luster::Image.solid(16, 16, 0.8_f32, 0.5_f32, 0.0_f32, 1.0_f32, Luster::ColorSpace::Linear))

      cfg_path = File.join(dir, "check.yml")
      File.write(cfg_path, <<-YAML)
        version: 1
        rules:
          - match: "**/ships/**"
            orm_max_size: 8
        check:
          check_pbr_channels: true
          strict: false
        YAML

      # All-flat ORM is an Error even without --strict; --orm-max-size 16 overrides rule's 8px cap
      warn_code, warn_out, _ = run_luster_bin(bin_path, ["check", dir, "--config", cfg_path, "--orm-max-size", "16", "--json"])
      warn_code.should eq(2)
      warn_parsed = JSON.parse(warn_out)
      warn_parsed["passed"].as_bool.should be_false
      warn_issues = warn_parsed["issues"].as_a
      warn_issues.none? { |iss| iss["rule"].as_s == "budget.max_size" }.should be_true
      warn_issues.any? { |iss| iss["rule"].as_s == "pbr.flat_channel" && iss["severity"].as_s == "error" }.should be_true

      # Single-channel constant non-zero AO (with textured roughness) -> warning unless --strict
      var_orm = File.join(dir, "ships", "var_orm.png")
      File.delete(flat_orm)
      orm_img = Luster::Image.new(16, 16, Luster::ColorSpace::Linear)
      16.times do |y|
        16.times do |x|
          orm_img.set_pixel(x, y, 0.85_f32, 0.2_f32 + 0.6_f32 * (x / 15.0_f32), 0.0_f32, 1.0_f32)
        end
      end
      Luster.write(var_orm, orm_img)

      c_warn, o_warn, _ = run_luster_bin(bin_path, ["check", dir, "--config", cfg_path, "--orm-max-size", "16", "--json"])
      c_warn.should eq(0)
      JSON.parse(o_warn)["issues"].as_a.any? { |iss| iss["rule"].as_s == "pbr.flat_channel" && iss["severity"].as_s == "warning" }.should be_true

      c_strict, _, _ = run_luster_bin(bin_path, ["check", dir, "--config", cfg_path, "--orm-max-size", "16", "--strict"])
      c_strict.should eq(2)

      # Cache signature changes when per-slot cap or ktx2_mode changes
      set = Luster::PBR::Set.new("ship", {Luster::PBR::Slot::Albedo => var_orm})
      sig1 = Luster::PBR::BuildCache.compute_signature(set, Luster::PBR::CookOptions.new(color_max_size: 1024))
      sig2 = Luster::PBR::BuildCache.compute_signature(set, Luster::PBR::CookOptions.new(color_max_size: 512))
      sig3 = Luster::PBR::BuildCache.compute_signature(set, Luster::PBR::CookOptions.new(color_max_size: 512, ktx2_mode: Luster::Ktx2Mode::Uastc))
      sig1.should_not eq(sig2)
      sig2.should_not eq(sig3)

      # Verify --help exposes all new flags
      {
        {"cook", ["--in-place", "--config", "--include-unmatched", "--color-max-size", "--normal-max-size", "--orm-max-size", "--emissive-max-size", "--data-max-size", "--ktx2-mode"]},
        {"resize", ["--in-place", "--config", "--include-unmatched", "--color-max-size", "--normal-max-size", "--orm-max-size", "--emissive-max-size", "--data-max-size", "--ktx2-mode", "--jobs"]},
        {"check", ["--check-normal-maps", "--check-pbr-channels", "--check-orm", "--forbid-unused-alpha", "--include-unmatched", "--config", "--jobs", "--color-max-size", "--data-max-size"]},
        {"inspect", ["--include-unmatched", "--jobs"]},
        {"mips", ["--ktx2-mode"]},
      }.each do |cmd, expected_flags|
        hc, hout, _ = run_luster_bin(bin_path, [cmd, "--help"])
        hc.should eq(0)
        expected_flags.each { |flag| hout.should contain(flag) }
      end
    end
  end

  it "skips unsupported KTX2 pixel formats in PBR::SemanticLinter without crashing Checker.run" do
    SpecFixtures.with_temp_dir do |dir|
      ktx_path = File.join(dir, "hull_basecolor.ktx2")
      buf = Bytes.new(80, 0_u8)
      Luster::Codec::KTX2::MAGIC.copy_to(buf)
      IO::ByteFormat::LittleEndian.encode(44_u32, buf[12, 4]) # VK_FORMAT_B8G8R8A8_UNORM (unsupported decode)
      IO::ByteFormat::LittleEndian.encode(1_u32, buf[16, 4])
      IO::ByteFormat::LittleEndian.encode(8_u32, buf[20, 4])
      IO::ByteFormat::LittleEndian.encode(8_u32, buf[24, 4])
      IO::ByteFormat::LittleEndian.encode(1_u32, buf[36, 4])
      IO::ByteFormat::LittleEndian.encode(1_u32, buf[40, 4])
      File.write(ktx_path, buf)

      report = Luster::Checker.run([ktx_path], Luster::Checker::Config.new(forbid_unused_alpha: true))
      report.files_checked.should eq(1)
    end
  end
end
