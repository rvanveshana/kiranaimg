# EXIF and Analysis Fields Reference

Complete field-by-field specification for `probe_exif()`, `analyze_scene()`, `sharpness()`, `phash_hex()` / `dhash_hex()`, `histogram_rgba()`, and `to_tensor_f32()`.

All schemas and constants below match `src/raw_parser.zig`, `src/analysis.zig`, `src/codec.zig`, and `src/c_api.zig`.

## `probe_exif(path)` Dictionary Fields (14 Keys)

On success, `probe_exif()` returns a KiranaLang `dict` decoded from UTF-8 JSON with all 14 keys present. On read failure (missing file, unreadable permissions, 0-byte file, or file `> 512 MB`), it returns `{}`. Legacy Latin-1 bytes in EXIF strings are automatically transcoded to valid UTF-8.

| Key | Kirana Type | Source Tag / Header | Formatting & Default When Absent |
| :--- | :---: | :--- | :--- |
| `"format"` | `str` | Magic bytes / `ftyp` / TIFF magic | One of `"jpeg"`, `"png"`, `"raf"`, `"cr3"`, `"isobmff"`, `"rw2"`, `"orf"`, `"tiff_raw"`, `"unknown"` |
| `"make"` | `str` | TIFF `0x010F` (`Make`) | Trimmed ASCII/UTF-8, max 64 bytes (`""`) |
| `"model"` | `str` | TIFF `0x0110` (`Model`) | Trimmed ASCII/UTF-8, max 64 bytes (`""`) |
| `"datetime"` | `str` | TIFF `0x9003` (`DateTimeOriginal`) or `0x0132` (`DateTime`) | Typically `"YYYY:MM:DD HH:MM:SS"`, max 32 bytes (`""`) |
| `"subsec"` | `str` | TIFF `0x9291` (`SubSecTimeOriginal`) | Sub-second digits, max 16 bytes (`""`) |
| `"orientation"` | `int` | TIFF `0x0112` (`Orientation`) | Integer `1..8` (default `1`) |
| `"iso"` | `int` | ExifIFD `0x8827` (`ISOSpeedRatings`) | Unsigned 32-bit ISO sensitivity (`0`) |
| `"fnumber"` | `float` | ExifIFD `0x829D` (`FNumber`) | Rational formatted to 2 decimal places (`0.0`) |
| `"exposure_s"` | `float` | ExifIFD `0x829A` (`ExposureTime`) | Rational in seconds formatted to 6 decimal places (`0.0`) |
| `"focal_mm"` | `float` | ExifIFD `0x920A` (`FocalLength`) | Rational in millimeters formatted to 1 decimal place (`0.0`) |
| `"width"` | `int` | TIFF `0x0100`, JPEG `SOF0`/`SOF2`, or PNG `IHDR` | Reported pixel width (`0`) |
| `"height"` | `int` | TIFF `0x0101`, JPEG `SOF0`/`SOF2`, or PNG `IHDR` | Reported pixel height (`0`) |
| `"preview_offset"` | `int` | `PRVW`, `0x0201`, `0x0111`, `0x002E`, RAF `84..88`, or fallback scan | Byte offset of embedded JPEG preview (`0` for standard JPEG or none) |
| `"preview_len"` | `int` | `PRVW`, `0x0202`, `0x0117`, `0x002E`, RAF `88..92`, or fallback scan | Byte length of embedded JPEG preview (full file size for JPEG; `0` if none) |

### EXIF Orientation Codes (`orientation` `1..8`)

`decode()` applies these transforms automatically after shrink-on-load resizing:

| Code | Transform | Swaps `width` & `height`? |
| :---: | :--- | :---: |
| `1` | Normal (0°) | No |
| `2` | Horizontal mirror | No |
| `3` | Rotate 180° | No |
| `4` | Vertical mirror | No |
| `5` | Transpose (mirror + rotate 90° CCW) | Yes |
| `6` | Rotate 90° CW | Yes |
| `7` | Transverse (mirror + rotate 90° CW) | Yes |
| `8` | Rotate 270° CW (90° CCW) | Yes |

## `analyze_scene(iso_hint)` Dictionary Fields (10 Keys)

Samples an approximately `128 × 128` grid (`step = max(1, dim / 128)`) across the active surface. When the surface is empty, returns `mean_luma = 0.5`, `wb_r_gain = 1.0`, `wb_b_gain = 1.0`, and `0.0` for all other fields.

