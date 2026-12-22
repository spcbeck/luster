# Luster Optional Backlog (Post-v0.12.0)

`luster` covers the core Godot 4, glTF 2.0, `facet`, `geode`, and `prism` texture pipeline: linear `Float32` processing, multi-core scaling and SIMD kernels, streaming single-channel ORM packing, streaming PNG presets (`default`/`fast`/`best`/`none`), PNG Third Edition `cICP`/`mDCV`/`cLLI` metadata, normal map ops, `unpack` and deterministic `transform` (`crop`/`flip`/`rotate`/`pad` with `--normal` vector fixup), linear and Toksvig roughness mipmaps, seam-aware cubemap mips, equirectangular/cubemap conversions, HDR skybox cooking, 16-bit PNG, TGA/HDR/KTX2/DDS codecs (including native 3D KTX2 `pixel_depth > 0` via `Luster::Volume`), optional BasisU 2.0+ KTX2 delegation (`--ktx2-mode`, `XUASTC`, `UASTC HDR`, `--no-rdo`), decode safety limits, semantic PBR linting, incremental `cook` caching, and `Bytes`/`IO` container APIs.

The items below were implemented after `v0.12.0` on the feature branch (pending version bump after integration testing with `prism` and `geode`):

- **Native 3D KTX2 (`pixel_depth > 0`):** `Luster::Volume` with slice-sheet helpers, 3D KTX2 encode/decode and 3D mipmaps, `ImageInfo`/`VramEstimate`/`Checker`/`DecodeLimits` depth support, and `luster mips --slices`.
- **2D utility ops (`unpack` and `transform`):** `Luster::Transforms::Unpack` + `luster unpack` (`--orm` and explicit `--r/--g/--b/--a` with inversions) and `Luster::Transforms::Geometry` + `luster transform` (`crop`, `flip`, `rotate`, `pad`/`pad-pot` with GL/DX `--normal` vector fixup).
- **Seam-aware cubemap mips & Toksvig roughness:** cross-face padded cubemap mip generation enabled by default (`--no-seam-aware` opt-out) and Toksvig specular-AA roughness variance baking via `Transforms::Mips.generate_toksvig`, `luster mips --toksvig-normal`, and `cook --toksvig`.

The remaining items below are **kept deferred unless an actual workflow requires them**:

## Deferred Items Ranked by Impact

| Rank | Capability | Impact | Effort | Primary Trigger |
| --- | --- | --- | --- | --- |
| 1 | OpenEXR (`.exr`) Codec (scanline subset) | High (for HDR / DCC workflows) | Medium | Precision float16/float32 HDRIs with alpha, signed/negative floats, or displacement maps from Blender/Substance |
| 2 | Additional Godot 4 `.tres` Material Emitters | Low–Medium | Low | Generating `StandardMaterial3D` (separate AO/roughness/metallic) or custom `ShaderMaterial` templates beyond `ORMMaterial3D` |
| 3 | Native Pure-Crystal GPU Block Encoders (`BCn` / `ASTC`) | Workflow-dependent | High | Shipping pre-compressed `.dds` without external `basisu`/`toktx`/`facet` binaries |

## Notes on Skipped / Sibling-Owned Items

- **Offline IBL prefiltering:** Already implemented in sibling tool `prism` (`Prism::IBL::Baker`: L2 SH irradiance, GGX split-sum radiance mips, BRDF LUT).
- **2D sprite/sheet atlas packing:** Already implemented in sibling tool `strata`.
- **BasisU 2.0+ KTX2 (`XUASTC` / `UASTC HDR`):** Already supported via optional external CLIs and `geode`'s in-process `Facet::BasisU` hooks, while Godot 4 compiles BC7/ETC2/ASTC from PNG/HDR/slice-sheet inputs.

---

## 1. OpenEXR (`.exr`) Codec

- **When it's worth building:** Blender, Substance, or `geode` pipelines pass multi-channel HDRIs with alpha, signed/negative float data (e.g., displacement or vector maps), or high-precision 16-bit/32-bit float maps that `.hdr` and PNG Third Edition cannot represent accurately.
- **Pragmatic scope:** Pure-Crystal scanline reader/writer covering `HALF` / `FLOAT` pixel types and `NONE`, `RLE`, and `ZIP`/`ZIPS` compression via Crystal stdlib `Compress::Zlib`, skipping tiled/deep/multi-part/`PIZ`/`B44`/`DWAA`.

## 2. Additional Godot 4 `.tres` Material Emitters

- **Current state:** `Luster::Godot::MaterialEmitter` (`src/luster/godot/material_emitter.cr`) emits `ORMMaterial3D` `.tres` files during `cook`.
- **When it's worth building:** A project prefers `StandardMaterial3D` (separate AO, roughness, and metallic bindings) or wants `cook` / `luster.yml` to scaffold custom `ShaderMaterial` `.tres` presets pointing to a project `.gdshader`.

## 3. Native Pure-Crystal GPU Block Encoders (`BCn` / `ASTC`)

- **Current state:** `luster` inspects compressed KTX2/DDS container headers and VRAM footprints, natively reads/writes uncompressed `RGBA8`/`RGBA16F`/`RGBA32F` (2D, cubemap, and 3D KTX2 with parallel ZLIB or optional `zstd` CLI), and supports BasisU `UASTC`/`ETC1S`/`XUASTC`/`UASTC HDR` `.ktx2` via `toktx`/`basisu`/`ktx`/`facet`.
- **When it's worth building:** A non-Godot target requires zero-external-tool native `BC1`/`BC4`/`BC5` (or `BC6H`) `.dds` emission inside a single binary. Native `BC7`/`ASTC` remain strongly deferred in favor of BasisU / `facet`.
