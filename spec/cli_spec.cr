require "./spec_helper"
require "json"

private def run_bin(bin_path : String, args : Array(String)) : {Int32, String, String}
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(bin_path, args: args, output: stdout, error: stderr)
  {status.exit_code, stdout.to_s, stderr.to_s}
end

describe "luster CLI integration" do
  bin_path = File.expand_path("../bin/luster", __DIR__)

  before_all do
    unless File::Info.executable?(bin_path)
      status = Process.run("shards", args: ["build", "--no-debug"])
      raise "Failed to build bin/luster" unless status.success?
    end
  end

  it "runs inspect --json and check with deterministic exit codes (0, 1, 2)" do
    SpecFixtures.with_temp_dir do |dir|
      tex_path = File.join(dir, "albedo.png")
      Luster.write(tex_path, Luster::Image.solid(16, 16, 0.5_f32, 0.5_f32, 0.5_f32))

      code, out_s, _ = run_bin(bin_path, ["inspect", tex_path, "--json"])
      code.should eq(0)
      parsed = JSON.parse(out_s)
      parsed["files"].as_a.size.should eq(1)
      parsed["files"][0]["width"].as_i.should eq(16)
      parsed["files"][0]["vram"]["bc7_bytes"].as_i64.should be > 0_i64

      # Check passing
      ok_code, _, _ = run_bin(bin_path, ["check", tex_path, "--max-size", "32", "--pot"])
      ok_code.should eq(0)

      # Check budget violation -> exit code 2
      fail_code, fail_out, _ = run_bin(bin_path, ["check", tex_path, "--max-size", "8", "--json"])
      fail_code.should eq(2)
      JSON.parse(fail_out)["passed"].as_bool.should be_false

      # Check bad usage -> exit code 1
      err_code, _, _ = run_bin(bin_path, ["check"])
      err_code.should eq(1)
    end
  end

  it "executes pack, normal, resize, bleed, and cook subcommands end-to-end" do
    SpecFixtures.with_temp_dir do |dir|
      raw_dir = File.join(dir, "raw")
      out_dir = File.join(dir, "godot", "assets")
      godot_root = File.join(dir, "godot")
      Dir.mkdir_p(raw_dir)
      Dir.mkdir_p(out_dir)

      ao_path = File.join(raw_dir, "crate_ao.png")
      gloss_path = File.join(raw_dir, "crate_gloss.png")
      metal_path = File.join(raw_dir, "crate_metal.png")
      albedo_path = File.join(raw_dir, "crate_albedo.png")
      height_path = File.join(raw_dir, "crate_height.png")

      Luster.write(ao_path, Luster::Image.solid(16, 16, 0.8_f32, 0.8_f32, 0.8_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(gloss_path, Luster::Image.solid(16, 16, 0.6_f32, 0.6_f32, 0.6_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(metal_path, Luster::Image.solid(16, 16, 0.1_f32, 0.1_f32, 0.1_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(albedo_path, SpecFixtures.alpha_cutout(16, 16))
      Luster.write(height_path, SpecFixtures.height_ramp(16, 16))

      orm_out = File.join(dir, "packed_orm.png")
      code, _, _ = run_bin(bin_path, ["pack", "--orm", "--ao", ao_path, "--gloss", gloss_path, "--metal", metal_path, "-o", orm_out])
      code.should eq(0)
      File.file?(orm_out).should be_true

      nrm_out = File.join(dir, "normal.png")
      code, _, _ = run_bin(bin_path, ["normal", height_path, "--from-height", "--strength", "2.0", "--filter", "scharr", "-o", nrm_out])
      code.should eq(0)
      File.file?(nrm_out).should be_true

      resized_out = File.join(dir, "resized.png")
      code, _, _ = run_bin(bin_path, ["resize", albedo_path, "--max-size", "8", "--bleed", "-o", resized_out])
      code.should eq(0)
      Luster.inspect_file(resized_out).width.should eq(8)

      bled_out = File.join(dir, "bled.png")
      code, _, _ = run_bin(bin_path, ["bleed", albedo_path, "--radius", "2", "-o", bled_out])
      code.should eq(0)
      File.file?(bled_out).should be_true

      code, _, _ = run_bin(bin_path, ["cook", raw_dir, "-o", out_dir, "--target", "godot4", "--res-root", godot_root, "--max-size", "8"])
      code.should eq(0)
      File.file?(File.join(out_dir, "crate_albedo.png")).should be_true
      File.file?(File.join(out_dir, "crate_orm.png")).should be_true
      File.file?(File.join(out_dir, "crate_normal.png")).should be_true
      File.file?(File.join(out_dir, "crate.tres")).should be_true
    end
  end

  it "executes mips, sky/cube, and inspect --json on HDR, KTX2, and DDS end-to-end" do
    SpecFixtures.with_temp_dir do |dir|
      hdr_path = File.join(dir, "nebula.hdr")
      hdr_img = Luster::Image.solid(32, 16, 6.0_f32, 2.0_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::HDR)
      Luster.write(hdr_path, hdr_img)

      # mips -> KTX2 with zlib supercompression
      ktx_mips_path = File.join(dir, "nebula_mips.ktx2")
      code, _, _ = run_bin(bin_path, ["mips", hdr_path, "-o", ktx_mips_path, "--supercompression", "zlib"])
      code.should eq(0)
      File.file?(ktx_mips_path).should be_true

      # mips -> horizontal preview strip
      strip_path = File.join(dir, "nebula_strip.png")
      code, _, _ = run_bin(bin_path, ["mips", hdr_path, "--strip", "-o", strip_path])
      code.should eq(0)
      Luster.inspect_file(strip_path).width.should eq(32 + 16 + 8 + 4 + 2 + 1)

      # sky -> 6-face mipmapped KTX2 cubemap
      sky_ktx_path = File.join(dir, "nebula_sky.ktx2")
      code, _, _ = run_bin(bin_path, ["sky", hdr_path, "--to", "cubemap", "--face-size", "8", "--mips", "--pixel-format", "rgba16f", "--supercompression", "zlib", "-o", sky_ktx_path])
      code.should eq(0)
      File.file?(sky_ktx_path).should be_true

      # inspect --json on cubemap reports 6 faces, 4 mips, and 6x VRAM
      code, out_s, _ = run_bin(bin_path, ["inspect", sky_ktx_path, "--json"])
      code.should eq(0)
      parsed = JSON.parse(out_s)
      entry = parsed["files"][0]
      entry["format"].as_s.should eq("ktx2")
      entry["face_count"].as_i.should eq(6)
      entry["mip_levels"].as_i.should eq(4)
      entry["supercompression"].as_s.should eq("zlib")

      # cube alias -> equirectangular PNG with exposure & ACES tonemap
      preview_path = File.join(dir, "nebula_preview.png")
      code, _, _ = run_bin(bin_path, ["cube", sky_ktx_path, "--to", "equirect", "--exposure", "-1.0", "--tonemap", "aces", "-o", preview_path])
      code.should eq(0)
      prev_info = Luster.inspect_file(preview_path)
      prev_info.width.should eq(32)
      prev_info.height.should eq(16)

      # sky -> DDS cubemap
      sky_dds_path = File.join(dir, "nebula_sky.dds")
      code, _, _ = run_bin(bin_path, ["sky", hdr_path, "--to", "cubemap", "--face-size", "8", "--mips", "-o", sky_dds_path])
      code.should eq(0)
      dds_info = Luster.inspect_file(sky_dds_path)
      dds_info.format.should eq(Luster::Format::DDS)
      dds_info.face_count.should eq(6)
      dds_info.mip_levels.should eq(4)
    end
  end

  it "applies cook manifest overrides, recursive directory mode, and handles File::Error cleanly" do
    SpecFixtures.with_temp_dir do |dir|
      raw_dir = File.join(dir, "raw")
      sub_dir = File.join(raw_dir, "nested")
      out_dir = File.join(dir, "out")
      proj_dir = File.join(dir, "godot")
      Dir.mkdir_p(sub_dir)
      Dir.mkdir_p(proj_dir)

      Luster.write(File.join(sub_dir, "crate_albedo.png"), Luster::Image.solid(16, 16, 0.7_f32, 0.7_f32, 0.7_f32))

      # Directory recursive mode via CLI
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      code = Luster::CLI.run(["cook", raw_dir, "-o", out_dir, "--recursive", "--max-size", "8"], stdout, stderr)
      code.should eq(0)
      File.file?(File.join(out_dir, "nested", "crate_albedo.png")).should be_true

      # Manifest overrides (--no-material, --filter)
      manifest_path = File.join(dir, "luster.yml")
      File.write(manifest_path, <<-YAML)
        version: 1
        target: godot4
        res_root: godot
        defaults:
          emit_material: true
        sets:
          - name: crate
            source: raw/nested
            output: godot/cooked
        YAML

      stdout.clear
      stderr.clear
      code = Luster::CLI.run(["cook", manifest_path, "--no-material", "--filter", "bilinear", "--max-size", "8"], stdout, stderr)
      code.should eq(0)
      File.file?(File.join(proj_dir, "cooked", "crate_albedo.png")).should be_true
      File.file?(File.join(proj_dir, "cooked", "crate.tres")).should be_false

      # Unwritable path (output path points inside a regular file) returns exit code 1 without raw backtrace
      blocker = File.join(dir, "blocker")
      File.write(blocker, "not a directory")
      stdout.clear
      stderr.clear
      err_code = Luster::CLI.run(["bleed", File.join(sub_dir, "crate_albedo.png"), "-o", File.join(blocker, "out.png")], stdout, stderr)
      err_code.should eq(1)
      stderr.to_s.should start_with("Error:")

      # CLI cook with --format ktx2 --mips --supercompression zlib
      ktx_out = File.join(dir, "ktx_out")
      stdout.clear
      stderr.clear
      ktx_code = Luster::CLI.run(["cook", sub_dir, "-o", ktx_out, "--format", "ktx2", "--mips", "--supercompression", "zlib"], stdout, stderr)
      ktx_code.should eq(0)
      ktx_info = Luster.inspect_file(File.join(ktx_out, "crate_albedo.ktx2"))
      ktx_info.format.should eq(Luster::Format::KTX2)
      ktx_info.mip_levels.should eq(5)
      ktx_info.supercompression.should eq("zlib")

      # CLI normal with --from-height --bit-depth 16
      height_in = File.join(dir, "height.png")
      nrm16_out = File.join(dir, "normal16.png")
      Luster.write(height_in, SpecFixtures.height_ramp(8, 8), bit_depth: 16)
      stdout.clear
      stderr.clear
      nrm_code = Luster::CLI.run(["normal", height_in, "--from-height", "--bit-depth", "16", "-o", nrm16_out], stdout, stderr)
      nrm_code.should eq(0)
      Luster.inspect_file(nrm16_out).bit_depth.should eq(16)
    end
  end

  it "covers custom pack swizzle, normal flip/blend/renormalize, sky cross/dir, and ignored-flag warnings" do
    SpecFixtures.with_temp_dir do |dir|
      src_img = Luster::Image.solid(4, 4, 0.2_f32, 0.6_f32, 0.8_f32, 1.0_f32, Luster::ColorSpace::Linear)
      src_path = File.join(dir, "src.png")
      Luster.write(src_path, src_img)

      # Custom pack swizzle with invert-g and non-square --size 8x4
      packed_out = File.join(dir, "packed.png")
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      code = Luster::CLI.run(["pack", "--r", "#{src_path}:r", "--g", "0.25", "--invert-g", "--b", "#{src_path}:b", "--size", "8x4", "-o", packed_out], stdout, stderr)
      code.should eq(0)
      packed_img = Luster.read(packed_out, color_space: Luster::ColorSpace::Linear)
      packed_img.width.should eq(8)
      packed_img.height.should eq(4)
      packed_img.pixel(0, 0)[1].should be_close(0.75_f32, 0.02_f32)

      # Normal CLI: --flip-y, --blend-detail, --renormalize
      base_nrm_path = File.join(dir, "base_nrm.png")
      detail_nrm_path = File.join(dir, "detail_nrm.png")
      nrm_out = File.join(dir, "out_nrm.png")
      Luster.write(base_nrm_path, SpecFixtures.normal_field(4, 4, 0.0_f32, 0.4_f32, 0.9_f32))
      Luster.write(detail_nrm_path, SpecFixtures.normal_field(4, 4, 0.0_f32, 0.0_f32, 1.0_f32))

      stdout.clear
      stderr.clear
      code = Luster::CLI.run(["normal", base_nrm_path, "--flip-y", "--blend-detail", detail_nrm_path, "--renormalize", "-o", nrm_out], stdout, stderr)
      code.should eq(0)
      nrm_res = Luster.read(nrm_out, color_space: Luster::ColorSpace::Linear)
      nrm_res.pixel(1, 1)[1].should be < 0.5_f32

      # Mips --strip to PNG with --pixel-format warns on ignored flag
      strip_out = File.join(dir, "strip.png")
      stdout.clear
      stderr.clear
      code = Luster::CLI.run(["mips", src_path, "--strip", "--pixel-format", "rgba16f", "-o", strip_out], stdout, stderr)
      code.should eq(0)
      stderr.to_s.should contain("Warning:")

      # Sky: equirect -> cross (--mips warns) -> cubemap dir (*_px..nz) -> equirect from dir
      equi_in = File.join(dir, "equi.png")
      cross_out = File.join(dir, "cross.png")
      faces_dir = File.join(dir, "faces")
      equi_back = File.join(dir, "equi_back.png")
      Luster.write(equi_in, Luster::Image.solid(16, 8, 0.3_f32, 0.5_f32, 0.7_f32))

      stdout.clear
      stderr.clear
      code = Luster::CLI.run(["sky", equi_in, "--to", "cross", "--face-size", "4", "--mips", "-o", cross_out], stdout, stderr)
      code.should eq(0)
      stderr.to_s.should contain("Warning:")
      Luster.inspect_file(cross_out).width.should eq(16)
      Luster.inspect_file(cross_out).height.should eq(12)

      stdout.clear
      stderr.clear
      code = Luster::CLI.run(["sky", cross_out, "--to", "cubemap", "-o", faces_dir], stdout, stderr)
      code.should eq(0)
      File.file?(File.join(faces_dir, "cross_px.png")).should be_true
      File.file?(File.join(faces_dir, "cross_nz.png")).should be_true

      stdout.clear
      stderr.clear
      code = Luster::CLI.run(["sky", faces_dir, "--to", "equirect", "--width", "16", "--height", "8", "-o", equi_back], stdout, stderr)
      code.should eq(0)
      Luster.inspect_file(equi_back).width.should eq(16)

      # Pack rejects stray positional arguments
      stdout.clear
      stderr.clear
      bad_pack = Luster::CLI.run(["pack", src_path, "-o", File.join(dir, "bad_pack.png")], stdout, stderr)
      bad_pack.should eq(1)
      stderr.to_s.should contain("unexpected positional argument")

      # Mips warns when --supercompression zlib is paired with DDS
      stdout.clear
      stderr.clear
      dds_mip_code = Luster::CLI.run(["mips", src_path, "--supercompression", "zlib", "-o", File.join(dir, "out.dds")], stdout, stderr)
      dds_mip_code.should eq(0)
      stderr.to_s.should contain("ignored for dds")

      # Sky warns on ignored container flags for equirect PNG output
      stdout.clear
      stderr.clear
      sky_warn_code = Luster::CLI.run(["sky", faces_dir, "--to", "equirect", "--mips", "--pixel-format", "rgba16f", "-o", File.join(dir, "warn_equi.png")], stdout, stderr)
      sky_warn_code.should eq(0)
      stderr.to_s.should contain("Warning:")
    end
  end

  it "supports --lossless and --lossy WebP flags across CLI commands and reports lossless in inspect" do
    SpecFixtures.with_temp_dir do |dir|
      src_img = Luster::Image.new(32, 32, Luster::ColorSpace::SRGB)
      32.times do |y|
        32.times do |x|
          src_img.set_pixel(x, y, x / 31.0_f32, y / 31.0_f32, 0.5_f32, 1.0_f32)
        end
      end
      src_path = File.join(dir, "grad.png")
      Luster.write(src_path, src_img)

      # --lossless with quality 80 still forces VP8L lossless
      ll_out = File.join(dir, "resized_lossless.webp")
      code, _, _ = run_bin(bin_path, ["resize", src_path, "--width", "16", "--height", "16", "--format", "webp", "--quality", "80", "--lossless", "-o", ll_out])
      code.should eq(0)

      code, json_out, _ = run_bin(bin_path, ["inspect", ll_out, "--json"])
      code.should eq(0)
      parsed = JSON.parse(json_out)
      parsed["files"][0]["lossless"].as_bool.should be_true

      code, table_out, _ = run_bin(bin_path, ["inspect", ll_out])
      code.should eq(0)
      table_out.should contain("WEBP(lossless)")

      if Luster::Codec::WebP.cwebp_available?
        # resize, pack, bleed, normal, cook, sky with --lossy
        lossy_resize = File.join(dir, "resized_lossy.webp")
        code, _, _ = run_bin(bin_path, ["resize", src_path, "--width", "16", "--height", "16", "--format", "webp", "--quality", "85", "--lossy", "-o", lossy_resize])
        code.should eq(0)
        Luster.inspect_file(lossy_resize).lossless?.should be_false

        code, lossy_table, _ = run_bin(bin_path, ["inspect", lossy_resize])
        code.should eq(0)
        lossy_table.should contain("WEBP(lossy)")

        lossy_pack = File.join(dir, "packed_lossy.webp")
        code, _, _ = run_bin(bin_path, ["pack", "--r", "#{src_path}:r", "--g", "#{src_path}:g", "--b", "#{src_path}:b", "--format", "webp", "--lossy", "-o", lossy_pack])
        code.should eq(0)
        Luster.inspect_file(lossy_pack).lossless?.should be_false

        lossy_bleed = File.join(dir, "bled_lossy.webp")
        code, _, _ = run_bin(bin_path, ["bleed", src_path, "--format", "webp", "--lossy", "-o", lossy_bleed])
        code.should eq(0)
        Luster.inspect_file(lossy_bleed).lossless?.should be_false

        lossy_normal = File.join(dir, "normal_lossy.webp")
        code, _, _ = run_bin(bin_path, ["normal", src_path, "--renormalize", "--format", "webp", "--lossy", "-o", lossy_normal])
        code.should eq(0)
        Luster.inspect_file(lossy_normal).lossless?.should be_false

        raw_dir = File.join(dir, "cook_raw")
        cook_out = File.join(dir, "cook_out")
        Dir.mkdir_p(raw_dir)
        File.copy(src_path, File.join(raw_dir, "panel_albedo.png"))
        code, _, _ = run_bin(bin_path, ["cook", raw_dir, "-o", cook_out, "--format", "webp", "--quality", "85", "--lossy"])
        code.should eq(0)
        Luster.inspect_file(File.join(cook_out, "panel_albedo.webp")).lossless?.should be_false

        equi_in = File.join(dir, "equi.png")
        Luster.write(equi_in, Luster::Image.solid(16, 8, 0.4_f32, 0.5_f32, 0.6_f32))
        sky_cross = File.join(dir, "sky_cross.webp")
        code, _, _ = run_bin(bin_path, ["sky", equi_in, "--to", "cross", "--face-size", "4", "--format", "webp", "--lossy", "-o", sky_cross])
        code.should eq(0)
        Luster.inspect_file(sky_cross).lossless?.should be_false
      end
    end
  end
end
