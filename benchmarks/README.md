# `luster` Cross-Ecosystem Comparison & Benchmarks

This directory contains a cross-ecosystem feature comparison and a reproducible benchmark suite comparing **`luster` (Crystal)** against leading image, PBR texture, and GPU container tools from **C**, **C++**, and **Python**.

---

## 1. Cross-Ecosystem Feature Comparison

| Feature | `luster` (Crystal 0.11.0) | `ImageMagick` (C) | `OpenImageIO` (`oiiotool`/`maketx`, C++) | `libvips` (C) | `BasisU` (`basisu`, C++) | `KTX-Software` (`toktx`, C++) | `Pillow` + `NumPy` (Python) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **Linear-light float32 pipeline** | Yes (default sRGB↔linear) | Manual `-colorspace` | Manual `--colorconvert` | Manual `--linear` | Linear / sRGB flag | Linear / sRGB flag | Manual float arrays |
| **PBR set auto-detection & batch cook** | Yes (`luster cook` + `.luster-cache.json`) | No | No | No | No | No | Custom scripts |
| **Single-call ORM channel packing** (`--orm`, gloss invert) | Yes | `-combine` (no gloss invert) | `--chappend` | Multi-step `extract_band` + `bandjoin` | No | No | Custom NumPy |
| **Normal map flip-Y + unit renormalization** | Yes (`--flip-y --renormalize`) | Flip-Y only | Flip-Y (`--mulc`/`--addc`) | Manual math | `--normal_map` | `--normal_mode` | Custom NumPy |
| **Height→normal & RNM detail blend** | Yes (`normal --from-height`, `--blend-detail`) | No | No | No | No | No | Custom NumPy |
| **Alpha-edge color bleed dilation** | Yes (`luster bleed`) | Manual morphology | No | No | No | No | Custom scripts |
| **Mipmap chain + KTX2 / DDS containers** | Yes (Zlib/Zstd/BasisU) | DDS only (no KTX2) | `.tx` TIFF/EXR (`maketx`) | No | KTX2 UASTC/ETC1S | KTX2 UASTC/ETC1S | No |
| **HDR equirectangular ↔ cubemap + ACES/Reinhard** | Yes (`luster sky`) | No (needs custom distort) | No native equirect→cube | No | Cubemap input only | Cubemap input only | Custom scripts |
| **Godot 4 `.import` & `.tres` material linting** | Yes (`luster check` / `cook`) | No | No | No | No | No | No |
| **Embeddable library + standalone CLI** | Both (Crystal) | Both (C / CLI) | Both (C++ / CLI) | Both (C / CLI) | Both (C++ / CLI) | Both (C++ / CLI) | Library only |

---

## 2. Benchmark Environment & Methodology

* **Host:** `Darwin 25.6.0 arm64` — **Apple M5** (10 CPU cores)
* **Tools Benchmarked:**
  * **`luster` (`0.11.0`)** — built with `shards build --release -Dexecution_context` (uses pure-Crystal zlib PNG encoding/decoding)
  * **`vips` (`8.19.0`)** — `libvips` C streaming CLI (`brew install vips`)
  * **`oiiotool` / `maketx` (`3.2.3.0`)** — OpenImageIO C++ CLI (`brew install openimageio`)
  * **`magick` (`7.1.2-38` Q16-HDRI)** — ImageMagick C CLI (`brew install imagemagick`)
  * **`basisu`** — Binomial Basis Universal C++ CLI (`brew install basisu`)
  * **`ffmpeg` (`9.1`)** — `v360` filter (`brew install ffmpeg`)
* **Deterministic High-Entropy Fixtures (`210.24 MB` total):**
  * Generated in `/tmp/luster-bench/fixtures` (override via `LUSTER_BENCH_DIR`) using 4-octave 2D FBM, pixel-level grain, panel grooves, and height-derived normals so PNG compression reflects real PBR textures rather than synthetic flat gradients:
    * `albedo_2k.png` (`2048×2048`, `6.8 MB`), `ao_2k.png` / `rough_2k.png` / `metal_2k.png` (`2048×2048`, `5.5 MB` each), `normal_2k.png` (`2048×2048`, `11 MB`), `sky_2k.hdr` (`2048×1024`, `3.4 MB`), plus `pbr_batch/` (`12` PBR sets = `48` maps: `4` hero sets at `2048×2048` + `8` prop sets at `1024×1024`).
