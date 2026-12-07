require "./spec_helper"

describe "PBR detection, Godot 4 emitters, import auditor, and manifest cooking" do
  it "classifies AmbientCG, Poly Haven, and Substance PBR filenames accurately" do
    Luster::PBR::Detector.classify("Metal032_2K-PNG_NormalDX.png").should eq({"Metal032_2K-PNG", Luster::PBR::Slot::NormalDX})
    Luster::PBR::Detector.classify("ship_hull_nor_gl.png").should eq({"ship_hull", Luster::PBR::Slot::NormalGL})
    Luster::PBR::Detector.classify("ship_hull_BaseColor.png").should eq({"ship_hull", Luster::PBR::Slot::Albedo})
    Luster::PBR::Detector.classify("ship_hull_AmbientOcclusion.png").should eq({"ship_hull", Luster::PBR::Slot::AO})
    Luster::PBR::Detector.classify("ship_hull_roughness.tga").should eq({"ship_hull", Luster::PBR::Slot::Roughness})
    Luster::PBR::Detector.classify("ship_hull_gloss.png").should eq({"ship_hull", Luster::PBR::Slot::Glossiness})
    Luster::PBR::Detector.classify("ship_hull_metallic.png").should eq({"ship_hull", Luster::PBR::Slot::Metallic})
    Luster::PBR::Detector.classify("ship_hull_emissive.png").should eq({"ship_hull", Luster::PBR::Slot::Emissive})
    Luster::PBR::Detector.classify("planet_disp.png").should eq({"planet", Luster::PBR::Slot::Height})
    Luster::PBR::Detector.classify("readme_notes.png").should eq({"readme_notes", Luster::PBR::Slot::Unknown})
  end

  it "emits valid Godot 4 ORMMaterial3D .tres with res:// paths and load_steps" do
    SpecFixtures.with_temp_dir do |dir|
      res_root = File.join(dir, "godot_project")
      tex_dir = File.join(res_root, "assets", "textures", "ship_hull")
      Dir.mkdir_p(tex_dir)

      tres = Luster::Godot::MaterialEmitter.emit(
        res_root: res_root,
        albedo_path: File.join(tex_dir, "ship_hull_albedo.png"),
        orm_path: File.join(tex_dir, "ship_hull_orm.png"),
        normal_path: File.join(tex_dir, "ship_hull_normal.png"),
        emissive_path: File.join(tex_dir, "ship_hull_emissive.png")
      )

      tres.should contain("[gd_resource type=\"ORMMaterial3D\" load_steps=5 format=3]")
      tres.should contain("path=\"res://assets/textures/ship_hull/ship_hull_albedo.png\" id=\"1_albedo\"")
      tres.should contain("path=\"res://assets/textures/ship_hull/ship_hull_orm.png\" id=\"2_orm\"")
      tres.should contain("path=\"res://assets/textures/ship_hull/ship_hull_normal.png\" id=\"3_normal\"")
      tres.should contain("path=\"res://assets/textures/ship_hull/ship_hull_emissive.png\" id=\"4_emissive\"")
      tres.should contain("normal_enabled = true")
      tres.should contain("emission_enabled = true")
    end
  end

  it "audits Godot 4 .import sidecars for normal invert_y, normal_map disabled, uncompressed VRAM, and missing mipmaps" do
    SpecFixtures.with_temp_dir do |dir|
      nrm_path = File.join(dir, "hull_normal.png")
      nrm_img = SpecFixtures.normal_field(512, 512, 0.0_f32, 0.0_f32, 1.0_f32)
      Luster.write(nrm_path, nrm_img)

      File.write("#{nrm_path}.import", <<-INI)
      [remap]
      importer="texture"

      [params]
      compress/mode=0
      compress/normal_map=0
      mipmaps/generate=false
      process/normal_map_invert_y=true
      INI

      report = Luster::Checker.run([dir], Luster::Checker::Config.new(target: "godot4"))
      report.passed.should be_false
      rules = report.issues.map(&.rule)
      rules.should contain("godot4.normal_invert_y")
      rules.should contain("godot4.normal_map_disabled")
      rules.should contain("godot4.uncompressed_vram")
      rules.should contain("godot4.missing_mipmaps")
    end
  end

  it "cooks luster.yml manifests and skips unchanged sets via incremental cache" do
    SpecFixtures.with_temp_dir do |dir|
      raw_dir = File.join(dir, "raw", "hull")
      proj_dir = File.join(dir, "space_game")
      out_dir = File.join(proj_dir, "assets", "textures", "hull")
      Dir.mkdir_p(raw_dir)
      Dir.mkdir_p(proj_dir)

      Luster.write(File.join(raw_dir, "hull_albedo.png"), Luster::Image.solid(16, 16, 0.7_f32, 0.7_f32, 0.7_f32))
      Luster.write(File.join(raw_dir, "hull_ao.png"), Luster::Image.solid(16, 16, 0.9_f32, 0.9_f32, 0.9_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(raw_dir, "hull_roughness.png"), Luster::Image.solid(16, 16, 0.4_f32, 0.4_f32, 0.4_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(raw_dir, "hull_metallic.png"), Luster::Image.solid(16, 16, 0.8_f32, 0.8_f32, 0.8_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(raw_dir, "hull_normal_dx.png"), SpecFixtures.normal_field(16, 16, 0.0_f32, 0.4_f32, 0.9_f32))

      manifest_path = File.join(dir, "luster.yml")
      File.write(manifest_path, <<-YAML)
      version: 1
      target: godot4
      res_root: space_game
      defaults:
        max_size: 8
        format: png
        emit_material: true
      sets:
        - name: ship_hull
          source: raw/hull
          output: space_game/assets/textures/hull
      YAML

      manifest = Luster::PBR::Manifest.load(manifest_path)
      first_results = manifest.execute(manifest_path)
      first_results.size.should eq(1)
      first_results[0].skipped.should be_false
      File.file?(File.join(out_dir, "ship_hull_albedo.png")).should be_true
      File.file?(File.join(out_dir, "ship_hull_orm.png")).should be_true
      File.file?(File.join(out_dir, "ship_hull_normal.png")).should be_true
      File.file?(File.join(out_dir, "ship_hull.tres")).should be_true

      # Verify max_size=8 downscaled outputs
      Luster.inspect_file(File.join(out_dir, "ship_hull_albedo.png")).width.should eq(8)

      # Verify DX normal was flipped to OpenGL Y+
      cooked_nrm = Luster.read(File.join(out_dir, "ship_hull_normal.png"), color_space: Luster::ColorSpace::Linear)
      cooked_nrm.pixel(4, 4)[1].should be < 0.5_f32

      # Second run hits cache
      second_results = manifest.execute(manifest_path)
      second_results[0].skipped.should be_true

      # Mutating an input invalidates cache
      Luster.write(File.join(raw_dir, "hull_roughness.png"), Luster::Image.solid(16, 16, 0.2_f32, 0.2_f32, 0.2_f32, 1.0_f32, Luster::ColorSpace::Linear))
      third_results = manifest.execute(manifest_path)
      third_results[0].skipped.should be_false
    end
  end
end
