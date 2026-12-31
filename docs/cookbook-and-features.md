# Complete Feature Guide & KiranaLang Cookbook

**KiranaIMG** gives KiranaLang desktop, CLI, and server applications a complete native imaging pipeline — from zero-copy camera RAW/EXIF parsing to perceptual deduplication, sharpness scoring, AI tensor preprocessing, and 16-bit studio export.

```mermaid
flowchart LR
    File["RAW / JPEG / PNG"] --> Exif["probe_exif()"]
    File --> Decode["decode(path, max_dim)"]
    Decode --> Hash["phash_hex() / dhash_hex()"]
    Decode --> Qual["sharpness() / analyze_scene()"]
    Decode --> Tensor["to_tensor_f32(224) -> KiranaONNX"]
    Decode --> Grade["apply_recipe() / apply_look()"]
    Grade --> Out["copy_rgba() -> KiranaUI or save_jpg/save_png"]
```

## 1. Sub-Millisecond RAW & EXIF Inspection

`probe_exif(path)` reads only file headers and TIFF/EXIF IFDs — never decoding full pixels — supporting **JPEG, PNG, CR3, CR2, NEF, ARW, DNG, RAF, ORF, and RW2**.

```kirana
from kiranaimg import create_image_context

ctx = create_image_context()
meta = ctx.probe_exif("hampi_trip.CR3")
print("Camera:", meta["camera_model"])
print("ISO:", meta["iso"], "| Aperture: f/", meta["f_number"], "| Focal:", meta["focal_mm"], "mm")
print("Captured:", meta["date_taken"])
ctx.close()
```

## 2. Perceptual Hashing & Burst Duplicate Detection

Pair `KiranaIMG` with **[KiranaVec](https://rvanveshana.github.io/kiranavec/)** to detect identical and near-duplicate bursts across thousands of photos:

```kirana
from kiranaimg import create_image_context
from kiranavec import hamming_hex

ctx = create_image_context()
ctx.decode("shot_001.jpg", 256)
h1 = ctx.phash_hex()

ctx.decode("shot_002.jpg", 256)
h2 = ctx.phash_hex()
ctx.close()

dist = hamming_hex(h1, h2)
if dist <= 8:
    print("Near-duplicate burst frames! Hamming distance =", dist)
```

## 3. Automated Scene Analysis & Eye-ROI Sharpness

Score focus sharpness on the full image or a specific face/eye bounding box (`x, y, w, h`), and compute automatic exposure/white-balance suggestions:

```kirana
ctx = create_image_context()
ctx.decode("hampi_original.jpg", 960)

full_sharp = ctx.sharpness()
eye_sharp = ctx.sharpness(320, 140, 180, 120)
scene = ctx.analyze_scene(100)

print("Sharpness (Full / ROI):", full_sharp, "/", eye_sharp)
print("Mean Luma:", scene["mean_luma"], "| Shadow Clip %:", scene["shadow_clip_pct"])
print("Suggested EV:", scene["suggested_ev"], "| WB Gains:", scene["wb_r_gain"], scene["wb_b_gain"])
ctx.close()
```

## 4. Zero-Copy ONNX AI Tensor Preparation

Convert any decoded photo straight into a letterboxed, normalized `NCHW f32` buffer ready for **[KiranaONNX](https://rvanveshana.github.io/kiranaonnx/)** vision models (CLIP, face detection, aesthetics):

```kirana
from kiranaimg import create_image_context
from kiranaonnx import create_session

img = create_image_context()
img.decode("hampi_original.jpg", 640)
tensor = img.to_tensor_f32(224)   # Contiguous f32[3 * 224 * 224]
img.close()

sess = create_session("models/clip_visual.onnx", "directml")
embedding = sess.run_f32("pixel_values", tensor, [1, 3, 224, 224])
sess.close()
```

## 5. Direct RGBA Buffer Transfer into KiranaUI

Pass `ctx.copy_rgba()` directly into a `KiranaUI` `ImageViewport` for smooth 60fps zoom & pan with zero intermediate PNG encoding:

```kirana
rgba = ctx.copy_rgba()
viewport.set_rgba(ctx.width(), ctx.height(), rgba)
```

> [!TIP]
> Always reuse a single `ImageContext` across a batch loop and call `ctx.close()` when finished to keep peak memory flat and deterministic.