| Key | Range | Precision | Exact Definition in `src/analysis.zig` |
| :--- | :---: | :---: | :--- |
| `"mean_luma"` | `[0.0, 1.0]` | 4 decimals | Average Rec. 601 luminance (`0.299R + 0.587G + 0.114B`) |
| `"shadow_clip_pct"` | `[0.0, 100.0]` | 2 decimals | Percentage of sampled pixels with `luma < 0.04` |
| `"highlight_clip_pct"` | `[0.0, 100.0]` | 2 decimals | Percentage of sampled pixels with `luma > 0.96` |
| `"backlit_score"` | `[0.0, 1.0]` | 4 decimals | `max(0, border_mean_luma - center_mean_luma)` where center is the middle 50% (`[w/4..3w/4] × [h/4..3h/4]`) |
| `"noise_floor"` | `[0.0, 1.0]` | 4 decimals | `min(1.0, mean_flat_adj_diff * 25.0 + iso_term)` where flat pairs have `|l1 - l2| < 0.06` and `iso_term = min(0.6, iso_hint / 12800.0)` when `iso_hint >= 1600` else `0.0` |
| `"wb_r_gain"` | `[0.80, 1.25]` | 4 decimals | Clamped 40%-damped gray-world Red gain: `1 + 0.40 * (gray / max(avg_r, 0.05) - 1)` |
| `"wb_b_gain"` | `[0.80, 1.25]` | 4 decimals | Clamped 40%-damped gray-world Blue gain: `1 + 0.40 * (gray / max(avg_b, 0.05) - 1)` |
| `"suggested_ev"` | `[-0.85, +0.95]` | 4 decimals | `clamp((0.47 - mean_luma) * 1.4, -0.85, 0.95)` |
| `"suggested_shadows"` | `[0.0, 0.65]` | 4 decimals | `min(0.65, backlit_score * 1.8)` if `backlit_score > 0.14`, else `0.28` if `shadow_clip_pct > 12%`, else `0.0` |
| `"suggested_highlights"` | `-0.35` or `0.0` | 4 decimals | `-0.35` when `highlight_clip_pct > 5%`, else `0.0` |

## Perceptual Hash Format (`phash_hex`, `dhash_hex`)

| Method | Native C Equivalent | Grid & Algorithm | Output Format | Empty / `< 2×2` Surface |
| :--- | :--- | :--- | :--- | :---: |
| `phash_hex()` | `kimg_phash_hex` / `kimg_phash64` | Box-averaged `32×32` luma → separable 2D DCT-II (`8×8` low-freq block, comptime cosine table) → bit `i` (`1..63`) set if `coeffs[i] > median(AC[1..63])`; bit `0` always `0` | 16-char lowercase hex (`u64` zero-padded) | `"0000000000000000"` (`0`) |
| `dhash_hex()` | `kimg_dhash_hex` / `kimg_dhash64` | Box-averaged `9×8` luma → bit `(y*8 + x)` set if `grid[y][x] > grid[y][x + 1]` | 16-char lowercase hex (`u64` zero-padded) | `"0000000000000000"` (`0`) |

## Focus Sharpness Metric (`sharpness`)

| Property | Exact Specification |
| :--- | :--- |
| Algorithm | Contrast-normalized Tenengrad (`3×3` Sobel $G_x$, $G_y$ on Rec. 601 luma) |
| Noise-floor gate | Only pixels with $G_x^2 + G_y^2 > 400.0$ contribute to `grad_sum` |
| Contrast normalization | `raw = (grad_sum / count) / max(stddev_luma, 18.0)` |
| Final range | `min(1.0, raw / 6.5)` in `[0.0, 1.0]` (`0.0` if surface `< 4×4`) |
| ROI coordinate bounds | `x, y, w, h` in `0..65535` (clamped); `w <= 0` or `h <= 0` evaluates full frame |
| C-ABI packing | `kimg_sharpness_roi(ctx, 0)` = full frame; `-1` = ROI from `kimg_set_roi((x<<16)\|y, (w<<16)\|h)`; else `(x<<48)\|(y<<32)\|(w<<16)\|h` |

## Histogram Buffer Layout (`histogram_rgba`)

Returns a contiguous `i32` buffer of `1024` elements (`4,096` bytes; `u32` bins in native `kimg_histogram_u32`):

| Index Range | Channel | Formula |
| :--- | :--- | :--- |
| `0 .. 255` | Red | `pixels[p*4 + 0]` |
| `256 .. 511` | Green | `pixels[p*4 + 1]` |
| `512 .. 767` | Blue | `pixels[p*4 + 2]` |
| `768 .. 1023` | Luminance | `(77 * R + 150 * G + 29 * B) >> 8` |

Sampling stride is `step = max(1, (width * height) / 160000)` to keep computation under `0.3 ms` on high-megapixel frames.

## AI Vision Tensor Layout (`to_tensor_f32`)

| Property | Exact Specification |
| :--- | :--- |
| Buffer element type | Contiguous little-endian `f32` (`alloc("f32", 3 * target_size * target_size)`) |
| Byte length | `12 * target_size * target_size` (for `target_size = 224`: `150,528` floats = `602,112` bytes) |
| Tensor shape | Planar NCHW `[1, 3, target_size, target_size]` (Plane 0 = R, Plane 1 = G, Plane 2 = B) |
| Resampling | Aspect-preserving pixel-center-aligned bilinear interpolation (`((d + 0.5) * src / dst) - 0.5`) |
| Letterbox padding | Centered; unused borders filled with normalized mid-gray `(0.5 - mean[c]) / std[c]` |
| Channel means (CLIP) | `R = 0.48145466`, `G = 0.4578275`, `B = 0.40821073` |
| Channel stds (CLIP) | `R = 0.26862954`, `G = 0.26130258`, `B = 0.27577711` |
| Alignment safety | Unaligned output slices supported via `[*]align(1) f32` |

## Related Documentation

- See practical hashing, focus, and ONNX workflows in [How to Compute Perceptual Hashes, Sharpness, and AI Tensors](../how-to/compute-phash-sharpness-and-tensors.md).
- Inspect the container parsers behind `probe_exif()` in [RAW Container Formats](../topics/raw-container-formats.md).
