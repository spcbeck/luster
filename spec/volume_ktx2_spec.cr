require "./spec_helper"

describe Luster::Volume do
  it "validates dimensions and round-trips tiled slice sheets including partial depth" do
    slices = Array(Luster::Image).new(5) do |z|
      v = z.to_f32 / 4.0_f32
      Luster::Image.solid(4, 3, v, 1.0_f32 - v, 0.5_f32, 1.0_f32, Luster::ColorSpace::Linear)
    end
    vol = Luster::Volume.new(slices)
    vol.width.should eq(4)
    vol.height.should eq(3)
    vol.depth.should eq(5)

    sheet = vol.to_slice_sheet(3, 2)
    sheet.width.should eq(12)
    sheet.height.should eq(6)

    round = Luster::Volume.from_slice_sheet(sheet, 3, 2, depth: 5)
    round.width.should eq(4)
    round.height.should eq(3)
    round.depth.should eq(5)
    5.times do |z|
      r, g, b, a = round[z].pixel(2, 1)
      expected = z.to_f32 / 4.0_f32
      r.should be_close(expected, 1e-5_f32)
      g.should be_close(1.0_f32 - expected, 1e-5_f32)
      b.should be_close(0.5_f32, 1e-5_f32)
      a.should be_close(1.0_f32, 1e-5_f32)
    end

    expect_raises(Luster::ValidationError) do
      Luster::Volume.from_slice_sheet(sheet, 5, 2)
    end
    expect_raises(Luster::ValidationError) do
      Luster::Volume.from_slice_sheet(sheet, 3, 2, depth: 7)
    end
    expect_raises(Luster::ValidationError) do
      vol.to_slice_sheet(2, 2)
    end
  end

  it "round-trips 3D KTX2 containers with mip chains across formats and supercompression" do
    slices = Array(Luster::Image).new(8) do |z|
      img = Luster::Image.new(8, 8, Luster::ColorSpace::Linear)
      8.times do |y|
        8.times do |x|
          img.set_pixel(x, y, x / 7.0_f32, y / 7.0_f32, z / 7.0_f32, 1.0_f32)
        end
      end
      img
    end
    vol = Luster::Volume.new(slices)
    mips = Luster::Transforms::Mips.generate_3d(vol, filter: Luster::Transforms::Resize::Filter::Box)
    mips.map { |lvl| {lvl.width, lvl.height, lvl.depth} }.should eq([
      {8, 8, 8}, {4, 4, 4}, {2, 2, 2}, {1, 1, 1},
    ])

    {
      {Luster::GPUPixelFormat::RGBA8Unorm, Luster::Codec::KTX2::Supercompression::None, 0.01_f32},
      {Luster::GPUPixelFormat::RGBA8Unorm, Luster::Codec::KTX2::Supercompression::Zlib, 0.01_f32},
      {Luster::GPUPixelFormat::RGBA16F, Luster::Codec::KTX2::Supercompression::None, 0.002_f32},
      {Luster::GPUPixelFormat::RGBA32F, Luster::Codec::KTX2::Supercompression::Zlib, 1e-5_f32},
    }.each do |pix_fmt, supercomp, tol|
      bytes = Luster.encode_gpu_container(mips, format: Luster::Format::KTX2, pixel_format: pix_fmt, supercompression: supercomp)
      info = Luster.inspect(bytes, format: Luster::Format::KTX2)
      info.width.should eq(8)
      info.height.should eq(8)
      info.depth.should eq(8)
      info.mip_levels.should eq(4)
      info.face_count.should eq(1)
      info.power_of_two?.should be_true

      container = Luster.decode_container(bytes, format: Luster::Format::KTX2)
      container.volume?.should be_true
      container.cubemap?.should be_false
      container.depth.should eq(8)
      container.level_count.should eq(4)
      container.kvd["KTXorientation"]?.should eq("rdi")

      expect_raises(Luster::ValidationError) { container.cubemap }
      expect_raises(Luster::ValidationError) { container.mip_chain }

      decoded0 = container.volume(0)
      decoded0.depth.should eq(8)
      r, g, b, _ = decoded0[5].pixel(3, 6)
      r.should be_close(3.0_f32 / 7.0_f32, tol)
      g.should be_close(6.0_f32 / 7.0_f32, tol)
      b.should be_close(5.0_f32 / 7.0_f32, tol)

      decoded_last = container.volume(3)
      decoded_last.width.should eq(1)
      decoded_last.height.should eq(1)
      decoded_last.depth.should eq(1)
      lr, lg, lb, _ = decoded_last[0].pixel(0, 0)
      lr.should be_close(0.5_f32, tol)
      lg.should be_close(0.5_f32, tol)
      lb.should be_close(0.5_f32, tol)
    end

    if Process.find_executable("zstd")
      bytes = Luster.encode_gpu_container(mips, format: Luster::Format::KTX2, pixel_format: Luster::GPUPixelFormat::RGBA8Unorm, supercompression: Luster::Codec::KTX2::Supercompression::Zstd)
      container = Luster.decode_container(bytes, format: Luster::Format::KTX2)
      container.volume?.should be_true
      container.depth.should eq(8)
      container.supercompression.should eq(Luster::Codec::KTX2::Supercompression::Zstd)
    end
  end

  it "generates energy-conserving 3D mip chains for non-POT volumes" do
    slices = Array(Luster::Image).new(5) do
      Luster::Image.solid(6, 4, 0.25_f32, 0.5_f32, 0.75_f32, 1.0_f32, Luster::ColorSpace::Linear)
    end
    vol = Luster::Volume.new(slices)
    mips = Luster::Transforms::Mips.generate_3d(vol, filter: Luster::Transforms::Resize::Filter::Box)
    mips.map { |lvl| {lvl.width, lvl.height, lvl.depth} }.should eq([
      {6, 4, 5}, {3, 2, 2}, {1, 1, 1},
    ])

    mips.each do |lvl|
      r, g, b, _ = lvl[0].pixel(0, 0)
      r.should be_close(0.25_f32, 1e-4_f32)
      g.should be_close(0.5_f32, 1e-4_f32)
      b.should be_close(0.75_f32, 1e-4_f32)
    end

    bytes = Luster.encode_gpu_container(mips, format: Luster::Format::KTX2, pixel_format: Luster::GPUPixelFormat::RGBA16F)
    info = Luster.inspect(bytes, format: Luster::Format::KTX2)
    info.depth.should eq(5)
    info.power_of_two?.should be_false

    decoded = Luster.decode_container(bytes, format: Luster::Format::KTX2)
    decoded.volume(1).depth.should eq(2)
    decoded.volume(2).depth.should eq(1)
  end

  it "computes accurate 3D VRAM estimates and enforces depth in Checker and DecodeLimits" do
    vram = Luster::VramEstimate.from_dimensions(8, 8, has_alpha: true, depth: 8, mip_levels: 4, bit_depth: 8)
    vram.rgba8_bytes.should eq(8_i64 * 8_i64 * 8_i64 * 4_i64)
    expected_mip_rgba8 = (8*8*8 + 4*4*4 + 2*2*2 + 1*1*1).to_i64 * 4_i64
    vram.rgba8_mipmapped_bytes.should eq(expected_mip_rgba8)
    expected_bc7 = (2*2*8 + 1*1*4 + 1*1*2 + 1*1*1).to_i64 * 16_i64
    vram.bc7_bytes.should eq(expected_bc7)

    slices = Array(Luster::Image).new(6) do
      Luster::Image.solid(4, 4, 0.5_f32, 0.5_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::Linear)
    end
    vol = Luster::Volume.new(slices)

    expect_raises(Luster::ValidationError) do
      Luster.encode_gpu_container(vol, format: Luster::Format::DDS)
    end

    bytes = Luster.encode_gpu_container(vol, format: Luster::Format::KTX2, pixel_format: Luster::GPUPixelFormat::RGBA8Unorm)

    # Corrupt header faceCount=6 to test invalid 3D cubemap rejection.
    bad = bytes.dup
    Luster::Codec::Binary.encode_u32(bad, 36, 6_u32)
    expect_raises(Luster::FormatError, /cubemap/i) do
      Luster.decode_container(bad, format: Luster::Format::KTX2)
    end

    # Enforce DecodeLimits across width * height * depth.
    expect_raises(Luster::FormatError, /max-pixels/i) do
      Luster.with_decode_limits(Luster::DecodeLimits.new(max_pixels: 32_i64)) do
        Luster.decode_container(bytes, format: Luster::Format::KTX2)
      end
    end

    SpecFixtures.with_temp_dir do |dir|
      ktx_path = File.join(dir, "vol.ktx2")
      File.write(ktx_path, bytes)

      cfg = Luster::Checker::Config.new(max_size: 4, require_pot: true)
      report = Luster::Checker.run([ktx_path], cfg)
      report.passed?.should be_false
      report.issues.any? { |issue| issue.rule == "budget.max_size" && issue.message.includes?("4x4x6") }.should be_true
      report.issues.any? { |issue| issue.rule == "hygiene.power_of_two" && issue.message.includes?("4x4x6") }.should be_true
    end
  end

  it "converts a 2D slice sheet to a mipmapped 3D KTX2 via CLI and reports 3D dimensions" do
    SpecFixtures.with_temp_dir do |dir|
      slices = Array(Luster::Image).new(8) do |z|
        Luster::Image.solid(4, 4, z / 7.0_f32, 0.2_f32, 0.8_f32, 1.0_f32, Luster::ColorSpace::Linear)
      end
      sheet = Luster::Volume.new(slices).to_slice_sheet(4, 2)
      sheet_path = File.join(dir, "sheet.png")
      Luster.write(sheet_path, sheet, format: Luster::Format::PNG)

      out_path = File.join(dir, "cloud.ktx2")
      stdout_io = IO::Memory.new
      stderr_io = IO::Memory.new
      code = Luster::CLI.run(["mips", sheet_path, "--slices", "4x2", "--supercompression", "zlib", "-o", out_path], stdout_io, stderr_io)
      code.should eq(0), stderr_io.to_s
      stdout_io.to_s.should contain("4x4x8")

      container = Luster.read_container(out_path)
      container.volume?.should be_true
      container.width.should eq(4)
      container.height.should eq(4)
      container.depth.should eq(8)
      container.level_count.should eq(4)

      ins_out = IO::Memory.new
      ins_err = IO::Memory.new
      Luster::CLI.run(["inspect", out_path], ins_out, ins_err).should eq(0)
      ins_out.to_s.should contain("4x4x8")

      json_out = IO::Memory.new
      Luster::CLI.run(["inspect", out_path, "--json"], json_out, ins_err).should eq(0)
      parsed = JSON.parse(json_out.to_s)
      parsed["files"][0]["depth"].as_i.should eq(8)
      parsed["files"][0]["width"].as_i.should eq(4)
    end
  end
end
