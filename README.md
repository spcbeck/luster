# luster

A pure-Crystal PBR & game texture pipeline library and native CLI with first-class **Godot 4** and **glTF 2.0** support.

## Features

- **Zero C dependencies** — single native binary built with Crystal and `naqvis/crimage`, featuring a pure-Crystal streaming PNG encoder (`8`/`16`-bit with `--png-compression` presets), pure-Crystal **TGA**, **Radiance HDR (`.hdr`)**, **KTX2** (2D, cubemap, and native 3D `pixel_depth > 0` via `Luster::Volume`, with parallel level-4 ZLIB supercompression, optional Zstandard via `zstd` CLI, and optional BasisU `toktx`/`basisu`/`ktx`/`facet` delegation), and **DX10 DDS** codecs, plus **WebP** (optional `cwebp` or pure-Crystal VP8L fallback).
- **Linear-light `Float32` pipeline & multi-core scaling** — exact IEC 61966-2-1 sRGB ↔ Linear transfer math with 8-bit sRGB decode LUTs, IEEE 754 Float16/Float32 GPU formats, wave-synchronized BFS alpha bleed, cache-friendly separable resampling, low-RSS streamed single-channel `pack`/`cook` decoding, `@[TargetFeature]` SIMD hot loops (NEON/AVX2), and multi-core execution across resize, normal math, multi-file ORM packing, cubemap faces/mips, KTX2 zlib mips, and `cook`/`check`/`inspect` worker pools.
- **Space & skybox toolkit (`sky` / `cube`)** — convert 2:1 equirectangular panoramas ↔ 6-face cubemaps ↔ horizontal/vertical crosses & strips, adjust HDR EV exposure, and apply ACES/Reinhard tonemapping.
- **In-memory `IO`/`Bytes`-first library API** — unified `Luster::TextureContainer` (`encode_gpu_container` / `decode_container`) so companion tools like [`facet`](https://github.com/spbeck/facet) and `geode` can decode, resize, pack, mipmap, and re-encode `.glb` and GPU container textures without temporary files.
- **Godot 4 ready** — `--target godot4` packs `ORM` (`R=AO, G=Roughness, B=Metallic`), converts DirectX `Y-` normals to OpenGL `Y+`, emits `ORMMaterial3D` `.tres` files, and audits `.import` sidecars.

## Installation & Build

```bash
shards install
shards build --release
./bin/luster --version
```

Multi-core CPU scaling is enabled by default on Crystal `>= 1.22.0` (configurable at runtime via `CRYSTAL_WORKERS`).

## CLI Commands

```bash
# Inspect image dimensions, format, mip levels, faces, POT status, and GPU VRAM footprint
luster inspect assets/textures/ --jobs 8 --include-unmatched --json

# CI texture budget, Godot 4 .import hygiene, and semantic PBR content lint (exit code 2 on violation)
luster check assets/textures/ --max-size 2048 --pot --max-vram 32 --vram-format bc7 --target godot4
luster check assets/textures/ --check-normal-maps --check-pbr-channels --forbid-unused-alpha --include-unmatched --jobs 8

# Pack ORM texture (R=AO, G=Roughness or 1-Gloss, B=Metallic)
# --png-compression: default (Sub + zlib 4), fast (Sub + zlib 1), best (5-filter + zlib 6), or none
luster pack --orm --ao hull_ao.png --gloss hull_gloss.png --metal hull_metal.png --png-compression default -o hull_orm.png

# Custom channel swizzle (with optional 16-bit PNG or lossless/lossy WebP output)
luster pack --r mask.png:r --g 1.0 --b height.png:luma --a mask.png:a --bit-depth 16 -o packed.png
luster resize decal.png --lossless -o decal.webp

# Unpack ORM or individual channels (supports --invert-r/g/b/a)
luster unpack hull_orm.png --orm -o split/
luster unpack hull_orm.png --g hull_gloss.png --invert-g --a hull_alpha.png

# Deterministic 2D crop, flip, orthogonal rotate, and pad (with GL/DX --normal vector fixup)
luster transform sprite.png --crop 4,4,64,64 --flip h --rotate 90 --pad-pot --pad-mode edge -o out.png
luster transform hull_normal.png --flip v --rotate 90 --normal --normal-convention gl -o hull_normal_rot.png

# Normal map operations (flip Y, renormalize, height->normal, RNM detail blend)
luster normal height.png --from-height --strength 2.0 --filter scharr --wrap --bit-depth 16 -o normal.png
luster normal base_nrm.png --blend-detail micro_nrm.png --detail-strength 0.5 -o out_nrm.png

# Linear-space resize, alpha-edge color bleed, or parallel in-place per-slot downscaling
luster resize albedo.png --max-size 1024 --bleed --png-compression fast -o albedo_1k.png
luster resize assets/textures/ --in-place -r --color-max-size 1024 --normal-max-size 1024 --orm-max-size 512 --data-max-size 512 --config rules.yml
luster bleed decal.png --radius 8 -o decal_bled.png

# Generate linear-space mipmap chains, 3D KTX2 volumes from slice sheets, Toksvig roughness mips, or preview strips
luster mips hull_albedo.png -o hull_albedo.ktx2 --supercompression zlib
luster mips hull_albedo.png -o hull_albedo_zstd.ktx2 --supercompression zstd
luster mips hull_normal.png --normal -o hull_normal.ktx2 --ktx2-mode uastc --no-rdo
luster mips hull_orm.png --toksvig-normal hull_normal.png --toksvig-strength 1.0 -o hull_orm_toksvig.ktx2
luster mips volume_sheet.png --slices 8x8 --depth 64 --supercompression zlib -o volume.ktx2
luster mips hull_normal.png --normal --strip -o hull_normal_mips.png

# Convert HDR space skyboxes & planet maps (equirectangular <-> cubemap/cross/strip; seam-aware cubemap mips enabled by default)
luster sky nebula.hdr --to cubemap --face-size 512 --mips --pixel-format rgba16f -o nebula_sky.ktx2
luster cube nebula_sky.ktx2 --to equirect --exposure -1.0 --tonemap aces -o nebula_preview.png

# Batch-cook PBR texture folder (supports .luster-cache.json incremental caching, --force, *_basecolor, *_orm, shared bare normal.png, *_data, --include-unmatched, --in-place)
luster cook raw/ -r -o ../space_game/assets/textures/ --target godot4 --res-root ../space_game --max-size 2048
luster cook assets/textures/ --in-place -r --config release_rules.yml --color-max-size 1024 --normal-max-size 1024 --orm-max-size 512
luster cook raw/ship_hull/ -o cooked/ship_hull/ --format ktx2 --ktx2-mode uastc --no-rdo --force
luster cook luster.yml
```

## Manifest & Glob-Rule Config (`luster.yml` / JSON)

```yaml
version: 1
target: godot4
res_root: ../space_game
include_unmatched: true
exclude:
  - "**/ui/**"
defaults:
  max_size: 2048
  format: png
  emit_material: true
  # Optional per-slot caps, encoder & GPU container settings:
  # color_max_size: 2048
  # normal_max_size: 2048
  # orm_max_size: 1024
  # emissive_max_size: 1024
  # data_max_size: 1024
  # filter: lanczos
  # png_compression: default
  # quality: 90
  # lossless: true
  # mips: true
  # pixel_format: rgba8_srgb
  # supercompression: zlib   # none, zlib, or zstd (requires zstd CLI on PATH)
  # ktx2_mode: auto
  # ktx2_rdo: false
  # bit_depth: 16
rules:
  - match: "**/ships/**"
    color_max_size: 1024
    normal_max_size: 1024
    orm_max_size: 512
  - match: "**/stations/**"
    color_max_size: 2048
    normal_max_size: 1024
check:
  check_normal_maps: true
  check_pbr_channels: true
  forbid_unused_alpha: true
  # Optional budget & threshold overrides:
  # max_size: 2048
  # pot: true
  # max_vram: 64MB
  # vram_format: bc7
  # min_channel_std: 0.005
  # strict: true
sets:
  - name: ship_hull
    source: raw/ship_hull/
    output: ../space_game/assets/textures/ship_hull/
    normal_convention: dx
  - name: cockpit_decal
    source: raw/decals/
    output: ../space_game/assets/textures/decals/
    max_size: 1024
    bleed: true
    emit_material: false
```

## Benchmarks & Ecosystem Comparison

Measured on macOS (`Darwin 25.6.0 arm64`, Apple M5 10 cores, median of 5 timed runs after 1 warmup) on high-entropy FBM/grained PBR fixtures (`210.24 MB` total corpus: `5.5–11 MB` 2K PNGs and `3.4 MB` HDR sky) against `libvips` 8.19.0 (C), `OpenImageIO` (`oiiotool`/`maketx` 3.2.3.0, C++), `ImageMagick` 7.1.2-38 (C), `BasisU` (C++), and `ffmpeg` 9.1 (C):

| Workload | `luster` | Competitor Baseline(s) | Result |
| :--- | ---: | :--- | :--- |
| **Linear Lanczos Resize** (`2048→1024`, `6.8 MB` PNG) | **294.6 ms** (fast PNG)<br>**316.5 ms** (default PNG) | `vips thumbnail`: 156.8 ms · `oiiotool`: 406.4 ms · `magick`: 487.9 ms | **1.4×** faster than `oiiotool`, **1.7×** faster than `magick`; C `libvips` fastest on single resize |
| **ORM Channel Pack** (`3 × 5.5 MB 2048² → RGB PNG`) | **736.3 ms** (fast PNG)<br>**776.3 ms** (default PNG) | `magick`: 367.8 ms · `oiiotool`: 413.1 ms · `vips`: 438.8 ms (`39.5 MB` RSS) | Single-call `--orm` with gloss invert; pure-Crystal zlib trails C `libpng` on large noisy PNGs |
| **Normal Flip-Y + Renorm** (`11 MB 2048²` PNG) | **542.5 ms** (`96.3 MB` RSS) | `magick` *(flip-Y only)*: 328.6 ms · `oiiotool` *(flip-Y only)*: 370.8 ms (`212.5 MB`) | Lowest RSS (**2.2× lower** than `oiiotool`) while also renormalizing unit vectors |
| **12-Level Mips + Container** (`6.8 MB 2048²` → `.ktx2`) | **580.9 ms** (`KTX2 Zlib`) | `maketx` (`.tx` TIFF): 211.1 ms · `basisu` (`KTX2 UASTC`): 421.1 ms | Native KTX2 generation with zero external C tools |
| **HDR Equirect → Cubemap** (`3.4 MB 2048×1024 .hdr → 6×512`) | **83.6 ms** (`.hdr` 6 faces)<br>**146.5 ms** (ACES cross PNG) | `ffmpeg v360=e:c6x1` (6×512 PNG strip): 520.3 ms | **3.6×–6.2× faster** than `ffmpeg` with native HDR face export |
| **Batch PBR Cook** (`48` maps: `4×2048²` + `8×1024² → 512²`) | **6,318.6 ms** cold (fast)<br>**71.5 ms** warm cache | `xargs -P 10 + magick` *(no bleed/renorm/cache)*: 889.3 ms | Full PBR detection + alpha-bleed + normal renorm + **71.5 ms** warm no-op (**4.1× lower RSS** vs `-j 1`) |

See [`benchmarks/README.md`](benchmarks/README.md) for the full 7-tool cross-ecosystem feature comparison, L1–L6 tables, fairness disclosures, and reproduction steps.

## Library Usage (`Bytes` / `IO`)

```crystal
require "luster"

# Decode, resize, and re-encode 2D images (8-bit or 16-bit PNG with compression presets)
img = Luster.decode(glb_image_bytes, color_space: Luster::ColorSpace::SRGB)
resized = Luster::Transforms::Resize.call(img, max_size: 1024, filter: Luster::Transforms::Resize::Filter::Lanczos)
out_bytes = Luster.encode(
  resized,
  format: Luster::Format::PNG,
  bit_depth: 16,
  png_compression: Luster::PngCompression::Default
)

# Low-RSS parallel streamed file-based ORM packing
orm = Luster::Transforms::Pack.orm_files(ao_path: "ao.png", roughness_path: "rough.png", metallic_path: "metal.png")

# Generate mipmaps and round-trip unified GPU containers in memory
mips = Luster::Transforms::Mips.generate(resized)
ktx2_bytes = Luster.encode_gpu_container(
  mips,
  format: Luster::Format::KTX2,
  supercompression: Luster::Codec::KTX2::Supercompression::Zlib
)
# Or customize KTX2 Zlib compression level (Codec::KTX2::DEFAULT_ZLIB_LEVEL == 4) directly:
z_io = IO::Memory.new
Luster::Codec::KTX2.encode(mips.map { |lvl| [lvl] }, z_io, supercompression: Luster::Codec::KTX2::Supercompression::Zlib, zlib_level: 1)

container = Luster.decode_container(ktx2_bytes)
puts "#{container.format.label}: #{container.level_count} mips, cubemap=#{container.cubemap?}"
```
