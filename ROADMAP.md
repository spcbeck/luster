# Luster Optional Backlog (Post-v0.9.0)

`luster` v0.9.0 covers the core Godot 4, glTF 2.0, `facet`, and `geode` texture pipeline: linear `Float32` processing, multi-core `-Dexecution_context` scaling, streaming single-channel ORM packing, streaming PNG presets (`default`/`fast`/`best`/`none`), normal map ops, mipmaps, equirectangular/cubemap conversions, 16-bit PNG, TGA/HDR/KTX2/DDS codecs, optional BasisU KTX2 delegation (`--ktx2-mode`, `--no-rdo`), semantic PBR linting, incremental `cook` caching, and `Bytes`/`IO` container APIs.

The items below are **only worth adding if an actual workflow requires them**, ranked from highest to lowest overall impact.

## Summary Ranked by Impact

| Rank | Capability | Impact | Effort | Primary Trigger |
| --- | --- | --- | --- | --- |
| 1 | Native Pure-Crystal GPU Block Encoders (`BCn` / `ASTC` & DDS BCn) | High (workflow-dependent) | High | Shipping pre-compressed `.dds`/`.ktx2` without external `basisu`/`toktx` binaries |
| 2 | OpenEXR (`.exr`) Codec | High (for HDR / DCC workflows) | Medium | Precision float16/float32 HDRIs, displacement/heightmaps, or alpha/negative float data |
| 3 | 2D Utility Ops (`unpack`, `crop`/`pad`/`flip`/`rotate`, Atlas Packing) | Medium–High | Low–Medium | Splitting packed ORM textures back out, decal/trim cleanup, or sprite/sheet atlasing |
| 4 | Advanced PBR Mip & IBL Baking | Medium | Medium | Shipping pre-mipmapped specular maps or custom offline IBL cubemaps |
| 5 | Additional Godot 4 `.tres` Material Emitters | Low–Medium | Low | Generating `StandardMaterial3D` or custom `ShaderMaterial` templates beyond `ORMMaterial3D` |

---

## 1. Native Pure-Crystal GPU Block Encoders (`BCn` / `ASTC` & DDS BCn)

- **Impact:** High (if delivering pre-compressed assets without external CLI tools) | **Effort:** High
- **Current state:** `luster` inspects compressed KTX2/DDS container headers and VRAM footprints, natively reads/writes uncompressed pixel formats (`RGBA8`, `RGBA16F`, `RGBA32F`, optional level-4 parallel ZLIB or optional `zstd` CLI Zstandard), and already supports BasisU UASTC/ETC1S `.ktx2` output (`--ktx2-mode auto|uastc|etc1s`, `--no-rdo`) by delegating to whichever of `toktx`, `basisu`, `ktx`, or `facet` is on `PATH`.
- **When it's worth building:**
  - Pipelines need zero-external-tool native `BC1`–`BC7` / `BC6H` `.dds` or `.ktx2` emission inside a single binary without installing `basisu`/`toktx`.
- **When it's not needed:**
  - Targeting Godot 4's importer (which compiles BC7/ETC2/ASTC from PNG, HDR, or uncompressed KTX2) or workflows where delegating KTX2 UASTC/ETC1S to `basisu`/`toktx` is acceptable.
- **Design tradeoff:** Pure-Crystal encoders are feasible for simpler block formats (`BC1`, `BC4`, `BC5`, `BC6H`), whereas native `BC7`/`ASTC` require substantial compute and lookup infrastructure compared to external `basisu`/`toktx`.

## 2. OpenEXR (`.exr`) Codec

- **Impact:** High (for HDR & precision DCC interchange) | **Effort:** Medium
- **Current state:** HDR workflows rely on Radiance `.hdr` (RGBE) or uncompressed float16/float32 KTX2/DDS.
- **When it's worth building:**
  - Blender, Substance, or `geode` pipelines pass multi-channel HDRIs with alpha, signed/negative float data (e.g., displacement or vector maps), or high-precision 16-bit/32-bit float maps that `.hdr` cannot represent accurately.
- **Pragmatic scope:** A pure-Crystal scanline reader/writer covering the common subset (`HALF` / `FLOAT` pixel types, `NONE`, `RLE`, and `ZIP`/`ZIPS` compression via Crystal stdlib `Compress::Zlib`) handles most game/DCC assets without tackling tiled/deep/PIZ/B44 complexity up front.

## 3. 2D Utility Operations (`unpack`, Geometry Ops, Texture Atlas Packing)

- **Impact:** Medium–High | **Effort:** Low–Medium
- **Current state:** Channel packing (`pack`), resize, alpha bleed, normal map ops, and mip/cubemap transforms exist; splitting, cropping/rotating, and atlas packing do not.
- **Candidates (can be added independently; note that 2D sprite/sheet atlas packing is already covered by the sibling `strata` tool):**
  - **`unpack`:** Split packed `ORM` or custom multi-channel textures back into grayscale/color maps (useful when editing or re-cooking packed `.glb` textures via `facet`).
  - **`crop` / `pad` / `flip` / `rotate`:** Deterministic pixel/tile trimming, POT padding, orientation fixes, and decal cleanup for PBR materials.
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
