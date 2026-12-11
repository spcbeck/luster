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

  it "classifies and groups Substance 3D Painter export suffixes cleanly" do
    Luster::PBR::Detector.classify("Ship_Hull_Normal_DirectX.png").should eq({"Ship_Hull", Luster::PBR::Slot::NormalDX})
    Luster::PBR::Detector.classify("Ship_Hull_Normal_OpenGL.png").should eq({"Ship_Hull", Luster::PBR::Slot::NormalGL})
    Luster::PBR::Detector.classify("Ship_Hull_Mixed_AO.png").should eq({"Ship_Hull", Luster::PBR::Slot::AO})
    Luster::PBR::Detector.classify("Ship_Hull_OcclusionRoughnessMetallic.png").should eq({"Ship_Hull", Luster::PBR::Slot::ORM})
    Luster::PBR::Detector.classify("Ship_Hull_Occlusion_Roughness_Metallic.png").should eq({"Ship_Hull", Luster::PBR::Slot::ORM})
    Luster::PBR::Detector.classify("Ship_Hull_ARM.png").should eq({"Ship_Hull", Luster::PBR::Slot::ORM})

    SpecFixtures.with_temp_dir do |dir|
      Luster.write(File.join(dir, "Ship_Hull_BaseColor.png"), Luster::Image.solid(4, 4, 0.7_f32, 0.7_f32, 0.7_f32))
      Luster.write(File.join(dir, "Ship_Hull_Normal_DirectX.png"), SpecFixtures.normal_field(4, 4, 0.0_f32, 0.4_f32, 0.9_f32))
      Luster.write(File.join(dir, "Ship_Hull_Mixed_AO.png"), Luster::Image.solid(4, 4, 0.9_f32, 0.9_f32, 0.9_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(dir, "Ship_Hull_Roughness.png"), Luster::Image.solid(4, 4, 0.5_f32, 0.5_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(dir, "Ship_Hull_Metallic.png"), Luster::Image.solid(4, 4, 0.8_f32, 0.8_f32, 0.8_f32, 1.0_f32, Luster::ColorSpace::Linear))

      sets = Luster::PBR::Detector.discover_sets(dir)
      sets.size.should eq(1)
      sets[0].name.should eq("Ship_Hull")
      sets[0][Luster::PBR::Slot::Albedo].should eq(File.join(dir, "Ship_Hull_BaseColor.png"))
      sets[0][Luster::PBR::Slot::NormalDX].should eq(File.join(dir, "Ship_Hull_Normal_DirectX.png"))
      sets[0][Luster::PBR::Slot::AO].should eq(File.join(dir, "Ship_Hull_Mixed_AO.png"))
      sets[0][Luster::PBR::Slot::Roughness].should eq(File.join(dir, "Ship_Hull_Roughness.png"))
      sets[0][Luster::PBR::Slot::Metallic].should eq(File.join(dir, "Ship_Hull_Metallic.png"))
    end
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

      report = Luster::Checker.run([dir], Luster::Checker::Config.new(target: Luster::Target::Godot4))
      report.passed?.should be_false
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
      first_results[0].skipped?.should be_false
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
      second_results[0].skipped?.should be_true

      # Mutating an input invalidates cache
      Luster.write(File.join(raw_dir, "hull_roughness.png"), Luster::Image.solid(16, 16, 0.2_f32, 0.2_f32, 0.2_f32, 1.0_f32, Luster::ColorSpace::Linear))
      third_results = manifest.execute(manifest_path)
      third_results[0].skipped?.should be_false
    end
  end

  it "discovers PBR sets recursively with relative subpath names and cooks mirrored output layout" do
    SpecFixtures.with_temp_dir do |dir|
      raw_dir = File.join(dir, "raw")
      fighter_dir = File.join(raw_dir, "ships", "fighter")
      frigate_dir = File.join(raw_dir, "ships", "frigate")
      Dir.mkdir_p(fighter_dir)
      Dir.mkdir_p(frigate_dir)

      Luster.write(File.join(raw_dir, "decal_albedo.png"), Luster::Image.solid(8, 8, 0.9_f32, 0.2_f32, 0.2_f32))
      Luster.write(File.join(fighter_dir, "hull_albedo.png"), Luster::Image.solid(8, 8, 0.6_f32, 0.6_f32, 0.7_f32))
      Luster.write(File.join(fighter_dir, "hull_normal.png"), SpecFixtures.normal_field(8, 8, 0.0_f32, 0.0_f32, 1.0_f32))
      Luster.write(File.join(frigate_dir, "hull_albedo.png"), Luster::Image.solid(8, 8, 0.3_f32, 0.4_f32, 0.5_f32))
      Luster.write(File.join(frigate_dir, "hull_roughness.png"), Luster::Image.solid(8, 8, 0.5_f32, 0.5_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::Linear))

      # Default non-recursive discovery only sees immediate files
      flat_sets = Luster::PBR::Detector.discover_sets(raw_dir)
      flat_sets.map(&.name).should eq(["decal"])

      # Recursive discovery prefixes nested stems with relative subpaths without collisions
      rec_sets = Luster::PBR::Detector.discover_sets(raw_dir, recursive: true)
      rec_sets.map(&.name).should eq(["decal", "ships/fighter/hull", "ships/frigate/hull"])
      rec_sets[1][Luster::PBR::Slot::NormalGL].should eq(File.join(fighter_dir, "hull_normal.png"))
      rec_sets[2][Luster::PBR::Slot::Roughness].should eq(File.join(frigate_dir, "hull_roughness.png"))

      # Cooking recursively discovered sets mirrors directory hierarchy and emits valid res:// .tres files
      res_root = File.join(dir, "godot")
      out_dir = File.join(res_root, "textures")
      opts = Luster::PBR::CookOptions.new(
        output_dir: out_dir,
        target: Luster::Target::Godot4,
        res_root: res_root,
        emit_material: true
      )
      results = Luster::PBR::Manifest.cook_directory(raw_dir, opts, recursive: true)
      results.size.should eq(3)

      File.file?(File.join(out_dir, "decal_albedo.png")).should be_true
      File.file?(File.join(out_dir, "ships", "fighter", "hull_albedo.png")).should be_true
      File.file?(File.join(out_dir, "ships", "fighter", "hull_normal.png")).should be_true
      File.file?(File.join(out_dir, "ships", "fighter", "hull.tres")).should be_true
      File.file?(File.join(out_dir, "ships", "frigate", "hull_albedo.png")).should be_true
      File.file?(File.join(out_dir, "ships", "frigate", "hull_orm.png")).should be_true
      File.file?(File.join(out_dir, "ships", "frigate", "hull.tres")).should be_true

      fighter_tres = File.read(File.join(out_dir, "ships", "fighter", "hull.tres"))
      fighter_tres.should contain("path=\"res://textures/ships/fighter/hull_albedo.png\"")
      fighter_tres.should contain("path=\"res://textures/ships/fighter/hull_normal.png\"")
    end
  end

  it "safely creates output directories across concurrent fibers and -Dexecution_context" do
    SpecFixtures.with_temp_dir do |dir|
      # Stress Luster.mkdir_p across concurrent fibers creating the same deep directory tree
      20.times do |round|
        target = File.join(dir, "stress_#{round}", "a", "b", "c", "d")
        done = Channel(Exception?).new(16)
        16.times do
          spawn do
            Luster.mkdir_p(target)
            done.send(nil)
          rescue ex : Exception
            done.send(ex)
          end
        end
        16.times do
          err = done.receive
          err.should be_nil
        end
        Dir.exists?(target).should be_true
      end

      # Concurrently cook 16 distinct sets into the same non-existent nested output_dir
      src_dir = File.join(dir, "src")
      Dir.mkdir_p(src_dir)
      sets = (0...16).map do |i|
        albedo = File.join(src_dir, "mat_#{i}_albedo.png")
        Luster.write(albedo, Luster::Image.solid(4, 4, 0.5_f32, 0.5_f32, 0.5_f32))
        Luster::PBR::Set.new("mat_#{i}", {Luster::PBR::Slot::Albedo => albedo})
      end

      shared_out = File.join(dir, "nested", "shared", "cooked")
      opts = Luster::PBR::CookOptions.new(output_dir: shared_out, emit_material: false)

      cook_done = Channel(Exception?).new(sets.size)
      sets.each do |set|
        spawn do
          Luster::PBR::Cooker.cook_set(set, opts)
          cook_done.send(nil)
        rescue ex : Exception
          cook_done.send(ex)
        end
      end

      sets.size.times do
        err = cook_done.receive
        err.should be_nil
      end

      sets.each do |set|
        File.file?(File.join(shared_out, "#{set.name}_albedo.png")).should be_true
      end

      # Still raises File::AlreadyExistsError when a path component is an existing regular file
      file_blocker = File.join(dir, "existing_file")
      File.write(file_blocker, "not a dir")
      expect_raises(File::AlreadyExistsError) do
        Luster.mkdir_p(file_blocker)
      end
      expect_raises(File::AlreadyExistsError) do
        Luster.mkdir_p(File.join(file_blocker, "child"))
      end
    end
  end

  it "validates manifest fields eagerly on load" do
    SpecFixtures.with_temp_dir do |dir|
      cases = [
        {"target: unreal", "invalid target"},
        {"defaults:\n  format: bmp", "invalid format"},
        {"defaults:\n  filter: gaussian", "invalid filter"},
        {"defaults:\n  normal_convention: maya", "invalid normal_convention"},
        {"defaults:\n  pixel_format: bc7", "invalid pixel_format"},
        {"defaults:\n  supercompression: lz4", "invalid supercompression"},
        {"defaults:\n  bit_depth: 12", "invalid bit_depth"},
      ]

      cases.each_with_index do |(snippet, _label), idx|
        path = File.join(dir, "bad_#{idx}.yml")
        File.write(path, <<-YAML)
          version: 1
          #{snippet}
          sets:
            - name: hull
              source: raw
              output: out
          YAML

        expect_raises(Luster::ValidationError) do
          Luster::PBR::Manifest.load(path)
        end
      end
    end
  end

  it "cooks mipmapped KTX2 PBR sets via manifest and invalidates cache on mips/bit_depth changes" do
    SpecFixtures.with_temp_dir do |dir|
      raw_dir = File.join(dir, "raw")
      out_dir = File.join(dir, "cooked")
      Dir.mkdir_p(raw_dir)

      Luster.write(File.join(raw_dir, "hull_albedo.png"), Luster::Image.solid(16, 16, 0.7_f32, 0.5_f32, 0.3_f32))
      Luster.write(File.join(raw_dir, "hull_normal.png"), SpecFixtures.normal_field(16, 16, 0.2_f32, -0.3_f32, 0.9_f32))
      Luster.write(File.join(raw_dir, "hull_roughness.png"), Luster::Image.solid(16, 16, 0.4_f32, 0.4_f32, 0.4_f32, 1.0_f32, Luster::ColorSpace::Linear))

      manifest_path = File.join(dir, "luster.yml")
      File.write(manifest_path, <<-YAML)
        version: 1
        defaults:
          format: ktx2
          mips: true
          supercompression: zlib
        sets:
          - name: hull
            source: raw
            output: cooked
        YAML

      manifest = Luster::PBR::Manifest.load(manifest_path)
      first = manifest.execute(manifest_path)
      first[0].skipped?.should be_false

      albedo_ktx = File.join(out_dir, "hull_albedo.ktx2")
      normal_ktx = File.join(out_dir, "hull_normal.ktx2")
      orm_ktx = File.join(out_dir, "hull_orm.ktx2")

      Luster.inspect_file(albedo_ktx).mip_levels.should eq(5)
      Luster.inspect_file(albedo_ktx).supercompression.should eq("zlib")

      normal_container = Luster.read_container(normal_ktx)
      normal_container.level_count.should eq(5)
      normal_container.mip_chain.each do |lvl|
        r_val, g_val, b_val, _ = lvl.pixel(0, 0)
        nx = r_val * 2.0_f32 - 1.0_f32
        ny = g_val * 2.0_f32 - 1.0_f32
        nz = b_val * 2.0_f32 - 1.0_f32
        Math.sqrt(nx * nx + ny * ny + nz * nz).should be_close(1.0_f32, 1e-2_f32)
      end

      Luster.inspect_file(orm_ktx).mip_levels.should eq(5)

      # Second run hits cache
      second = manifest.execute(manifest_path)
      second[0].skipped?.should be_true

      # Overriding mips: false invalidates cache
      third = manifest.execute(manifest_path, override_mips: false)
      third[0].skipped?.should be_false
      Luster.inspect_file(albedo_ktx).mip_levels.should eq(1)

      # Changing bit_depth on PNG cook invalidates cache
      fourth = manifest.execute(manifest_path, override_format: Luster::Format::PNG, override_mips: false, override_bit_depth: 8)
      fourth[0].skipped?.should be_false
      fifth = manifest.execute(manifest_path, override_format: Luster::Format::PNG, override_mips: false, override_bit_depth: 16)
      fifth[0].skipped?.should be_false
      Luster.inspect_file(File.join(out_dir, "hull_normal.png")).bit_depth.should eq(16)
    end
  end

  it "skips hidden directories like .godot and .git during inspection" do
    SpecFixtures.with_temp_dir do |dir|
      visible = File.join(dir, "albedo.png")
      godot_dir = File.join(dir, ".godot", "imported")
      git_dir = File.join(dir, ".git", "assets")
      Dir.mkdir_p(godot_dir)
      Dir.mkdir_p(git_dir)

      Luster.write(visible, Luster::Image.solid(4, 4, 0.5_f32, 0.5_f32, 0.5_f32))
      Luster.write(File.join(godot_dir, "albedo.png"), Luster::Image.solid(4, 4, 0.5_f32, 0.5_f32, 0.5_f32))
      Luster.write(File.join(git_dir, "albedo.png"), Luster::Image.solid(4, 4, 0.5_f32, 0.5_f32, 0.5_f32))

      files = Luster::Inspector.collect_files([dir])
      files.should eq([visible])
    end
  end

  it "emits warnings for ORM overlap, ignored mips on PNG, and multi-set manifest merges" do
    SpecFixtures.with_temp_dir do |dir|
      raw_dir = File.join(dir, "raw")
      out_dir = File.join(dir, "out")
      Dir.mkdir_p(raw_dir)

      orm_path = File.join(raw_dir, "hull_orm.png")
      rough_path = File.join(raw_dir, "hull_roughness.png")
      other_albedo = File.join(raw_dir, "trim_albedo.png")
      Luster.write(orm_path, Luster::Image.solid(4, 4, 1.0_f32, 0.8_f32, 0.0_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(rough_path, Luster::Image.solid(4, 4, 0.2_f32, 0.2_f32, 0.2_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(other_albedo, Luster::Image.solid(4, 4, 0.5_f32, 0.5_f32, 0.5_f32))

      set = Luster::PBR::Set.new("hull", {
        Luster::PBR::Slot::ORM       => orm_path,
        Luster::PBR::Slot::Roughness => rough_path,
      })
      opts = Luster::PBR::CookOptions.new(output_dir: out_dir, format: Luster::Format::PNG, mips: true, emit_material: false)
      cook_res = Luster::PBR::Cooker.cook_set(set, opts)
      cook_res.warnings.any?(&.includes?("Ignoring mips option")).should be_true
      cook_res.warnings.any?(&.includes?("repacking from individual maps")).should be_true

      # Verify repacked ORM used the individual roughness map (~0.2), not the existing ORM (~0.8)
      repacked = Luster.read(File.join(out_dir, "hull_orm.png"), color_space: Luster::ColorSpace::Linear)
      repacked.pixel(0, 0)[1].should be_close(0.2_f32, 0.02_f32)

      # Manifest with multiple sets in one source directory warns in non-strict mode, raises in strict mode
      manifest_path = File.join(dir, "luster.yml")
      File.write(manifest_path, <<-YAML)
        version: 1
        sets:
          - name: combined
            source: raw
            output: out_manifest
        YAML
      manifest = Luster::PBR::Manifest.load(manifest_path)
      merged_res = manifest.execute(manifest_path)
      merged_res[0].warnings.any?(&.includes?("multiple discovered sets")).should be_true

      expect_raises(Luster::ValidationError) do
        manifest.execute(manifest_path, force: true, override_strict: true)
      end
    end
  end

  it "adapts pixel_format per slot color_space and avoids false-positive Godot import warnings on HDR, cubemap, mipmapped KTX2, and 16-bit PNG" do
    SpecFixtures.with_temp_dir do |dir|
      raw_dir = File.join(dir, "raw")
      out_dir = File.join(dir, "out")
      Dir.mkdir_p(raw_dir)

      Luster.write(File.join(raw_dir, "hull_albedo.png"), Luster::Image.solid(4, 4, 0.5_f32, 0.5_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::SRGB))
      Luster.write(File.join(raw_dir, "hull_normal.png"), SpecFixtures.normal_field(4, 4, 0.0_f32, 0.0_f32, 1.0_f32))

      set = Luster::PBR::Detector.discover_sets(raw_dir)[0]
      opts = Luster::PBR::CookOptions.new(
        output_dir: out_dir,
        format: Luster::Format::KTX2,
        pixel_format: Luster::GPUPixelFormat::RGBA8SRGB,
        emit_material: false
      )
      Luster::PBR::Cooker.cook_set(set, opts)

      Luster.read_container(File.join(out_dir, "hull_albedo.ktx2")).pixel_format.should eq(Luster::GPUPixelFormat::RGBA8SRGB)
      Luster.read_container(File.join(out_dir, "hull_normal.ktx2")).pixel_format.should eq(Luster::GPUPixelFormat::RGBA8Unorm)

      # Pre-mipmapped 512x512 KTX2 and 16-bit 512x512 PNG and HDR skybox should not trigger uncompressed_vram / missing_mipmaps
      ktx_path = File.join(out_dir, "premip.ktx2")
      ktx_info = Luster::ImageInfo.new(
        format: Luster::Format::KTX2,
        width: 512,
        height: 512,
        channels: 4,
        bit_depth: 8,
        has_alpha: true,
        file_size: 1024_i64,
        path: ktx_path,
        mip_levels: 10
      )
      File.write(ktx_path, "stub")
      File.write("#{ktx_path}.import", "[params]\ncompress/mode=2\nmipmaps/generate=false\n")
      Luster::Godot::ImportAuditor.audit(ktx_path, ktx_info).should be_empty

      png16_path = File.join(out_dir, "height16.png")
      png16_info = Luster::ImageInfo.new(
        format: Luster::Format::PNG,
        width: 512,
        height: 512,
        channels: 4,
        bit_depth: 16,
        has_alpha: false,
        file_size: 1024_i64,
        path: png16_path,
        mip_levels: 1
      )
      File.write(png16_path, "stub")
      File.write("#{png16_path}.import", "[params]\ncompress/mode=0\nmipmaps/generate=true\n")
      Luster::Godot::ImportAuditor.audit(png16_path, png16_info).should be_empty

      hdr_path = File.join(out_dir, "sky.hdr")
      hdr_info = Luster::ImageInfo.new(
        format: Luster::Format::HDR,
        width: 1024,
        height: 512,
        channels: 3,
        bit_depth: 32,
        has_alpha: false,
        file_size: 4096_i64,
        path: hdr_path,
        mip_levels: 1
      )
      File.write(hdr_path, "stub")
      File.write("#{hdr_path}.import", "[params]\ncompress/mode=0\nmipmaps/generate=false\n")
      Luster::Godot::ImportAuditor.audit(hdr_path, hdr_info).should be_empty
    end
  end

  it "matches Inspector VRAM accounting in Checker and warns on DDS supercompression in Cook" do
    SpecFixtures.with_temp_dir do |dir|
      hdr_path = File.join(dir, "sky.hdr")
      Luster.write(hdr_path, Luster::Image.solid(4, 4, 2.0_f32, 1.0_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::HDR))

      insp = Luster::Inspector.inspect_paths([hdr_path])
      chk = Luster::Checker.run([hdr_path], Luster::Checker::Config.new(vram_format: Luster::VramFormat::RGBA8))
      chk.total_vram_bytes.should eq(insp.total_vram.rgba8_mipmapped_bytes)

      raw_dir = File.join(dir, "raw")
      out_dir = File.join(dir, "out")
      Dir.mkdir_p(raw_dir)
      Luster.write(File.join(raw_dir, "plate_albedo.png"), Luster::Image.solid(4, 4, 0.5_f32, 0.5_f32, 0.5_f32))
      set = Luster::PBR::Detector.discover_sets(raw_dir)[0]
      overrides = Luster::PBR::CookOverrides.new(
        format: Luster::Format::DDS,
        supercompression: Luster::Codec::KTX2::Supercompression::Zlib,
        emit_material: false
      )
      res = Luster::PBR::Cooker.cook_set(set, overrides.to_cook_options(out_dir))
      res.warnings.any?(&.includes?("supercompression")).should be_true
    end
  end

  it "respects png_compression manifest/CLI setting and invalidates cook cache when changed" do
    SpecFixtures.with_temp_dir do |dir|
      raw_dir = File.join(dir, "raw")
      out_dir = File.join(dir, "out")
      Dir.mkdir_p(raw_dir)
      img = Luster::Image.new(32, 32, Luster::ColorSpace::SRGB)
      32.times do |y|
        32.times do |x|
          img.set_pixel(x, y, x.to_f32 / 31.0_f32, y.to_f32 / 31.0_f32, 0.4_f32, 1.0_f32)
        end
      end
      Luster.write(File.join(raw_dir, "crate_albedo.png"), img)

      stdout = IO::Memory.new
      stderr = IO::Memory.new
      code1 = Luster::CLI.run(["cook", raw_dir, "-o", out_dir, "--no-material", "--png-compression", "none"], stdout, stderr)
      code1.should eq(0)
      none_size = File.size(File.join(out_dir, "crate_albedo.png"))

      # Cache hit with same compression preset
      stdout2 = IO::Memory.new
      code2 = Luster::CLI.run(["cook", raw_dir, "-o", out_dir, "--no-material", "--png-compression", "none"], stdout2, stderr)
      code2.should eq(0)
      stdout2.to_s.should contain("SKIP (cached)")

      # Switching compression preset invalidates cache and shrinks output
      stdout3 = IO::Memory.new
      code3 = Luster::CLI.run(["cook", raw_dir, "-o", out_dir, "--no-material", "--png-compression", "best"], stdout3, stderr)
      code3.should eq(0)
      stdout3.to_s.should contain("COOKED")
      best_size = File.size(File.join(out_dir, "crate_albedo.png"))
      best_size.should be < none_size
    end
  end

  it "parses ktx2_rdo in manifest and includes it in CookOptions signature" do
    yaml = <<-YAML
      version: 1
      defaults:
        format: ktx2
        ktx2_mode: uastc
        ktx2_rdo: false
      YAML
    SpecFixtures.with_temp_dir do |dir|
      manifest_path = File.join(dir, "luster.yml")
      File.write(manifest_path, yaml)
      manifest = Luster::PBR::Manifest.load(manifest_path)
      opts, _ = manifest.resolve_options_for(File.join(dir, "hull_albedo.png"), Luster::PBR::CookOverrides.new, dir)
      opts.ktx2_rdo?.should be_false
      opts.options_signature.should contain("ktx2_rdo=false")

      default_opts = Luster::PBR::CookOptions.new
      default_opts.ktx2_rdo?.should be_true
      default_opts.options_signature.should contain("ktx2_rdo=true")
      opts.options_signature.should_not eq(default_opts.options_signature)
    end
  end
end
