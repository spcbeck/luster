require "./spec_helper"

describe "Pure-Crystal KTX2 and DDS GPU containers" do
  it "round-trips 2D mipmapped KTX2 across RGBA8, RGBA16F, and RGBA32F with None and Zlib supercompression" do
    hdr_img = Luster::Image.new(8, 8, Luster::ColorSpace::HDR)
    8.times do |y|
      8.times do |x|
        hdr_img.set_pixel(x, y, 12.5_f32, 0.5_f32, 2.25_f32, 1.0_f32)
      end
    end
    hdr_mips = Luster::Transforms::Mips.generate(hdr_img).map { |mip| [mip] }

    [
      {Luster::GPUPixelFormat::RGBA16F, Luster::Codec::KTX2::Supercompression::None},
      {Luster::GPUPixelFormat::RGBA16F, Luster::Codec::KTX2::Supercompression::Zlib},
      {Luster::GPUPixelFormat::RGBA32F, Luster::Codec::KTX2::Supercompression::Zlib},
    ].each do |gpu_fmt, supercomp|
      io = IO::Memory.new
      Luster::Codec::KTX2.encode(hdr_mips, io, pixel_format: gpu_fmt, supercompression: supercomp)
      bytes = io.to_slice

      info = Luster.inspect(bytes)
      info.format.should eq(Luster::Format::KTX2)
      info.width.should eq(8)
      info.height.should eq(8)
      info.mip_levels.should eq(4)
      info.face_count.should eq(1)
      info.supercompression.should eq(supercomp.label)

      decoded = Luster::Codec::KTX2.decode(bytes)
      decoded.level_count.should eq(4)
      decoded.face_count.should eq(1)
      decoded.kvd["KTXwriter"]?.should eq("luster #{Luster::VERSION}")
      decoded.kvd["KTXorientation"]?.should eq("rd")

      r, g, b, a = decoded.mip_levels[0][0].pixel(3, 3)
      r.should be_close(12.5_f32, 0.02_f32)
      g.should be_close(0.5_f32, 1e-3_f32)
      b.should be_close(2.25_f32, 0.01_f32)
      a.should be_close(1.0_f32, 1e-3_f32)
      decoded.mip_levels[3][0].width.should eq(1)
    end

    # RGBA8_SRGB round-trip
    srgb_img = Luster::Image.solid(4, 4, 0.5_f32, 0.25_f32, 0.75_f32, 1.0_f32, Luster::ColorSpace::SRGB)
    srgb_bytes = Luster.encode(srgb_img, format: Luster::Format::KTX2)
    srgb_decoded = Luster.decode(srgb_bytes)
    srgb_decoded.color_space.should eq(Luster::ColorSpace::SRGB)
    srgb_decoded.pixel(1, 1)[0].should be_close(0.5_f32, 0.01_f32)
  end

  it "round-trips 6-face mipmapped cubemaps in KTX2 and DDS" do
    faces = Array(Luster::Image).new(6) do |face_idx|
      Luster::Image.solid(8, 8, (face_idx + 1).to_f32 * 2.0_f32, 0.5_f32, 1.0_f32, 1.0_f32, Luster::ColorSpace::HDR)
    end
    cmap = Luster::Cubemap.new(faces)
    mip_cube = Luster::Transforms::Mips.generate_cubemap(cmap)

    # KTX2 cubemap + zlib
    ktx_io = IO::Memory.new
    Luster::Codec::KTX2.encode(mip_cube, ktx_io, pixel_format: Luster::GPUPixelFormat::RGBA16F, supercompression: Luster::Codec::KTX2::Supercompression::Zlib)
    ktx_bytes = ktx_io.to_slice
    ktx_info = Luster.inspect(ktx_bytes)
    ktx_info.face_count.should eq(6)
    ktx_info.mip_levels.should eq(4)

    ktx_decoded = Luster::Codec::KTX2.decode(ktx_bytes)
    6.times do |face_idx|
      ktx_decoded.mip_levels[0][face_idx].pixel(2, 2)[0].should be_close((face_idx + 1).to_f32 * 2.0_f32, 0.02_f32)
      ktx_decoded.mip_levels[2][face_idx].width.should eq(2)
    end

    # DDS cubemap
    dds_io = IO::Memory.new
    Luster::Codec::DDS.encode(mip_cube, dds_io, pixel_format: Luster::GPUPixelFormat::RGBA16F)
    dds_bytes = dds_io.to_slice
    dds_info = Luster.inspect(dds_bytes)
    dds_info.format.should eq(Luster::Format::DDS)
    dds_info.face_count.should eq(6)
    dds_info.mip_levels.should eq(4)
    dds_info.gpu_format.should eq("R16G16B16A16_FLOAT")

    dds_decoded = Luster::Codec::DDS.decode(dds_bytes)
    6.times do |face_idx|
      dds_decoded.mip_levels[0][face_idx].pixel(2, 2)[0].should be_close((face_idx + 1).to_f32 * 2.0_f32, 0.02_f32)
      dds_decoded.mip_levels[3][face_idx].width.should eq(1)
    end

    # Single-level Cubemap convenience overloads and GPUPixelFormat#label
    Luster::GPUPixelFormat::RGBA16F.label.should eq("RGBA16F")
    cube_ktx = IO::Memory.new
    Luster::Codec::KTX2.encode(cmap, cube_ktx)
    Luster::Codec::KTX2.inspect(cube_ktx.to_slice).face_count.should eq(6)

    cube_dds = IO::Memory.new
    Luster::Codec::DDS.encode(cmap, cube_dds)
    Luster::Codec::DDS.inspect(cube_dds.to_slice).face_count.should eq(6)
  end

  it "inspects compressed BC7 KTX2 headers cleanly without decoding pixels" do
    # Build a valid minimal 80-byte KTX2 header claiming VK_FORMAT_BC7_SRGB_BLOCK (146)
    buf = Bytes.new(80, 0_u8)
    Luster::Codec::KTX2::MAGIC.copy_to(buf)
    IO::ByteFormat::LittleEndian.encode(146_u32, buf[12, 4]) # BC7_SRGB_BLOCK
    IO::ByteFormat::LittleEndian.encode(1_u32, buf[16, 4])
    IO::ByteFormat::LittleEndian.encode(1024_u32, buf[20, 4])
    IO::ByteFormat::LittleEndian.encode(1024_u32, buf[24, 4])
    IO::ByteFormat::LittleEndian.encode(1_u32, buf[36, 4])  # faceCount
    IO::ByteFormat::LittleEndian.encode(11_u32, buf[40, 4]) # levelCount

    info = Luster.inspect(buf, filename: "hull.ktx2")
    info.format.should eq(Luster::Format::KTX2)
    info.width.should eq(1024)
    info.height.should eq(1024)
    info.mip_levels.should eq(11)
    info.gpu_format.should eq("BC7_SRGB_BLOCK")

    expect_raises(Luster::FormatError) do
      Luster::Codec::KTX2.decode(buf)
    end
  end

  it "treats DDS without DDSD_MIPMAPCOUNT flag as 1 mip level and rejects oversized headers with FormatError" do
    dds_hdr = Bytes.new(148, 0_u8)
    Luster::Codec::DDS::MAGIC.copy_to(dds_hdr)
    IO::ByteFormat::LittleEndian.encode(124_u32, dds_hdr[4, 4])
    # Flags omit DDSD_MIPMAPCOUNT even though mipMapCount field is 5
    flags = Luster::Codec::DDS::DDSD_CAPS | Luster::Codec::DDS::DDSD_HEIGHT | Luster::Codec::DDS::DDSD_WIDTH | Luster::Codec::DDS::DDSD_PIXELFORMAT
    IO::ByteFormat::LittleEndian.encode(flags, dds_hdr[8, 4])
    IO::ByteFormat::LittleEndian.encode(16_u32, dds_hdr[12, 4])
    IO::ByteFormat::LittleEndian.encode(16_u32, dds_hdr[16, 4])
    IO::ByteFormat::LittleEndian.encode(5_u32, dds_hdr[28, 4])
    IO::ByteFormat::LittleEndian.encode(32_u32, dds_hdr[76, 4])
    IO::ByteFormat::LittleEndian.encode(Luster::Codec::DDS::DDPF_FOURCC, dds_hdr[80, 4])
    "DX10".to_slice.copy_to(dds_hdr[84, 4])
    IO::ByteFormat::LittleEndian.encode(28_u32, dds_hdr[128, 4])

    dds_info = Luster::Codec::DDS.inspect(dds_hdr)
    dds_info.level_count.should eq(1)

    # Oversized KTX2 width > Int32::MAX raises FormatError (not OverflowError)
    ktx_bad = Bytes.new(80, 0_u8)
    Luster::Codec::KTX2::MAGIC.copy_to(ktx_bad)
    IO::ByteFormat::LittleEndian.encode(37_u32, ktx_bad[12, 4])
    IO::ByteFormat::LittleEndian.encode(0x9000_0000_u32, ktx_bad[20, 4])
    expect_raises(Luster::FormatError) { Luster::Codec::KTX2.inspect(ktx_bad) }

    # Oversized DDS dimensions > Int32::MAX raise FormatError
    IO::ByteFormat::LittleEndian.encode(0x9000_0000_u32, dds_hdr[16, 4])
    expect_raises(Luster::FormatError) { Luster::Codec::DDS.inspect(dds_hdr) }

    # Oversized TGA buffer requirement raises FormatError
    tga_bad = Bytes.new(18, 0_u8)
    tga_bad[2] = 2_u8
    IO::ByteFormat::LittleEndian.encode(65000_u16, tga_bad[12, 2])
    IO::ByteFormat::LittleEndian.encode(65000_u16, tga_bad[14, 2])
    tga_bad[16] = 32_u8
    expect_raises(Luster::FormatError) { Luster::Codec::TGA.decode(tga_bad) }
  end

  it "provides unified in-memory and file TextureContainer encode/decode APIs" do
    img = Luster::Image.solid(8, 8, 0.25_f32, 0.5_f32, 0.75_f32, 1.0_f32, Luster::ColorSpace::Linear)
    mips = Luster::Transforms::Mips.generate(img)

    # 2D mip chain -> Bytes -> TextureContainer
    ktx_bytes = Luster.encode_gpu_container(
      mips,
      format: Luster::Format::KTX2,
      pixel_format: Luster::GPUPixelFormat::RGBA8Unorm,
      supercompression: Luster::Codec::KTX2::Supercompression::Zlib
    )
    ktx_container = Luster.decode_container(ktx_bytes)
    ktx_container.format.should eq(Luster::Format::KTX2)
    ktx_container.cubemap?.should be_false
    ktx_container.level_count.should eq(4)
    ktx_container.supercompression.should eq(Luster::Codec::KTX2::Supercompression::Zlib)
    ktx_container.base_image.width.should eq(8)
    ktx_container.mip_chain.size.should eq(4)
    ktx_container.mip_chain[3].width.should eq(1)

    # Cubemap -> IO -> TextureContainer
    faces = Array(Luster::Image).new(6) do |face_idx|
      Luster::Image.solid(4, 4, (face_idx + 1) * 0.1_f32, 0.5_f32, 0.2_f32, 1.0_f32, Luster::ColorSpace::Linear)
    end
    cmap = Luster::Cubemap.new(faces)
    dds_io = IO::Memory.new
    Luster.encode_gpu_container(cmap, dds_io, format: Luster::Format::DDS)
    dds_io.rewind
    dds_container = Luster.decode_container(dds_io)
    dds_container.format.should eq(Luster::Format::DDS)
    dds_container.cubemap?.should be_true
    dds_container.face_count.should eq(6)
    extracted_cube = dds_container.cubemap
    extracted_cube[3].pixel(1, 1)[0].should be_close(0.4_f32, 0.02_f32)

    # Disk write + read_container
    SpecFixtures.with_temp_dir do |dir|
      out_path = File.join(dir, "cube.ktx2")
      Luster.write_gpu_container(out_path, cmap, format: Luster::Format::KTX2)
      read_back = Luster.read_container(out_path)
      read_back.cubemap?.should be_true
      read_back.face_count.should eq(6)
    end

    # Calling decode_container on PNG bytes raises FormatError
    png_bytes = Luster.encode(img, format: Luster::Format::PNG)
    expect_raises(Luster::FormatError) { Luster.decode_container(png_bytes) }
  end

  it "decodes legacy uncompressed 32-bit BGRA8 DDS files swapping B and R channels" do
    # 128-byte DDS header + 2x2 * 4 bytes = 144 bytes
    buf = Bytes.new(144, 0_u8)
    Luster::Codec::DDS::MAGIC.copy_to(buf)
    IO::ByteFormat::LittleEndian.encode(124_u32, buf[4, 4])
    flags = Luster::Codec::DDS::DDSD_CAPS | Luster::Codec::DDS::DDSD_HEIGHT | Luster::Codec::DDS::DDSD_WIDTH | Luster::Codec::DDS::DDSD_PIXELFORMAT
    IO::ByteFormat::LittleEndian.encode(flags, buf[8, 4])
    IO::ByteFormat::LittleEndian.encode(2_u32, buf[12, 4]) # height
    IO::ByteFormat::LittleEndian.encode(2_u32, buf[16, 4]) # width
    IO::ByteFormat::LittleEndian.encode(32_u32, buf[76, 4])
    IO::ByteFormat::LittleEndian.encode(Luster::Codec::DDS::DDPF_RGB | Luster::Codec::DDS::DDPF_ALPHAPIXELS, buf[80, 4])
    IO::ByteFormat::LittleEndian.encode(32_u32, buf[88, 4])         # rgbBitCount
    IO::ByteFormat::LittleEndian.encode(0x00FF0000_u32, buf[92, 4]) # R mask
    IO::ByteFormat::LittleEndian.encode(0x0000FF00_u32, buf[96, 4]) # G mask
    IO::ByteFormat::LittleEndian.encode(0x000000FF_u32, buf[100, 4])
    IO::ByteFormat::LittleEndian.encode(0xFF000000_u32, buf[104, 4])

    # Pixel (0, 0) in BGRA byte order: B=51, G=128, R=255, A=128
    buf[128] = 51_u8
    buf[129] = 128_u8
    buf[130] = 255_u8
    buf[131] = 128_u8

    hdr = Luster::Codec::DDS.inspect(buf)
    hdr.format_name.should eq("B8G8R8A8_UNORM")
    hdr.legacy_bgra?.should be_true

    decoded = Luster::Codec::DDS.decode(buf, color_space: Luster::ColorSpace::Linear)
    r, g, b, a = decoded.mip_levels[0][0].pixel(0, 0)
    r.should be_close(1.0_f32, 1e-3_f32)
    g.should be_close(128.0_f32 / 255.0_f32, 1e-3_f32)
    b.should be_close(51.0_f32 / 255.0_f32, 1e-3_f32)
    a.should be_close(128.0_f32 / 255.0_f32, 1e-3_f32)
  end

  it "rejects KTX2 zlib streams whose uncompressed payload exceeds expected mip byte length" do
    img = Luster::Image.solid(2, 2, 1.0_f32, 0.5_f32, 0.25_f32, 1.0_f32, Luster::ColorSpace::Linear)
    # Build a valid KTX2 + Zlib bytes buffer, then tamper uncompressedByteLength header field
    valid = Luster.encode_gpu_container(
      [[img]],
      format: Luster::Format::KTX2,
      pixel_format: Luster::GPUPixelFormat::RGBA8Unorm,
      supercompression: Luster::Codec::KTX2::Supercompression::Zlib
    )

    tampered_hdr = valid.dup
    # Level 0 index entry starts at offset 80: byteOffset(8), byteLength(8), uncompressedByteLength(8 at offset 96)
    IO::ByteFormat::LittleEndian.encode(999999_u64, tampered_hdr[96, 8])
    expect_raises(Luster::FormatError) do
      Luster::Codec::KTX2.decode(tampered_hdr)
    end

    # Replace zlib payload with compressed stream containing more bytes than expected (16 bytes expected for 2x2 RGBA8)
    bomb_z = IO::Memory.new
    Compress::Zlib::Writer.open(bomb_z, &.write(Bytes.new(64, 0xAA_u8)))
    bomb_bytes = bomb_z.to_slice
    level_offset = IO::ByteFormat::LittleEndian.decode(UInt64, valid[80, 8]).to_i32
    rebuilt = IO::Memory.new
    rebuilt.write(valid[0, level_offset])
    rebuilt.write(bomb_bytes)
    bomb_ktx = rebuilt.to_slice
    IO::ByteFormat::LittleEndian.encode(bomb_bytes.size.to_u64, bomb_ktx[88, 8])
    expect_raises(Luster::FormatError) do
      Luster::Codec::KTX2.decode(bomb_ktx)
    end
  end

  it "decodes legacy opaque BGRX DDS with alpha = 1.0 and rejects DX10 array/3D slices" do
    buf = Bytes.new(144, 0_u8)
    Luster::Codec::DDS::MAGIC.copy_to(buf)
    IO::ByteFormat::LittleEndian.encode(124_u32, buf[4, 4])
    flags = Luster::Codec::DDS::DDSD_CAPS | Luster::Codec::DDS::DDSD_HEIGHT | Luster::Codec::DDS::DDSD_WIDTH | Luster::Codec::DDS::DDSD_PIXELFORMAT
    IO::ByteFormat::LittleEndian.encode(flags, buf[8, 4])
    IO::ByteFormat::LittleEndian.encode(2_u32, buf[12, 4])
    IO::ByteFormat::LittleEndian.encode(2_u32, buf[16, 4])
    IO::ByteFormat::LittleEndian.encode(32_u32, buf[76, 4])
    IO::ByteFormat::LittleEndian.encode(Luster::Codec::DDS::DDPF_RGB, buf[80, 4])
    IO::ByteFormat::LittleEndian.encode(32_u32, buf[88, 4])
    IO::ByteFormat::LittleEndian.encode(0x00FF0000_u32, buf[92, 4])
    IO::ByteFormat::LittleEndian.encode(0x0000FF00_u32, buf[96, 4])
    IO::ByteFormat::LittleEndian.encode(0x000000FF_u32, buf[100, 4])
    buf[128] = 64_u8
    buf[129] = 128_u8
    buf[130] = 255_u8
    buf[131] = 0_u8

    info = Luster::Codec::DDS.inspect(buf)
    info.has_alpha?.should be_false
    decoded = Luster::Codec::DDS.decode(buf, color_space: Luster::ColorSpace::Linear)
    decoded.mip_levels[0][0].pixel(0, 0)[3].should eq(1.0_f32)

    dx10_arr = Bytes.new(148, 0_u8)
    Luster::Codec::DDS::MAGIC.copy_to(dx10_arr)
    IO::ByteFormat::LittleEndian.encode(124_u32, dx10_arr[4, 4])
    IO::ByteFormat::LittleEndian.encode(flags, dx10_arr[8, 4])
    IO::ByteFormat::LittleEndian.encode(2_u32, dx10_arr[12, 4])
    IO::ByteFormat::LittleEndian.encode(2_u32, dx10_arr[16, 4])
    IO::ByteFormat::LittleEndian.encode(32_u32, dx10_arr[76, 4])
    IO::ByteFormat::LittleEndian.encode(Luster::Codec::DDS::DDPF_FOURCC, dx10_arr[80, 4])
    "DX10".to_slice.copy_to(dx10_arr[84, 4])
    IO::ByteFormat::LittleEndian.encode(28_u32, dx10_arr[128, 4])
    IO::ByteFormat::LittleEndian.encode(3_u32, dx10_arr[132, 4])
    IO::ByteFormat::LittleEndian.encode(4_u32, dx10_arr[140, 4]) # arraySize = 4
    expect_raises(Luster::FormatError) { Luster::Codec::DDS.decode(dx10_arr) }
  end

  it "honors rdo flag in BasisU KTX2 encoding and backend args" do
    args_with_rdo = Luster::Codec::BasisU.build_backend_args(
      bin_name: "basisu",
      in_png: "in.png",
      out_ktx2: "out.ktx2",
      use_uastc: true,
      is_data: false,
      quality: 90,
      uastc_level: 2,
      etc1s_qlevel: 229,
      gen_mips: true,
      max_levels: nil,
      rdo: true
    )
    args_with_rdo.should contain("-uastc_rdo_l")

    args_no_rdo = Luster::Codec::BasisU.build_backend_args(
      bin_name: "basisu",
      in_png: "in.png",
      out_ktx2: "out.ktx2",
      use_uastc: true,
      is_data: false,
      quality: 90,
      uastc_level: 2,
      etc1s_qlevel: 229,
      gen_mips: true,
      max_levels: nil,
      rdo: false
    )
    args_no_rdo.should_not contain("-uastc_rdo_l")

    toktx_no_rdo = Luster::Codec::BasisU.build_backend_args(
      bin_name: "toktx",
      in_png: "in.png",
      out_ktx2: "out.ktx2",
      use_uastc: true,
      is_data: false,
      quality: 90,
      uastc_level: 2,
      etc1s_qlevel: 229,
      gen_mips: true,
      max_levels: nil,
      rdo: false
    )
    toktx_no_rdo.should_not contain("--uastc_rdo_l")
  end

  it "uses zlib level 4 by default, supports custom zlib_level across parallel mip encoding, and rejects out-of-range levels" do
    Luster::Codec::KTX2::DEFAULT_ZLIB_LEVEL.should eq(4)

    img = Luster::Image.new(16, 16, Luster::ColorSpace::Linear)
    16.times do |y|
      16.times do |x|
        img.set_pixel(x, y, x / 15.0_f32, y / 15.0_f32, ((x ^ y) & 0xF) / 15.0_f32, 1.0_f32)
      end
    end
    mips = Luster::Transforms::Mips.generate(img).map { |mip| [mip] }
    mips.size.should eq(5)

    {nil, 1, 6}.each do |lvl|
      io = IO::Memory.new
      if lvl
        Luster::Codec::KTX2.encode(
          mips,
          io,
          pixel_format: Luster::GPUPixelFormat::RGBA8Unorm,
          supercompression: Luster::Codec::KTX2::Supercompression::Zlib,
          zlib_level: lvl
        )
      else
        Luster::Codec::KTX2.encode(
          mips,
          io,
          pixel_format: Luster::GPUPixelFormat::RGBA8Unorm,
          supercompression: Luster::Codec::KTX2::Supercompression::Zlib
        )
      end

      decoded = Luster::Codec::KTX2.decode(io.to_slice)
      decoded.level_count.should eq(5)
      decoded.supercompression.should eq(Luster::Codec::KTX2::Supercompression::Zlib)

      mips.each_with_index do |mip_faces, m_idx|
        expected = mip_faces[0]
        actual = decoded.mip_levels[m_idx][0]
        actual.width.should eq(expected.width)
        actual.height.should eq(expected.height)
        expected.height.times do |row|
          expected.width.times do |col|
            er, eg, eb, ea = expected.pixel(col, row)
            ar, ag, ab, aa = actual.pixel(col, row)
            ar.should be_close(er, 0.01_f32)
            ag.should be_close(eg, 0.01_f32)
            ab.should be_close(eb, 0.01_f32)
            aa.should be_close(ea, 0.01_f32)
          end
        end
      end
    end

    expect_raises(Luster::ValidationError) do
      Luster::Codec::KTX2.encode(
        mips,
        IO::Memory.new,
        pixel_format: Luster::GPUPixelFormat::RGBA8Unorm,
        supercompression: Luster::Codec::KTX2::Supercompression::Zlib,
        zlib_level: -1
      )
    end
    expect_raises(Luster::ValidationError) do
      Luster::Codec::KTX2.encode(
        mips,
        IO::Memory.new,
        pixel_format: Luster::GPUPixelFormat::RGBA8Unorm,
        supercompression: Luster::Codec::KTX2::Supercompression::Zlib,
        zlib_level: 10
      )
    end
  end

  it "parses Zstd supercompression, validates zstd_level bounds, and round-trips KTX2 Zstd when zstd CLI is available" do
    Luster::Codec::KTX2::Supercompression.parse("zstd").should eq(Luster::Codec::KTX2::Supercompression::Zstd)
    Luster::Codec::KTX2::Supercompression.parse("2").should eq(Luster::Codec::KTX2::Supercompression::Zstd)

    img = Luster::Image.new(16, 16, Luster::ColorSpace::Linear)
    16.times do |row|
      16.times do |col|
        img.set_pixel(col, row, col / 15.0_f32, row / 15.0_f32, ((col ^ row) & 0xF) / 15.0_f32, 1.0_f32)
      end
    end
    mips = Luster::Transforms::Mips.generate(img)

    if zstd_bin = Process.find_executable("zstd")
      {0, 20}.each do |bad_level|
        expect_raises(Luster::ValidationError) do
          Luster::Codec::KTX2.encode(
            mips.map { |mip| [mip] },
            IO::Memory.new,
            pixel_format: Luster::GPUPixelFormat::RGBA8Unorm,
            supercompression: Luster::Codec::KTX2::Supercompression::Zstd,
            zstd_level: bad_level
          )
        end
      end

      # 2D mipmapped RGBA8 via unified encode_gpu_container / decode_container
      ktx_bytes = Luster.encode_gpu_container(
        mips,
        format: Luster::Format::KTX2,
        pixel_format: Luster::GPUPixelFormat::RGBA8Unorm,
        supercompression: Luster::Codec::KTX2::Supercompression::Zstd
      )
      info = Luster.inspect(ktx_bytes)
      info.supercompression.should eq("zstd")
      info.mip_levels.should eq(5)

      decoded = Luster.decode_container(ktx_bytes)
      decoded.supercompression.should eq(Luster::Codec::KTX2::Supercompression::Zstd)
      decoded.level_count.should eq(5)
      16.times do |row|
        16.times do |col|
          er, eg, eb, ea = img.pixel(col, row)
          ar, ag, ab, aa = decoded.base_image.pixel(col, row)
          ar.should be_close(er, 0.01_f32)
          ag.should be_close(eg, 0.01_f32)
          ab.should be_close(eb, 0.01_f32)
          aa.should be_close(ea, 0.01_f32)
        end
      end

      # 6-face RGBA16F cubemap round-trip
      faces = Array(Luster::Image).new(6) do |face_idx|
        Luster::Image.solid(4, 4, (face_idx + 1) * 0.25_f32, 0.5_f32, 1.0_f32, 1.0_f32, Luster::ColorSpace::HDR)
      end
      cube_bytes = Luster.encode_gpu_container(
        Luster::Cubemap.new(faces),
        format: Luster::Format::KTX2,
        pixel_format: Luster::GPUPixelFormat::RGBA16F,
        supercompression: Luster::Codec::KTX2::Supercompression::Zstd
      )
      cube_decoded = Luster.decode_container(cube_bytes)
      cube_decoded.cubemap?.should be_true
      6.times do |face_idx|
        cube_decoded.cubemap[face_idx].pixel(1, 1)[0].should be_close((face_idx + 1) * 0.25_f32, 0.01_f32)
      end

      # Decompression bomb guard: 64-byte zstd stream stuffed into a 2x2 RGBA8 (16-byte) mip slot
      small = Luster.encode_gpu_container(
        [Luster::Image.solid(2, 2, 1.0_f32, 0.5_f32, 0.25_f32, 1.0_f32, Luster::ColorSpace::Linear)],
        format: Luster::Format::KTX2,
        pixel_format: Luster::GPUPixelFormat::RGBA8Unorm,
        supercompression: Luster::Codec::KTX2::Supercompression::Zstd
      )
      bomb_zst = IO::Memory.new
      Process.run(zstd_bin, ["-q", "-c", "-3"], input: IO::Memory.new(Bytes.new(64, 0xAA_u8)), output: bomb_zst)
      bomb_payload = bomb_zst.to_slice
      lvl0_off = IO::ByteFormat::LittleEndian.decode(UInt64, small[80, 8]).to_i32
      rebuilt = IO::Memory.new
      rebuilt.write(small[0, lvl0_off])
      rebuilt.write(bomb_payload)
      bomb_ktx = rebuilt.to_slice
      IO::ByteFormat::LittleEndian.encode(bomb_payload.size.to_u64, bomb_ktx[88, 8])
      expect_raises(Luster::FormatError) { Luster::Codec::KTX2.decode(bomb_ktx) }
    end
  end
end