* **Protocol:** 1 warmup run + 5 measured runs per workload; median wall-clock time via `Time.instant`, peak resident set size (**Peak RSS**) via `/usr/bin/time -l`.
* **Fairness disclosures:**
  * **Pure-Crystal zlib vs C `libpng`:** `luster` decodes and encodes PNGs in pure Crystal without C `libpng`/`libdeflate`, which makes large `5.5–11 MB` noisy PNG encode/decode heavier than C tools (`vips`, `magick`, `oiiotool`) on I/O-bound tasks (L2, L3, cold L6).
  * **L3 (Normal Map):** `luster normal --flip-y --renormalize` flips the green channel and renormalizes every vector to unit length; `oiiotool` and `magick` only flip the green channel without unit-vector renormalization.
  * **L4 (Mips + GPU Container):** `luster mips --format ktx2 --supercompression zlib` writes a 12-level linear-light Lanczos mipmap chain in a Zlib-compressed `RGBA8` KTX2 container; `basisu` runs UASTC 4×4 GPU block compression (`-uastc_level 0`); `maketx` writes an OpenImageIO tiled `.tx` TIFF container.
  * **L5 (HDR Sky):** `luster sky` emits 6 separate `512×512` Radiance `.hdr` cubemap faces (or an ACES-tonemapped cross `.png`), whereas `ffmpeg -vf v360=e:c6x1` outputs a `3072×512` 6×1 strip `.png`.
  * **L6 (Batch PBR Cook):** `luster cook` performs PBR set auto-detection, linear Lanczos resize to `512`, ORM packing, GL normal conversion with renormalization, alpha-edge color bleed (`radius=8`), and incremental `.luster-cache.json` hashing; the `xargs -P 10` + `magick` shell script skips alpha-bleed, normal renormalization, and incremental caching.

---

## 3. Measured Results

### L1: `2048×2048` → `1024×1024` Linear-Space Lanczos Resize (`6.8 MB` sRGB RGBA PNG)

| Tool | Mode | Median Time | Min – Max | Peak RSS | Output Size |
| :--- | :--- | ---: | ---: | ---: | ---: |
| `vips` | `thumbnail --linear` (C) | **156.8 ms** | 154.6 – 157.9 ms | **118.3 MB** | 1,605.4 KB |
| **`luster`** | `resize --png-compression fast` | **294.6 ms** | 290.0 – 298.8 ms | 141.6 MB | 1,784.9 KB |
| **`luster`** | `resize` (default PNG) | **316.5 ms** | 312.4 – 330.9 ms | 141.6 MB | 1,669.4 KB |
| `oiiotool` | linear Lanczos3 (C++) | 406.4 ms | 403.7 – 433.9 ms | 225.4 MB | 1,190.4 KB |
| `magick` | linear Lanczos (C) | 487.9 ms | 484.8 – 492.4 ms | 217.4 MB | 1,189.5 KB |

### L2: `2048×2048` ORM Channel Packing (`3 × 5.5 MB` PNGs → 1 RGB PNG)

| Tool | Mode | Median Time | Min – Max | Peak RSS | Output Size |
| :--- | :--- | ---: | ---: | ---: | ---: |
| `magick` | `-channel RGB -combine` (C) | **367.8 ms** | 366.1 – 374.8 ms | 201.4 MB | 8,916.0 KB |
| `oiiotool` | `--ch 0 --chappend` (C++) | 413.1 ms | 405.0 – 432.6 ms | 244.7 MB | 9,084.3 KB |
| `vips` | 3× `extract_band` + `bandjoin` (C) | 438.8 ms | 437.7 – 449.1 ms | **39.5 MB** | 10,197.9 KB |
| **`luster`** | `pack --orm --png-compression fast` | **736.3 ms** | 734.2 – 739.8 ms | 112.8 MB | 9,610.4 KB |
| **`luster`** | `pack --orm` (default PNG) | **776.3 ms** | 771.7 – 788.7 ms | 128.8 MB | 9,410.6 KB |

