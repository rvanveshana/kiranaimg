# KiranaIMG API Reference

## KiranaLang Binding (`from kiranaimg import create_image_context`)

### Lifecycle
- `ctx = create_image_context(lib_path: str = "")` — Creates a native imaging context (auto-discovers `kiranaimg.dll` / `libkiranaimg.so`).
- `ctx.close()` — Releases decoded pixel surface and internal buffers deterministically.
- `ctx.version() -> str` — Returns library version string.

### RAW / EXIF Probing & Decoding
- `ctx.probe_exif(path: str) -> dict` — Returns `format`, `make`, `model`, `datetime`, `subsec`, `orientation`, `iso`, `fnumber`, `exposure_s`, `focal_mm`, `width`, `height`, `preview_offset`, `preview_len`.
- `ctx.decode(path: str, max_dim: int = 0) -> int` — Decodes RAW embedded preview, JPEG, or PNG with optional shrink-on-load max dimension (`0` = full resolution) and automatic EXIF orientation.
- `ctx.width() -> int` / `ctx.height() -> int` — Current decoded surface dimensions.
- `ctx.copy_rgba() -> Buffer` — Copies current RGBA8 surface into a `kirana.buffers` byte buffer.
- `ctx.set_rgba(w: int, h: int, rgba_buf) -> int` — Loads a raw RGBA8 buffer directly into the context.
- `ctx.to_tensor_f32(target_size: int = 224) -> Buffer` — Exports aspect-preserved, ImageNet-normalized `f32` NCHW tensor (`3 * target_size * target_size`).

### Perceptual Hashing, Sharpness & Histogram
- `ctx.phash_hex() -> str` — 64-bit DCT perceptual hash as 16-char lowercase hex.
- `ctx.dhash_hex() -> str` — 64-bit difference hash as 16-char lowercase hex.
- `ctx.sharpness(x: int = 0, y: int = 0, w: int = 0, h: int = 0) -> float` — Normalized Tenengrad focus score in `[0.0, 1.0]` (full frame or custom ROI).
- `ctx.analyze_scene(iso_hint: int = 0) -> dict` — Returns `mean_luma`, `shadow_clip_pct`, `highlight_clip_pct`, `backlit_score`, `noise_floor`, `wb_r_gain`, `wb_b_gain`, `suggested_ev`, `suggested_shadows`, `suggested_highlights`.
- `ctx.histogram_rgba() -> Buffer` — Returns `i32[1024]` buffer (`R[0..255]`, `G[256..511]`, `B[512..767]`, `Luma[768..1023]`).

### 16-Bit Color Grading, 3D LUTs & Export
- `ctx.apply_recipe(recipe: dict) -> int` — Applies non-destructive JSON grading recipe (`exposure`, `contrast`, `highlights`, `shadows`, `temp`, `tint`, `vibrance`, `saturation`, `clarity`, `skin_polish`, `strength`).
- `ctx.apply_lut3d(lut_f32_buf) -> int` — Applies a `33*33*33*3` `f32` 3D LUT via tetrahedral interpolation.
- `ctx.apply_look(look_name: str, strength_pct: int = 80) -> int` — Applies built-in studio looks (`natural`, `editorial`, `warm_film`, `clean_bw`, `golden_hour`, `vivid`).
- `ctx.save_jpg(path: str, quality: int = 92) -> int` — Encodes surface as JPEG (`0` on success).
- `ctx.save_png(path: str) -> int` — Encodes surface as lossless PNG (`0` on success).

## C ABI Header (`include/kiranaimg.h`)
All functions (`kimg_ctx_create`, `kimg_probe_json`, `kimg_decode_file`, `kimg_to_tensor_f32`, `kimg_phash_hex`, `kimg_sharpness_roi`, `kimg_analyze_scene_json`, `kimg_histogram_u32`, `kimg_apply_recipe_json`, `kimg_apply_lut3d`, `kimg_save_jpg`, `kimg_save_png`) are exported with standard C linkage for Python, C/C++, and Rust bindings.
