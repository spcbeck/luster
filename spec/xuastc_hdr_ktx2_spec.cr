require "./spec_helper"

private def make_synthetic_basisu_ktx2(
  width : Int32,
  height : Int32,
  color_model : UInt8,
  supercompression : UInt32 = 0_u32,
  block_w : Int32 = 4,
  block_h : Int32 = 4,
  faces : Int32 = 1,
  levels : Int32 = 1,
) : Bytes
  dfd_offset = (80 + levels * 24).to_u32
  dfd_length = 44_u32

  io = IO::Memory.new
  io.write(Luster::Codec::KTX2::MAGIC)
  io.write_bytes(0_u32, IO::ByteFormat::LittleEndian) # vkFormat = UNDEFINED
  io.write_bytes(1_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(width.to_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(height.to_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(faces.to_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(levels.to_u32, IO::ByteFormat::LittleEndian)
  io.write_bytes(supercompression, IO::ByteFormat::LittleEndian)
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
  dfd[12] = color_model
  dfd[16] = (block_w - 1).to_u8
  dfd[17] = (block_h - 1).to_u8
  io.write(dfd)
  io.to_slice
end

describe "BasisU 2.0+ KTX2 modes (XUASTC LDR & UASTC HDR)" do
  it "parses all XUASTC LDR and UASTC HDR Ktx2Mode variants" do
    Luster::Ktx2Mode.parse("xuastc").should eq(Luster::Ktx2Mode::Xuastc6x6)
    Luster::Ktx2Mode.parse("xuastc_4x4").xuastc?.should be_true
    Luster::Ktx2Mode.parse("xuastc_12x12").label.should eq("xuastc_12x12")
    Luster::Ktx2Mode.parse("uastc_hdr").should eq(Luster::Ktx2Mode::UastcHdr4x4)
    Luster::Ktx2Mode.parse("uastc_hdr_4x4").hdr?.should be_true
    Luster::Ktx2Mode.parse("uastc_hdr_6x6").should eq(Luster::Ktx2Mode::UastcHdr6x6i)
    Luster::Ktx2Mode.parse("uastc_hdr_6x6i").hdr?.should be_true
  end

  it "inspects KTX2 DFD color models 167, 168, 169 and computes accurate VRAM estimates" do
    hdr_4x4_bytes = make_synthetic_basisu_ktx2(64, 64, 167_u8, supercompression: 2_u32)
    h4 = Luster::Codec::KTX2.inspect(hdr_4x4_bytes)
    h4.vk_format_name.should eq("BASIS_UASTC_HDR_4X4")
    h4.bit_depth.should eq(16)
    h4.channels.should eq(3)
    h4.has_alpha?.should be_false

    hdr_6x6_bytes = make_synthetic_basisu_ktx2(60, 60, 168_u8, supercompression: 4_u32)
    h6 = Luster::Codec::KTX2.inspect(hdr_6x6_bytes)
    h6.vk_format_name.should eq("BASIS_UASTC_HDR_6X6I")
    h6.supercompression_name.should eq("uastc_hdr_6x6i")

    info6 = Luster::ImageInfo.new(
      format: Luster::Format::KTX2,
      width: 60,
      height: 60,
      channels: h6.channels,
      bit_depth: h6.bit_depth,
      has_alpha: h6.has_alpha?,
      file_size: hdr_6x6_bytes.size.to_i64,
      mip_levels: 1,
      face_count: 1,
      gpu_format: h6.vk_format_name,
      supercompression: h6.supercompression_name
    )
    vram6 = Luster::VramEstimate.from_image_info(info6)
    vram6.rgba8_bytes.should eq(60_i64 * 60_i64 * 8_i64)
    vram6.astc_4x4_bytes.should eq(10_i64 * 10_i64 * 16_i64) # 6x6 blocks => 10x10 blocks

    xuastc_bytes = make_synthetic_basisu_ktx2(48, 48, 169_u8, supercompression: 0_u32, block_w: 6, block_h: 6)
    hx = Luster::Codec::KTX2.inspect(xuastc_bytes)
    hx.vk_format_name.should eq("BASIS_XUASTC_LDR_6X6")
    info_x = Luster::ImageInfo.new(
      format: Luster::Format::KTX2,
      width: 48,
      height: 48,
      channels: hx.channels,
      bit_depth: hx.bit_depth,
      has_alpha: hx.has_alpha?,
      file_size: xuastc_bytes.size.to_i64,
      mip_levels: 1,
      face_count: 1,
      gpu_format: hx.vk_format_name,
      supercompression: hx.supercompression_name
    )
    vram_x = Luster::VramEstimate.from_image_info(info_x)
    vram_x.astc_4x4_bytes.should eq(8_i64 * 8_i64 * 16_i64) # 48/6 = 8x8 blocks
  end

  it "invokes in-process BasisU hooks for LDR and sky HDR cubemap output" do
    ldr_called = false
    hdr_called = false
    prev_ldr = Luster::Codec::BasisU.in_process_ldr_encoder
    prev_hdr = Luster::Codec::BasisU.in_process_hdr_encoder

    begin
      Luster::Codec::BasisU.in_process_ldr_encoder = ->(img : Luster::Image, mode : Luster::Ktx2Mode, _is_data : Bool, _is_normal : Bool, _q : Int32, _mips : Bool, _rdo : Bool) do
        ldr_called = true
        mode.should eq(Luster::Ktx2Mode::Xuastc6x6)
        make_synthetic_basisu_ktx2(img.width, img.height, 169_u8, block_w: 6, block_h: 6)
      end

      Luster::Codec::BasisU.in_process_hdr_encoder = ->(mips : Array(Array(Luster::Image)), mode : Luster::Ktx2Mode, _q : Int32, _gen_mips : Bool) do
        hdr_called = true
        mode.should eq(Luster::Ktx2Mode::UastcHdr4x4)
        mips[0].size.should eq(6)
        make_synthetic_basisu_ktx2(mips[0][0].width, mips[0][0].height, 167_u8, supercompression: 2_u32, faces: 6, levels: mips.size)
      end

      img = SpecFixtures.checkerboard(16, 16)
      encoded_ldr = Luster::Codec::BasisU.encode_ktx2(img, mode: Luster::Ktx2Mode::Xuastc6x6)
      ldr_called.should be_true
      Luster::Codec::KTX2.inspect(encoded_ldr).vk_format_name.should eq("BASIS_XUASTC_LDR_6X6")

      SpecFixtures.with_temp_dir do |dir|
        hdr_src = File.join(dir, "sky.hdr")
        equirect = Luster::Image.new(32, 16, Luster::ColorSpace::HDR)
        equirect.pixels.fill(1.0_f32)
        Luster.write(hdr_src, equirect, format: Luster::Format::HDR)

        out_ktx2 = File.join(dir, "sky_cube.ktx2")
        stdout = IO::Memory.new
        stderr = IO::Memory.new
        code = Luster::CLI.run(["sky", hdr_src, "--to", "cubemap", "--face-size", "8", "--mips", "--ktx2-mode", "uastc_hdr_4x4", "-o", out_ktx2], stdout, stderr)
        code.should eq(0), stderr.to_s
        hdr_called.should be_true
        inspected = Luster::Codec::KTX2.inspect(Luster.read_file_bytes(out_ktx2))
        inspected.face_count.should eq(6)
        inspected.vk_format_name.should eq("BASIS_UASTC_HDR_4X4")
      end
    ensure
      Luster::Codec::BasisU.in_process_ldr_encoder = prev_ldr
      Luster::Codec::BasisU.in_process_hdr_encoder = prev_hdr
    end
  end
end
