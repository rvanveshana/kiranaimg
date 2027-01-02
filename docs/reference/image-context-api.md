# ImageContext API Reference

Complete reference for KiranaIMG's KiranaLang classes, factory/loader functions, method signatures, return codes, exceptions, and verified C-ABI symbols.

This reference covers every public symbol in `lib/kiranaimg.krn`, `lib/kiranaimg/loader.krn`, and `include/kiranaimg.h`.

## Module Exports (`kiranaimg` and `kiranaimg.loader`)

### `create_image_context(lib_path: str = "") -> ImageContext`

Factory function in `lib/kiranaimg.krn` returning `ImageContext(lib_path)`.

- **`lib_path`**: Optional explicit filesystem path to `kiranaimg.dll`, `libkiranaimg.so`, or `libkiranaimg.dylib`. Leave empty (`""`) for automatic discovery.
- **Returns**: Newly allocated `ImageContext`.
- **Raises**: `RuntimeError` if the native shared library cannot be loaded or `kimg_ctx_create()` fails.

### `load_native(explicit_path: str = "") -> int`

Library loader in `lib/kiranaimg/loader.krn`. Tries candidates in strict priority order:

1. `explicit_path` (when non-empty).
2. `KIRANAIMG_LIB` environment variable (when set and non-empty).
3. `"kiranaimg"` via `kirana.ffi.open("kiranaimg")` (searches platform library filenames across executable directory, `KIRANA_LIB_DIRS`, `dist/lib`, `zig-out/bin`, `zig-out/lib`, and sibling package paths).

- **Returns**: Non-negative FFI library handle (cached by `kirana.ffi`).
- **Raises**: `RuntimeError` containing the last loader error if all candidates fail.

## `class ImageContext`

Stateful native imaging session owning one active `RGBA8` pixel surface (`width × height × 4`), one UTF-8 JSON scratch buffer, one 256-byte error buffer, stored 16-bit ROI coordinates, and one `std.Io.Threaded` backend. Not safe for concurrent mutation across threads; allocate one context per worker.

### Lifecycle and Diagnostics

| Method | Signature | Returns | Raises / Failure Behavior |
| :--- | :--- | :--- | :--- |
| `__init__` | `ImageContext(lib_path: str = "")` | `ImageContext` | Raises if native library fails to load or `kimg_ctx_create()` returns null |
| `version` | `ctx.version() -> str` | Native version string (e.g. `"0.1.0"`) | Does not require an open surface |
| `last_error` | `ctx.last_error() -> str` | Last native diagnostic string, or `""` | Raises if context is closed |
| `close` | `ctx.close()` | `none` | Idempotent; destroys native handle and marks context closed. All subsequent method calls (except `version()` and `close()`) raise `"KiranaIMG: ImageContext is closed"` |

### Metadata Inspection and Decoding

| Method | Signature | Parameters & Limits | Returns | Raises / Failure Behavior |
| :--- | :--- | :--- | :--- | :--- |
| `probe_exif` | `ctx.probe_exif(path: str) -> dict` | UTF-8 `path`; max file size `512 MB`; reads `256 KB` prefix first | 14-key EXIF dictionary, or `{}` on unreadable/missing/empty/>512 MB file | Raises if closed. Clears prior JSON buffer before read; check `last_error()` when `{}` |
| `decode` | `ctx.decode(path: str, max_dim: int = 0) -> int` | UTF-8 `path`; `max_dim = 0` for native size or `1..65536` for shrink-on-load; auto-orients EXIF `1..8` | Decoded RGBA8 byte length (`width() * height() * 4`) | Raises if closed, file read fails, exceeds `512 MB`, dimensions outside `1..65536`, or decode fails |
| `set_rgba` | `ctx.set_rgba(width: int, height: int, rgba_buf) -> int` | `width`, `height` in `1..65536`; `rgba_buf` contiguous `u8` buffer of `width * height * 4` bytes | Loaded byte length on success, `-1` if null buffer, `-2` on byte-length mismatch | Raises if closed or dimensions invalid / allocation fails |
| `width` | `ctx.width() -> int` | None | Current surface width in pixels (`0` if empty) | Raises if closed |
| `height` | `ctx.height() -> int` | None | Current surface height in pixels (`0` if empty) | Raises if closed |
| `copy_rgba` | `ctx.copy_rgba()` | None | New contiguous `u8` `kirana.buffers` array (`width() * height() * 4` bytes) | Raises if closed |

### Analysis, Hashing, and AI Tensors

