# KiranaIMG Architecture & Color Science

KiranaIMG consolidates four traditionally separate native libraries (RAW/EXIF parsing, image decoding, computer-vision feature extraction, and 16-bit photographic color grading) into one 528 KB Zig shared library.

## 1. Universal Single-Pass RAW & EXIF Parser (`src/raw_parser.zig`)

Professional wedding and event shoots mix Canon (`CR3`/`CR2`), Nikon (`NEF`), Sony (`ARW`), Fujifilm (`RAF`), Olympus (`ORF`), Panasonic (`RW2`), and Adobe (`DNG`) files alongside JPEGs and PNGs.

- **Zero 4 MB Cap**: Parses ISO-BMFF (`ftyp`/`moov`/`uuid`/`mdat` for CR3), TIFF/IFD/SubIFD chains, Fujifilm RAF headers, and JPEG APP1 EXIF blocks, falling back to full-file JPEG SOI/EOI extraction whenever embedded previews sit deeper than 4 MB.
- **Sub-Second Capture Precision**: Extracts `DateTimeOriginal` + `SubSecTimeOriginal`, camera `Make`/`Model`, `ISO`, `FNumber`, `ExposureTime`, `FocalLength`, and EXIF `Orientation (1..8)`.
- **Sub-Millisecond Preview Extraction**: Instead of spending 400–900 ms demosaicing a 50 MP RAW sensor during browsing, KiranaIMG extracts the camera's full-resolution embedded JPEG preview in `<0.2 ms`.

## 2. Shrink-on-Load Codec & ONNX Tensor Export (`src/codec.zig`)

- Area-averaged downsampling during decode keeps peak RAM tiny when generating 320px grid thumbnails or 640px loupe previews.
- Automatic EXIF orientation normalization (rotations & flips `1..8`).
- **Zero-Copy Letterbox Tensor (`to_tensor_f32`)**: Produces aspect-ratio-preserving, ImageNet-normalized `f32` NCHW tensors directly inside `kirana.buffers` for immediate consumption by `KiranaONNX`.

## 3. Computer-Vision Quality & Scene Analysis (`src/analysis.zig`)

- **64-bit Perceptual Hashing**: DCT-based `pHash` and gradient `dHash` returned as 16-character hex strings (100% safe across 48-bit VM ints and 64-bit AOT).
- **Eye-ROI Tenengrad Sharpness**: Evaluates Sobel gradient energy inside any caller-supplied bounding box (e.g. a detected face/eye ROI), normalized for scene contrast and ISO noise so dark portraits and bright outdoor shots score consistently.
- **4×256 RGB+Luma Histogram**: Single-pass `u32[1024]` layout (`R[0..255]`, `G[256..511]`, `B[512..767]`, `Luma[768..1023]`).
- **Automated Scene Analyzer**: Computes mean luminance, shadow/highlight clipping percentages, backlit score, noise floor, gray-world white-balance gains, and suggested non-destructive EV/shadow/highlight recovery.

## 4. 16-Bit Linear-Light Studio Color Engine (`src/color_studio.zig`)

All edits are non-destructive and computed in **linear light** (sRGB → linear → grade → sRGB) to avoid muddy highlights and hue shifts:

1. **Exposure & White Balance**: Physically accurate `2^EV` gain + temperature/tint chromatic adaptation.
2. **Halo-Free Shadow/Highlight Recovery**: Smooth tonal roll-off masks that lift deep shadows and protect clipped sky/dress highlights.
3. **S-Curve Contrast & Skin-Safe Vibrance**: Boosts muted tones while protecting orange/peach skin hues from oversaturation.
4. **33×33×33 Tetrahedral 3D-LUT Interpolation**: Industry-standard tetrahedral simplex interpolation (zero trilinear banding artifacts) plus 6 built-in studio looks (`natural`, `editorial`, `warm_film`, `clean_bw`, `golden_hour`, `vivid`).
5. **Frequency-Separation Skin Polish**: Separates low-frequency tonal smoothness from high-frequency micro-texture so skin looks natural without plastic blur.
