require "./spec_helper"

describe "Luster::Target::UE5" do
  it "parses, labels, and round-trips through JSON" do
    target = Luster::Target.parse("ue5")
    target.ue5?.should be_true
    target.godot4?.should be_false
    target.label.should eq("ue5")
    Luster::Target.parse("UE5").should eq(Luster::Target::UE5)

    json = target.to_json
    json.should eq(%("ue5"))
    Luster::Target.from_json(json).should eq(Luster::Target::UE5)
  end

  it "outputs DirectX (-Y green) normals and skips .tres emission under Target::UE5" do
    SpecFixtures.with_temp_dir do |dir|
      src_gl = File.join(dir, "src_gl")
      src_dx = File.join(dir, "src_dx")
      src_h = File.join(dir, "src_h")
      Dir.mkdir_p(src_gl)
      Dir.mkdir_p(src_dx)
      Dir.mkdir_p(src_h)

      # Uniform tilted GL normal with positive Y (green > 0.5)
      gl_img = SpecFixtures.normal_field(8, 8, 0.0_f32, 0.6_f32, 0.8_f32)
      Luster.write(File.join(src_gl, "brick_albedo.png"), SpecFixtures.checkerboard(8, 8), format: Luster::Format::PNG)
      Luster.write(File.join(src_gl, "brick_normal.png"), gl_img, format: Luster::Format::PNG)

      # DX normal input
      Luster.write(File.join(src_dx, "stone_normal_dx.png"), gl_img, format: Luster::Format::PNG)

      # Height ramp for height-to-normal comparison
      ramp = SpecFixtures.height_ramp(16, 16, vertical: true)
      Luster.write(File.join(src_h, "tile_height.png"), ramp, format: Luster::Format::PNG)

      # 1. GL normal with Auto -> flipped to DX for UE5, no .tres
      out_gl_auto = File.join(dir, "out_gl_auto")
      set_gl = Luster::PBR::Detector.discover_sets(src_gl).first
      opts_gl_auto = Luster::PBR::CookOptions.new(
        output_dir: out_gl_auto,
        target: Luster::Target::UE5,
        res_root: dir,
        normal_convention: Luster::PBR::NormalConvention::Auto,
        emit_material: true
      )
      res_gl_auto = Luster::PBR::Cooker.cook_set(set_gl, opts_gl_auto)
      res_gl_auto.outputs.any?(&.ends_with?(".tres")).should be_false
      in_g = Luster.read(File.join(src_gl, "brick_normal.png"), color_space: Luster::ColorSpace::Linear).pixel(4, 4)[1]
      out_g_auto = Luster.read(File.join(out_gl_auto, "brick_normal.png"), color_space: Luster::ColorSpace::Linear).pixel(4, 4)[1]
      out_g_auto.should be_close(1.0_f32 - in_g, 0.02_f32)

      # 2. GL normal with explicit GL -> still flipped to DX for UE5
      out_gl_explicit = File.join(dir, "out_gl_explicit")
      opts_gl_explicit = Luster::PBR::CookOptions.new(
        output_dir: out_gl_explicit,
        target: Luster::Target::UE5,
        normal_convention: Luster::PBR::NormalConvention::GL,
        emit_material: false
      )
      Luster::PBR::Cooker.cook_set(set_gl, opts_gl_explicit)
      out_g_gl = Luster.read(File.join(out_gl_explicit, "brick_normal.png"), color_space: Luster::ColorSpace::Linear).pixel(4, 4)[1]
      out_g_gl.should be_close(1.0_f32 - in_g, 0.02_f32)

      # 3. GL normal slot explicitly marked DX -> NOT flipped for UE5
      out_gl_marked_dx = File.join(dir, "out_gl_marked_dx")
      opts_gl_marked_dx = Luster::PBR::CookOptions.new(
        output_dir: out_gl_marked_dx,
        target: Luster::Target::UE5,
        normal_convention: Luster::PBR::NormalConvention::DX,
        emit_material: false
      )
      Luster::PBR::Cooker.cook_set(set_gl, opts_gl_marked_dx)
      out_g_dx = Luster.read(File.join(out_gl_marked_dx, "brick_normal.png"), color_space: Luster::ColorSpace::Linear).pixel(4, 4)[1]
      out_g_dx.should be_close(in_g, 0.02_f32)

      # 4. DX normal input with Auto/DX -> NOT flipped for UE5; with GL -> flipped
      set_dx = Luster::PBR::Detector.discover_sets(src_dx).first
      out_dx_auto = File.join(dir, "out_dx_auto")
      Luster::PBR::Cooker.cook_set(set_dx, Luster::PBR::CookOptions.new(
        output_dir: out_dx_auto,
        target: Luster::Target::UE5,
        normal_convention: Luster::PBR::NormalConvention::Auto,
        emit_material: false
      ))
      Luster.read(File.join(out_dx_auto, "stone_normal.png"), color_space: Luster::ColorSpace::Linear).pixel(4, 4)[1].should be_close(in_g, 0.02_f32)

      out_dx_gl = File.join(dir, "out_dx_gl")
      Luster::PBR::Cooker.cook_set(set_dx, Luster::PBR::CookOptions.new(
        output_dir: out_dx_gl,
        target: Luster::Target::UE5,
        normal_convention: Luster::PBR::NormalConvention::GL,
        emit_material: false
      ))
      Luster.read(File.join(out_dx_gl, "stone_normal.png"), color_space: Luster::ColorSpace::Linear).pixel(4, 4)[1].should be_close(1.0_f32 - in_g, 0.02_f32)

      # 5. Height-to-normal under UE5 has inverted green channel compared to Godot4
      set_h = Luster::PBR::Detector.discover_sets(src_h).first
      out_h_godot = File.join(dir, "out_h_godot")
      out_h_ue5 = File.join(dir, "out_h_ue5")
      Luster::PBR::Cooker.cook_set(set_h, Luster::PBR::CookOptions.new(output_dir: out_h_godot, target: Luster::Target::Godot4, emit_material: false))
      Luster::PBR::Cooker.cook_set(set_h, Luster::PBR::CookOptions.new(output_dir: out_h_ue5, target: Luster::Target::UE5, emit_material: false))
      godot_g = Luster.read(File.join(out_h_godot, "tile_normal.png"), color_space: Luster::ColorSpace::Linear).pixel(8, 8)[1]
      ue5_g = Luster.read(File.join(out_h_ue5, "tile_normal.png"), color_space: Luster::ColorSpace::Linear).pixel(8, 8)[1]
      ue5_g.should be_close(1.0_f32 - godot_g, 0.02_f32)
    end
  end
end
