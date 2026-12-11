require "./spec_helper"

private def collect_png_chunks(bytes : Bytes) : Array({String, Bytes})
  chunks = [] of {String, Bytes}
  pos = 8
  while pos + 12 <= bytes.size
    len = IO::ByteFormat::BigEndian.decode(UInt32, bytes[pos, 4]).to_i32
    tag = String.new(bytes[pos + 4, 4])
    data = bytes[pos + 8, len]
    chunks << {tag, data}
    pos += 12 + len
    break if tag == "IEND"
  end
  chunks
end

describe "PNG Third Edition (cICP, mDCV, cLLI)" do
  it "round-trips PQ and HLG transfer functions accurately" do
    [0.0_f32, 0.05_f32, 0.5_f32, 1.0_f32, 4.0_f32, 10.0_f32, 50.0_f32].each do |lin|
      pq = Luster::ColorSpace.linear_to_pq(lin, sdr_white_nits: 100.0)
      pq.should be >= 0.0_f32
      pq.should be <= 1.0_f32
      back = Luster::ColorSpace.pq_to_linear(pq, sdr_white_nits: 100.0)
      back.should be_close(lin, Math.max(1e-4_f32, lin * 1e-4_f32))
    end

    [0.0_f32, 0.02_f32, 0.0833333_f32, 0.25_f32, 0.75_f32, 1.0_f32].each do |lin|
      hlg = Luster::ColorSpace.linear_to_hlg(lin)
      back = Luster::ColorSpace.hlg_to_linear(hlg)
      back.should be_close(lin, 1e-4_f32)
    end
  end

  it "encodes and inspects 16-bit HDR10 PNG with cICP, mDCV, and cLLI before IDAT" do
    img = Luster::Image.new(4, 2, Luster::ColorSpace::HDR)
    img.set_pixel(0, 0, 1.0_f32, 1.0_f32, 1.0_f32, 1.0_f32)
    img.set_pixel(1, 0, 10.0_f32, 5.0_f32, 2.0_f32, 1.0_f32)
    img.set_pixel(2, 1, 0.25_f32, 0.5_f32, 0.1_f32, 1.0_f32)

    clli = Luster::Clli.from_image(img, sdr_white_nits: 100.0)
    clli.max_cll.should be_close(1000.0, 1e-3)
    clli.max_fall.should be_close((1.0 + 10.0 + 0.5) / 8.0 * 100.0, 1e-3)

    mdcv = Luster::Mdcv.bt2020_1000
    meta = Luster::PngColorMetadata.new(cicp: Luster::Cicp::BT2020_PQ, mdcv: mdcv, clli: clli)

    bytes = Luster.encode(img, format: Luster::Format::PNG, bit_depth: 16, png_color_metadata: meta)
    chunks = collect_png_chunks(bytes)
    tags = chunks.map(&.[0])
    idat_idx = tags.index!("IDAT")
    tags.index!("IHDR").should eq(0)
    tags.index!("cICP").should be < idat_idx
    tags.index!("mDCV").should be < idat_idx
    tags.index!("cLLI").should be < idat_idx
    tags[1, 3].should eq(["cICP", "mDCV", "cLLI"])

    info = Luster::Codec.inspect(bytes, filename: "hdr10.png")
    info.bit_depth.should eq(16)
    cicp = info.cicp.not_nil!
    cicp.colour_primaries.should eq(9_u8)
    cicp.transfer_function.should eq(16_u8)
    cicp.matrix_coefficients.should eq(0_u8)
    cicp.video_full_range?.should be_true
    cicp.label.should eq("BT.2020/PQ")
    cicp.hdr?.should be_true
    cicp.wide_gamut?.should be_true

    dec_mdcv = info.mdcv.not_nil!
    dec_mdcv.red_x.should be_close(0.708, 1e-4)
    dec_mdcv.green_y.should be_close(0.797, 1e-4)
    dec_mdcv.max_luminance.should be_close(1000.0, 1e-4)
    dec_mdcv.min_luminance.should be_close(0.0001, 1e-5)

    dec_clli = info.clli.not_nil!
    dec_clli.max_cll.should be_close(1000.0, 1e-3)
    dec_clli.max_fall.should be_close(clli.max_fall, 1e-3)

    json_str = info.to_json
    json_str.should contain("cicp")
    json_str.should contain("mdcv")
    json_str.should contain("clli")

    # Standard PNGs omit cICP/mDCV/cLLI from JSON
    plain_img = Luster::Image.solid(2, 2, 0.5_f32, 0.5_f32, 0.5_f32, 1.0_f32)
    plain_info = Luster::Codec.inspect(Luster.encode(plain_img, format: Luster::Format::PNG))
    plain_info.cicp.should be_nil
    plain_info.to_json.should_not contain("cicp")
    plain_info.to_json.should_not contain("mdcv")
    plain_info.to_json.should_not contain("clli")
  end

  it "supports --cicp on luster sky PNG output and shows cICP label in luster inspect" do
    SpecFixtures.with_temp_dir do |dir|
      hdr_path = File.join(dir, "sky.hdr")
      hdr_img = Luster::Image.solid(16, 8, 2.0_f32, 4.0_f32, 1.0_f32, 1.0_f32, Luster::ColorSpace::HDR)
      Luster.write(hdr_path, hdr_img, format: Luster::Format::HDR)

      png_out = File.join(dir, "sky_hdr10.png")
      stdout = IO::Memory.new
      stderr = IO::Memory.new
      code = Luster::CLI.run(
        ["sky", hdr_path, "--to", "cross", "--face-size", "4", "--format", "png", "--cicp", "bt2020_pq", "-o", png_out],
        stdout,
        stderr
      )
      code.should eq(0), stderr.to_s
      File.file?(png_out).should be_true

      info = Luster.inspect_file(png_out)
      info.bit_depth.should eq(16)
      info.cicp.not_nil!.label.should eq("BT.2020/PQ")
      info.mdcv.should_not be_nil
      info.clli.not_nil!.max_cll.should be_close(400.0, 5.0)

      inspect_out = IO::Memory.new
      Luster::CLI.run(["inspect", png_out], inspect_out, stderr).should eq(0)
      inspect_out.to_s.should contain("PNG(BT.2020/PQ)")
    end
  end
end