### L3: `2048×2048` Normal Map Flip-Y + Renormalization (`11 MB` PNG)

| Tool | Mode | Median Time | Min – Max | Peak RSS | Output Size |
| :--- | :--- | ---: | ---: | ---: | ---: |
| `magick` | flip-Y only *(no renormalization)* | **328.6 ms** | 322.9 – 329.8 ms | 105.2 MB | 10,592.9 KB |
| `oiiotool` | flip-Y only *(no renormalization)* | 370.8 ms | 365.2 – 391.2 ms | 212.5 MB | 10,658.2 KB |
| **`luster`** | `normal --flip-y --renormalize` | **542.5 ms** | 535.0 – 548.1 ms | **96.3 MB** | 10,957.6 KB |

### L4: `2048×2048` Mipmap Chain + GPU Container (12 levels, `6.8 MB` PNG)

| Tool | Mode | Median Time | Min – Max | Peak RSS | Output Size |
| :--- | :--- | ---: | ---: | ---: | ---: |
| `maketx` | OIIO tiled mip `.tx` | **211.1 ms** | 161.5 – 242.5 ms | **140.9 MB** | 7,608.6 KB |
| `basisu` | `-ktx2 -mipmap -uastc` (level 0, no RDO) | 421.1 ms | 400.1 – 449.5 ms | 153.5 MB | 5,461.8 KB |
| **`luster`** | `mips --format ktx2 --supercompression zlib` | **580.9 ms** | 576.5 – 586.5 ms | 265.3 MB | 11,590.7 KB |

### L5: HDR Equirectangular (`2048×1024`, `3.4 MB` `.hdr`) → Cubemap (`6 × 512×512`)

| Tool | Mode | Median Time | Min – Max | Peak RSS | Output Size |
| :--- | :--- | ---: | ---: | ---: | ---: |
| **`luster`** | `sky --to cubemap` (`.hdr`, 6 faces) | **83.6 ms** | 79.0 – 87.2 ms | **64.7 MB** | 3,144.9 KB |
| **`luster`** | `sky --to cross --tonemap aces` (PNG) | **146.5 ms** | 144.1 – 149.0 ms | 137.1 MB | 1,189.1 KB |
| `ffmpeg` | `v360=e:c6x1` (6×512 PNG strip) | 520.3 ms | 509.4 – 528.5 ms | 125.7 MB | 6,272.8 KB |

### L6: Batch PBR Cook (12 Material Sets / 48 Maps: `4×2048²` + `8×1024²` → `512²` + ORM + GL Normal + Bleed)

| Tool | Mode | Median Time | Min – Max | Peak RSS | Output Size |
| :--- | :--- | ---: | ---: | ---: | ---: |
| **`luster`** | `cook -j 10` (warm `.luster-cache.json`) | **71.5 ms** | 70.9 – 73.2 ms | **6.8 MB** | 16,830.1 KB |
| `xargs + magick` | `-P 10` shell *(no bleed/renorm/cache)* | 889.3 ms | 871.5 – 1,074.0 ms | 219.8 MB | 14,438.3 KB |
| **`luster`** | `cook -j 10 --png-compression fast` (cold) | **6,318.6 ms** | 6,253.5 – 6,474.6 ms | 320.1 MB | 17,634.0 KB |
| **`luster`** | `cook -j 10` (cold, full PBR + bleed) | **6,451.9 ms** | 6,382.2 – 6,571.3 ms | 271.3 MB | 16,830.1 KB |
| **`luster`** | `cook -j 1` (cold, single-threaded) | 6,519.8 ms | 6,429.4 – 6,562.8 ms | 1,106.5 MB | 16,830.1 KB |

---

## 4. Reproducing the Benchmarks

```sh
# 1. Build luster release binary with multi-core ExecutionContext support
shards build --release -Dexecution_context

# 2. Install optional competitor CLIs (macOS Homebrew)
brew install vips openimageio imagemagick basisu ffmpeg

# 3. Compile and run the benchmark harness (writes results to /tmp/luster-bench/results.json)
crystal build --release -Dexecution_context benchmarks/run.cr -o /tmp/luster-bench/bench_runner
/tmp/luster-bench/bench_runner --runs 5
```
