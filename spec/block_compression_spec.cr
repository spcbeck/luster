require "./spec_helper"

private def make_noisy_normal(size : Int32) : Luster::Image
  img = Luster::Image.new(size, size, Luster::ColorSpace::Linear)
  size.times do |y|
    size.times do |x|
      nx = ((x + y) % 2 == 0) ? 0.8_f32 : -0.8_f32
      nz = Math.sqrt(1.0_f32 - nx * nx)
      img.set_pixel(x, y, nx * 0.5_f32 + 0.5_f32, 0.5_f32, nz * 0.5_f32 + 0.5_f32, 1.0_f32)
    end
  end
  img
end

private def make_synthetic_basisu_ktx2(width : Int32, height : Int32, levels : Int32) : Bytes
  dfd_offset = (80 + levels * 24).to_u32
  dfd_length = 44_u32
  io = IO::Memory.new
  io.write(Luster::Codec::KTX2::MAGIC)
  io.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(1_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(width.to_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(height.to_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(1_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(levels.to_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(2_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(dfd_offset, IO::ByteFormat::LittleEndian)
  io.write_bytes(dfd_length, IO::ByteFormat::LittleEndian)
  io.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(0_u64, IO::ByteFormat::LittleEndian)
  io.write_bytes(0_u64, IO::ByteFormat::LittleEndian)
  levels.times do
    io.write_bytes(0_u64, IO::ByteFormat::LittleEndian)
    io.write_bytes(0_u64, IO::ByteFormat::LittleEndian)
    io.write_bytes(0_u64, IO::ByteFormat::LittleEndian)
  end
  dfd = Bytes.new(dfd_length.to_i32, 0_u8)
  dfd[12] = 166_u8 # UASTC
  dfd[16] = 3_u8
  dfd[17] = 3_u8
  io.write(dfd)
  io.to_slice
end

describe "Block-compressed BC7/ETC2 and BasisU custom mip encoding" do
  it "parses GPUPixelFormat block formats, metadata, sizes, and rejects invalid combinations" do
    Luster::GPUPixelFormat.parse("bc7").should eq(Luster::GPUPixelFormat::BC7Unorm)
    Luster::GPUPixelFormat.parse("bptc").should eq(Luster::GPUPixelFormat::BC7Unorm)
    Luster::GPUPixelFormat.parse("bc7_srgb").should eq(Luster::GPUPixelFormat::BC7SRGB)
    Luster::GPUPixelFormat.parse("etc2").should eq(Luster::GPUPixelFormat::ETC2RGBA8Unorm)
    Luster::GPUPixelFormat.parse("etc2_srgb").should eq(Luster::GPUPixelFormat::ETC2RGBA8SRGB)
    Luster::GPUPixelFormat.parse("etc2_rgb8").should eq(Luster::GPUPixelFormat::ETC2RGB8Unorm)
    Luster::GPUPixelFormat.parse("etc2_rgb8_srgb").should eq(Luster::GPUPixelFormat::ETC2RGB8SRGB)

    bc7 = Luster::GPUPixelFormat::BC7Unorm
    bc7.block_compressed?.should be_true
    bc7.bc7?.should be_true
    bc7.etc2?.should be_false
    bc7.dds_supported?.should be_true
    bc7.vk_format.should eq(145_u32)
    bc7.dxgi_format?.should eq(98_u32)
    bc7.level_byte_size(16, 16).should eq(16 * 16)
    bc7.level_byte_size(2, 2).should eq(16)
    bc7.level_byte_size(1, 1).should eq(16)
    bc7.for_color_space_variant(Luster::ColorSpace::SRGB).should eq(Luster::GPUPixelFormat::BC7SRGB)
    Luster::GPUPixelFormat::BC7SRGB.for_color_space_variant(Luster::ColorSpace::Linear).should eq(Luster::GPUPixelFormat::BC7Unorm)

    etc2_rgb = Luster::GPUPixelFormat::ETC2RGB8Unorm
    etc2_rgb.etc2?.should be_true
    etc2_rgb.dds_supported?.should be_false
    etc2_rgb.dxgi_format?.should be_nil
    etc2_rgb.vk_format.should eq(147_u32)
    etc2_rgb.level_byte_size(16, 16).should eq(16 * 8)
    etc2_rgb.level_byte_size(1, 1).should eq(8)
    etc2_rgb.for_color_space_variant(Luster::ColorSpace::SRGB).should eq(Luster::GPUPixelFormat::ETC2RGB8SRGB)

    # ETC2 rejected for DDS
    expect_raises(Luster::ValidationError) { etc2_rgb.dxgi_format }
    img = Luster::Image.solid(4, 4, 0.5_f32, 0.5_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::Linear)
    expect_raises(Luster::ValidationError) do
      Luster.encode_gpu_container([img], format: Luster::Format::DDS, pixel_format: Luster::GPUPixelFormat::ETC2RGBA8Unorm)
    end

    # Block-compressed rejected for 3D KTX2 volume
    vol = Luster::Volume.new([img])
    expect_raises(Luster::ValidationError) do
      Luster.encode_gpu_container(vol, format: Luster::Format::KTX2, pixel_format: Luster::GPUPixelFormat::BC7Unorm)
    end

    # Block-compressed rejected when combined with ktx2_mode
    opts = Luster::PBR::CookOptions.new(format: Luster::Format::KTX2, ktx2_mode: Luster::Ktx2Mode::Uastc, pixel_format: Luster::GPUPixelFormat::BC7Unorm)
    expect_raises(Luster::ValidationError) { opts.validate! }

    # Direct raw conversion rejected for block-compressed formats
    expect_raises(Luster::FormatError) { bc7.image_to_raw(img) }
    expect_raises(Luster::FormatError) { bc7.raw_to_image(Bytes.new(16), 4, 4) }
  end

  it "encodes BC7/ETC2 headers and DFD via in_process_block_encoder hook" do
    prev_hook = Luster::Codec::BlockEncoder.in_process_block_encoder
    begin
      Luster::Codec::BlockEncoder.in_process_block_encoder = ->(mip_levels : Array(Array(Luster::Image)), fmt : Luster::GPUPixelFormat, _q : Int32) do
        base_w = mip_levels[0][0].width
        base_h = mip_levels[0][0].height
        Array(Array(Bytes)).new(mip_levels.size) do |lvl|
          mw = Math.max(1, base_w >> lvl)
          mh = Math.max(1, base_h >> lvl)
          sz = fmt.level_byte_size(mw, mh)
          Array(Bytes).new(mip_levels[lvl].size) { |face| Bytes.new(sz, (lvl * 16 + face).to_u8) }
        end
      end

      img = Luster::Image.solid(16, 16, 0.8_f32, 0.3_f32, 0.2_f32, 1.0_f32, Luster::ColorSpace::Linear)
      mips = Luster::Transforms::Mips.generate(img)

      # BC7 UNORM DX10 DDS
      dds_bytes = Luster.encode_gpu_container(mips, format: Luster::Format::DDS, pixel_format: Luster::GPUPixelFormat::BC7Unorm)
      dds_flags = IO::ByteFormat::LittleEndian.decode(UInt32, dds_bytes[8, 4])
      dds_linear_size = IO::ByteFormat::LittleEndian.decode(UInt32, dds_bytes[20, 4])
      (dds_flags & Luster::Codec::DDS::DDSD_LINEARSIZE).should_not eq(0_u32)
      (dds_flags & Luster::Codec::DDS::DDSD_PITCH).should eq(0_u32)
      dds_linear_size.should eq(256_u32)
      dds_info = Luster.inspect(dds_bytes, filename: "test.dds")
      dds_info.gpu_format.should eq("BC7_UNORM")
      dds_info.mip_levels.should eq(5)
      dds_info.lossless?.should be_false
      expect_raises(Luster::FormatError) { Luster::Codec::DDS.decode(dds_bytes) }

      # BC7 sRGB 6-face cubemap DDS
      faces = Array(Luster::Image).new(6) { Luster::Image.solid(8, 8, 0.5_f32, 0.5_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::SRGB) }
      cube_mips = Luster::Transforms::Mips.generate_cubemap(Luster::Cubemap.new(faces))
      cube_dds = Luster.encode_gpu_container(cube_mips, format: Luster::Format::DDS, pixel_format: Luster::GPUPixelFormat::BC7SRGB)
      cube_info = Luster.inspect(cube_dds, filename: "cube.dds")
      cube_info.face_count.should eq(6)
      cube_info.mip_levels.should eq(4)
      cube_info.gpu_format.should eq("BC7_UNORM_SRGB")

      # KTX2 BC7, ETC2 RGB8, ETC2 RGBA8 UNORM/SRGB + Zlib supercompression
      {
        {Luster::GPUPixelFormat::BC7Unorm, "BC7_UNORM_BLOCK", 134_u8, 1_u8, 44_u32, Luster::Codec::KTX2::Supercompression::None},
        {Luster::GPUPixelFormat::BC7SRGB, "BC7_SRGB_BLOCK", 134_u8, 2_u8, 44_u32, Luster::Codec::KTX2::Supercompression::Zlib},
        {Luster::GPUPixelFormat::ETC2RGB8Unorm, "ETC2_R8G8B8_UNORM_BLOCK", 161_u8, 1_u8, 44_u32, Luster::Codec::KTX2::Supercompression::None},
        {Luster::GPUPixelFormat::ETC2RGBA8SRGB, "ETC2_R8G8B8A8_SRGB_BLOCK", 161_u8, 2_u8, 60_u32, Luster::Codec::KTX2::Supercompression::Zlib},
      }.each do |pixel_fmt, expected_name, color_model, transfer_fn, dfd_len, supercomp|
        ktx = Luster.encode_gpu_container(mips, format: Luster::Format::KTX2, pixel_format: pixel_fmt, supercompression: supercomp)
        k_hdr = Luster::Codec::KTX2.inspect(ktx)
        k_hdr.vk_format_name.should eq(expected_name)
        k_hdr.type_size.should eq(1_u32)
        k_hdr.level_count.should eq(5)
        k_hdr.supercompression_name.should eq(supercomp.label)

        dfd_off = IO::ByteFormat::LittleEndian.decode(UInt32, ktx[48, 4]).to_i32
        dfd_size = IO::ByteFormat::LittleEndian.decode(UInt32, ktx[52, 4])
        dfd_size.should eq(dfd_len)
        ktx[dfd_off + 12].should eq(color_model)
        ktx[dfd_off + 14].should eq(transfer_fn)
        if pixel_fmt == Luster::GPUPixelFormat::ETC2RGBA8SRGB
          ktx[dfd_off + 31].should eq(15_u8 | 0x10_u8) # linear alpha flag
        end

        info = Luster.inspect(ktx, filename: "test.ktx2")
        info.lossless?.should be_false
        expect_raises(Luster::FormatError) { Luster::Codec::KTX2.decode(ktx) }
      end
    ensure
      Luster::Codec::BlockEncoder.in_process_block_encoder = prev_hook
    end
  end

  it "builds BasisU custom-mip args and invokes in_process_ldr_mips_encoder hook" do
    basisu_args = Luster::Codec::BasisU.build_mips_backend_args(
      bin_name: "basisu",
      inputs: ["in.dds"],
      out_ktx2: "out.ktx2",
      use_uastc: true,
      is_data: true,
      quality: 90,
      uastc_level: 2,
      etc1s_qlevel: 229,
      rdo: true,
      mode: Luster::Ktx2Mode::Uastc
    )
    basisu_args.should contain("-uastc")
    basisu_args.should contain("-linear")
    basisu_args.should_not contain("-mipmap")
    basisu_args.should_not contain("-uastc_rdo_l")

    toktx_args = Luster::Codec::BasisU.build_mips_backend_args(
      bin_name: "toktx",
      inputs: ["m0.png", "m1.png", "m2.png"],
      out_ktx2: "out.ktx2",
      use_uastc: true,
      is_data: true,
      quality: 85,
      uastc_level: 2,
      etc1s_qlevel: 216,
      rdo: false,
      mode: Luster::Ktx2Mode::Uastc
    )
    toktx_args.should_not contain("--genmipmap")
    toktx_args.should contain("--levels")
    toktx_args.should contain("3")

    called = false
    prev_hook = Luster::Codec::BasisU.in_process_ldr_mips_encoder
    begin
      Luster::Codec::BasisU.in_process_ldr_mips_encoder = ->(mips : Array(Luster::Image), mode : Luster::Ktx2Mode, is_data : Bool, _is_nrm : Bool, _q : Int32, _rdo : Bool) do
        called = true
        mode.should eq(Luster::Ktx2Mode::Uastc)
        is_data.should be_true
        mips.size.should eq(5)
        make_synthetic_basisu_ktx2(mips[0].width, mips[0].height, mips.size)
      end

      orm = Luster::Image.solid(16, 16, 0.9_f32, 0.25_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::Linear)
      mips = Luster::Transforms::Mips.generate_toksvig(orm, make_noisy_normal(16), channel: Luster::Transforms::Pack::ChannelSelector::G)
      encoded_ktx = Luster::Codec::BasisU.encode_ktx2(mips, mode: Luster::Ktx2Mode::Uastc, is_data: true)
      called.should be_true
      Luster::Codec::KTX2.inspect(encoded_ktx).level_count.should eq(5)
    ensure
      Luster::Codec::BasisU.in_process_ldr_mips_encoder = prev_hook
    end
  end

  if basisu_bin = Process.find_executable("basisu")
    it "encodes Toksvig mip chains straight into BC7 DDS/KTX2, ETC2 KTX2, and BasisU UASTC KTX2 preserving roughness" do
      SpecFixtures.with_temp_dir do |dir|
        src_dir = File.join(dir, "src")
        Dir.mkdir_p(src_dir)

        albedo = Luster::Image.solid(32, 32, 0.6_f32, 0.4_f32, 0.2_f32, 1.0_f32, Luster::ColorSpace::SRGB)
        orm = Luster::Image.solid(32, 32, 0.9_f32, 0.25_f32, 0.5_f32, 1.0_f32, Luster::ColorSpace::Linear)
        noisy = make_noisy_normal(32)
        Luster.write(File.join(src_dir, "hull_albedo.png"), albedo)
        Luster.write(File.join(src_dir, "hull_orm.png"), orm)
        Luster.write(File.join(src_dir, "hull_normal.png"), noisy)

        orm_path = File.join(src_dir, "hull_orm.png")
        nrm_path = File.join(src_dir, "hull_normal.png")
        stdout_io = IO::Memory.new
        stderr_io = IO::Memory.new

        # 1. luster mips --toksvig-normal --pixel-format bc7 -> DX10 BC7 DDS
        bc7_dds = File.join(dir, "hull_orm_tok.dds")
        Luster::CLI.run(
          ["mips", orm_path, "--toksvig-normal", nrm_path, "--pixel-format", "bc7", "--quality", "80", "-o", bc7_dds],
          stdout_io, stderr_io
        ).should eq(0), stderr_io.to_s
        dds_info = Luster.inspect_file(bc7_dds)
        dds_info.gpu_format.should eq("BC7_UNORM")
        dds_info.mip_levels.should eq(6)
        dds_info.lossless?.should be_false

        # Unpack BC7 DDS with basisu and verify Toksvig roughness ramp is preserved
        unpack_dir = File.join(dir, "unpack_bc7")
        Dir.mkdir_p(unpack_dir)
        status = Process.run(basisu_bin, ["-unpack", "-no_ktx", bc7_dds], chdir: unpack_dir, output: IO::Memory.new, error: IO::Memory.new)
        status.success?.should be_true
        mip0 = Luster.read(File.join(unpack_dir, "hull_orm_tok_unpacked_rgba_BC7_RGBA_level_0_face_0_layer_0000.png"), color_space: Luster::ColorSpace::Linear)
        mip1 = Luster.read(File.join(unpack_dir, "hull_orm_tok_unpacked_rgba_BC7_RGBA_level_1_face_0_layer_0000.png"), color_space: Luster::ColorSpace::Linear)
        mip2 = Luster.read(File.join(unpack_dir, "hull_orm_tok_unpacked_rgba_BC7_RGBA_level_2_face_0_layer_0000.png"), color_space: Luster::ColorSpace::Linear)
        mip0.pixel(0, 0)[1].should be_close(0.25_f32, 0.02_f32)
        mip1.pixel(0, 0)[1].should be > mip0.pixel(0, 0)[1] + 0.1_f32
        mip2.pixel(0, 0)[1].should be >= mip1.pixel(0, 0)[1]
        mip1.pixel(0, 0)[0].should be_close(0.9_f32, 0.03_f32)
        mip1.pixel(0, 0)[2].should be_close(0.5_f32, 0.03_f32)

        # 2. BC7 KTX2 (with zlib), ETC2 RGBA8 KTX2, ETC2 RGB8 KTX2
        {
          {"bc7", "BC7_UNORM_BLOCK", "zlib"},
          {"etc2", "ETC2_R8G8B8A8_UNORM_BLOCK", "none"},
          {"etc2_rgb8", "ETC2_R8G8B8_UNORM_BLOCK", "none"},
        }.each do |pf_arg, expected_fmt, sc_arg|
          out_ktx = File.join(dir, "tok_#{pf_arg}.ktx2")
          Luster::CLI.run(
            ["mips", orm_path, "--toksvig-normal", nrm_path, "--pixel-format", pf_arg, "--supercompression", sc_arg, "-o", out_ktx],
            stdout_io, stderr_io
          ).should eq(0), stderr_io.to_s
          k_info = Luster.inspect_file(out_ktx)
          k_info.gpu_format.should eq(expected_fmt)
          k_info.mip_levels.should eq(6)
          k_info.supercompression.should eq(sc_arg)
          k_info.lossless?.should be_false
        end

        # 3. BasisU UASTC KTX2 custom mips via mips --toksvig-normal and cook --toksvig
        uastc_ktx = File.join(dir, "tok_uastc.ktx2")
        Luster::CLI.run(
          ["mips", orm_path, "--toksvig-normal", nrm_path, "--ktx2-mode", "uastc", "--no-rdo", "-o", uastc_ktx],
          stdout_io, stderr_io
        ).should eq(0), stderr_io.to_s
        Luster.inspect_file(uastc_ktx).mip_levels.should eq(6)

        unpack_uastc = File.join(dir, "unpack_uastc")
        Dir.mkdir_p(unpack_uastc)
        status_u = Process.run(basisu_bin, ["-unpack", "-no_ktx", uastc_ktx], chdir: unpack_uastc, output: IO::Memory.new, error: IO::Memory.new)
        status_u.success?.should be_true
        u0 = Luster.read(File.join(unpack_uastc, "tok_uastc_unpacked_rgba_BC7_RGBA_level_0_face_0_layer_0000.png"), color_space: Luster::ColorSpace::Linear)
        u1 = Luster.read(File.join(unpack_uastc, "tok_uastc_unpacked_rgba_BC7_RGBA_level_1_face_0_layer_0000.png"), color_space: Luster::ColorSpace::Linear)
        u1.pixel(0, 0)[1].should be > u0.pixel(0, 0)[1] + 0.1_f32

        # 4. Cook --target godot4 with --pixel-format bc7 (DDS) and etc2 (KTX2) auto-selects SRGB for albedo & UNORM for ORM/normal
        out_bc7_dir = File.join(dir, "cook_bc7")
        Luster::CLI.run(
          ["cook", src_dir, "-o", out_bc7_dir, "--target", "godot4", "--format", "dds", "--mips", "--pixel-format", "bc7", "--toksvig", "--no-material"],
          stdout_io, stderr_io
        ).should eq(0), stderr_io.to_s
        Luster.inspect_file(File.join(out_bc7_dir, "hull_albedo.dds")).gpu_format.should eq("BC7_UNORM_SRGB")
        Luster.inspect_file(File.join(out_bc7_dir, "hull_orm.dds")).gpu_format.should eq("BC7_UNORM")
        Luster.inspect_file(File.join(out_bc7_dir, "hull_normal.dds")).gpu_format.should eq("BC7_UNORM")

        out_etc2_dir = File.join(dir, "cook_etc2")
        Luster::CLI.run(
          ["cook", src_dir, "-o", out_etc2_dir, "--target", "godot4", "--format", "ktx2", "--mips", "--pixel-format", "etc2", "--toksvig", "--no-material"],
          stdout_io, stderr_io
        ).should eq(0), stderr_io.to_s
        Luster.inspect_file(File.join(out_etc2_dir, "hull_albedo.ktx2")).gpu_format.should eq("ETC2_R8G8B8A8_SRGB_BLOCK")
        Luster.inspect_file(File.join(out_etc2_dir, "hull_orm.ktx2")).gpu_format.should eq("ETC2_R8G8B8A8_UNORM_BLOCK")
        Luster.inspect_file(File.join(out_etc2_dir, "hull_normal.ktx2")).gpu_format.should eq("ETC2_R8G8B8A8_UNORM_BLOCK")

        # 5. Cook --ktx2-mode uastc --mips --toksvig preserves Toksvig mips without fallback warning
        cook_err = IO::Memory.new
        out_uastc_dir = File.join(dir, "cook_uastc")
        Luster::CLI.run(
          ["cook", src_dir, "-o", out_uastc_dir, "--format", "ktx2", "--mips", "--ktx2-mode", "uastc", "--no-rdo", "--toksvig", "--no-material"],
          stdout_io, cook_err
        ).should eq(0), cook_err.to_s
        cook_err.to_s.should_not contain("Toksvig applied to base ORM")
        Luster.inspect_file(File.join(out_uastc_dir, "hull_orm.ktx2")).mip_levels.should eq(6)

        # 6. Cook --target godot4 --format ktx2 --pixel-format bc7 emits BC7_UNORM_BLOCK (145) + DFD transferFunction=1
        #    while still encoding sRGB pixel values for albedo.
        if Process.find_executable("zstd")
          godot_src_dir = File.join(dir, "godot_src")
          Dir.mkdir_p(godot_src_dir)
          mid_gray_linear = 0.214_f32
          Luster.write(File.join(godot_src_dir, "hull_albedo.png"), Luster::Image.solid(16, 16, mid_gray_linear, mid_gray_linear, mid_gray_linear, 1.0_f32, Luster::ColorSpace::SRGB))
          Luster.write(File.join(godot_src_dir, "hull_orm.png"), orm)
          Luster.write(File.join(godot_src_dir, "hull_normal.png"), noisy)

          out_godot_ktx2_dir = File.join(dir, "cook_godot_bc7_ktx2")
          Luster::CLI.run(
            ["cook", godot_src_dir, "-o", out_godot_ktx2_dir, "--target", "godot4", "--format", "ktx2", "--mips", "--pixel-format", "bc7", "--supercompression", "zstd", "--toksvig", "--no-material"],
            stdout_io, stderr_io
          ).should eq(0), stderr_io.to_s

          albedo_ktx_path = File.join(out_godot_ktx2_dir, "hull_albedo.ktx2")
          albedo_ktx = Luster.read_file_bytes(albedo_ktx_path)
          albedo_hdr = Luster::Codec::KTX2.inspect(albedo_ktx)
          albedo_hdr.vk_format.should eq(145_u32)
          albedo_hdr.vk_format_name.should eq("BC7_UNORM_BLOCK")
          albedo_hdr.supercompression_name.should eq("zstd")
          dfd_off = IO::ByteFormat::LittleEndian.decode(UInt32, albedo_ktx[48, 4]).to_i32
          albedo_ktx[dfd_off + 14].should eq(1_u8)

          # Wrap the decompressed mip 0 BC7 block payload from the KTX2 into a minimal DX10 DDS
          # so basisu -unpack (which only reads BasisU KTX2 or DDS) can decode the exact stored blocks.
          lvl0_off = IO::ByteFormat::LittleEndian.decode(UInt64, albedo_ktx[80, 8]).to_i32
          lvl0_len = IO::ByteFormat::LittleEndian.decode(UInt64, albedo_ktx[88, 8]).to_i32
          lvl0_uncomp = IO::ByteFormat::LittleEndian.decode(UInt64, albedo_ktx[96, 8]).to_i32
          zstd_out = IO::Memory.new
          zstd_err = IO::Memory.new
          z_st = Process.run("zstd", ["-d", "-q", "-c"], input: IO::Memory.new(albedo_ktx[lvl0_off, lvl0_len]), output: zstd_out, error: zstd_err)
          z_st.success?.should be_true, zstd_err.to_s
          raw_mip0 = zstd_out.to_slice
          raw_mip0.size.should eq(lvl0_uncomp)

          bc7_dds_io = IO::Memory.new
          bc7_dds_io.write(Luster::Codec::DDS::MAGIC)
          bc7_dds_io.write_bytes(124_u32, IO::ByteFormat::LittleEndian)
          flags = Luster::Codec::DDS::DDSD_CAPS | Luster::Codec::DDS::DDSD_HEIGHT |
                  Luster::Codec::DDS::DDSD_WIDTH | Luster::Codec::DDS::DDSD_PIXELFORMAT |
                  Luster::Codec::DDS::DDSD_LINEARSIZE
          bc7_dds_io.write_bytes(flags, IO::ByteFormat::LittleEndian)
          bc7_dds_io.write_bytes(16_u32, IO::ByteFormat::LittleEndian)
          bc7_dds_io.write_bytes(16_u32, IO::ByteFormat::LittleEndian)
          bc7_dds_io.write_bytes(raw_mip0.size.to_u32, IO::ByteFormat::LittleEndian)
          bc7_dds_io.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
          bc7_dds_io.write_bytes(1_u32, IO::ByteFormat::LittleEndian)
          11.times { bc7_dds_io.write_bytes(0_u32, IO::ByteFormat::LittleEndian) }
          bc7_dds_io.write_bytes(32_u32, IO::ByteFormat::LittleEndian)
          bc7_dds_io.write_bytes(Luster::Codec::DDS::DDPF_FOURCC, IO::ByteFormat::LittleEndian)
          bc7_dds_io.write("DX10".to_slice)
          5.times { bc7_dds_io.write_bytes(0_u32, IO::ByteFormat::LittleEndian) }
          bc7_dds_io.write_bytes(Luster::Codec::DDS::DDSCAPS_TEXTURE, IO::ByteFormat::LittleEndian)
          4.times { bc7_dds_io.write_bytes(0_u32, IO::ByteFormat::LittleEndian) }
          bc7_dds_io.write_bytes(Luster::GPUPixelFormat::BC7Unorm.dxgi_format, IO::ByteFormat::LittleEndian)
          bc7_dds_io.write_bytes(Luster::Codec::DDS::D3D10_RESOURCE_DIMENSION_TEXTURE2D, IO::ByteFormat::LittleEndian)
          bc7_dds_io.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
          bc7_dds_io.write_bytes(1_u32, IO::ByteFormat::LittleEndian)
          bc7_dds_io.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
          bc7_dds_io.write(raw_mip0)

          wrap_dds_path = File.join(dir, "godot_albedo_mip0.dds")
          File.write(wrap_dds_path, bc7_dds_io.to_slice)

          unpack_godot = File.join(dir, "unpack_godot_bc7")
          Dir.mkdir_p(unpack_godot)
          g_err = IO::Memory.new
          status_g = Process.run(basisu_bin, ["-unpack", "-no_ktx", wrap_dds_path], chdir: unpack_godot, output: IO::Memory.new, error: g_err)
          status_g.success?.should be_true, g_err.to_s
          unpacked_mip0 = Dir.glob(File.join(unpack_godot, "*_BC7_RGBA_*.png")).first?
          unpacked_mip0.should_not be_nil
          decoded_albedo = Luster.read(unpacked_mip0.not_nil!, color_space: Luster::ColorSpace::Linear)
          # Linear 0.214 encodes to ~0.50 sRGB (~128/255), proving is_srgb = true was used.
          decoded_albedo.pixel(0, 0)[0].should be > 0.4_f32
        end
      end
    end
  end

  it "emits BC7_UNORM_BLOCK (145) and transferFunction=1 for target godot4 while passing BC7SRGB to BlockEncoder" do
    prev_hook = Luster::Codec::BlockEncoder.in_process_block_encoder
    seen_formats = [] of Luster::GPUPixelFormat
    begin
      Luster::Codec::BlockEncoder.in_process_block_encoder = ->(mip_levels : Array(Array(Luster::Image)), fmt : Luster::GPUPixelFormat, _q : Int32) do
        seen_formats << fmt
        base_w = mip_levels[0][0].width
        base_h = mip_levels[0][0].height
        Array(Array(Bytes)).new(mip_levels.size) do |lvl|
          mw = Math.max(1, base_w >> lvl)
          mh = Math.max(1, base_h >> lvl)
          sz = fmt.level_byte_size(mw, mh)
          Array(Bytes).new(mip_levels[lvl].size) { Bytes.new(sz, 0x42_u8) }
        end
      end

      img = Luster::Image.solid(16, 16, 0.214_f32, 0.214_f32, 0.214_f32, 1.0_f32, Luster::ColorSpace::SRGB)
      mips = Luster::Transforms::Mips.generate(img)

      godot_ktx = Luster.encode_gpu_container(mips, format: Luster::Format::KTX2, pixel_format: Luster::GPUPixelFormat::BC7SRGB, target: Luster::Target::Godot4)
      seen_formats.last.should eq(Luster::GPUPixelFormat::BC7SRGB)
      godot_hdr = Luster::Codec::KTX2.inspect(godot_ktx)
      godot_hdr.vk_format.should eq(145_u32)
      godot_hdr.vk_format_name.should eq("BC7_UNORM_BLOCK")
      godot_dfd_off = IO::ByteFormat::LittleEndian.decode(UInt32, godot_ktx[48, 4]).to_i32
      godot_ktx[godot_dfd_off + 14].should eq(1_u8)

      default_ktx = Luster.encode_gpu_container(mips, format: Luster::Format::KTX2, pixel_format: Luster::GPUPixelFormat::BC7SRGB)
      seen_formats.last.should eq(Luster::GPUPixelFormat::BC7SRGB)
      default_hdr = Luster::Codec::KTX2.inspect(default_ktx)
      default_hdr.vk_format.should eq(146_u32)
      default_hdr.vk_format_name.should eq("BC7_SRGB_BLOCK")
      default_dfd_off = IO::ByteFormat::LittleEndian.decode(UInt32, default_ktx[48, 4]).to_i32
      default_ktx[default_dfd_off + 14].should eq(2_u8)
    ensure
      Luster::Codec::BlockEncoder.in_process_block_encoder = prev_hook
    end
  end

  it "serializes concurrent zstd CLI fallback encoding and supports in-process zstd hooks without PATH" do
    prev_comp = Luster::Codec::KTX2.in_process_zstd_compressor
    prev_decomp = Luster::Codec::KTX2.in_process_zstd_decompressor
    prev_path = ENV["PATH"]?
    begin
      if Process.find_executable("zstd")
        Luster::Codec::KTX2.in_process_zstd_compressor = nil
        Luster::Codec::KTX2.in_process_zstd_decompressor = nil

        img = Luster::Image.solid(16, 16, 0.3_f32, 0.6_f32, 0.9_f32, 1.0_f32, Luster::ColorSpace::Linear)
        mips = Luster::Transforms::Mips.generate(img)
        encoded = Array(Bytes).new(4, Bytes.empty)
        Luster::Parallel.each_index(4) do |idx|
          encoded[idx] = Luster.encode_gpu_container(
            mips,
            format: Luster::Format::KTX2,
            pixel_format: Luster::GPUPixelFormat::RGBA8Unorm,
            supercompression: Luster::Codec::KTX2::Supercompression::Zstd
          )
        end
        encoded.each do |bytes|
          container = Luster.decode_container(bytes)
          container.level_count.should eq(5)
          container.supercompression.should eq(Luster::Codec::KTX2::Supercompression::Zstd)
        end
      end

      # Verify in-process zstd hooks work with empty PATH (zero subprocess spawning).
      comp_calls = 0
      decomp_calls = 0
      Luster::Codec::KTX2.in_process_zstd_compressor = ->(data : Bytes, _level : Int32) do
        comp_calls += 1
        data.dup
      end
      Luster::Codec::KTX2.in_process_zstd_decompressor = ->(data : Bytes, expected_size : Int32) do
        decomp_calls += 1
        data[0, expected_size].dup
      end
      ENV["PATH"] = ""

      img = Luster::Image.solid(8, 8, 0.4_f32, 0.5_f32, 0.6_f32, 1.0_f32, Luster::ColorSpace::Linear)
      mips = Luster::Transforms::Mips.generate(img)
      bytes = Luster.encode_gpu_container(
        mips,
        format: Luster::Format::KTX2,
        pixel_format: Luster::GPUPixelFormat::RGBA8Unorm,
        supercompression: Luster::Codec::KTX2::Supercompression::Zstd
      )
      container = Luster.decode_container(bytes)
      container.level_count.should eq(4)
      comp_calls.should eq(4)
      decomp_calls.should eq(4)
    ensure
      Luster::Codec::KTX2.in_process_zstd_compressor = prev_comp
      Luster::Codec::KTX2.in_process_zstd_decompressor = prev_decomp
      if prev_path
        ENV["PATH"] = prev_path
      else
        ENV.delete("PATH")
      end
    end
  end
end
