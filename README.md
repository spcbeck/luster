# luster

A pure-Crystal PBR & game texture pipeline library and native CLI with first-class **Godot 4** and **glTF 2.0** support.

## Features (v0.2)

- **Zero C dependencies** — single native binary built with Crystal and `naqvis/crimage`, plus pure-Crystal **TGA**, **Radiance HDR (`.hdr`)**, **KTX2** (with optional ZLIB supercompression), and **DX10 DDS** codecs.
- **Linear-light `Float32` pipeline** — exact IEC 61966-2-1 sRGB ↔ Linear transfer math and IEEE 754 Float16/Float32 GPU formats prevent gamma darkening during resizing and mipmapping.
- **Space & skybox toolkit (`sky` / `cube`)** — convert 2:1 equirectangular panoramas ↔ 6-face cubemaps ↔ horizontal/vertical crosses & strips, adjust HDR EV exposure, and apply ACES/Reinhard tonemapping.
- **In-memory `IO`/`Bytes`-first library API** — designed so companion tools like [`facet`](https://github.com/spbeck/facet) can decode, resize, pack, and re-encode `.glb` textures without temporary files.
- **Godot 4 ready** — `--target godot4` packs `ORM` (`R=AO, G=Roughness, B=Metallic`), converts DirectX `Y-` normals to OpenGL `Y+`, emits `ORMMaterial3D` `.tres` files, and audits `.import` sidecars.

## Installation & Build

```bash
shards install
shards build --release
./bin/luster --version
```

## CLI Commands

```bash
# Inspect image dimensions, format, mip levels, faces, POT status, and GPU VRAM footprint
luster inspect assets/textures/ --json

# CI texture budget & Godot 4 .import hygiene check (exit code 2 on violation)
luster check assets/textures/ --max-size 2048 --pot --max-vram 32 --vram-format bc7 --target godot4

# Pack ORM texture (R=AO, G=Roughness or 1-Gloss, B=Metallic)
luster pack --orm --ao hull_ao.png --gloss hull_gloss.png --metal hull_metal.png -o hull_orm.png

# Custom channel swizzle
luster pack --r mask.png:r --g 1.0 --b height.png:luma --a mask.png:a -o packed.png

# Normal map operations (flip Y, renormalize, height->normal, RNM detail blend)
luster normal height.png --from-height --strength 2.0 --filter scharr --wrap -o normal.png
luster normal base_nrm.png --blend-detail micro_nrm.png --detail-strength 0.5 -o out_nrm.png

# Linear-space resize & alpha-edge color bleed
luster resize albedo.png --max-size 1024 --bleed -o albedo_1k.png
luster bleed decal.png --radius 8 -o decal_bled.png

# Generate linear-space mipmap chains, preview strips, or KTX2/DDS GPU containers
luster mips hull_albedo.png -o hull_albedo.ktx2 --supercompression zlib
luster mips hull_normal.png --normal --strip -o hull_normal_mips.png

# Convert HDR space skyboxes & planet maps (equirectangular <-> cubemap/cross/strip)
luster sky nebula.hdr --to cubemap --face-size 512 --mips --pixel-format rgba16f -o nebula_sky.ktx2
luster cube nebula_sky.ktx2 --to equirect --exposure -1.0 --tonemap aces -o nebula_preview.png

# Batch-cook PBR texture folder or luster.yml manifest
luster cook raw/ship_hull/ -o ../space_game/assets/textures/ship_hull/ --target godot4 --res-root ../space_game --max-size 2048
luster cook luster.yml
```

## Manifest (`luster.yml`)

```yaml
version: 1
target: godot4
res_root: ../space_game
defaults:
  max_size: 2048
  format: png
  emit_material: true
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

## Library Usage (`Bytes` / `IO`)

```crystal
require "luster"

img = Luster.decode(glb_image_bytes, color_space: Luster::ColorSpace::SRGB)
resized = Luster::Transforms::Resize.call(img, max_size: 1024, filter: Luster::Transforms::Resize::Filter::Lanczos)
out_bytes = Luster.encode(resized, format: Luster::Format::PNG)
```
