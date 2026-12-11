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
    info.lossless?.should be_true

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
    jpg_info.lossless?.should be_false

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
    tga_info.lossless?.should be_true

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
    vp8_info.lossless?.should be_false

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
      info.lossless?.should be_true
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
      info.lossless?.should be_false
    end

    # VP8X + VP8L extended container with alpha decodes in pure Crystal and inspects as lossless
    alpha_img = Luster::Image.new(8, 8, Luster::ColorSpace::SRGB)
    8.times do |y|
      8.times do |x|
        alpha_img.set_pixel(x, y, x / 7.0_f32, y / 7.0_f32, 0.5_f32, (x + y).even? ? 1.0_f32 : 0.4_f32)
      end
    end
    vp8x_vp8l_io = IO::Memory.new
    CrImage::WEBP.write(
      vp8x_vp8l_io,
      Luster::Codec::CrImageAdapter.to_nrgba(alpha_img),
      CrImage::WEBP::Options.new(use_extended_format: true, quality: 100)
    )
    vp8x_vp8l_bytes = vp8x_vp8l_io.to_slice
    String.new(vp8x_vp8l_bytes[12, 4]).should eq("VP8X")
    vp8x_vp8l_info = Luster.inspect(vp8x_vp8l_bytes)
    vp8x_vp8l_info.lossless?.should be_true
    vp8x_vp8l_info.has_alpha?.should be_true
    vp8x_decoded = Luster.decode(vp8x_vp8l_bytes, color_space: Luster::ColorSpace::SRGB)
    vp8x_decoded.width.should eq(8)
    vp8x_decoded.height.should eq(8)
    vp8x_decoded.pixel(0, 1)[3].should be_close(0.4_f32, 1e-2_f32)

    # inspect_file falls back past 64 KB ICCP chunk in VP8X to detect VP8L lossless accurately
    SpecFixtures.with_temp_dir do |dir|
      iccp_len = 66000
      vp8l_payload_len = IO::ByteFormat::LittleEndian.decode(UInt32, vp8x_vp8l_bytes[34, 4])
      vp8l_chunk = vp8x_vp8l_bytes[30, 8 + vp8l_payload_len.to_i32 + (vp8l_payload_len.odd? ? 1 : 0)]
      padded_vp8x = IO::Memory.new
      padded_vp8x.write("RIFF".to_slice)
      IO::ByteFormat::LittleEndian.encode((4 + 18 + 8 + iccp_len + vp8l_chunk.size).to_u32, padded_vp8x)
      padded_vp8x.write("WEBP".to_slice)
      padded_vp8x.write(vp8x_vp8l_bytes[12, 18])
      padded_vp8x.write("ICCP".to_slice)
      IO::ByteFormat::LittleEndian.encode(iccp_len.to_u32, padded_vp8x)
      padded_vp8x.write(Bytes.new(iccp_len, 0_u8))
      padded_vp8x.write(vp8l_chunk)

      iccp_path = File.join(dir, "iccp_lossless.webp")
      File.write(iccp_path, padded_vp8x.to_slice)
      iccp_info = Luster.inspect_file(iccp_path)
      iccp_info.format.should eq(Luster::Format::WebP)
      iccp_info.lossless?.should be_true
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

  it "decodes CrImage::RGBA, CrImage::RGBA64, and CrImage::Paletted fast paths accurately" do
    # Opaque CrImage::RGBA (returned by 24-bit RGB PNG & color JPEG decoders)
    rgba = CrImage.rgba(2, 2)
    rgba[0, 0] = CrImage::Color::RGBA.new(255_u8, 128_u8, 0_u8, 255_u8)
    rgba[1, 0] = CrImage::Color::RGBA.new(0_u8, 0_u8, 0_u8, 0_u8)
    # 50% premultiplied red: r=128, a=128 => straight red ~1.0
    rgba[0, 1] = CrImage::Color::RGBA.new(128_u8, 0_u8, 0_u8, 128_u8)
    decoded_rgba = Luster::Codec::CrImageAdapter.from_crimage(rgba, Luster::ColorSpace::Linear)
    decoded_rgba.pixel(0, 0)[0].should be_close(1.0_f32, 1e-3_f32)
    decoded_rgba.pixel(0, 0)[1].should be_close(128.0_f32 / 255.0_f32, 1e-3_f32)
    decoded_rgba.pixel(1, 0).should eq({0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32})
    decoded_rgba.pixel(0, 1)[0].should be_close(1.0_f32, 1e-3_f32)
    decoded_rgba.pixel(0, 1)[3].should be_close(128.0_f32 / 255.0_f32, 1e-3_f32)

    # 48-bit / 64-bit CrImage::RGBA64
    rgba64 = CrImage::RGBA64.new(CrImage.rect(0, 0, 2, 1))
    rgba64.set_rgba64(0, 0, CrImage::Color::RGBA64.new(65535_u16, 32768_u16, 0_u16, 65535_u16))
    rgba64.set_rgba64(1, 0, CrImage::Color::RGBA64.new(0_u16, 0_u16, 0_u16, 0_u16))
    decoded_rgba64 = Luster::Codec::CrImageAdapter.from_crimage(rgba64, Luster::ColorSpace::Linear)
    decoded_rgba64.pixel(0, 0)[1].should be_close(32768.0_f32 / 65535.0_f32, 1e-4_f32)
    decoded_rgba64.pixel(1, 0)[3].should eq(0.0_f32)

    # CrImage::Paletted (indexed PNG)
    pal = CrImage::Color::Palette.new([
      CrImage::Color::NRGBA.new(255_u8, 0_u8, 0_u8, 255_u8).as(CrImage::Color::Color),
      CrImage::Color::NRGBA.new(0_u8, 255_u8, 0_u8, 128_u8).as(CrImage::Color::Color),
    ])
    pal_img = CrImage::Paletted.new(CrImage.rect(0, 0, 2, 1), pal)
    pal_img.set_color_index(0, 0, 0_u8)
    pal_img.set_color_index(1, 0, 1_u8)
    decoded_pal = Luster::Codec::CrImageAdapter.from_crimage(pal_img, Luster::ColorSpace::Linear)
    decoded_pal.pixel(0, 0).should eq({1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32})
    decoded_pal.pixel(1, 0)[1].should be_close(1.0_f32, 1e-4_f32)
    decoded_pal.pixel(1, 0)[3].should be_close(128.0_f32 / 255.0_f32, 1e-3_f32)
  end

  it "validates JPEG SOF dimensions, TGA max dimensions, and header-prefix inspect_file accuracy" do
    # Zero-height JPEG SOF0 raises FormatError instead of returning invalid metadata
    bad_jpg = Bytes[0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x00, 0x00, 0x10, 0x03, 0x01, 0x11, 0x00]
    expect_raises(Luster::FormatError) do
      Luster.inspect(bad_jpg, filename: "bad.jpg")
    end

    # TGA > 65535 raises ValidationError instead of OverflowError
    wide_img = Luster::Image.new(65536, 1, Luster::ColorSpace::Linear)
    expect_raises(Luster::ValidationError) do
      Luster.encode(wide_img, format: Luster::Format::TGA)
    end

    # inspect_file falls back to full read when JPEG SOF sits past 64 KB EXIF padding
    SpecFixtures.with_temp_dir do |dir|
      jpg_path = File.join(dir, "padded_exif.jpg")
      real_jpg = Luster.encode(Luster::Image.solid(16, 8, 0.4_f32, 0.5_f32, 0.6_f32), format: Luster::Format::JPEG)
      app1_len = 65500
      padded = IO::Memory.new
      padded.write(Bytes[0xFF, 0xD8, 0xFF, 0xE1])
      IO::ByteFormat::BigEndian.encode((app1_len + 2).to_u16, padded)
      padded.write(Bytes.new(app1_len, 0_u8))
      padded.write(real_jpg[2..])
      File.write(jpg_path, padded.to_slice)

      info = Luster.inspect_file(jpg_path)
      info.format.should eq(Luster::Format::JPEG)
      info.width.should eq(16)
      info.height.should eq(8)
      info.file_size.should eq(padded.size.to_i64)
    end
  end

  it "round-trips JPEG chroma/luma accurately, writes zigzag DQT, and reads from File IO" do
    solid_colors = [
      {255_u8, 0_u8, 0_u8},
      {0_u8, 255_u8, 0_u8},
      {0_u8, 0_u8, 255_u8},
      {180_u8, 100_u8, 50_u8},
      {128_u8, 128_u8, 128_u8},
      {255_u8, 255_u8, 255_u8},
      {0_u8, 0_u8, 0_u8},
    ]

    solid_colors.each do |r, g, b|
      cr_img = CrImage.nrgba(16, 16)
      16.times do |y|
        16.times { |x| cr_img[x, y] = CrImage::Color::NRGBA.new(r, g, b, 255_u8) }
      end
      io = IO::Memory.new
      CrImage::JPEG.write(io, cr_img, 90)
      io.rewind
      cr_dec = CrImage::JPEG.read(io)
      out_c = cr_dec.at(8, 8).to_rgba8
      (out_c.r.to_i32 - r.to_i32).abs.should be <= 6
      (out_c.g.to_i32 - g.to_i32).abs.should be <= 6
      (out_c.b.to_i32 - b.to_i32).abs.should be <= 6

      luster_img = Luster::Image.solid(16, 16, r.to_f32 / 255.0_f32, g.to_f32 / 255.0_f32, b.to_f32 / 255.0_f32, 1.0_f32, Luster::ColorSpace::Linear)
      jpg_bytes = Luster.encode(luster_img, format: Luster::Format::JPEG, quality: 90)
      luster_dec = Luster.decode(jpg_bytes, color_space: Luster::ColorSpace::Linear)
      lr, lg, lb, la = luster_dec.pixel(8, 8)
      (lr * 255.0_f32 - r.to_f32).abs.should be <= 6.0_f32
      (lg * 255.0_f32 - g.to_f32).abs.should be <= 6.0_f32
      (lb * 255.0_f32 - b.to_f32).abs.should be <= 6.0_f32
      la.should be_close(1.0_f32, 1e-4_f32)
    end

    # Gradient round-trip + DQT zigzag order verification + File IO BitReader path
    grad = CrImage.nrgba(32, 32)
    32.times do |y|
      32.times do |x|
        grad[x, y] = CrImage::Color::NRGBA.new((x * 8).to_u8, (y * 8).to_u8, ((x + y) * 4).to_u8, 255_u8)
      end
    end
    grad_io = IO::Memory.new
    CrImage::JPEG.write(grad_io, grad, 90)
    grad_bytes = grad_io.to_slice

    # Locate first DQT (0xFF 0xDB) and verify luminance table is stored in ZIGZAG order
    expected_lum = CrImage::JPEG.scale_quant_table(CrImage::JPEG::STANDARD_LUMINANCE_QUANT_TABLE, 90)
    dqt_pos = (0...(grad_bytes.size - 68)).find { |i| grad_bytes[i] == 0xFF_u8 && grad_bytes[i + 1] == 0xDB_u8 }
    dqt_pos.should_not be_nil
    pos = dqt_pos.not_nil!
    64.times do |i|
      grad_bytes[pos + 5 + i].should eq(expected_lum[CrImage::JPEG::Writer::ZIGZAG[i]].to_u8)
    end

    SpecFixtures.with_temp_dir do |dir|
      jpg_path = File.join(dir, "grad.jpg")
      File.write(jpg_path, grad_bytes)
      file_dec = File.open(jpg_path, "rb") { |file| CrImage::JPEG.read(file) }
      c_corner = file_dec.at(0, 0).to_rgba8
      c_mid = file_dec.at(16, 16).to_rgba8
      c_corner.r.to_i32.should be <= 12
      c_corner.g.to_i32.should be <= 12
      (c_mid.r.to_i32 - 128).abs.should be <= 12
      (c_mid.g.to_i32 - 128).abs.should be <= 12
      (c_mid.b.to_i32 - 128).abs.should be <= 12
    end
  end

  it "encodes and decodes high-contrast rgb24 and pal8 inputs to JPEG without OverflowError" do
    rng = Random.new(42)

    # High-contrast rgb24 image across odd/even dimensions and quality levels
    [{16, 16}, {17, 13}, {31, 29}].each do |w, height|
      rgb24 = CrImage.rgba(w, height)
      height.times do |y|
        w.times do |x|
          rgb24[x, y] = CrImage::Color::RGBA.new(
            rng.rand(256).to_u8,
            rng.rand(256).to_u8,
            rng.rand(256).to_u8,
            255_u8
          )
        end
      end
      png_io = IO::Memory.new
      CrImage::PNG.write(png_io, rgb24)
      png_bytes = png_io.to_slice
      decoded_png_cr = CrImage::PNG.read(IO::Memory.new(png_bytes))
      luster_png = Luster.decode(png_bytes, color_space: Luster::ColorSpace::SRGB)

      [1, 50, 75, 90, 95, 100].each do |quality|
        jio = IO::Memory.new
        CrImage::JPEG.write(jio, decoded_png_cr, quality)
        jio.rewind
        dec_cr = CrImage::JPEG.read(jio)
        dec_cr.bounds.width.should eq(w)
        dec_cr.bounds.height.should eq(height)

        luster_jpg = Luster.encode(luster_png, format: Luster::Format::JPEG, quality: quality)
        dec_luster = Luster.decode(luster_jpg, color_space: Luster::ColorSpace::SRGB)
        dec_luster.width.should eq(w)
        dec_luster.height.should eq(height)
      end
    end

    # Paletted (pal8) PNG across qualities
    pal = CrImage::Color::Palette.new((0...32).map do |i|
      CrImage::Color::RGBA.new(
        ((i * 53) & 255).to_u8,
        ((255 - i * 19) & 255).to_u8,
        ((i * 97) & 255).to_u8,
        255_u8
      ).as(CrImage::Color::Color)
    end)
    pal_img = CrImage::Paletted.new(CrImage.rect(0, 0, 23, 19), pal)
    19.times do |y|
      23.times { |x| pal_img.set_color_index(x, y, rng.rand(32).to_u8) }
    end
    pal_png_io = IO::Memory.new
    CrImage::PNG.write(pal_png_io, pal_img)
    pal_png_bytes = pal_png_io.to_slice
    pal_png_bytes[25].should eq(3_u8)

    pal_cr = CrImage::PNG.read(IO::Memory.new(pal_png_bytes))
    pal_luster = Luster.decode(pal_png_bytes, color_space: Luster::ColorSpace::SRGB)
    [1, 50, 75, 90, 95, 100].each do |quality|
      jio = IO::Memory.new
      CrImage::JPEG.write(jio, pal_cr, quality)
      jio.rewind
      dec_cr = CrImage::JPEG.read(jio)
      dec_cr.bounds.width.should eq(23)
      dec_cr.bounds.height.should eq(19)

      luster_jpg = Luster.encode(pal_luster, format: Luster::Format::JPEG, quality: quality)
      dec_luster = Luster.decode(luster_jpg, color_space: Luster::ColorSpace::SRGB)
      dec_luster.width.should eq(23)
      dec_luster.height.should eq(19)
    end
  end

  it "respects quality in CrImage::WEBP.write and Luster WebP encoding" do
    rng = Random.new(1337)
    w = 64
    h = 64
    img = Luster::Image.new(w, h, Luster::ColorSpace::Linear)
    cr_img = CrImage.nrgba(w, h)
    h.times do |y|
      w.times do |x|
        r = ((x * 4 + rng.rand(12)) & 255).to_u8
        g = ((y * 4 + rng.rand(12)) & 255).to_u8
        b = (((x + y) * 2 + rng.rand(12)) & 255).to_u8
        a = ((x + y) % 5 == 0 ? 180_u8 : 255_u8)
        cr_img[x, y] = CrImage::Color::NRGBA.new(r, g, b, a)
        img.set_pixel(x, y, r.to_f32 / 255.0_f32, g.to_f32 / 255.0_f32, b.to_f32 / 255.0_f32, a.to_f32 / 255.0_f32)
      end
    end

    w50 = Luster.encode(img, format: Luster::Format::WebP, quality: 50)
    w80 = Luster.encode(img, format: Luster::Format::WebP, quality: 80)
    w100 = Luster.encode(img, format: Luster::Format::WebP, quality: 100)

    w50.size.should be < w80.size
    w80.size.should be < w100.size

    # Quality 100 is bit-exact lossless
    dec100 = Luster.decode(w100, color_space: Luster::ColorSpace::Linear)
    h.times do |y|
      w.times do |x|
        r0, g0, b0, a0 = img.pixel(x, y)
        r1, g1, b1, a1 = dec100.pixel(x, y)
        (r1 - r0).abs.should be <= 1e-5_f32
        (g1 - g0).abs.should be <= 1e-5_f32
        (b1 - b0).abs.should be <= 1e-5_f32
        (a1 - a0).abs.should be <= 1e-5_f32
      end
    end

    # Direct CrImage::WEBP.write quality overload
    cr_io50 = IO::Memory.new
    cr_io100 = IO::Memory.new
    CrImage::WEBP.write(cr_io50, cr_img, 50)
    CrImage::WEBP.write(cr_io100, cr_img, 100)
    cr_io50.size.should be < cr_io100.size

    expect_raises(ArgumentError) do
      CrImage::WEBP::Options.new(quality: 101)
    end
    expect_raises(ArgumentError) do
      CrImage::WEBP.write(IO::Memory.new, cr_img, -1)
    end
  end

  it "uses VP8L palette indexing for pal8 PNGs and skips it for >256-color images" do
    [1, 2, 4, 16, 64, 256].each do |num_colors|
      pal = CrImage::Color::Palette.new((0...num_colors).map do |i|
        CrImage::Color::NRGBA.new(
          ((i * 37 + 10) & 255).to_u8,
          ((i * 73 + 20) & 255).to_u8,
          ((i * 113 + 30) & 255).to_u8,
          (i.even? ? 255_u8 : 160_u8)
        ).as(CrImage::Color::Color)
      end)
      w = 32
      h = 32
      pal_img = CrImage::Paletted.new(CrImage.rect(0, 0, w, h), pal)
      h.times do |y|
        w.times do |x|
          pal_img.set_color_index(x, y, ((y * w + x) % num_colors).to_u8)
        end
      end

      png_io = IO::Memory.new
      CrImage::PNG.write(png_io, pal_img)
      png_bytes = png_io.to_slice
      png_bytes[25].should eq(3_u8)

      # Direct CrImage::WEBP.write on CrImage::Paletted
      cr_webp_io = IO::Memory.new
      CrImage::WEBP.write(cr_webp_io, CrImage::PNG.read(IO::Memory.new(png_bytes)), 100)
      cr_webp = cr_webp_io.to_slice
      (cr_webp[25] & 0x07_u8).should eq(0x07_u8)

      # Luster decode -> encode WebP
      luster_img = Luster.decode(png_bytes, color_space: Luster::ColorSpace::SRGB)
      luster_webp = Luster.encode(luster_img, format: Luster::Format::WebP, quality: 100)
      (luster_webp[25] & 0x07_u8).should eq(0x07_u8)

      decoded = Luster.decode(luster_webp, color_space: Luster::ColorSpace::SRGB)
      h.times do |y|
        w.times do |x|
          r0, g0, b0, a0 = luster_img.pixel(x, y)
          r1, g1, b1, a1 = decoded.pixel(x, y)
          r1.should be_close(r0, 1e-4_f32)
          g1.should be_close(g0, 1e-4_f32)
          b1.should be_close(b0, 1e-4_f32)
          a1.should be_close(a0, 1e-4_f32)
        end
      end
    end

    # >256 unique colors should NOT emit TRANSFORM_COLOR_INDEXING (type 3)
    photo = Luster::Image.new(32, 32, Luster::ColorSpace::Linear)
    32.times do |y|
      32.times do |x|
        idx = y * 32 + x
        r_val = (idx & 255).to_f32 / 255.0_f32
        g_val = (((idx >> 2) ^ (idx * 7)) & 255).to_f32 / 255.0_f32
        b_val = (((idx * 13) + (idx >> 5)) & 255).to_f32 / 255.0_f32
        photo.set_pixel(x, y, r_val, g_val, b_val, 1.0_f32)
      end
    end
    photo_webp = Luster.encode(photo, format: Luster::Format::WebP, quality: 100)
    (photo_webp[25] & 0x07_u8).should_not eq(0x07_u8)
  end

  it "encodes true lossy VP8 WebP when cwebp is available, preserves bit-exact VP8L for lossless, and falls back cleanly" do
    # Bit-exact lossless via quality: 100 and via lossless: true (even with quality < 100)
    exact_img = Luster::Image.new(32, 32, Luster::ColorSpace::SRGB)
    32.times do |y|
      32.times do |x|
        exact_img.set_pixel(x, y, x / 31.0_f32, y / 31.0_f32, ((x ^ y) & 15) / 15.0_f32, (x + y).even? ? 1.0_f32 : 0.6_f32)
      end
    end

    [
      Luster.encode(exact_img, format: Luster::Format::WebP, quality: 100),
      Luster.encode(exact_img, format: Luster::Format::WebP, lossless: true),
      Luster.encode(exact_img, format: Luster::Format::WebP, quality: 75, lossless: true),
    ].each do |lossless_bytes|
      info = Luster.inspect(lossless_bytes)
      info.format.should eq(Luster::Format::WebP)
      info.lossless?.should be_true
      decoded = Luster.decode(lossless_bytes, color_space: Luster::ColorSpace::SRGB)
      decoded.width.should eq(32)
      decoded.height.should eq(32)
      32.times do |y|
        32.times do |x|
          r0, g0, b0, a0 = exact_img.pixel(x, y)
          r1, g1, b1, a1 = decoded.pixel(x, y)
          (r1 - r0).abs.should be <= 1e-2_f32
          (g1 - g0).abs.should be <= 1e-2_f32
          (b1 - b0).abs.should be <= 1e-2_f32
          (a1 - a0).abs.should be <= 1e-2_f32
        end
      end
    end

    if Luster::Codec::WebP.cwebp_available? && Luster::Codec::WebP.dwebp_available?
      # Photographic/gradient 256x256 RGB image: lossy VP8 should be dramatically smaller than lossless VP8L
      w = 256
      h = 256
      photo = Luster::Image.new(w, h, Luster::ColorSpace::SRGB)
      rng = Random.new(2026)
      h.times do |y|
        w.times do |x|
          r = (0.5 + 0.4 * Math.sin(x * 0.04) + (rng.rand - 0.5) * 0.08).to_f32.clamp(0.0_f32, 1.0_f32)
          g = (0.5 + 0.4 * Math.cos(y * 0.04) + (rng.rand - 0.5) * 0.08).to_f32.clamp(0.0_f32, 1.0_f32)
          b = (((x + y).to_f64 / (w + h)) * 0.9 + (rng.rand - 0.5) * 0.06).to_f32.clamp(0.0_f32, 1.0_f32)
          photo.set_pixel(x, y, r, g, b, 1.0_f32)
        end
      end

      lossless_vp8l = Luster.encode(photo, format: Luster::Format::WebP, quality: 100)
      lossy_auto = Luster.encode(photo, format: Luster::Format::WebP, quality: 90)
      lossy_forced = Luster.encode(photo, format: Luster::Format::WebP, quality: 100, lossless: false)

      lossy_auto.size.should be < (lossless_vp8l.size // 2)
      lossy_forced.size.should be < lossless_vp8l.size

      auto_info = Luster.inspect(lossy_auto)
      auto_info.format.should eq(Luster::Format::WebP)
      auto_info.width.should eq(w)
      auto_info.height.should eq(h)
      auto_info.has_alpha?.should be_false
      auto_info.lossless?.should be_false

      forced_info = Luster.inspect(lossy_forced)
      forced_info.lossless?.should be_false

      dec_auto = Luster.decode(lossy_auto, color_space: Luster::ColorSpace::SRGB)
      dec_auto.width.should eq(w)
      dec_auto.height.should eq(h)
      r0, g0, b0, a0 = photo.pixel(128, 128)
      r1, g1, b1, a1 = dec_auto.pixel(128, 128)
      (r1 - r0).abs.should be <= 0.1_f32
      (g1 - g0).abs.should be <= 0.1_f32
      (b1 - b0).abs.should be <= 0.1_f32
      a1.should be_close(a0, 1e-4_f32)

      # Alpha lossy WebP (VP8X + ALPH + VP8)
      alpha_grad = Luster::Image.new(128, 128, Luster::ColorSpace::SRGB)
      128.times do |y|
        128.times do |x|
          r = (x / 127.0_f32)
          g = (y / 127.0_f32)
          b = 0.4_f32
          a = ((x + y) / 254.0_f32).clamp(0.1_f32, 1.0_f32)
          alpha_grad.set_pixel(x, y, r, g, b, a)
        end
      end

      SpecFixtures.with_temp_dir do |dir|
        alpha_webp_path = File.join(dir, "alpha_lossy.webp")
        Luster.write(alpha_webp_path, alpha_grad, format: Luster::Format::WebP, quality: 90)
        alpha_info = Luster.inspect_file(alpha_webp_path)
        alpha_info.format.should eq(Luster::Format::WebP)
        alpha_info.width.should eq(128)
        alpha_info.height.should eq(128)
        alpha_info.has_alpha?.should be_true
        alpha_info.lossless?.should be_false

        dec_alpha = Luster.read(alpha_webp_path, color_space: Luster::ColorSpace::SRGB)
        dec_alpha.width.should eq(128)
        dec_alpha.height.should eq(128)
        ar0, ag0, ab0, aa0 = alpha_grad.pixel(64, 64)
        ar1, ag1, ab1, aa1 = dec_alpha.pixel(64, 64)
        (ar1 - ar0).abs.should be <= 0.1_f32
        (ag1 - ag0).abs.should be <= 0.1_f32
        (ab1 - ab0).abs.should be <= 0.1_f32
        (aa1 - aa0).abs.should be <= 0.05_f32
      end
    end

    # Missing cwebp on PATH: auto mode falls back cleanly to VP8L; explicit lossless: false raises FormatError
    orig_path = ENV["PATH"]?
    begin
      ENV["PATH"] = ""
      fallback_bytes = Luster.encode(exact_img, format: Luster::Format::WebP, quality: 80)
      fallback_info = Luster.inspect(fallback_bytes)
      fallback_info.format.should eq(Luster::Format::WebP)
      fallback_info.lossless?.should be_true
      dec_fallback = Luster.decode(fallback_bytes, color_space: Luster::ColorSpace::SRGB)
      dec_fallback.width.should eq(32)
      dec_fallback.height.should eq(32)

      expect_raises(Luster::FormatError) do
        Luster.encode(exact_img, format: Luster::Format::WebP, quality: 80, lossless: false)
      end
    ensure
      if orig_path
        ENV["PATH"] = orig_path
      else
        ENV.delete("PATH")
      end
    end
  end

  it "detects PNG tRNS transparency in Codec.inspect on indexed and grayscale PNGs" do
    # Indexed (color_type=3) 2x1 PNG with PLTE + tRNS alpha < 255
    pal = CrImage::Color::Palette.new([
      CrImage::Color::NRGBA.new(255_u8, 0_u8, 0_u8, 128_u8).as(CrImage::Color::Color),
      CrImage::Color::NRGBA.new(0_u8, 255_u8, 0_u8, 255_u8).as(CrImage::Color::Color),
    ])
    pal_img = CrImage::Paletted.new(CrImage.rect(0, 0, 2, 1), pal)
    pal_img.set_color_index(0, 0, 0_u8)
    pal_img.set_color_index(1, 0, 1_u8)
    io = IO::Memory.new
    CrImage::PNG.write(io, pal_img)
    info = Luster.inspect(io.to_slice, filename: "indexed_trns.png")
    info.has_alpha?.should be_true
    info.channels.should eq(4)
  end

  it "matches ColorSpace.srgb_to_linear identically via 16-bit srgb_u16_to_linear LUT" do
    [0_u16, 1024_u16, 32768_u16, 65535_u16].each do |v|
      expected = Luster::ColorSpace.srgb_to_linear(v.to_f32 / 65535.0_f32)
      Luster::ColorSpace.srgb_u16_to_linear(v).should be_close(expected, 1e-6_f32)
    end
  end

  it "round-trips 8-bit and 16-bit RGB/RGBA PNGs across all PngCompression presets" do
    opaque = Luster::Image.new(17, 13, Luster::ColorSpace::SRGB)
    alpha_img = Luster::Image.new(17, 13, Luster::ColorSpace::Linear)
    13.times do |y|
      17.times do |x|
        r = x.to_f32 / 16.0_f32
        g = y.to_f32 / 12.0_f32
        b = ((x + y) % 16).to_f32 / 15.0_f32
        opaque.set_pixel(x, y, r, g, b, 1.0_f32)
        alpha_img.set_pixel(x, y, r, g, b, (x.even? ? 0.4_f32 : 0.9_f32))
      end
    end

    [
      Luster::PngCompression::None,
      Luster::PngCompression::Fast,
      Luster::PngCompression::Default,
      Luster::PngCompression::Best,
    ].each do |preset|
      # 8-bit opaque RGB
      bytes_rgb8 = Luster.encode(opaque, format: Luster::Format::PNG, bit_depth: 8, png_compression: preset)
      info_rgb8 = Luster.inspect(bytes_rgb8)
      info_rgb8.channels.should eq(3)
      info_rgb8.has_alpha?.should be_false
      CrImage::PNG.read(IO::Memory.new(bytes_rgb8)).bounds.width.should eq(17)
      dec_rgb8 = Luster.decode(bytes_rgb8, color_space: Luster::ColorSpace::SRGB)
      r, g, b, a = dec_rgb8.pixel(10, 7)
      or, og, ob, _ = opaque.pixel(10, 7)
      r.should be_close(or, 0.01_f32)
      g.should be_close(og, 0.01_f32)
      b.should be_close(ob, 0.01_f32)
      a.should eq(1.0_f32)

      # 8-bit transparent RGBA
      bytes_rgba8 = Luster.encode(alpha_img, format: Luster::Format::PNG, bit_depth: 8, png_compression: preset)
      info_rgba8 = Luster.inspect(bytes_rgba8)
      info_rgba8.channels.should eq(4)
      info_rgba8.has_alpha?.should be_true
      dec_rgba8 = Luster.decode(bytes_rgba8, color_space: Luster::ColorSpace::Linear)
      ar, ag, ab, aa = dec_rgba8.pixel(4, 5)
      er, eg, eb, ea = alpha_img.pixel(4, 5)
      ar.should be_close(er, 0.005_f32)
      ag.should be_close(eg, 0.005_f32)
      ab.should be_close(eb, 0.005_f32)
      aa.should be_close(ea, 0.005_f32)

      # 16-bit RGBA
      bytes_rgba16 = Luster.encode(alpha_img, format: Luster::Format::PNG, bit_depth: 16, png_compression: preset)
      info_rgba16 = Luster.inspect(bytes_rgba16)
      info_rgba16.bit_depth.should eq(16)
      info_rgba16.channels.should eq(4)
      dec_rgba16 = Luster.decode(bytes_rgba16, color_space: Luster::ColorSpace::Linear)
      r16, g16, b16, a16 = dec_rgba16.pixel(5, 9)
      er16, eg16, eb16, ea16 = alpha_img.pixel(5, 9)
      r16.should be_close(er16, 1e-4_f32)
      g16.should be_close(eg16, 1e-4_f32)
      b16.should be_close(eb16, 1e-4_f32)
      a16.should be_close(ea16, 1e-4_f32)
    end
  end

  it "routes 8-bit PNG/WebP through optional native hooks and bypasses native_rgba8_decoder for 16-bit PNGs" do
    img8 = Luster::Image.solid(4, 4, 0.5_f32, 0.25_f32, 0.75_f32, 0.8_f32, color_space: Luster::ColorSpace::SRGB)
    png8_bytes = Luster.encode(img8, format: Luster::Format::PNG, bit_depth: 8)
    png16_bytes = Luster.encode(img8, format: Luster::Format::PNG, bit_depth: 16)
    webp_bytes = Luster.encode(img8, format: Luster::Format::WebP, lossless: true)

    rgba_calls = 0
    webp_enc_calls = 0
    webp_dec_calls = 0

    prev_rgba = Luster::Codec.native_rgba8_decoder
    prev_wenc = Luster::Codec::WebP.native_encoder
    prev_wdec = Luster::Codec::WebP.native_decoder
    begin
      Luster::Codec.native_rgba8_decoder = ->(_bytes : Bytes) : {Bytes, Int32, Int32}? do
        rgba_calls += 1
        {Bytes.new(4 * 4 * 4, 128_u8), 4, 4}
      end
      Luster::Codec::WebP.native_encoder = ->(_rgba : Bytes, _w : Int32, _h : Int32, _q : Int32, _ll : Bool) : Bytes? do
        webp_enc_calls += 1
        webp_bytes
      end
      Luster::Codec::WebP.native_decoder = ->(_bytes : Bytes) : {Bytes, Int32, Int32}? do
        webp_dec_calls += 1
        {Bytes.new(4 * 4 * 4, 64_u8), 4, 4}
      end

      dec8 = Luster.decode(png8_bytes, color_space: Luster::ColorSpace::Linear)
      rgba_calls.should eq(1)
      dec8.pixel(0, 0)[0].should be_close(128.0_f32 / 255.0_f32, 1e-5_f32)

      # 16-bit PNG must bypass native_rgba8_decoder and decode accurately via CrImageAdapter.
      dec16 = Luster.decode(png16_bytes, color_space: Luster::ColorSpace::SRGB)
      rgba_calls.should eq(1)
      dec16.pixel(0, 0)[0].should be_close(0.5_f32, 1e-3_f32)

      enc_webp = Luster.encode(img8, format: Luster::Format::WebP, quality: 85)
      webp_enc_calls.should eq(1)
      enc_webp.should eq(webp_bytes)

      dec_webp = Luster.decode(webp_bytes, color_space: Luster::ColorSpace::Linear)
      webp_dec_calls.should eq(1)
      dec_webp.pixel(0, 0)[0].should be_close(64.0_f32 / 255.0_f32, 1e-5_f32)
    ensure
      Luster::Codec.native_rgba8_decoder = prev_rgba
      Luster::Codec::WebP.native_encoder = prev_wenc
      Luster::Codec::WebP.native_decoder = prev_wdec
    end
  end
end
