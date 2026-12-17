require "./spec_helper"
require "json"

private def run_bin_cmd(bin_path : String, args : Array(String)) : {Int32, String, String}
  stdout = IO::Memory.new
  stderr = IO::Memory.new
  status = Process.run(bin_path, args: args, output: stdout, error: stderr)
  {status.exit_code, stdout.to_s, stderr.to_s}
end

private def max_normal_length_deviation(img : Luster::Image) : Float32
  max_dev = 0.0_f32
  img.height.times do |y|
    img.width.times do |x|
      r, g, b, _ = img.pixel(x, y)
      nx = r * 2.0_f32 - 1.0_f32
      ny = g * 2.0_f32 - 1.0_f32
      nz = b * 2.0_f32 - 1.0_f32
      len = Math.sqrt(nx * nx + ny * ny + nz * nz)
      dev = (len - 1.0_f32).abs
      max_dev = dev if dev > max_dev
    end
  end
  max_dev
end

describe "PNG decode limits, partial PBR sets, normal renormalization/height-to-normal, and HDR skyboxes" do
  bin_path = File.expand_path("../bin/luster", __DIR__)

  it "decodes high-ratio sparse and flat 2048x2048 PNGs without false-positive bomb errors" do
    SpecFixtures.with_temp_dir do |dir|
      # Flat 2048x2048 RGBA metallic map compressed with zlib level 9 (~16MB raw -> <16KB PNG, >1000:1 ratio)
      flat_path = File.join(dir, "hull_metallic.png")
      ihdr = IO::Memory.new
      IO::ByteFormat::BigEndian.encode(2048_u32, ihdr)
      IO::ByteFormat::BigEndian.encode(2048_u32, ihdr)
      ihdr.write_byte(8_u8)
      ihdr.write_byte(6_u8)
      ihdr.write_byte(0_u8)
      ihdr.write_byte(0_u8)
      ihdr.write_byte(0_u8)

      raw_row = Bytes.new(1 + 2048 * 4, 0_u8)
      idat_io = IO::Memory.new
      Compress::Zlib::Writer.open(idat_io, level: Compress::Zlib::BEST_COMPRESSION) do |writer|
        2048.times { writer.write(raw_row) }
      end

      png_io = IO::Memory.new
      png_io.write(Luster::Codec::PNG_MAGIC)
      { {"IHDR", ihdr.to_slice}, {"IDAT", idat_io.to_slice}, {"IEND", Bytes.empty} }.each do |tag, payload|
        IO::ByteFormat::BigEndian.encode(payload.size.to_u32, png_io)
        tag_bytes = tag.to_slice
        png_io.write(tag_bytes)
        png_io.write(payload) unless payload.empty?
        crc = Digest::CRC32.checksum(tag_bytes)
        crc = Digest::CRC32.update(payload, crc) unless payload.empty?
        IO::ByteFormat::BigEndian.encode(crc, png_io)
      end
      File.write(flat_path, png_io.to_slice)

      # Sparse 2048x2048 emissive mask with a small 16x16 lit patch
      sparse_img = Luster::Image.solid(2048, 2048, 0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32, Luster::ColorSpace::SRGB)
      (100...116).each do |y|
        (100...116).each do |x|
          sparse_img.set_pixel(x, y, 0.9_f32, 0.6_f32, 0.1_f32, 1.0_f32)
        end
      end
      sparse_path = File.join(dir, "hull_emissive.png")
      Luster.write(sparse_path, sparse_img, png_compression: Luster::PngCompression::Best)

      raw_decoded_bytes = 2048_i64 * 2048_i64 * 4_i64
      flat_ratio = raw_decoded_bytes.to_f64 / File.size(flat_path).to_f64
      flat_ratio.should be > 1000.0

      # Direct library decode + read succeed cleanly
      decoded_flat = Luster.read(flat_path, color_space: Luster::ColorSpace::Linear)
      decoded_flat.width.should eq(2048)
      decoded_flat.height.should eq(2048)

      decoded_sparse = Luster.read(sparse_path, color_space: Luster::ColorSpace::SRGB)
      decoded_sparse.pixel(105, 105)[0].should be > 0.8_f32

      # CLI check and cook succeed on the high-ratio PNGs
      chk_code, _, chk_err = run_bin_cmd(bin_path, ["check", flat_path, sparse_path, "--check-pbr-channels"])
      (chk_code == 0 || chk_code == 2).should be_true, "unexpected check error: #{chk_err}"

      out_dir = File.join(dir, "cooked")
      cook_code, _, cook_err = run_bin_cmd(bin_path, ["cook", dir, "-o", out_dir, "--max-size", "256", "--no-material"])
      cook_code.should eq(0), "stderr: #{cook_err}"
      Luster.inspect_file(File.join(out_dir, "hull_orm.png")).width.should eq(256)
      Luster.inspect_file(File.join(out_dir, "hull_emissive.png")).width.should eq(256)
    end
  end

  it "enforces configurable --max-pixels and --max-decoded-mb limits before allocating huge buffers" do
    SpecFixtures.with_temp_dir do |dir|
      img_path = File.join(dir, "panel_albedo.png")
      Luster.write(img_path, Luster::Image.solid(256, 256, 0.4_f32, 0.5_f32, 0.6_f32))

      # Exceeds --max-pixels 10000 -> fails cleanly with exit code 1
      bad_px_code, _, bad_px_err = run_bin_cmd(bin_path, ["resize", img_path, "-o", File.join(dir, "out1.png"), "--max-size", "64", "--max-pixels", "10000"])
      bad_px_code.should eq(1)
      bad_px_err.should contain("max-pixels")

      # Global pre-subcommand flag works too and higher limit passes
      ok_px_code, _, ok_px_err = run_bin_cmd(bin_path, ["--max-pixels", "100000", "resize", img_path, "-o", File.join(dir, "out2.png"), "--max-size", "64"])
      ok_px_code.should eq(0), "stderr: #{ok_px_err}"

      # Exceeds --max-decoded-mb 1 on a 1024x1024 RGBA PNG (~4 MB decoded)
      big_path = File.join(dir, "big_albedo.png")
      SpecFixtures.write_rgba_png(big_path, 1024, 1024, 128_u8, 128_u8, 128_u8, 255_u8)
      bad_mb_code, _, bad_mb_err = run_bin_cmd(bin_path, ["bleed", big_path, "-o", File.join(dir, "bled.png"), "--max-decoded-mb", "1"])
      bad_mb_code.should eq(1)
      bad_mb_err.should contain("max-decoded-mb")

      ok_mb_code, _, ok_mb_err = run_bin_cmd(bin_path, ["bleed", big_path, "-o", File.join(dir, "bled.png"), "--max-decoded-mb", "16"])
      ok_mb_code.should eq(0), "stderr: #{ok_mb_err}"

      # Crafted 30000x30000 PNG IHDR (tiny truncated payload) is rejected immediately by DecodeLimits
      ihdr = IO::Memory.new
      IO::ByteFormat::BigEndian.encode(30_000_u32, ihdr)
      IO::ByteFormat::BigEndian.encode(30_000_u32, ihdr)
      ihdr.write_byte(8_u8)
      ihdr.write_byte(6_u8)
      ihdr.write_byte(0_u8)
      ihdr.write_byte(0_u8)
      ihdr.write_byte(0_u8)
      fake_png = IO::Memory.new
      fake_png.write(Luster::Codec::PNG_MAGIC)
      IO::ByteFormat::BigEndian.encode(13_u32, fake_png)
      fake_png.write("IHDR".to_slice)
      fake_png.write(ihdr.to_slice)
      IO::ByteFormat::BigEndian.encode(0_u32, fake_png)

      expect_raises(Luster::FormatError, /max-pixels|max-decoded-mb/) do
        Luster.decode(fake_png.to_slice)
      end
    end
  end

  it "cooks partial PBR sets cleanly and respects glob rules and local .luster.yml folder overrides" do
    SpecFixtures.with_temp_dir do |dir|
      raw_dir = File.join(dir, "raw")
      full_dir = File.join(raw_dir, "props", "crate")
      parallax_dir = File.join(raw_dir, "atlases", "rooms")
      decal_dir = File.join(raw_dir, "decals")
      FileUtils.mkdir_p(full_dir)
      FileUtils.mkdir_p(parallax_dir)
      FileUtils.mkdir_p(decal_dir)

      # 1. Full set
      Luster.write(File.join(full_dir, "crate_albedo.png"), Luster::Image.solid(32, 32, 0.7_f32, 0.5_f32, 0.4_f32))
      Luster.write(File.join(full_dir, "crate_roughness.png"), Luster::Image.solid(32, 32, 0.6_f32, 0.6_f32, 0.6_f32, 1.0_f32, Luster::ColorSpace::Linear))
      Luster.write(File.join(full_dir, "crate_normal.png"), SpecFixtures.normal_field(32, 32, 0.0_f32, 0.0_f32, 1.0_f32))

      # 2. Partial parallax room atlas: only albedo + emissive, with local .luster.yml opting out of .tres and setting max_size: 16
      Luster.write(File.join(parallax_dir, "interior_albedo.png"), Luster::Image.solid(32, 32, 0.5_f32, 0.5_f32, 0.5_f32))
      Luster.write(File.join(parallax_dir, "interior_emissive.png"), Luster::Image.solid(32, 32, 0.9_f32, 0.7_f32, 0.2_f32))
      local_cfg = File.join(parallax_dir, ".luster.yml")
      File.write(local_cfg, <<-YAML)
        emit_material: false
        max_size: 16
        YAML

      # 3. Albedo-only decal: keeps .tres (albedo-only) when not opted out
      Luster.write(File.join(decal_dir, "scorch_albedo.png"), SpecFixtures.alpha_cutout(32, 32))

      godot_root = File.join(dir, "godot")
      out_dir = File.join(godot_root, "textures")
      Dir.mkdir_p(out_dir)

      code, _, err_s = run_bin_cmd(bin_path, [
        "cook", raw_dir, "-o", out_dir, "-r",
        "--target", "godot4", "--res-root", godot_root, "--max-size", "32",
      ])
      code.should eq(0), "stderr: #{err_s}"

      # Full set has albedo, orm, normal, .tres
      File.file?(File.join(out_dir, "props", "crate", "crate_albedo.png")).should be_true
      File.file?(File.join(out_dir, "props", "crate", "crate_orm.png")).should be_true
      File.file?(File.join(out_dir, "props", "crate", "crate_normal.png")).should be_true
      File.file?(File.join(out_dir, "props", "crate", "crate.tres")).should be_true

      # Partial parallax atlas has ONLY albedo + emissive, downscaled to 16 by local .luster.yml, NO orm/normal/tres
      File.file?(File.join(out_dir, "atlases", "rooms", "interior_albedo.png")).should be_true
      File.file?(File.join(out_dir, "atlases", "rooms", "interior_emissive.png")).should be_true
      File.file?(File.join(out_dir, "atlases", "rooms", "interior_orm.png")).should be_false
      File.file?(File.join(out_dir, "atlases", "rooms", "interior_normal.png")).should be_false
      File.file?(File.join(out_dir, "atlases", "rooms", "interior.tres")).should be_false
      Luster.inspect_file(File.join(out_dir, "atlases", "rooms", "interior_albedo.png")).width.should eq(16)

      # Partial decal has ONLY albedo + albedo-only .tres
      File.file?(File.join(out_dir, "decals", "scorch_albedo.png")).should be_true
      File.file?(File.join(out_dir, "decals", "scorch_orm.png")).should be_false
      File.file?(File.join(out_dir, "decals", "scorch_normal.png")).should be_false
      decal_tres = File.read(File.join(out_dir, "decals", "scorch.tres"))
      decal_tres.should contain("albedo_texture")
      decal_tres.should_not contain("orm_texture")
      decal_tres.should_not contain("normal_texture")

      # Second run hits cache; editing .luster.yml invalidates cache and re-emits .tres
      code2, out2, _ = run_bin_cmd(bin_path, [
        "cook", raw_dir, "-o", out_dir, "-r",
        "--target", "godot4", "--res-root", godot_root, "--max-size", "32", "--json",
      ])
      code2.should eq(0)
      JSON.parse(out2)["skipped"].as_i.should eq(3)

      File.write(local_cfg, <<-YAML)
        emit_material: true
        max_size: 8
        YAML
      code3, out3, _ = run_bin_cmd(bin_path, [
        "cook", raw_dir, "-o", out_dir, "-r",
        "--target", "godot4", "--res-root", godot_root, "--max-size", "32", "--json",
      ])
      code3.should eq(0)
      parsed3 = JSON.parse(out3)
      parsed3["cooked"].as_i.should eq(1)
      parsed3["skipped"].as_i.should eq(2)
      Luster.inspect_file(File.join(out_dir, "atlases", "rooms", "interior_albedo.png")).width.should eq(8)
      room_tres = File.read(File.join(out_dir, "atlases", "rooms", "interior.tres"))
      room_tres.should contain("albedo_texture")
      room_tres.should contain("emission_texture")
      room_tres.should_not contain("orm_texture")
      room_tres.should_not contain("normal_texture")

      # Glob rule override via --config can also disable .tres and cap decals
      glob_cfg = File.join(dir, "glob.yml")
      File.write(glob_cfg, <<-YAML)
        version: 1
        rules:
          - match: "**/decals/**"
            emit_material: false
            max_size: 8
        YAML
      out_dir2 = File.join(godot_root, "textures_glob")
      code4, _, err4 = run_bin_cmd(bin_path, [
        "cook", raw_dir, "-o", out_dir2, "-r", "--config", glob_cfg,
        "--target", "godot4", "--res-root", godot_root,
      ])
      code4.should eq(0), "stderr: #{err4}"
      File.file?(File.join(out_dir2, "decals", "scorch.tres")).should be_false
      Luster.inspect_file(File.join(out_dir2, "decals", "scorch_albedo.png")).width.should eq(8)
    end
  end

  it "guarantees normal renormalization in resize --normal and derives normals from height in cook" do
    # 1. Library resize normal_map: true across opposing steep vectors and all filters
    steep = Luster::Image.new(16, 16, Luster::ColorSpace::SRGB)
    16.times do |y|
      16.times do |x|
        if x < 8
          steep.set_pixel(x, y, 0.95_f32, 0.1_f32, 0.6_f32, 1.0_f32)
        else
          steep.set_pixel(x, y, 0.05_f32, 0.9_f32, 0.6_f32, 1.0_f32)
        end
      end
    end

    [
      Luster::Transforms::Resize::Filter::Lanczos,
      Luster::Transforms::Resize::Filter::Bicubic,
      Luster::Transforms::Resize::Filter::Bilinear,
      Luster::Transforms::Resize::Filter::Box,
    ].each do |filter|
      down = Luster::Transforms::Resize.call(steep, width: 8, height: 8, filter: filter, normal_map: true)
      down.color_space.should eq(Luster::ColorSpace::Linear)
      max_normal_length_deviation(down).should be < 1e-4_f32

      same = Luster::Transforms::Resize.call(steep, width: 16, height: 16, filter: filter, normal_map: true)
      same.color_space.should eq(Luster::ColorSpace::Linear)
      max_normal_length_deviation(same).should be < 1e-4_f32
    end

    SpecFixtures.with_temp_dir do |dir|
      # 2. CLI resize --normal (single-file + batch --in-place even when already <= max_size)
      non_unit = Luster::Image.solid(16, 16, 0.7_f32, 0.7_f32, 0.7_f32, 1.0_f32, Luster::ColorSpace::Linear)
      single_in = File.join(dir, "steep_nrm.png")
      Luster.write(single_in, steep)
      single_out = File.join(dir, "steep_resized.png")

      rc1, _, err1 = run_bin_cmd(bin_path, ["resize", single_in, "-o", single_out, "--max-size", "8", "--normal"])
      rc1.should eq(0), "stderr: #{err1}"
      max_normal_length_deviation(Luster.read(single_out, color_space: Luster::ColorSpace::Linear)).should be < 0.01_f32

      batch_dir = File.join(dir, "batch")
      Dir.mkdir_p(batch_dir)
      batch_nrm = File.join(batch_dir, "panel_normal.png")
      Luster.write(batch_nrm, non_unit)
      rc2, out2, err2 = run_bin_cmd(bin_path, ["resize", batch_dir, "--in-place", "--max-size", "32", "--normal", "--json"])
      rc2.should eq(0), "stderr: #{err2}"
      JSON.parse(out2)["resized"].as_i.should eq(1)
      max_normal_length_deviation(Luster.read(batch_nrm, color_space: Luster::ColorSpace::Linear)).should be < 0.01_f32

      # 3. Single-pass height-to-normal in `luster cook` with configurable filter/strength/wrap
      src_dir = File.join(dir, "height_src")
      Dir.mkdir_p(src_dir)
      Luster.write(File.join(src_dir, "brick_albedo.png"), Luster::Image.solid(16, 16, 0.6_f32, 0.3_f32, 0.2_f32))
      Luster.write(File.join(src_dir, "brick_height.png"), SpecFixtures.periodic_height(16))

      out_a = File.join(dir, "cooked_a")
      c_a, _, e_a = run_bin_cmd(bin_path, [
        "cook", src_dir, "-o", out_a, "--no-material",
        "--height-filter", "scharr", "--height-strength", "3.0", "--height-wrap",
      ])
      c_a.should eq(0), "stderr: #{e_a}"
      nrm_a_path = File.join(out_a, "brick_normal.png")
      File.file?(nrm_a_path).should be_true
      nrm_a = Luster.read(nrm_a_path, color_space: Luster::ColorSpace::Linear)
      max_normal_length_deviation(nrm_a).should be < 0.01_f32

      # Cache invalidates when height strength changes
      c_b, out_b, _ = run_bin_cmd(bin_path, [
        "cook", src_dir, "-o", out_a, "--no-material",
        "--height-filter", "scharr", "--height-strength", "1.0", "--height-wrap", "--json",
      ])
      c_b.should eq(0)
      JSON.parse(out_b)["cooked"].as_i.should eq(1)

      # --no-height-to-normal suppresses normal derivation from *_height
      out_no = File.join(dir, "cooked_no")
      c_no, _, e_no = run_bin_cmd(bin_path, ["cook", src_dir, "-o", out_no, "--no-material", "--no-height-to-normal"])
      c_no.should eq(0), "stderr: #{e_no}"
      File.file?(File.join(out_no, "brick_albedo.png")).should be_true
      File.file?(File.join(out_no, "brick_normal.png")).should be_false

      # YAML config height_to_normal block
      cfg_path = File.join(dir, "h2n.yml")
      File.write(cfg_path, <<-YAML)
        version: 1
        defaults:
          height_to_normal:
            enabled: true
            filter: scharr
            strength: 2.5
            wrap: true
        YAML
      out_yml = File.join(dir, "cooked_yml")
      c_yml, _, e_yml = run_bin_cmd(bin_path, ["cook", src_dir, "-o", out_yml, "--config", cfg_path, "--no-material"])
      c_yml.should eq(0), "stderr: #{e_yml}"
      File.file?(File.join(out_yml, "brick_normal.png")).should be_true
    end
  end

  it "cooks HDR skyboxes via luster cook (directory, manifest, --in-place) and audits Godot 4 .hdr.import files" do
    SpecFixtures.with_temp_dir do |dir|
      raw_dir = File.join(dir, "raw")
      sky_dir = File.join(raw_dir, "skyboxes")
      prop_dir = File.join(raw_dir, "props")
      FileUtils.mkdir_p(sky_dir)
      FileUtils.mkdir_p(prop_dir)

      sky_hdr = File.join(sky_dir, "nebula.hdr")
      Luster.write(sky_hdr, Luster::Image.solid(32, 16, 4.0_f32, 2.0_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::HDR))
      Luster.write(File.join(prop_dir, "crate_albedo.png"), Luster::Image.solid(16, 16, 0.5_f32, 0.5_f32, 0.5_f32))

      # 1. Mixed PBR + HDR skybox directory cook preserving HDR dynamic range and resizing via --sky-max-size
      out_hdr = File.join(dir, "cooked_hdr")
      c1, _, e1 = run_bin_cmd(bin_path, [
        "cook", raw_dir, "-o", out_hdr, "-r",
        "--no-material", "--sky-max-size", "16", "--sky-exposure", "1.0",
      ])
      c1.should eq(0), "stderr: #{e1}"
      cooked_sky_hdr = File.join(out_hdr, "skyboxes", "nebula.hdr")
      File.file?(cooked_sky_hdr).should be_true
      File.file?(File.join(out_hdr, "skyboxes", "nebula.tres")).should be_false
      sky_info = Luster.inspect_file(cooked_sky_hdr)
      sky_info.width.should eq(16)
      sky_info.height.should eq(8)
      decoded_sky = Luster.read(cooked_sky_hdr)
      decoded_sky.pixel(0, 0)[0].should be > 6.0_f32

      # 2. Tonemapped PNG output + cubemap KTX2 layout
      out_tm = File.join(dir, "cooked_tm")
      c2, _, e2 = run_bin_cmd(bin_path, [
        "cook", raw_dir, "-o", out_tm, "-r",
        "--no-material", "--sky-max-size", "16", "--sky-tonemap", "aces", "--sky-format", "png",
      ])
      c2.should eq(0), "stderr: #{e2}"
      File.file?(File.join(out_tm, "skyboxes", "nebula.png")).should be_true

      out_cube = File.join(dir, "cooked_cube")
      c3, _, e3 = run_bin_cmd(bin_path, [
        "cook", sky_dir, "-o", out_cube,
        "--sky-layout", "cubemap", "--sky-face-size", "8", "--sky-format", "ktx2", "--mips",
      ])
      c3.should eq(0), "stderr: #{e3}"
      cube_ktx = File.join(out_cube, "nebula.ktx2")
      File.file?(cube_ktx).should be_true
      cube_info = Luster.inspect_file(cube_ktx)
      cube_info.face_count.should eq(6)
      cube_info.width.should eq(8)
      cube_info.mip_levels.should eq(4)

      # 3. Manifest `skyboxes:` section + incremental build cache
      manifest_path = File.join(dir, "luster.yml")
      File.write(manifest_path, <<-YAML)
        version: 1
        skyboxes:
          - name: main_nebula
            source: raw/skyboxes/nebula.hdr
            output: cooked_manifest
            sky_max_size: 16
            exposure: -1.0
            tonemap: none
        YAML
      c4, out4, e4 = run_bin_cmd(bin_path, ["cook", manifest_path, "--json"])
      c4.should eq(0), "stderr: #{e4}"
      JSON.parse(out4)["cooked"].as_i.should eq(1)
      File.file?(File.join(dir, "cooked_manifest", "main_nebula.hdr")).should be_true
      Luster.read(File.join(dir, "cooked_manifest", "main_nebula.hdr")).pixel(0, 0)[0].should be_close(2.0_f32, 0.1_f32)

      c5, out5, _ = run_bin_cmd(bin_path, ["cook", manifest_path, "--json"])
      c5.should eq(0)
      JSON.parse(out5)["skipped"].as_i.should eq(1)

      # 4. In-place HDR skybox cook
      inplace_dir = File.join(dir, "inplace_sky")
      Dir.mkdir_p(inplace_dir)
      inplace_hdr = File.join(inplace_dir, "sky.hdr")
      Luster.write(inplace_hdr, Luster::Image.solid(32, 16, 2.0_f32, 1.0_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::HDR))
      c6, _, e6 = run_bin_cmd(bin_path, ["cook", inplace_dir, "--in-place", "--sky-max-size", "16"])
      c6.should eq(0), "stderr: #{e6}"
      Luster.inspect_file(inplace_hdr).width.should eq(16)

      # 5. Godot 4 .hdr.import checks
      bad_import_dir = File.join(dir, "hdr_import_checks")
      Dir.mkdir_p(bad_import_dir)
      bad_hdr = File.join(bad_import_dir, "env.hdr")
      Luster.write(bad_hdr, Luster::Image.solid(32, 16, 2.0_f32, 1.0_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::HDR))
      File.write("#{bad_hdr}.import", <<-INI)
        [params]
        compress/mode=1
        compress/normal_map=1
        process/hdr_as_srgb=true
        process/hdr_clamp_exposure=true
        INI

      chk_code, chk_json, _ = run_bin_cmd(bin_path, ["check", bad_import_dir, "--target", "godot4", "--sky-max-size", "16", "--json"])
      chk_code.should eq(2)
      rules = JSON.parse(chk_json)["issues"].as_a.map(&.["rule"].as_s)
      rules.should contain("budget.max_size")
      rules.should contain("godot4.hdr_as_srgb")
      rules.should contain("godot4.hdr_lossy_compression")
      rules.should contain("godot4.hdr_normal_map_enabled")
      rules.should contain("godot4.hdr_clamp_exposure")

      File.write("#{bad_hdr}.import", <<-INI)
        [params]
        compress/mode=2
        compress/hdr_compression=0
        INI
      chk_warn_code, chk_warn_json, _ = run_bin_cmd(bin_path, ["check", bad_import_dir, "--target", "godot4", "--json"])
      chk_warn_code.should eq(0)
      JSON.parse(chk_warn_json)["issues"].as_a.map(&.["rule"].as_s).should contain("godot4.hdr_compression_disabled")
    end
  end

  it "exposes all new flags in --help across commands" do
    {
      {"--help", ["--max-pixels", "--max-decoded-mb"]},
      {"cook", ["--max-pixels", "--max-decoded-mb", "--height-to-normal", "--no-height-to-normal", "--height-filter", "--height-strength", "--height-wrap", "--sky-max-size", "--sky-exposure", "--sky-tonemap", "--sky-format", "--sky-layout", "--sky-face-size"]},
      {"resize", ["--max-pixels", "--max-decoded-mb", "--sky-max-size", "--normal"]},
      {"check", ["--max-pixels", "--max-decoded-mb", "--sky-max-size"]},
      {"pack", ["--max-pixels", "--max-decoded-mb"]},
      {"normal", ["--max-pixels", "--max-decoded-mb"]},
      {"bleed", ["--max-pixels", "--max-decoded-mb"]},
      {"mips", ["--max-pixels", "--max-decoded-mb"]},
      {"sky", ["--max-pixels", "--max-decoded-mb"]},
    }.each do |cmd, flags|
      args = cmd == "--help" ? ["--help"] : [cmd, "--help"]
      code, out_s, _ = run_bin_cmd(bin_path, args)
      code.should eq(0)
      flags.each { |flag| out_s.should contain(flag) }
    end
  end
end
