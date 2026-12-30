# KiranaIMG Use Cases & Advantages

## Key Advantages

1. **Orders of Magnitude Smaller Than OpenCV/ImageMagick**: At ~528 KB compiled ReleaseFast, KiranaIMG embeds cleanly inside desktop installers with zero transitive DLL hell.
2. **Built for Real-World Photography Workflows**: Handles multi-vendor RAW formats (`CR3`, `CR2`, `NEF`, `ARW`, `DNG`, `RAF`, `ORF`, `RW2`) without slow full-sensor demosaicing during culling.
3. **True 16-Bit Linear Color Science**: Eliminates 8-bit color banding and harsh shadow clipping common in naive RGB filter libraries.
4. **AI-Pipeline Ready**: Built-in letterbox `f32` NCHW tensor generation feeds directly into `KiranaONNX` without NumPy or intermediate copies.

## Ideal Use Cases

- **High-Speed Photo Culling & Studio Enhancement Apps**: Instant RAW ingestion, eye-sharpness ranking, live RGB histograms, and batch album-harmonized JPEG exports.
- **Offline Visual Search & Duplicate Detection**: Combine `phash_hex()` + `to_tensor_f32()` with `KiranaONNX` and `KiranaVec` to index tens of thousands of images locally.
- **Digital Asset Management (DAM) & E-Commerce Pipelines**: Automated exposure/white-balance correction, 3D-LUT brand looks, and fast thumbnail generation.
