# KiranaIMG Architecture & Color Science

**KiranaIMG** consolidates four traditionally separate native libraries—RAW/EXIF parsing, shrink-on-load image decoding, computer-vision analysis, and 16-bit linear photographic color grading—into a single ~528 KB shared library built for **KiranaLang** (and reusable via standard C ABI from Python, C, and Rust).

```mermaid
flowchart LR
    File["RAW / JPEG / PNG / BMP"] --> Parser["1. Single-Pass RAW & EXIF Parser<br/>(src/raw_parser.zig)"]
    Parser --> Meta["14-Field EXIF JSON<br/>make, model, iso, fnumber, subsec..."]
    Parser --> Codec["2. Shrink-on-Load Codec + Auto-Orientation<br/>(src/codec.zig)"]
    Codec --> Vision["3. Vision & Scene Analysis<br/>(src/analysis.zig)"]
    Codec --> Tensor["Zero-Copy NCHW f32 Tensor<br/>-> KiranaONNX"]
    Codec --> Studio["4. 16-Bit Linear Color Studio<br/>(src/color_studio.zig)"]
    Studio --> Out["copy_rgba() -> KiranaUI / BlobCache<br/>or save_jpg() / save_png()"]
```

---

## 1. Universal Single-Pass RAW & EXIF Parser (`src/raw_parser.zig`)

Real-world photography shoots mix Canon (`CR3`/`CR2`), Nikon (`NEF`), Sony (`ARW`), Fujifilm (`RAF`), Olympus (`ORF`), Panasonic (`RW2`), and Adobe (`DNG`) files alongside JPEGs, PNGs, and BMPs.

- **Zero 4 MB Cap**: Walks ISO-BMFF boxes (`ftyp`/`moov`/`uuid`/`CMT1`/`CMT2`/`PRVW` for CR3), TIFF/IFD/SubIFD chains (`42`, RW2 `0x0055`, ORF `0x4F52`/`0x5352`), Fujifilm RAF offset headers, and JPEG APP1 EXIF blocks, falling back to a full-file JPEG SOI/EOI scan (skipping `< 16 KB` thumbnails) whenever embedded previews sit deeper than 4 MB.
- **Sub-Second Capture Precision**: Extracts `DateTimeOriginal` + `SubSecTimeOriginal`, camera `Make`/`Model`, `ISO`, `FNumber`, `ExposureTime`, `FocalLength`, dimensions, preview offsets, and EXIF `Orientation (1..8)`.
- **Sub-Millisecond Preview Extraction**: Instead of spending 400–900 ms demosaicing a 50 MP RAW sensor during culling, KiranaIMG extracts the camera's full-resolution embedded JPEG preview in `< 0.2 ms`.

See [RAW & EXIF Engine](raw-and-exif-engine.md) for the complete 14-field schema and multi-thousand-file scanning guide.

---

## 2. Shrink-on-Load Codec & ONNX Tensor Export (`src/codec.zig`)

- **SIMD Area-Averaged Downsampling**: Resizes directly to `max_dim` using `@Vector(4, u32)` area averaging before applying orientation, cutting peak surface RAM by up to `500×` for gallery thumbnails.
- **Automatic EXIF Orientation**: Normalizes all 8 rotation and flip transforms (`1..8`) automatically during `decode()`.
- **Zero-Copy Letterbox Tensor (`to_tensor_f32`)**: Writes aspect-preserving, mid-gray-padded, CLIP-normalized `NCHW f32` tensors straight into `kirana.buffers` for immediate execution in **KiranaONNX**.

---

## 3. Computer-Vision Quality & Scene Analysis (`src/analysis.zig`)

- **64-Bit Perceptual Hashing**: Separable 2D-DCT `phash_hex()` (`32×32 -> 8×8`) and horizontal gradient `dhash_hex()` (`9×8`, `< 0.05 ms`), returned as 16-character hex strings (100% portable across KiranaLang's 48-bit VM ints and 64-bit AOT).
- **Eye-ROI Tenengrad Sharpness**: Evaluates Sobel gradient energy inside the full frame or any caller-supplied bounding box `(x, y, w, h)` with a noise-floor threshold (`mag² > 400`) normalized by local contrast into `[0.0, 1.0]`.
- **4×256 RGB+Luma Histogram**: Single-pass `i32[1024]` (`4,096` bytes) layout (`R[0..255]`, `G[256..511]`, `B[512..767]`, `Luma[768..1023]`).
- **Automated Scene Analyzer**: Computes `mean_luma`, `shadow_clip_pct`, `highlight_clip_pct`, `backlit_score`, `noise_floor`, 40%-damped gray-world `wb_r_gain`/`wb_b_gain`, and non-destructive `suggested_ev`/`suggested_shadows`/`suggested_highlights`.

See [Analysis, Hashing & AI Tensors](analysis-hashing-and-ai-tensors.md) for runnable KiranaLang examples.

---

## 4. 16-Bit Linear-Light Studio Color Engine (`src/color_studio.zig`)

All edits are non-destructive and computed in **linear light** (IEC sRGB → linear → grade → sRGB) to avoid muddy highlights and hue shifts:

1. **Exposure & White Balance**: Physically accurate `2^EV` gain plus chromatic adaptation (`temp`, `tint`) scaled by master `strength`.
2. **Halo-Free Shadow/Highlight Recovery**: Quadratic luminance roll-off masks plus a soft highlight shoulder above `0.85` linear so bright skies and fabrics never clip harshly.
3. **Perceptual Contrast & Skin-Safe Vibrance**: Midpoint tonal contrast plus adaptive vibrance that damps saturation gain (`0.45×`) on warm skin hues.
4. **33×33×33 Tetrahedral 3D-LUT Interpolation**: 6-tetrahedra simplex interpolation (`apply_lut3d`, R-fastest `431,244`-byte `f32` cube) with zero trilinear banding, plus 5 named built-in studio looks (`editorial_clean`, `warm_film`, `airy_bright`, `rich_moody`, `classic_bw`) via `apply_look()`.
5. **Frequency-Separation Skin Polish**: Edge-preserving chromaticity-gated bilateral smoothing that re-injects 65% of high-frequency micro-texture so portraits look natural without plastic blur.

See the [Visual Studio Color Gallery](studio-color-gallery.md) for Hampi Vittala Temple before/after samples and full parameter tables, and [Batch Pipelines & Performance](batch-pipelines-and-performance.md) for multi-core `kirana.tasks` ingestion.
