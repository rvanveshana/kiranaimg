# KiranaIMG Architecture & Color Science

**KiranaIMG** consolidates four traditionally separate native libraries — camera RAW/EXIF parsing, shrink-on-load image decoding, computer-vision analysis, and linear-light photographic color grading — into a single ~530 KB shared library built for **KiranaLang** and reusable via a compile-time-verified C ABI (`include/kiranaimg.h`) from C, Python (`ctypes`), and Rust.

```mermaid
flowchart LR
    File["RAW / JPEG / PNG / BMP<br/>(UTF-8 Paths)"] --> Parser["1. Bounded RAW & EXIF Parser<br/>(src/raw_parser.zig)"]
    Parser --> Meta["14-Field UTF-8 EXIF JSON<br/>make, model, iso, fnumber, subsec..."]
    Parser --> Codec["2. Shrink-on-Load Codec + Auto-Orientation<br/>(src/codec.zig)"]
    Codec --> Vision["3. Vision & Scene Analysis<br/>(src/analysis.zig)"]
    Codec --> Tensor["Bilinear NCHW f32 Tensor<br/>-> KiranaONNX"]
    Codec --> Studio["4. Linear-Light Color Studio<br/>(src/color_studio.zig)"]
    Studio --> Out["copy_rgba() -> KiranaUI / BlobCache<br/>or UTF-8 save_jpg() / save_png()"]
```

---

## 1. Universal Single-Pass RAW & EXIF Parser (`src/raw_parser.zig`)

Real-world photography shoots mix Canon (`CR3`/`CR2`), Nikon (`NEF`), Sony (`ARW`), Fujifilm (`RAF`), Olympus (`ORF`), Panasonic (`RW2`), and Adobe (`DNG`) files alongside JPEGs, PNGs, and BMPs.

- **Bounded 256 KB Header Probing**: During `probe_exif()`, KiranaIMG reads only the first `256 KB` via Zig's UTF-8-aware `std.Io` file API (`CreateFileW` on Windows, POSIX `openat` on Linux/macOS). For JPEG and PNG files, probing finishes without touching the rest of the file; for Fujifilm `.RAF`, a positional `64 KB` chunk at the preview offset extracts EXIF without loading a 100 MB RAW; for TIFF/CR3 RAWs, full-file fallback triggers only if EXIF or embedded preview offsets sit beyond `256 KB`.
- **Canon CR3 UUID Verification & Overflow-Safe Box Walking**: Walks ISO-BMFF boxes (`moov`/`trak`/`mdia`/`minf`/`CMT1`/`CMT2`/`PRVW`) using checked `box_size <= end - pos` bounds and verifies Canon's 16-byte metadata/preview UUIDs before recursing into `uuid` boxes (preventing false recursion into XMP XML).
- **Marker-Aware Full-File Fallback Scanner**: When a vendor places a preview outside standard IFD tags, `fallbackScanLargestJpeg()` walks JPEG marker segments (`APPn`/`COM`/`DQT`/`DHT`/`SOFn`/`SOS`), handles consecutive `0xFF` fill bytes and `0xFF 0x00` byte stuffing, and skips over embedded EXIF thumbnails inside `APP1` so an inner thumbnail's `0xFF 0xD9` never truncates the full camera preview.
- **Sub-Second Capture Precision**: Extracts `DateTimeOriginal` + `SubSecTimeOriginal`, camera `Make`/`Model`, `ISO`, `FNumber`, `ExposureTime`, `FocalLength`, dimensions, preview offsets, and EXIF `Orientation (1..8)` into valid UTF-8 JSON.

See [RAW & EXIF Engine](raw-and-exif-engine.md) for the complete 14-field schema and folder auditing recipes.

---

## 2. Shrink-on-Load Codec & Bilinear ONNX Tensor Export (`src/codec.zig`)

- **Hardened Dimension & Overflow Validation**: Every surface allocation and decode checks `1 <= width, height <= 65536` and uses checked `std.math.mul` for `width * height * 4` byte counts.
- **SIMD Area-Averaged Downsampling**: Resizes directly to `max_dim` using `@Vector(4, u32)` area averaging before applying EXIF orientation (`1..8`), cutting peak surface RAM by up to `500×` for gallery thumbnails.
- **Bilinear Letterbox Tensor (`to_tensor_f32`)**: Writes pixel-center-aligned bilinearly resampled, aspect-preserving, mid-gray-padded, CLIP-normalized `NCHW f32` tensors straight into `kirana.buffers` using alignment-safe `[*]align(1) f32` writes for immediate execution in **KiranaONNX**.
- **Cross-Platform UTF-8 Save**: PNG and JPEG output use `STBIW_WINDOWS_UTF8` on Windows so non-ASCII paths (Kannada, Hindi, Japanese, accented European names) save and reload identically across operating systems.

---

## 3. Computer-Vision Quality & Scene Analysis (`src/analysis.zig`)

