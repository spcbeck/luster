require "./spec_helper"

describe Luster::Codec do
  it "round-trips PNG in memory via Bytes and IO" do
    img = Luster::Image.new(4, 4, Luster::ColorSpace::Linear)
    img.set_pixel(0, 0, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32)
    img.set_pixel(1, 0, 0.0_f32, 1.0_f32, 0.0_f32, 0.5_f32)
    img.set_pixel(2, 1, 0.2_f32, 0.4_f32, 0.8_f32, 1.0_f32)

    bytes = Luster.encode(img, format: Luster::Format::PNG)
    info = Luster.inspect(bytes)
    info.format.should eq(Luster::Format::PNG)
    info.width.should eq(4)
    info.height.should eq(4)
    info.power_of_two?.should be_true

    decoded = Luster.decode(IO::Memory.new(bytes), color_space: Luster::ColorSpace::Linear)
    r0, g0, b0, a0 = decoded.pixel(0, 0)
    r0.should be_close(1.0_f32, 1e-3_f32)
    g0.should be_close(0.0_f32, 1e-3_f32)
    b0.should be_close(0.0_f32, 1e-3_f32)
    a0.should be_close(1.0_f32, 1e-3_f32)

    r1, g1, b1, a1 = decoded.pixel(1, 0)
    r1.should be_close(0.0_f32, 1e-3_f32)
    g1.should be_close(1.0_f32, 1e-3_f32)
    b1.should be_close(0.0_f32, 1e-3_f32)
    a1.should be_close(128.0_f32 / 255.0_f32, 1e-2_f32)
  end

  it "preserves RGB values on fully transparent pixels through PNG encode/decode" do
    img = Luster::Image.new(2, 2, Luster::ColorSpace::Linear)
    img.set_pixel(0, 0, 1.0_f32, 0.5_f32, 0.25_f32, 0.0_f32)
    img.set_pixel(1, 0, 1.0_f32, 0.5_f32, 0.25_f32, 1.0_f32)

    bytes = Luster.encode(img, format: Luster::Format::PNG)
    decoded = Luster.decode(bytes, color_space: Luster::ColorSpace::Linear)
    r, g, b, a = decoded.pixel(0, 0)
    r.should be_close(1.0_f32, 1e-2_f32)
    g.should be_close(0.5_f32, 1e-2_f32)
    b.should be_close(0.25_f32, 1e-2_f32)
    a.should eq(0.0_f32)
  end

  it "round-trips WebP and inspects JPEG headers" do
    img = SpecFixtures.checkerboard(8, 8, cell_size: 2, color_space: Luster::ColorSpace::SRGB)

    webp_bytes = Luster.encode(img, format: Luster::Format::WebP)
    webp_info = Luster.inspect(webp_bytes)
    webp_info.format.should eq(Luster::Format::WebP)
    webp_info.width.should eq(8)
    webp_info.height.should eq(8)

    decoded_webp = Luster.decode(webp_bytes, color_space: Luster::ColorSpace::SRGB)
    r, _, _, _ = decoded_webp.pixel(0, 0)
    r.should be_close(1.0_f32, 1e-3_f32)

    jpg_bytes = Luster.encode(img, format: Luster::Format::JPEG, quality: 95)
    jpg_info = Luster.inspect(jpg_bytes)
    jpg_info.format.should eq(Luster::Format::JPEG)
    jpg_info.width.should eq(8)
    jpg_info.height.should eq(8)
    jpg_info.has_alpha?.should be_false

    decoded_jpg = Luster.decode(jpg_bytes, color_space: Luster::ColorSpace::SRGB)
    decoded_jpg.width.should eq(8)
    decoded_jpg.height.should eq(8)
  end

  it "decodes and encodes uncompressed and RLE TGA with top-left and bottom-left origins" do
    img = Luster::Image.new(4, 2, Luster::ColorSpace::Linear)
    img.set_pixel(0, 0, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32)
    img.set_pixel(3, 1, 0.0_f32, 0.0_f32, 1.0_f32, 0.5_f32)

    raw_tga = Luster.encode(img, format: Luster::Format::TGA)
    tga_info = Luster.inspect(raw_tga, filename: "test.tga")
    tga_info.format.should eq(Luster::Format::TGA)
    tga_info.width.should eq(4)
    tga_info.height.should eq(2)
    tga_info.has_alpha?.should be_true

    decoded = Luster.decode(raw_tga, color_space: Luster::ColorSpace::Linear, filename: "test.tga")
    r0, g0, b0, a0 = decoded.pixel(0, 0)
    r0.should be_close(1.0_f32, 1e-2_f32)
    g0.should be_close(0.0_f32, 1e-2_f32)
    b0.should be_close(0.0_f32, 1e-2_f32)
    a0.should be_close(1.0_f32, 1e-2_f32)

    r3, g3, b3, a3 = decoded.pixel(3, 1)
    r3.should be_close(0.0_f32, 1e-2_f32)
    g3.should be_close(0.0_f32, 1e-2_f32)
    b3.should be_close(1.0_f32, 1e-2_f32)
    a3.should be_close(0.5_f32, 1e-2_f32)

    # RLE TGA round-trip
    rle_io = IO::Memory.new
    Luster::Codec::TGA.encode(img, rle_io, rle: true)
    decoded_rle = Luster::Codec::TGA.decode(rle_io.to_slice, color_space: Luster::ColorSpace::Linear)
    decoded_rle.pixel(0, 0)[0].should be_close(1.0_f32, 1e-2_f32)
    decoded_rle.pixel(3, 1)[2].should be_close(1.0_f32, 1e-2_f32)

    # Bottom-left origin 24-bit TGA fixture
    bl_header = Bytes.new(18, 0_u8)
    bl_header[2] = 2_u8
    IO::ByteFormat::LittleEndian.encode(2_u16, bl_header[12, 2])
    IO::ByteFormat::LittleEndian.encode(2_u16, bl_header[14, 2])
    bl_header[16] = 24_u8
    bl_header[17] = 0x00_u8 # bottom-left origin
    # Bottom row (y=1): blue, green; Top row (y=0): red, white
    bl_pixels = Bytes[
      255, 0, 0, 0, 255, 0,
      0, 0, 255, 255, 255, 255,
    ]
    bl_buf = IO::Memory.new
    bl_buf.write(bl_header)
    bl_buf.write(bl_pixels)
    bl_decoded = Luster::Codec::TGA.decode(bl_buf.to_slice, color_space: Luster::ColorSpace::Linear)
    bl_decoded.pixel(0, 0)[0].should be_close(1.0_f32, 1e-3_f32) # red at top-left
    bl_decoded.pixel(0, 1)[2].should be_close(1.0_f32, 1e-3_f32) # blue at bottom-left
  end

  it "encodes and round-trips 16-bit PNGs with high precision and transparent RGB preservation" do
    img = Luster::Image.new(2, 2, Luster::ColorSpace::Linear)
    # Values between 8-bit steps (0.1234 * 255 = 31.467 -> 8-bit would lose > 1.8e-3)
    img.set_pixel(0, 0, 0.1234_f32, 0.5678_f32, 0.9012_f32, 1.0_f32)
    img.set_pixel(1, 0, 0.3456_f32, 0.7891_f32, 0.2345_f32, 0.0_f32)

    bytes16 = Luster.encode(img, format: Luster::Format::PNG, bit_depth: 16)
    info = Luster.inspect(bytes16)
    info.format.should eq(Luster::Format::PNG)
    info.bit_depth.should eq(16)

    decoded = Luster.decode(bytes16, color_space: Luster::ColorSpace::Linear)
    r0, g0, b0, a0 = decoded.pixel(0, 0)
    r0.should be_close(0.1234_f32, 1e-4_f32)
    g0.should be_close(0.5678_f32, 1e-4_f32)
    b0.should be_close(0.9012_f32, 1e-4_f32)
    a0.should be_close(1.0_f32, 1e-4_f32)

    # Transparent pixel RGB preserved via NRGBA64
    r1, g1, b1, a1 = decoded.pixel(1, 0)
    r1.should be_close(0.3456_f32, 1e-4_f32)
    g1.should be_close(0.7891_f32, 1e-4_f32)
    b1.should be_close(0.2345_f32, 1e-4_f32)
    a1.should eq(0.0_f32)

    expect_raises(Luster::ValidationError) do
      Luster.encode(img, format: Luster::Format::PNG, bit_depth: 12)
    end
    expect_raises(Luster::ValidationError) do
      Luster.encode(img, format: Luster::Format::JPEG, bit_depth: 16)
    end
    expect_raises(Luster::ValidationError) do
      Luster.encode(img, format: Luster::Format::TGA, bit_depth: 16)
    end
  end

  it "inspects RIFF VP8, VP8L, and VP8X WebP headers without pixel decoding" do
    # Lossy VP8 (1024x512 opaque)
    vp8 = Bytes.new(30, 0_u8)
    "RIFF".to_slice.copy_to(vp8[0, 4])
    IO::ByteFormat::LittleEndian.encode(22_u32, vp8[4, 4])
    "WEBP".to_slice.copy_to(vp8[8, 4])
    "VP8 ".to_slice.copy_to(vp8[12, 4])
    IO::ByteFormat::LittleEndian.encode(10_u32, vp8[16, 4])
    vp8[23] = 0x9D_u8
    vp8[24] = 0x01_u8
    vp8[25] = 0x2A_u8
    IO::ByteFormat::LittleEndian.encode(1024_u16, vp8[26, 2])
    IO::ByteFormat::LittleEndian.encode(512_u16, vp8[28, 2])

    vp8_info = Luster.inspect(vp8, filename: "lossy.webp")
    vp8_info.format.should eq(Luster::Format::WebP)
    vp8_info.width.should eq(1024)
    vp8_info.height.should eq(512)
    vp8_info.channels.should eq(3)
    vp8_info.has_alpha?.should be_false

    # Lossless VP8L (opaque 64x32 and alpha 128x64)
    {false, true}.each do |alpha|
      w = alpha ? 128_u32 : 64_u32
      h = alpha ? 64_u32 : 32_u32
      vp8l = Bytes.new(25, 0_u8)
      "RIFF".to_slice.copy_to(vp8l[0, 4])
      IO::ByteFormat::LittleEndian.encode(17_u32, vp8l[4, 4])
      "WEBP".to_slice.copy_to(vp8l[8, 4])
      "VP8L".to_slice.copy_to(vp8l[12, 4])
      IO::ByteFormat::LittleEndian.encode(5_u32, vp8l[16, 4])
      vp8l[20] = 0x2F_u8
      bits = (w - 1_u32) | ((h - 1_u32) << 14) | (alpha ? (1_u32 << 28) : 0_u32)
      IO::ByteFormat::LittleEndian.encode(bits, vp8l[21, 4])

      info = Luster.inspect(vp8l)
      info.format.should eq(Luster::Format::WebP)
      info.width.should eq(w.to_i32)
      info.height.should eq(h.to_i32)
      info.has_alpha?.should eq(alpha)
      info.channels.should eq(alpha ? 4 : 3)
    end

    # Extended VP8X (opaque 256x128 and alpha 512x256)
    {false, true}.each do |alpha|
      w_m1 = (alpha ? 512 : 256) - 1
      h_m1 = (alpha ? 256 : 128) - 1
      vp8x = Bytes.new(30, 0_u8)
      "RIFF".to_slice.copy_to(vp8x[0, 4])
      IO::ByteFormat::LittleEndian.encode(22_u32, vp8x[4, 4])
      "WEBP".to_slice.copy_to(vp8x[8, 4])
      "VP8X".to_slice.copy_to(vp8x[12, 4])
      IO::ByteFormat::LittleEndian.encode(10_u32, vp8x[16, 4])
      vp8x[20] = alpha ? 0x10_u8 : 0x00_u8
      vp8x[24] = (w_m1 & 0xFF).to_u8
      vp8x[25] = ((w_m1 >> 8) & 0xFF).to_u8
      vp8x[26] = ((w_m1 >> 16) & 0xFF).to_u8
      vp8x[27] = (h_m1 & 0xFF).to_u8
      vp8x[28] = ((h_m1 >> 8) & 0xFF).to_u8
      vp8x[29] = ((h_m1 >> 16) & 0xFF).to_u8

      info = Luster.inspect(vp8x)
      info.format.should eq(Luster::Format::WebP)
      info.width.should eq(w_m1 + 1)
      info.height.should eq(h_m1 + 1)
      info.has_alpha?.should eq(alpha)
      info.channels.should eq(alpha ? 4 : 3)
    end

    # Truncated and unsupported WebP raise FormatError
    expect_raises(Luster::FormatError) do
      Luster.inspect(vp8[0, 20], filename: "truncated.webp")
    end
    bad_chunk = vp8.dup
    "JUNK".to_slice.copy_to(bad_chunk[12, 4])
    expect_raises(Luster::FormatError) do
      Luster.inspect(bad_chunk, filename: "bad.webp")
    end
  end
end
