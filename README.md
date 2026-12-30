# KiranaIMG

Universal single-pass RAW/EXIF parser, SIMD shrink-on-load image codec, perceptual hashing, eye-ROI sharpness, RGB histogram, and 16-bit linear-light Studio Color/3D-LUT/Frequency-Separation engine for **KiranaLang** (with a reusable C-ABI for Python, C, and Rust).

## Features

- **Universal RAW & EXIF Parser (<0.2 ms)**: Extracts embedded previews & full sub-second EXIF across `CR3` (ISO-BMFF), `CR2`, `NEF`, `ARW`, `DNG`, `RAF` (Fujifilm), `ORF` (Olympus), `RW2` (Panasonic), `JPEG`, and `PNG` — with zero 4 MB scan cap.
- **SIMD Shrink-on-Load & Auto-Orientation**: Fast area-averaged downscaling + automatic EXIF orientation (`1..8`) + aspect-preserving `f32` NCHW letterbox tensor export for ONNX Runtime.
- **Vision Quality & Hashing**: 64-bit DCT `pHash` + `dHash`, contrast/noise-normalized Eye-ROI Tenengrad sharpness, 4×256 RGB+Luma histogram, and automated scene/backlit/WB/exposure analyzer.
- **16-bit Studio Color & Retouch Pipeline**: Linear-light Exposure, White Balance, halo-free Shadow/Highlight recovery, S-Curve Contrast, Skin-Safe Vibrance, **33×33×33 Tetrahedral 3D-LUT interpolation**, Frequency-Separation skin polish, and 6 built-in Studio Looks.

## Build & Test

```powershell
zig build -Doptimize=ReleaseFast
zig build test
```
