require "./spec_helper"

describe "Pure-Crystal KTX2 and DDS GPU containers" do
  it "round-trips 2D mipmapped KTX2 across RGBA8, RGBA16F, and RGBA32F with None and Zlib supercompression" do
    hdr_img = Luster::Image.new(8, 8, Luster::ColorSpace::HDR)
    8.times do |y|
      8.times do |x|
        hdr_img.set_pixel(x, y, 12.5_f32, 0.5_f32, 2.25_f32, 1.0_f32)
      end
    end
    hdr_mips = Luster::Transforms::Mips.generate(hdr_img).map { |m| [m] }

    [
      {Luster::GPUPixelFormat::RGBA16F, Luster::Codec::KTX2::Supercompression::None},
      {Luster::GPUPixelFormat::RGBA16F, Luster::Codec::KTX2::Supercompression::Zlib},
      {Luster::GPUPixelFormat::RGBA32F, Luster::Codec::KTX2::Supercompression::Zlib},
    ].each do |gpu_fmt, sc|
      io = IO::Memory.new
      Luster::Codec::KTX2.encode(hdr_mips, io, pixel_format: gpu_fmt, supercompression: sc)
      bytes = io.to_slice

      info = Luster.inspect(bytes)
      info.format.should eq("ktx2")
      info.width.should eq(8)
      info.height.should eq(8)
      info.mip_levels.should eq(4)
      info.face_count.should eq(1)
      info.supercompression.should eq(sc.label)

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
    faces = Array(Luster::Image).new(6) do |f|
      Luster::Image.solid(8, 8, (f + 1).to_f32 * 2.0_f32, 0.5_f32, 1.0_f32, 1.0_f32, Luster::ColorSpace::HDR)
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
    6.times do |f|
      ktx_decoded.mip_levels[0][f].pixel(2, 2)[0].should be_close((f + 1).to_f32 * 2.0_f32, 0.02_f32)
      ktx_decoded.mip_levels[2][f].width.should eq(2)
    end

    # DDS cubemap
    dds_io = IO::Memory.new
    Luster::Codec::DDS.encode(mip_cube, dds_io, pixel_format: Luster::GPUPixelFormat::RGBA16F)
    dds_bytes = dds_io.to_slice
    dds_info = Luster.inspect(dds_bytes)
    dds_info.format.should eq("dds")
    dds_info.face_count.should eq(6)
    dds_info.mip_levels.should eq(4)
    dds_info.gpu_format.should eq("R16G16B16A16_FLOAT")

    dds_decoded = Luster::Codec::DDS.decode(dds_bytes)
    6.times do |f|
      dds_decoded.mip_levels[0][f].pixel(2, 2)[0].should be_close((f + 1).to_f32 * 2.0_f32, 0.02_f32)
      dds_decoded.mip_levels[3][f].width.should eq(1)
    end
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
    info.format.should eq("ktx2")
    info.width.should eq(1024)
    info.height.should eq(1024)
    info.mip_levels.should eq(11)
    info.gpu_format.should eq("BC7_SRGB_BLOCK")

    expect_raises(Luster::FormatError) do
      Luster::Codec::KTX2.decode(buf)
    end
  end
end