- **Box-Averaged 64-Bit Perceptual Hashing**: Both `phash_hex()` (`32×32 -> 8×8` separable 2D DCT) and `dhash_hex()` (`9×8` horizontal gradient) use box-averaged luma downsampling to eliminate single-pixel aliasing across resizes. `phash64()` uses a `comptime`-precomputed `[8][32]f32` DCT-II cosine table (eliminating 10,240 runtime `cosf` calls per image). C callers can also query raw 64-bit hashes via `kimg_phash64()` / `kimg_dhash64()`.
- **65,535 px Eye-ROI Tenengrad Sharpness**: Evaluates Sobel gradient energy inside the full frame or any caller-supplied bounding box `(x, y, w, h)` up to `65535×65535` pixels (16-bit packing `(x<<48)|(y<<32)|(w<<16)|h` in C, and `kimg_set_roi` + `kimg_sharpness_roi(..., -1)` in KiranaLang for lossless 48-bit VM integer safety) with a noise-floor threshold (`mag² > 400`) normalized by local contrast into `[0.0, 1.0]`.
- **4×256 RGB+Luma Histogram**: Single-pass `i32[1024]` (`4,096` bytes) layout (`R[0..255]`, `G[256..511]`, `B[512..767]`, `Luma[768..1023]`).
- **Automated Scene Analyzer**: Computes `mean_luma`, `shadow_clip_pct`, `highlight_clip_pct`, `backlit_score`, `noise_floor`, 40%-damped gray-world `wb_r_gain`/`wb_b_gain`, and non-destructive `suggested_ev`/`suggested_shadows`/`suggested_highlights`.

See [Analysis, Hashing & AI Tensors](analysis-hashing-and-ai-tensors.md) for runnable KiranaLang examples.

---

## 4. LUT-Accelerated Linear-Light Studio Color Engine (`src/color_studio.zig`)

All tonal edits are computed in **linear light** using `comptime`-generated IEC 61966-2-1 lookup tables (`256`-entry `sRGB -> Linear` and `4097`-entry linearly interpolated `Linear -> sRGB`, achieving `< 1e-6` precision with zero per-pixel `pow()` calls — a 10–20× speedup over naive `powf` pipelines):

1. **Exposure & White Balance**: Physically accurate `2^EV` gain plus chromatic adaptation (`temp` / `"warmth"` alias, `tint`) scaled by master `strength`.
2. **Halo-Free Shadow/Highlight Recovery**: Quadratic luminance roll-off masks plus a soft highlight shoulder above `0.85` linear so bright skies and fabrics never clip harshly.
3. **Perceptual Contrast & Skin-Safe Vibrance**: Midpoint tonal contrast plus adaptive vibrance that damps saturation gain (`0.45×`) on warm skin hues.
4. **Local Midtone Clarity (`clarity`)**: O(1)-per-pixel separable 7×7 luminance box-blur unsharp mask weighted by `4·L·(1-L)` so midtone texture gains crisp micro-contrast without crushing blacks or haloing highlights.
5. **Zero-Smear Frequency-Separation Skin Polish (`skin_polish`)**: Chromaticity-gated `3×3` edge-preserving smoothing backed by a 2-row sliding scratch buffer (guaranteeing bit-exact horizontal/vertical symmetry with zero directional smear) that re-injects 65% of high-frequency micro-texture so pores, eyelashes, and hair remain natural.
6. **33×33×33 Tetrahedral 3D-LUT Interpolation (`apply_lut3d`)**: Alignment-safe (`[*]align(1) const f32`) 6-tetrahedra simplex interpolation (`431,244`-byte R-fastest `f32` cube) with zero trilinear banding, plus 5 named built-in studio looks (`editorial_clean`, `warm_film`, `airy_bright`, `rich_moody`, `classic_bw`).

---

## 5. Compile-Time Verified C-ABI & Memory Safety (`src/c_api.zig`, `include/kiranaimg.h`)

- **1:1 Header Alignment Guard**: `tests/engine_test.zig` translates `include/kiranaimg.h` via Zig's `addTranslateC` and asserts at `comptime` that every exported function in `src/c_api.zig` matches the C header's calling convention, parameter count, parameter sizes, pointer-vs-scalar kinds, and return size — making header drift impossible.
- **Null-Pointer & Stale-State Safety**: Every C-ABI entry point accepts optional `NULL` context/string/buffer pointers cleanly without crashing, validates JSON recipes via `std.json.parseFromSlice`, and clears prior probe buffers before reading a new path so a failed probe never returns stale EXIF metadata from an earlier image.
- **Deterministic Handle Guards**: In `lib/kiranaimg.krn`, every `ImageContext` method validates `self.closed` before dispatching into native memory, preventing use-after-free bugs after `ctx.close()`.

See [Visual Studio Color Gallery](studio-color-gallery.md) for Hampi Vittala Temple visual samples and [Batch Pipelines & Performance](batch-pipelines-and-performance.md) for multi-core `kirana.tasks` ingestion.
