require "./spec_helper"

describe Luster::SIMD do
  it "reports an active SIMD backend and default multi-threaded workers" do
    backend = Luster::SIMD.backend
    backend.should_not be_empty
    {% if flag?(:aarch64) %}
      backend.should eq("neon")
    {% end %}
    Luster::Parallel.runtime_workers.should be >= 1
  end

  it "matches scalar reference for accumulate_weighted_row across empty, small, and odd sizes" do
    [0, 1, 7, 19, 257].each do |len|
      acc = Slice(Float64).new(len) { |i| (i % 13) * 0.25 }
      expected = acc.clone
      src = Slice(Float32).new(len) { |i| ((i % 29) - 14).to_f32 * 0.125_f32 }
      weight = 0.625

      len.times { |k| expected[k] += src[k].to_f64 * weight }
      Luster::SIMD.accumulate_weighted_row(acc.to_unsafe, src.to_unsafe, len, weight)

      len.times do |k|
        acc[k].should be_close(expected[k], 1e-9)
      end
    end
  end

  it "matches scalar reference for flip_y_range across partial and multi-pixel spans" do
    [0, 1, 7, 19, 257].each do |pixels|
      buf = Slice(Float32).new(pixels * 4) { |i| ((i % 17).to_f32) / 16.0_f32 }
      expected = buf.clone

      start_px = pixels > 3 ? 1 : 0
      stop_px = pixels > 3 ? pixels - 1 : pixels

      (start_px...stop_px).each do |pixel_idx|
        idx = pixel_idx * 4 + 1
        expected[idx] = 1.0_f32 - expected[idx]
      end

      Luster::SIMD.flip_y_range(buf.to_unsafe, start_px, stop_px)

      buf.size.times do |i|
        buf[i].should be_close(expected[i], 1e-6_f32)
      end
    end
  end

  it "matches scalar ColorSpace.luma for rgb_to_luma_range across empty, odd, and large spans" do
    [0, 1, 7, 19, 257].each do |pixels|
      src = Slice(Float32).new(pixels * 4) { |i| ((i % 31).to_f32) / 30.0_f32 }
      dst = Slice(Float32).new(pixels, -1.0_f32)
      expected = Slice(Float32).new(pixels, -1.0_f32)

      start_px = pixels > 4 ? 2 : 0
      stop_px = pixels > 4 ? pixels - 1 : pixels

      (start_px...stop_px).each do |pixel_idx|
        idx = pixel_idx * 4
        expected[pixel_idx] = Luster::ColorSpace.luma(src[idx], src[idx + 1], src[idx + 2])
      end

      Luster::SIMD.rgb_to_luma_range(src.to_unsafe, dst.to_unsafe, start_px, stop_px)

      pixels.times do |i|
        dst[i].should be_close(expected[i], 1e-6_f32)
      end
    end
  end
end