| Method | Signature | Parameters & Limits | Returns | Raises / Failure Behavior |
| :--- | :--- | :--- | :--- | :--- |
| `phash_hex` | `ctx.phash_hex() -> str` | None | 16-char lowercase hex (`"0000000000000000"` if `< 2×2`) | Raises if closed |
| `dhash_hex` | `ctx.dhash_hex() -> str` | None | 16-char lowercase hex (`"0000000000000000"` if `< 2×2`) | Raises if closed |
| `sharpness` | `ctx.sharpness(x: int = 0, y: int = 0, w: int = 0, h: int = 0) -> float` | `x, y, w, h` clamped to `0..65535`; `w <= 0` or `h <= 0` evaluates full frame | Tenengrad focus score in `[0.0, 1.0]` (`0.0` if `< 4×4`) | Raises if closed |
| `analyze_scene` | `ctx.analyze_scene(iso_hint: int = 0) -> dict` | `iso_hint`: EXIF ISO speed (`0` if unknown) | 10-key scene telemetry dictionary (neutral defaults if empty) | Raises if closed |
| `histogram_rgba` | `ctx.histogram_rgba()` | None | Contiguous `i32` buffer of length `1024` (`4,096` bytes: R, G, B, Luma) | Raises if closed |
| `to_tensor_f32` | `ctx.to_tensor_f32(target_size: int = 224)` | `target_size` in `1..65536` (default `224`) | Contiguous `f32` buffer of length `3 * target_size * target_size` (NCHW, bilinear letterbox, CLIP normalized) | Raises if closed, surface empty, or `target_size` invalid |

### Color Grading and Export

| Method | Signature | Parameters & Limits | Returns | Raises / Failure Behavior |
| :--- | :--- | :--- | :--- | :--- |
| `apply_recipe` | `ctx.apply_recipe(recipe: dict) -> int` | Optional keys: `exposure`, `contrast`, `highlights`, `shadows`, `temp` (alias `warmth`), `tint`, `vibrance`, `saturation`, `clarity`, `skin_tone`, `skin_warmth`, `skin_brighten`, `skin_polish`, `bg_exposure`, `bg_denoise`, `bg_soften`, `bg_vibrance`, `deblur`, `deblur_radius`, `sharpen`, `strength` | `0` on success, `-1` null JSON, `-2` malformed JSON / wrong field types | Raises if closed. Unknown keys ignored; non-finite floats default to neutral |
| `set_subject_mask` | `ctx.set_subject_mask(mask_u8_buf) -> int` | Contiguous `u8` buffer of `width * height` bytes (`255` = subject, `0` = background) | Loaded byte length on success, `-1` null buffer, `-2` length mismatch, `-3` OOM | Raises if closed; cleared automatically on `decode()` / `set_rgba()` |
| `clear_subject_mask` | `ctx.clear_subject_mask() -> int` | None | `0` on success | Raises if closed; reverts `bg_*` keys to built-in auto-masking |
| `apply_lut3d` | `ctx.apply_lut3d(lut_f32_buf) -> int` | Contiguous `f32` buffer of `>= 33*33*33*3` floats (`431,244` bytes), R-fastest order | `0` on success, `-1` null buffer, `-2` buffer `< 431,244` bytes | Raises if closed |
| `apply_look` | `ctx.apply_look(look_name: str, strength_pct: int = 80) -> int` | Case-insensitive preset (`editorial_clean`, `warm_film`, `airy_bright`, `rich_moody`, `classic_bw`, or fallback); `strength_pct` clamped `0..100` | `0` on success, `-1` null string | Raises if closed |
| `save_png` | `ctx.save_png(path: str) -> int` | UTF-8 destination `.png` path (parent dir must exist) | `0` on success, `-1` on failure (empty surface or I/O error) | Raises if closed; check `last_error()` on `-1` |
| `save_jpg` | `ctx.save_jpg(path: str, quality: int = 94) -> int` | UTF-8 destination `.jpg` path; `quality` clamped `1..100` | `0` on success, `-1` on failure (empty surface or I/O error) | Raises if closed; check `last_error()` on `-1` |

## Native Diagnostic Messages (`last_error()`)

Native calls in `src/c_api.zig` clear the error buffer on entry and populate one of these messages on failure:

| Diagnostic String | Triggering Operations |
| :--- | :--- |
| `"null path"` | `probe_exif`, `decode`, `save_png`, `save_jpg` with null pointer (C callers) |
| `"failed to read file"` | `probe_exif` when file is missing, unreadable, 0 bytes, or `> 512 MB` |
| `"failed to read image file"` | `decode` when file is missing, unreadable, 0 bytes, or `> 512 MB` |
| `"decode failed"` | `decode` when image or embedded RAW preview is corrupt, unsupported, or `> 65536 px` |
| `"invalid dimensions"` | `set_rgba` (`kimg_set_dims`) with `width` or `height` outside `1..65536` |
| `"surface allocation failed"` | `set_rgba` (`kimg_set_dims`) on allocation failure / overflow |
| `"null rgba buffer"` / `"rgba buffer size mismatch"` | `set_rgba` (`kimg_load_rgba`) when buffer is null or byte length != `w * h * 4` |
| `"null output buffer"` / `"invalid target size"` / `"tensor export failed"` | `to_tensor_f32` with invalid size, empty surface, or undersized buffer |
| `"null recipe JSON"` / `"invalid recipe JSON"` | `apply_recipe` with malformed JSON or non-numeric field types |
| `"null subject mask"` / `"subject mask size mismatch"` / `"subject mask allocation failed"` | `set_subject_mask` with null pointer, byte length != `w * h`, or OOM |
| `"null lut buffer"` / `"invalid 3D-LUT buffer"` | `apply_lut3d` with buffer `< 431,244` bytes |
| `"null look name"` | `apply_look` with null look string (C callers) |
| `"failed to save PNG"` / `"failed to save JPEG"` | `save_png` / `save_jpg` on empty surface or I/O error |

