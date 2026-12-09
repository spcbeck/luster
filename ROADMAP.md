# Luster Optional Backlog (Post-v0.5.0)

`luster` v0.5.0 is feature-complete for its core Godot 4, glTF 2.0, `facet`, and `geode` texture pipeline (linear `Float32` processing, PBR packing, normal map ops, mipmaps, equirectangular/cubemap conversions, 16-bit PNG, TGA/HDR/KTX2/DDS codecs, and `Bytes`/`IO` container APIs).

The items below are **only worth adding if an actual workflow requires them**, ranked from highest to lowest overall impact.

## Summary Ranked by Impact

| Rank | Capability | Impact | Effort | Primary Trigger |
| --- | --- | --- | --- | --- |
| 1 | GPU Block Compression (`BCn` / `ETC2` / `ASTC` / `KHR_texture_basisu`) | High (workflow-dependent) | High | Shipping pre-compressed `.ktx2`/`.dds` directly inside `.glb` or non-Godot runtimes |
| 2 | OpenEXR (`.exr`) Codec | High (for HDR / DCC workflows) | Medium | Precision float16/float32 HDRIs, displacement/heightmaps, or alpha/negative float data |
| 3 | 2D Utility Ops (`unpack`, `crop`/`pad`/`flip`/`rotate`, Atlas Packing) | Medium–High | Low–Medium | Splitting packed ORM textures back out, decal/trim cleanup, or sprite/sheet atlasing |
| 4 | Advanced PBR Mip & IBL Baking | Medium | Medium | Shipping pre-mipmapped specular maps or custom offline IBL cubemaps |
| 5 | Additional Godot 4 `.tres` Material Emitters | Low–Medium | Low | Generating `StandardMaterial3D` or custom `ShaderMaterial` templates beyond `ORMMaterial3D` |

---

## 1. GPU Block Compression (`BCn` / `ETC2` / `ASTC` / `KHR_texture_basisu`)

- **Impact:** High (if delivering pre-compressed assets directly to runtime) | **Effort:** High
- **Current state:** `luster` inspects compressed KTX2/DDS container headers and VRAM footprints, but only reads/writes uncompressed pixel formats (`RGBA8`, `RGBA16F`, `RGBA32F`).
- **When it's worth building:**
  - `facet` needs to emit `.glb` files using `KHR_texture_basisu` (UASTC / ETC1S in `.ktx2`) for web or custom engines.
  - A pipeline bypasses Godot's importer and needs runtime-ready BC7/BC5/BC6H `.dds` or `.ktx2` files.
- **When it's not needed:**
  - Targeting Godot 4's standard asset import pipeline, where Godot already performs BC7/ETC2/ASTC VRAM compression on import from PNG, HDR, or uncompressed KTX2.
- **Design tradeoff:** Pure-Crystal encoders are feasible for simpler block formats (`BC1`, `BC4`, `BC5`, `BC6H`), whereas high-quality `BC7`, `ASTC`, and `BasisU` (`ETC1S`/`UASTC`) are large/compute-heavy and would likely warrant an optional external CLI wrapper (`toktx` / `basisu`) to preserve `luster`'s zero-C-dependency default build.

## 2. OpenEXR (`.exr`) Codec

- **Impact:** High (for HDR & precision DCC interchange) | **Effort:** Medium
- **Current state:** HDR workflows rely on Radiance `.hdr` (RGBE) or uncompressed float16/float32 KTX2/DDS.
- **When it's worth building:**
  - Blender, Substance, or `geode` pipelines pass multi-channel HDRIs with alpha, signed/negative float data (e.g., displacement or vector maps), or high-precision 16-bit/32-bit float maps that `.hdr` cannot represent accurately.
- **Pragmatic scope:** A pure-Crystal scanline reader/writer covering the common subset (`HALF` / `FLOAT` pixel types, `NONE`, `RLE`, and `ZIP`/`ZIPS` compression via Crystal stdlib `Compress::Zlib`) handles most game/DCC assets without tackling tiled/deep/PIZ/B44 complexity up front.

## 3. 2D Utility Operations (`unpack`, Geometry Ops, Texture Atlas Packing)

- **Impact:** Medium–High | **Effort:** Low–Medium
- **Current state:** Channel packing (`pack`), resize, alpha bleed, normal map ops, and mip/cubemap transforms exist; splitting, cropping/rotating, and atlas packing do not.
- **Candidates (can be added independently):**
  - **`unpack`:** Split packed `ORM` or custom multi-channel textures back into grayscale/color maps (useful when editing or re-cooking packed `.glb` textures via `facet`).
  - **`crop` / `pad` / `flip` / `rotate`:** Deterministic pixel/tile trimming, POT padding, orientation fixes, and decal cleanup.
  - **Texture atlas / sprite-sheet packing:** Bin-packing decals, UI icons, or foliage cards with JSON/metadata coordinates.
- **Architecture fit:** Cleanly implementable as standalone `Luster::Transforms::*` modules plus matching CLI subcommands with minimal cross-cutting impact.

## 4. Advanced PBR Mip & IBL Baking

- **Impact:** Medium | **Effort:** Medium
- **Current state:** `luster` generates linear-space 2D mips (`--normal` renormalization included) and equirectangular/cubemap conversions, without variance-coupled roughness or offline convolution.
- **Candidates:**
  - **Toksvig roughness / specular AA:** Bake normal-map variance across mip levels into the roughness channel to reduce distant specular aliasing.
  - **Edge-seam-aware cubemap mips:** Sample across adjacent cubemap faces when downsampling mip chains to avoid corner/edge seams at lower mips.
  - **Offline IBL prefiltering:** Bake diffuse irradiance cubemaps and split-sum GGX specular prefiltered mip chains into float16 `.ktx2`/`.dds` (primarily for custom renderers; Godot 4 already prefilters equirectangular HDRIs automatically).

## 5. Additional Godot 4 `.tres` Material Emitters

- **Impact:** Low–Medium | **Effort:** Low
- **Current state:** `Luster::Godot::MaterialEmitter` (`src/luster/godot/material_emitter.cr`) emits `ORMMaterial3D` `.tres` files during `cook`.
- **When it's worth building:**
  - A project prefers `StandardMaterial3D` (separate AO, roughness, and metallic bindings) or wants `cook` / `luster.yml` (`CookOptions`, `Manifest`) to scaffold custom `ShaderMaterial` `.tres` presets pointing to a project `.gdshader`.
