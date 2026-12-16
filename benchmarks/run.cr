require "file_utils"
require "json"
require "option_parser"
require "process"
require "../src/luster"

struct BenchResult
  include JSON::Serializable

  property workload : String
  property tool : String
  property mode : String
  property runs : Int32
  property median_ms : Float64
  property min_ms : Float64
  property max_ms : Float64
  property peak_rss_mb : Float64
  property output_bytes : Int64
  property notes : String

  def initialize(
    @workload : String,
    @tool : String,
    @mode : String,
    @runs : Int32,
    @median_ms : Float64,
    @min_ms : Float64,
    @max_ms : Float64,
    @peak_rss_mb : Float64,
    @output_bytes : Int64,
    @notes : String,
  )
  end
end

struct LusterBenchReport
  include JSON::Serializable

  property generated_at : String
  property host_os : String
  property cpu : String
  property cpu_cores : Int32
  property luster_version : String
  property runs_per_case : Int32
  property results : Array(BenchResult)

  def initialize(
    @generated_at : String,
    @host_os : String,
    @cpu : String,
    @cpu_cores : Int32,
    @luster_version : String,
    @runs_per_case : Int32,
    @results : Array(BenchResult),
  )
  end
end

module LusterBench
  def self.find_bin(name : String) : String?
    Process.find_executable(name)
  end

  def self.detect_cpu : String
    {% if flag?(:darwin) %}
      out = `sysctl -n machdep.cpu.brand_string 2>/dev/null`.strip
      out.empty? ? "Apple Silicon" : out
    {% else %}
      "Unknown CPU"
    {% end %}
  end

  def self.cpu_cores : Int32
    System.cpu_count.to_i32
  end

  def self.dir_bytes(path : String) : Int64
    if File.file?(path)
      return File.size(path).to_i64
    end
    return 0_i64 unless Dir.exists?(path)
    total = 0_i64
    Dir.glob(File.join(path, "**", "*")).each do |entry|
      total += File.size(entry).to_i64 if File.file?(entry)
    end
    total
  end

  def self.run_timed(cmd : String, args : Array(String)) : {Float64, Float64}
    # Use /usr/bin/time -l on macOS to capture maximum resident set size alongside wall clock.
    t0 = Time.instant
    stderr = IO::Memory.new
    stdout = IO::Memory.new
    status = Process.run("/usr/bin/time", ["-l", cmd] + args, output: stdout, error: stderr)
    elapsed_ms = (Time.instant - t0).total_milliseconds
    unless status.success?
      raise "Command failed (#{status.exit_code}): #{cmd} #{args.join(" ")}\n#{stderr}"
    end
    rss_bytes = 0_i64
    stderr.to_s.each_line do |line|
      if line =~ /^\s*(\d+)\s+maximum resident set size/
        rss_bytes = $1.to_i64
        break
      end
    end
    {elapsed_ms, rss_bytes.to_f64 / (1024.0 * 1024.0)}
  end

  def self.measure(
    workload : String,
    tool : String,
    mode : String,
    warmup : Int32,
    runs : Int32,
    output_path : String,
    notes : String = "",
    &block : Int32, Bool -> {String, Array(String)}
  ) : BenchResult
    times = [] of Float64
    rss_vals = [] of Float64
    total_iters = warmup + runs
    total_iters.times do |i|
      is_warmup = i < warmup
      cmd, args = block.call(i, is_warmup)
      elapsed_ms, rss_mb = run_timed(cmd, args)
      unless is_warmup
        times << elapsed_ms
        rss_vals << rss_mb
      end
    end
    sorted = times.sort
    median_ms = sorted[sorted.size // 2]
    peak_rss = rss_vals.max
    out_bytes = dir_bytes(output_path)
    puts "  [#{workload}] #{tool} (#{mode}): #{median_ms.round(1)} ms (min #{sorted.first.round(1)}, max #{sorted.last.round(1)}), #{peak_rss.round(1)} MB RSS, #{(out_bytes / 1024.0).round(1)} KB"
    BenchResult.new(
      workload: workload,
      tool: tool,
      mode: mode,
      runs: runs,
      median_ms: median_ms.round(2),
      min_ms: sorted.first.round(2),
      max_ms: sorted.last.round(2),
      peak_rss_mb: peak_rss.round(2),
      output_bytes: out_bytes,
      notes: notes
    )
  end

  def self.hash2(ix : Int32, iy : Int32, seed : Int32) : Float32
    h = (ix &* 374761393 &+ iy &* 668265263 &+ seed &* 1442695041) & 0x7FFFFFFF
    h = ((h ^ (h >> 13)) &* 1274126177) & 0x7FFFFFFF
    (h & 0xFFFF).to_f32 / 65535.0_f32
  end

  def self.value_noise_2d(x : Float32, y : Float32, seed : Int32) : Float32
    ix = x.floor.to_i32
    iy = y.floor.to_i32
    fx = x - ix.to_f32
    fy = y - iy.to_f32
    sx = fx * fx * (3.0_f32 - 2.0_f32 * fx)
    sy = fy * fy * (3.0_f32 - 2.0_f32 * fy)
    n00 = hash2(ix, iy, seed)
    n10 = hash2(ix + 1, iy, seed)
    n01 = hash2(ix, iy + 1, seed)
    n11 = hash2(ix + 1, iy + 1, seed)
    nx0 = n00 + sx * (n10 - n00)
    nx1 = n01 + sx * (n11 - n01)
    nx0 + sy * (nx1 - nx0)
  end

  def self.fbm_2d(u : Float32, v : Float32, base_freq : Float32, seed : Int32) : Float32
    acc = 0.0_f32
    amp = 0.5_f32
    freq = base_freq
    norm = 0.0_f32
    4.times do |o|
      acc += amp * value_noise_2d(u * freq, v * freq, seed + o * 73)
      norm += amp
      amp *= 0.5_f32
      freq *= 2.07_f32
    end
    acc / norm
  end

  def self.height_field(x : Int32, y : Int32, inv_w : Float32, inv_h : Float32, seed : Int32) : Float32
    fx = x.to_f32 * inv_w
    fy = y.to_f32 * inv_h
    macro_fbm = fbm_2d(fx, fy, 7.0_f32, seed)
    detail = fbm_2d(fx, fy, 43.0_f32, seed + 501) * 0.32_f32
    grain = (hash2(x, y, seed + 997) - 0.5_f32) * 0.14_f32
    seam_x = (x & 127) < 3 ? -0.18_f32 : 0.0_f32
    seam_y = (y & 127) < 3 ? -0.18_f32 : 0.0_f32
    (macro_fbm * 0.65_f32 + detail + grain + seam_x + seam_y).clamp(0.0_f32, 1.0_f32)
  end

  def self.generate_rgba_png(path : String, width : Int32, height : Int32, seed : Int32 = 101, transparent_border : Bool = false) : Nil
    img = Luster::Image.new(width, height, Luster::ColorSpace::SRGB)
    pix = img.pixels
    inv_w = 1.0_f32 / width.to_f32
    inv_h = 1.0_f32 / height.to_f32
    Luster::Parallel.each_row_chunk(height) do |y_start, y_end|
      y = y_start
      while y < y_end
        fy = y.to_f32 * inv_h
        seam_y = (y & 127) < 3 ? 0.12_f32 : 0.0_f32
        x = 0
        while x < width
          fx = x.to_f32 * inv_w
          n1 = fbm_2d(fx, fy, 8.0_f32, seed)
          n2 = fbm_2d(fx, fy, 39.0_f32, seed + 307)
          grain = (hash2(x, y, seed + 881) - 0.5_f32) * 0.12_f32
          seam = ((x & 127) < 3 ? 0.12_f32 : 0.0_f32) + seam_y
          idx = (y * width + x) * 4
          r = 0.22_f32 + 0.45_f32 * n1 + 0.22_f32 * n2 + grain - seam
          g = 0.18_f32 + 0.38_f32 * n1 + 0.25_f32 * n2 + grain * 0.9_f32 - seam
          b = 0.16_f32 + 0.30_f32 * n1 + 0.28_f32 * (1.0_f32 - n2) + grain * 0.8_f32 - seam
          a = if transparent_border
                edge = Math.min(Math.min(fx, 1.0_f32 - fx), Math.min(fy, 1.0_f32 - fy))
                cutoff = 0.045_f32 + 0.035_f32 * n1
                edge < cutoff ? 0.0_f32 : 1.0_f32
              else
                1.0_f32
              end
          pix[idx] = r.clamp(0.0_f32, 1.0_f32)
          pix[idx + 1] = g.clamp(0.0_f32, 1.0_f32)
          pix[idx + 2] = b.clamp(0.0_f32, 1.0_f32)
          pix[idx + 3] = a
          x += 1
        end
        y += 1
      end
    end
    File.write(path, Luster.encode(img, format: Luster::Format::PNG))
  end

  def self.generate_scalar_png(path : String, width : Int32, height : Int32, seed : Int32) : Nil
    img = Luster::Image.new(width, height, Luster::ColorSpace::Linear)
    pix = img.pixels
    inv_w = 1.0_f32 / width.to_f32
    inv_h = 1.0_f32 / height.to_f32
    Luster::Parallel.each_row_chunk(height) do |y_start, y_end|
      y = y_start
      while y < y_end
        fy = y.to_f32 * inv_h
        seam_y = (y & 127) < 3 ? 0.20_f32 : 0.0_f32
        x = 0
        while x < width
          fx = x.to_f32 * inv_w
          h = fbm_2d(fx, fy, 10.0_f32, seed)
          micro = fbm_2d(fx, fy, 47.0_f32, seed + 193)
          grain = (hash2(x, y, seed + 709) - 0.5_f32) * 0.14_f32
          seam = ((x & 127) < 3 ? 0.20_f32 : 0.0_f32) + seam_y
          v = (0.18_f32 + 0.52_f32 * h + 0.25_f32 * micro + grain - seam).clamp(0.0_f32, 1.0_f32)
          idx = (y * width + x) * 4
          pix[idx] = v
          pix[idx + 1] = v
          pix[idx + 2] = v
          pix[idx + 3] = 1.0_f32
          x += 1
        end
        y += 1
      end
    end
    File.write(path, Luster.encode(img, format: Luster::Format::PNG))
  end

  def self.generate_normal_png(path : String, width : Int32, height : Int32, seed : Int32 = 303) : Nil
    img = Luster::Image.new(width, height, Luster::ColorSpace::Linear)
    pix = img.pixels
    inv_w = 1.0_f32 / width.to_f32
    inv_h = 1.0_f32 / height.to_f32
    heights = Slice(Float32).new(width * height, 0.0_f32)
    Luster::Parallel.each_row_chunk(height) do |y_start, y_end|
      y = y_start
      while y < y_end
        x = 0
        while x < width
          heights[y * width + x] = height_field(x, y, inv_w, inv_h, seed)
          x += 1
        end
        y += 1
      end
    end

    strength = 4.5_f32
    Luster::Parallel.each_row_chunk(height) do |y_start, y_end|
      y = y_start
      while y < y_end
        ym = y > 0 ? y - 1 : 0
        yp = y + 1 < height ? y + 1 : height - 1
        x = 0
        while x < width
          xm = x > 0 ? x - 1 : 0
          xp = x + 1 < width ? x + 1 : width - 1
          dx = (heights[y * width + xp] - heights[y * width + xm]) * strength
          dy = (heights[yp * width + x] - heights[ym * width + x]) * strength
          nx = -dx
          ny = -dy
          nz = 1.0_f32
          inv_len = 1.0_f32 / Math.sqrt(nx * nx + ny * ny + nz * nz)
          idx = (y * width + x) * 4
          pix[idx] = (nx * inv_len) * 0.5_f32 + 0.5_f32
          pix[idx + 1] = (ny * inv_len) * 0.5_f32 + 0.5_f32
          pix[idx + 2] = (nz * inv_len) * 0.5_f32 + 0.5_f32
          pix[idx + 3] = 1.0_f32
          x += 1
        end
        y += 1
      end
    end
    File.write(path, Luster.encode(img, format: Luster::Format::PNG))
  end

  def self.generate_hdr_sky(path : String, width : Int32, height : Int32) : Nil
    img = Luster::Image.new(width, height, Luster::ColorSpace::HDR)
    pix = img.pixels
    inv_w = 1.0_f32 / width.to_f32
    inv_h = 1.0_f32 / height.to_f32
    Luster::Parallel.each_row_chunk(height) do |y_start, y_end|
      y = y_start
      while y < y_end
        v = y.to_f32 * inv_h
        elev = (0.5_f32 - v) * Math::PI.to_f32
        x = 0
        while x < width
          u = x.to_f32 * inv_w
          az = (u - 0.5_f32) * 2.0_f32 * Math::PI.to_f32
          sun_dist = Math.sqrt((az - 0.5_f32) ** 2 + (elev - 0.35_f32) ** 2)
          sun = sun_dist < 0.16_f32 ? 32.0_f32 * Math.exp(-sun_dist * 22.0_f32) : 0.0_f32
          cloud = fbm_2d(u, v, 9.0_f32, 707)
          nebula = fbm_2d(u, v, 23.0_f32, 809)
          star = hash2(x, y, 911) > 0.996_f32 ? 8.0_f32 * hash2(x + 17, y + 31, 919) : 0.0_f32
          sky_t = (elev / (Math::PI.to_f32 * 0.5_f32)).clamp(0.0_f32, 1.0_f32)
          horizon = Math.exp(-elev.abs * 5.0_f32)
          r = 0.06_f32 + 0.32_f32 * horizon + 0.35_f32 * cloud * (1.0_f32 - sky_t) + sun + star
          g = 0.10_f32 + 0.28_f32 * horizon + 0.42_f32 * cloud * nebula + sun * 0.88_f32 + star * 0.95_f32
          b = 0.24_f32 + 0.55_f32 * sky_t + 0.50_f32 * nebula + sun * 0.65_f32 + star * 1.1_f32
          idx = (y * width + x) * 4
          pix[idx] = r
          pix[idx + 1] = g
          pix[idx + 2] = b
          pix[idx + 3] = 1.0_f32
          x += 1
        end
        y += 1
      end
    end
    File.write(path, Luster.encode(img, format: Luster::Format::HDR))
  end

  def self.ensure_fixtures(fixtures_dir : String, force : Bool) : Nil
    marker = File.join(fixtures_dir, ".ready_v2")
    return if !force && File.file?(marker)

    FileUtils.rm_rf(fixtures_dir) if Dir.exists?(fixtures_dir)
    FileUtils.mkdir_p(fixtures_dir)

    puts "Generating deterministic high-entropy PBR fixtures in #{fixtures_dir}..."
    generate_rgba_png(File.join(fixtures_dir, "albedo_2k.png"), 2048, 2048, seed: 101, transparent_border: true)
    generate_scalar_png(File.join(fixtures_dir, "ao_2k.png"), 2048, 2048, seed: 201)
    generate_scalar_png(File.join(fixtures_dir, "rough_2k.png"), 2048, 2048, seed: 202)
    generate_scalar_png(File.join(fixtures_dir, "metal_2k.png"), 2048, 2048, seed: 203)
    generate_normal_png(File.join(fixtures_dir, "normal_2k.png"), 2048, 2048, seed: 303)
    generate_hdr_sky(File.join(fixtures_dir, "sky_2k.hdr"), 2048, 1024)

    pbr_dir = File.join(fixtures_dir, "pbr_batch")
    FileUtils.mkdir_p(pbr_dir)
    12.times do |i|
      dim = i < 4 ? 2048 : 1024
      prefix = "mat_#{i.to_s.rjust(2, '0')}"
      generate_rgba_png(File.join(pbr_dir, "#{prefix}_albedo.png"), dim, dim, seed: 1000 + i * 13, transparent_border: true)
      generate_normal_png(File.join(pbr_dir, "#{prefix}_normal.png"), dim, dim, seed: 2000 + i * 17)
      generate_scalar_png(File.join(pbr_dir, "#{prefix}_ao.png"), dim, dim, seed: 3000 + i * 19)
      generate_scalar_png(File.join(pbr_dir, "#{prefix}_roughness.png"), dim, dim, seed: 4000 + i * 23)
    end
    File.write(marker, "ok\n")
    puts "Fixtures total: #{(dir_bytes(fixtures_dir) / (1024.0 * 1024.0)).round(2)} MB"
  end
end

bench_dir = ENV["LUSTER_BENCH_DIR"]? || "/tmp/luster-bench"
luster_bin = File.expand_path("../bin/luster", __DIR__)
warmup = 1
runs = 5
jobs = LusterBench.cpu_cores
force_regen = false

OptionParser.parse do |parser|
  parser.banner = "Usage: luster_bench [options]"
  parser.on("--bench-dir DIR", "Scratch/fixtures directory (default /tmp/luster-bench)") { |v| bench_dir = v }
  parser.on("--luster PATH", "Path to luster binary") { |v| luster_bin = v }
  parser.on("--warmup N", "Warmup runs (default 1)") { |v| warmup = v.to_i }
  parser.on("--runs N", "Timed runs (default 5)") { |v| runs = v.to_i }
  parser.on("-j N", "--jobs N", "Parallel workers (default CPU count)") { |v| jobs = v.to_i }
  parser.on("--regenerate", "Force fixture regeneration") { force_regen = true }
end

raise "luster binary not found at #{luster_bin}" unless File::Info.executable?(luster_bin)

fixtures_dir = File.join(bench_dir, "fixtures")
work_dir = File.join(bench_dir, "work")
LusterBench.ensure_fixtures(fixtures_dir, force_regen)
FileUtils.rm_rf(work_dir) if Dir.exists?(work_dir)
FileUtils.mkdir_p(work_dir)

vips_bin = LusterBench.find_bin("vips")
oiio_bin = LusterBench.find_bin("oiiotool")
maketx_bin = LusterBench.find_bin("maketx")
magick_bin = LusterBench.find_bin("magick")
basisu_bin = LusterBench.find_bin("basisu")
ffmpeg_bin = LusterBench.find_bin("ffmpeg")

luster_ver = `#{luster_bin} --version`.strip
puts "Running luster benchmarks (#{luster_ver}, #{jobs} cores, warmup=#{warmup}, runs=#{runs})..."

results = [] of BenchResult

albedo_2k = File.join(fixtures_dir, "albedo_2k.png")
ao_2k = File.join(fixtures_dir, "ao_2k.png")
rough_2k = File.join(fixtures_dir, "rough_2k.png")
metal_2k = File.join(fixtures_dir, "metal_2k.png")
normal_2k = File.join(fixtures_dir, "normal_2k.png")
sky_2k = File.join(fixtures_dir, "sky_2k.hdr")
pbr_batch_dir = File.join(fixtures_dir, "pbr_batch")

# L1: 2048 -> 1024 Linear-Space Lanczos Resize
l1_luster_def = File.join(work_dir, "l1_luster_def.png")
results << LusterBench.measure("L1 Resize 2048->1024", "luster", "Lanczos (default PNG)", warmup, runs, l1_luster_def) do
  File.delete?(l1_luster_def)
  {luster_bin, ["resize", albedo_2k, "--max-size", "1024", "--filter", "lanczos", "--color-space", "srgb", "-o", l1_luster_def]}
end

l1_luster_fast = File.join(work_dir, "l1_luster_fast.png")
results << LusterBench.measure("L1 Resize 2048->1024", "luster", "Lanczos (--png-compression fast)", warmup, runs, l1_luster_fast) do
  File.delete?(l1_luster_fast)
  {luster_bin, ["resize", albedo_2k, "--max-size", "1024", "--filter", "lanczos", "--color-space", "srgb", "--png-compression", "fast", "-o", l1_luster_fast]}
end

if vips = vips_bin
  vips_cmd = vips
  l1_vips = File.join(work_dir, "l1_vips.png")
  results << LusterBench.measure("L1 Resize 2048->1024", "vips", "thumbnail --linear (C)", warmup, runs, l1_vips) do
    File.delete?(l1_vips)
    {vips_cmd, ["thumbnail", albedo_2k, l1_vips, "1024", "--linear"]}
  end
end

if oiio = oiio_bin
  oiio_cmd = oiio
  l1_oiio = File.join(work_dir, "l1_oiio.png")
  results << LusterBench.measure("L1 Resize 2048->1024", "oiiotool", "linear Lanczos3 (C++)", warmup, runs, l1_oiio) do
    File.delete?(l1_oiio)
    {oiio_cmd, [albedo_2k, "--colorconvert", "sRGB", "linear", "--resize:filter=lanczos3", "1024x1024", "--colorconvert", "linear", "sRGB", "-o", l1_oiio]}
  end
end

if magick = magick_bin
  magick_cmd = magick
  l1_magick = File.join(work_dir, "l1_magick.png")
  results << LusterBench.measure("L1 Resize 2048->1024", "magick", "linear Lanczos (C)", warmup, runs, l1_magick) do
    File.delete?(l1_magick)
    {magick_cmd, [albedo_2k, "-colorspace", "RGB", "-filter", "Lanczos", "-resize", "1024x1024", "-colorspace", "sRGB", l1_magick]}
  end
end

# L2: 2048x2048 ORM Channel Packing (3 PNGs -> 1 RGB PNG)
l2_luster = File.join(work_dir, "l2_luster_orm.png")
results << LusterBench.measure("L2 ORM Pack 2048x2048", "luster", "pack --orm (default PNG)", warmup, runs, l2_luster) do
  File.delete?(l2_luster)
  {luster_bin, ["pack", "--orm", "--ao", ao_2k, "--rough", rough_2k, "--metal", metal_2k, "-o", l2_luster]}
end

l2_luster_fast = File.join(work_dir, "l2_luster_orm_fast.png")
results << LusterBench.measure("L2 ORM Pack 2048x2048", "luster", "pack --orm (fast PNG)", warmup, runs, l2_luster_fast) do
  File.delete?(l2_luster_fast)
  {luster_bin, ["pack", "--orm", "--ao", ao_2k, "--rough", rough_2k, "--metal", metal_2k, "--png-compression", "fast", "-o", l2_luster_fast]}
end

if oiio = oiio_bin
  oiio_cmd = oiio
  l2_oiio = File.join(work_dir, "l2_oiio_orm.png")
  results << LusterBench.measure("L2 ORM Pack 2048x2048", "oiiotool", "chappend R,R,R (C++)", warmup, runs, l2_oiio) do
    File.delete?(l2_oiio)
    {oiio_cmd, [ao_2k, "--ch", "0", rough_2k, "--ch", "0", "--chappend", metal_2k, "--ch", "0", "--chappend", "-o", l2_oiio]}
  end
end

if magick = magick_bin
  magick_cmd = magick
  l2_magick = File.join(work_dir, "l2_magick_orm.png")
  results << LusterBench.measure("L2 ORM Pack 2048x2048", "magick", "-combine RGB (C)", warmup, runs, l2_magick) do
    File.delete?(l2_magick)
    {magick_cmd, [ao_2k, rough_2k, metal_2k, "-channel", "RGB", "-combine", l2_magick]}
  end
end

if vips = vips_bin
  vips_cmd = vips
  l2_vips = File.join(work_dir, "l2_vips_orm.png")
  results << LusterBench.measure("L2 ORM Pack 2048x2048", "vips", "bandjoin via sh (C)", warmup, runs, l2_vips, "3 extract_band + bandjoin invocations") do
    File.delete?(l2_vips)
    cmd_str = "#{vips_cmd} extract_band #{ao_2k} #{work_dir}/va.v 0 && #{vips_cmd} extract_band #{rough_2k} #{work_dir}/vr.v 0 && #{vips_cmd} extract_band #{metal_2k} #{work_dir}/vm.v 0 && #{vips_cmd} bandjoin \"#{work_dir}/va.v #{work_dir}/vr.v #{work_dir}/vm.v\" #{l2_vips}"
    {"sh", ["-c", cmd_str]}
  end
end

# L3: 2048x2048 Normal Map Flip-Y + Renormalize
l3_luster = File.join(work_dir, "l3_luster_normal.png")
results << LusterBench.measure("L3 Normal Flip-Y + Renorm", "luster", "normal --flip-y --renormalize", warmup, runs, l3_luster) do
  File.delete?(l3_luster)
  {luster_bin, ["normal", normal_2k, "--flip-y", "--renormalize", "-o", l3_luster]}
end

if oiio = oiio_bin
  oiio_cmd = oiio
  l3_oiio = File.join(work_dir, "l3_oiio_normal.png")
  results << LusterBench.measure("L3 Normal Flip-Y + Renorm", "oiiotool", "flip-Y only (no renorm)", warmup, runs, l3_oiio, "Flips green channel without unit-vector renormalization") do
    File.delete?(l3_oiio)
    {oiio_cmd, [normal_2k, "--mulc", "1.0,-1.0,1.0,1.0", "--addc", "0.0,1.0,0.0,0.0", "-o", l3_oiio]}
  end
end

if magick = magick_bin
  magick_cmd = magick
  l3_magick = File.join(work_dir, "l3_magick_normal.png")
  results << LusterBench.measure("L3 Normal Flip-Y + Renorm", "magick", "flip-Y only (no renorm)", warmup, runs, l3_magick, "Flips green channel without unit-vector renormalization") do
    File.delete?(l3_magick)
    {magick_cmd, [normal_2k, "-channel", "G", "-negate", "+channel", l3_magick]}
  end
end

# L4: 2048x2048 Mipmap Chain + GPU Container
l4_luster_ktx2 = File.join(work_dir, "l4_luster.ktx2")
results << LusterBench.measure("L4 Mips + GPU Container", "luster", "mips --format ktx2 (Zlib)", warmup, runs, l4_luster_ktx2, "12 linear Lanczos mip levels, KTX2 Zlib") do
  File.delete?(l4_luster_ktx2)
  {luster_bin, ["mips", albedo_2k, "--format", "ktx2", "--supercompression", "zlib", "-o", l4_luster_ktx2]}
end

if basisu = basisu_bin
  basisu_cmd = basisu
  l4_basisu = File.join(work_dir, "l4_basisu.ktx2")
  results << LusterBench.measure("L4 Mips + GPU Container", "basisu", "-ktx2 -mipmap -uastc (level 0, no RDO)", warmup, runs, l4_basisu, "GPU UASTC 4x4 block compression + mipmaps") do
    File.delete?(l4_basisu)
    {basisu_cmd, ["-ktx2", "-mipmap", "-uastc", "-uastc_level", "0", "-ktx2_no_zstandard", "-quiet", "-output_file", l4_basisu, albedo_2k]}
  end
end

if maketx = maketx_bin
  maketx_cmd = maketx
  l4_maketx = File.join(work_dir, "l4_maketx.tx")
  results << LusterBench.measure("L4 Mips + GPU Container", "maketx", "OIIO tiled mip .tx", warmup, runs, l4_maketx, "Tiled mipmapped TIFF/TX container") do
    File.delete?(l4_maketx)
    {maketx_cmd, [albedo_2k, "-o", l4_maketx]}
  end
end

# L5: HDR Equirectangular (2048x1024 .hdr) -> Cubemap (6 x 512x512)
l5_luster_hdr = File.join(work_dir, "l5_luster_hdr")
results << LusterBench.measure("L5 HDR Sky -> Cubemap", "luster", "sky --to cubemap (.hdr 6x512)", warmup, runs, l5_luster_hdr) do
  FileUtils.rm_rf(l5_luster_hdr)
  {luster_bin, ["sky", sky_2k, "--to", "cubemap", "--face-size", "512", "--format", "hdr", "-o", l5_luster_hdr]}
end

l5_luster_png = File.join(work_dir, "l5_luster_cross.png")
results << LusterBench.measure("L5 HDR Sky -> Cubemap", "luster", "sky --to cross --tonemap aces (PNG)", warmup, runs, l5_luster_png) do
  File.delete?(l5_luster_png)
  {luster_bin, ["sky", sky_2k, "--to", "cross", "--face-size", "512", "--tonemap", "aces", "--format", "png", "-o", l5_luster_png]}
end

if ffmpeg = ffmpeg_bin
  ffmpeg_cmd = ffmpeg
  l5_ffmpeg = File.join(work_dir, "l5_ffmpeg_c6x1.png")
  results << LusterBench.measure("L5 HDR Sky -> Cubemap", "ffmpeg", "v360=e:c6x1 (6x512 PNG strip)", warmup, runs, l5_ffmpeg, "Equirectangular to 6x1 cubemap PNG strip") do
    File.delete?(l5_ffmpeg)
    {ffmpeg_cmd, ["-y", "-hide_banner", "-loglevel", "error", "-i", sky_2k, "-vf", "v360=e:c6x1:w=3072:h=512", l5_ffmpeg]}
  end
end

# L6: Batch PBR Cook (12 material sets = 48 textures: 4x2048 + 8x1024)
l6_luster_par = File.join(work_dir, "l6_luster_par")
results << LusterBench.measure("L6 Batch PBR Cook (12 sets / 48 tex)", "luster", "cook -j #{jobs} (cold)", warmup, runs, l6_luster_par, "Resize 512 + ORM pack + GL normal + bleed") do
  FileUtils.rm_rf(l6_luster_par)
  File.delete?(File.join(pbr_batch_dir, ".luster-cache.json"))
  {luster_bin, ["cook", pbr_batch_dir, "-o", l6_luster_par, "--max-size", "512", "--bleed", "--normal-convention", "gl", "--no-material", "-j", jobs.to_s]}
end

l6_luster_fast = File.join(work_dir, "l6_luster_fast")
results << LusterBench.measure("L6 Batch PBR Cook (12 sets / 48 tex)", "luster", "cook -j #{jobs} --png-compression fast (cold)", warmup, runs, l6_luster_fast, "Fast PNG preset + full PBR + bleed") do
  FileUtils.rm_rf(l6_luster_fast)
  File.delete?(File.join(pbr_batch_dir, ".luster-cache.json"))
  {luster_bin, ["cook", pbr_batch_dir, "-o", l6_luster_fast, "--max-size", "512", "--bleed", "--normal-convention", "gl", "--no-material", "--png-compression", "fast", "-j", jobs.to_s]}
end

l6_luster_1t = File.join(work_dir, "l6_luster_1t")
results << LusterBench.measure("L6 Batch PBR Cook (12 sets / 48 tex)", "luster", "cook -j 1 (cold)", warmup, runs, l6_luster_1t) do
  FileUtils.rm_rf(l6_luster_1t)
  File.delete?(File.join(pbr_batch_dir, ".luster-cache.json"))
  {luster_bin, ["cook", pbr_batch_dir, "-o", l6_luster_1t, "--max-size", "512", "--bleed", "--normal-convention", "gl", "--no-material", "-j", "1"]}
end

# Warm cache run (do NOT delete output dir or cache!)
FileUtils.rm_rf(l6_luster_par)
# Prime cache once before warmup/timed runs
Process.run(luster_bin, ["cook", pbr_batch_dir, "-o", l6_luster_par, "--max-size", "512", "--bleed", "--normal-convention", "gl", "--no-material", "-j", jobs.to_s])
results << LusterBench.measure("L6 Batch PBR Cook (12 sets / 48 tex)", "luster", "cook -j #{jobs} (warm cache)", warmup, runs, l6_luster_par, "Incremental .luster-cache.json no-op") do
  {luster_bin, ["cook", pbr_batch_dir, "-o", l6_luster_par, "--max-size", "512", "--bleed", "--normal-convention", "gl", "--no-material", "-j", jobs.to_s]}
end

if magick = magick_bin
  l6_magick = File.join(work_dir, "l6_magick")
  shell_script = <<-SH
    set -e
    out_dir="#{l6_magick}"
    mkdir -p "$out_dir"
    seq 0 11 | xargs -n 1 -P #{jobs} sh -c '
      n="$1"
      i=$(printf "%02d" "$n")
      if [ "$n" -lt 4 ]; then sz=2048; else sz=1024; fi
      src="#{pbr_batch_dir}/mat_${i}"
      dst="'"$out_dir"'/mat_${i}"
      #{magick} "${src}_albedo.png" -colorspace RGB -filter Lanczos -resize 512x512 -colorspace sRGB "${dst}_albedo.png"
      #{magick} "${src}_normal.png" -filter Lanczos -resize 512x512 -channel G -negate +channel "${dst}_normal.png"
      #{magick} "${src}_ao.png" "${src}_roughness.png" \\( -size "${sz}x${sz}" xc:black \\) -channel RGB -combine -filter Lanczos -resize 512x512 "${dst}_orm.png"
    ' _
  SH
  results << LusterBench.measure("L6 Batch PBR Cook (12 sets / 48 tex)", "xargs + magick", "-P #{jobs} shell (no bleed/renorm)", warmup, runs, l6_magick, "Parallel magick resize + ORM combine + flip-Y (no alpha-bleed or normal renorm)") do
    FileUtils.rm_rf(l6_magick)
    {"sh", ["-c", shell_script]}
  end
end

report = LusterBenchReport.new(
  generated_at: Time.utc.to_s("%Y-%m-%dT%H:%M:%SZ"),
  host_os: `uname -srm`.strip,
  cpu: LusterBench.detect_cpu,
  cpu_cores: jobs,
  luster_version: luster_ver,
  runs_per_case: runs,
  results: results
)

out_json = File.join(bench_dir, "results.json")
File.write(out_json, report.to_pretty_json)
puts "Saved results to #{out_json}"