## Complete C ABI Symbol Table (`include/kiranaimg.h`)

All 29 symbols below are compile-time verified 1:1 against `src/c_api.zig` by `zig build test`:

| C Function Signature | Notes |
| :--- | :--- |
| `const char* kimg_version(void)` | Returns static `"0.1.0"` |
| `void* kimg_ctx_create(void)` | Allocates `ImgCtx` or returns `NULL` |
| `void kimg_ctx_destroy(void* ctx)` | Frees `ImgCtx` (`NULL`-safe) |
| `const char* kimg_ctx_last_error(void* ctx)` | Pointer to internal 256-byte error buffer |
| `const char* kimg_probe_json(void* ctx, const char* path)` | Bounded probe returning UTF-8 JSON or `"{}"` |
| `int64_t kimg_probe_into(void* ctx, const char* path)` | Bounded probe returning JSON byte length or `-1` |
| `const char* kimg_probe_result(void* ctx)` | Returns JSON from last `kimg_probe_into` or `"{}"` |
| `int64_t kimg_decode(void* ctx, int64_t max_dim, const char* path)` | Decodes file/RAW preview; returns RGBA byte count or `< 0` |
| `int64_t kimg_set_dims(void* ctx, int64_t width, int64_t height)` | Allocates `width × height` RGBA8 surface; returns byte count or `< 0` |
| `int64_t kimg_load_rgba(void* ctx, const uint8_t* rgba, size_t byte_len)` | Copies RGBA bytes into active surface; returns byte count or `< 0` |
| `int64_t kimg_width(void* ctx)` | Current surface width (`0` if empty or `NULL`) |
| `int64_t kimg_height(void* ctx)` | Current surface height (`0` if empty or `NULL`) |
| `int64_t kimg_copy_rgba(void* ctx, uint8_t* out_rgba, size_t byte_len)` | Copies active RGBA pixels; if `out_rgba == NULL`, returns required byte length |
| `int64_t kimg_to_tensor_f32(void* ctx, int64_t target_size, uint8_t* out_f32_bytes, size_t byte_len)` | Writes bilinear CLIP NCHW `f32` tensor; returns bytes written or `< 0` |
| `int64_t kimg_phash64(void* ctx)` | Raw 64-bit `pHash64` bitcast to `int64_t` |
| `int64_t kimg_dhash64(void* ctx)` | Raw 64-bit `dHash64` bitcast to `int64_t` |
| `const char* kimg_phash_hex(void* ctx)` | 16-char lowercase hex `pHash64` |
| `const char* kimg_dhash_hex(void* ctx)` | 16-char lowercase hex `dHash64` |
| `int64_t kimg_set_roi(void* ctx, int64_t packed_xy, int64_t packed_wh)` | Stores `(x<<16)\|y` and `(w<<16)\|h` for `kimg_sharpness_roi(ctx, -1)` |
| `double kimg_sharpness_roi(void* ctx, int64_t packed_roi_xywh)` | `0` = full frame, `-1` = stored ROI, else `(x<<48)\|(y<<32)\|(w<<16)\|h` |
| `const char* kimg_analyze_scene_json(void* ctx, int64_t iso_hint)` | 10-field scene analysis JSON |
| `int64_t kimg_histogram_u32(void* ctx, uint8_t* out_1024_u32_bytes, size_t byte_len)` | Writes `4096` bytes (`4×256` `u32`); if `out == NULL`, returns `4096` |
| `int64_t kimg_set_subject_mask(void* ctx, const uint8_t* mask_u8, size_t byte_len)` | Attaches an explicit `w × h` grayscale foreground matte (`255` = subject) |
| `int64_t kimg_clear_subject_mask(void* ctx)` | Detaches any external matte so `bg_*` recipes revert to automatic masking |
| `int64_t kimg_apply_recipe_json(void* ctx, const char* recipe_json)` | Applies JSON recipe in place; returns `0`, `-1`, or `-2` |
| `int64_t kimg_apply_lut3d(void* ctx, const uint8_t* lut_f32_bytes, size_t byte_len)` | Applies `33^3` R-fastest `f32` LUT (`>= 431,244` bytes); returns `0`, `-1`, or `-2` |
| `int64_t kimg_apply_look(void* ctx, int64_t strength_pct, const char* look_name)` | Applies named look preset scaled by `strength_pct` (`0..100`) |
| `int64_t kimg_save_png(void* ctx, const char* path)` | Writes RGBA PNG (`0` or `-1`) |
| `int64_t kimg_save_jpg(void* ctx, int64_t quality, const char* path)` | Writes baseline JPEG (`0` or `-1`, quality clamped `1..100`) |

## Related Documentation

- See every grading parameter and preset value in [Color Grading Parameters Reference](../reference/color-grading-parameters.md).
- See every EXIF and analysis dictionary key in [EXIF and Analysis Fields Reference](../reference/exif-and-analysis-fields.md).
