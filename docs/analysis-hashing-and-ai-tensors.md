# Analysis, Perceptual Hashing, Histograms & Zero-Copy AI Tensors

Beyond RAW decoding and studio color grading, **KiranaIMG** provides every computer-vision primitive a **KiranaLang** photo manager, content-moderation pipeline, or desktop creative tool needs — without pulling in OpenCV, NumPy, or Pillow:

- **Box-Averaged 64-Bit Perceptual Hashing**: `phash_hex()` (comptime DCT) and `dhash_hex()` (gradient) for aliasing-resistant burst deduplication, plus raw `kimg_phash64()` / `kimg_dhash64()` in the C ABI.
- **65,535 px Eye-ROI Tenengrad Focus Scoring**: `sharpness(x, y, w, h)` resistant to dark-portrait ISO grain, working cleanly on both thumbnails and full 50 MP masters.
- **Automated Scene Metering**: `analyze_scene(iso_hint)` returning luminance, clipping, backlit score, noise floor, WB gains, and auto-grade suggestions.
- **1024-Bin RGBA+Luma Histograms**: `histogram_rgba()` for live waveform UI and color-signature clustering.
- **Zero-Copy Bilinear ONNX Vision Tensors**: `to_tensor_f32(target_size)` producing CLIP/ImageNet-normalized NCHW `f32` buffers.
- **Zero-Copy UI Frame Exchange**: `copy_rgba()` and `set_rgba()` directly bridging `KiranaUI` viewports and `KiranaDB` caches.

---

## 1. Perceptual Hashing: `phash_hex()` vs `dhash_hex()`

Both hashing methods return a **16-character lowercase hexadecimal string** representing an unsigned 64-bit fingerprint. Returning hex strings guarantees 100% bit-exact portability between KiranaLang's 48-bit tagged VM integers and 64-bit Native AOT binaries. (C, Python, and Rust callers can also read 64-bit integers directly via `kimg_phash64()` and `kimg_dhash64()`.)

| Property | `phash_hex()` (DCT pHash64) | `dhash_hex()` (Gradient dHash64) |
| :--- | :--- | :--- |
| **Algorithm** | Box-averaged `32×32` luma → separable 2D DCT top-left `8×8` block via `comptime` `[8][32]f32` cosine table → compares 63 AC coefficients against their median (skipping DC) | Box-averaged `9×8` luma → sets each of 64 bits where `grid[y][x] > grid[y][x + 1]` |
| **Speed** | **< 0.08 ms** (zero runtime `cosf` calls) | **< 0.04 ms** |
| **Resilience** | High invariance to JPEG recompression, minor exposure/color grading, and aspect-preserving resizing | Very fast exact & near-exact burst matching without single-pixel aliasing |
| **Best Use** | Deduplicating edited vs unedited shots, cross-format RAW+JPEG matching, burst clustering | Ultra-fast first-pass burst screening across 50,000+ frames |

### Burst Duplicate Detection with `KiranaVec`

Pair `ctx.phash_hex()` with **[KiranaVec](https://rvanveshana.github.io/kiranavec/)** (`hamming_hex` and `create_phash_index`):

| Hamming Distance (`0..64`) | Interpretation |
| :---: | :--- |
| `0` | Visually identical (e.g., RAW preview vs exported JPEG) |
| `1 – 8` | Near-duplicate burst frames (same framing, subtle blink/smile change) |
| `9 – 14` | Related scene / slight camera pan or zoom |
| `> 16` | Distinct photographs |

```kirana
from kiranaimg import create_image_context
from kiranavec import hamming_hex, create_phash_index

idx = create_phash_index()
ctx = create_image_context()

shots = ["burst_001.CR3", "burst_002.CR3", "burst_003.CR3", "temple_wide.CR3"]
hashes = {}

try:
    for path in shots:
        ctx.decode(path, 256)
        ph = ctx.phash_hex()
        dh = ctx.dhash_hex()
        hashes[path] = ph
        idx.add(path, ph)
        print(path, "| pHash:", ph, "| dHash:", dh)
finally:
    ctx.close()

dist = hamming_hex(hashes["burst_001.CR3"], hashes["burst_002.CR3"])
print("Burst 1 vs 2 Hamming distance:", dist)
```

---

## 2. Full-Frame & Eye-ROI Sharpness (`sharpness`)

Naive Laplacian variance sharpness metrics fail in real photography for two reasons: high-ISO shadow grain creates fake high-frequency edges, and shallow-depth-of-field portraits (`f/1.4`) have sharp eyes surrounded by 85% soft bokeh background.

KiranaIMG's `ctx.sharpness(x, y, w, h)` computes **contrast-normalized Tenengrad (Sobel gradient energy)** inside any target Region of Interest (`src/analysis.zig`):
1. Evaluates `3×3` Sobel horizontal ($G_x$) and vertical ($G_y$) luminance gradients.
2. Applies a **noise-floor gate** ($G_x^2 + G_y^2 > 400.0$) that suppresses sensor ISO grain from inflating blur scores.
3. Divides mean gradient magnitude by local ROI luminance contrast ($\max(\sigma_{\text{luma}}, 18.0)$) and normalizes cleanly into `[0.0, 1.0]`.

### ROI Coordinate Range (`0..65535 px`)

- Pass `ctx.sharpness()` (all zeros) to evaluate the **full frame**.
- Pass `ctx.sharpness(x, y, w, h)` to evaluate any **face, eye, or subject bounding box** up to `65535 × 65535` pixels — even on full-resolution 50 MP frames (`8192 × 5464`).
- In KiranaLang, coordinates are dispatched via `kimg_set_roi` + `kimg_sharpness_roi(ctx, -1)` so coordinates up to `65535` never overflow 48-bit VM integers.
- In C / Python / Rust, `kimg_sharpness_roi(ctx, packed)` accepts full 16-bit packing `(x << 48) | (y << 32) | (w << 16) | h` directly in a single call (or `0` for full frame).

```kirana
ctx = create_image_context()
try:
    ctx.decode("bride_portrait.NEF", 0)
    w = ctx.width()
    h = ctx.height()

    full_sharp = ctx.sharpness()
    # Center-subject 2/3 box (fast portrait heuristic without face detector)
    center_sharp = ctx.sharpness(w // 6, h // 6, (w * 2) // 3, (h * 2) // 3)
    # Full-resolution eye ROI (works cleanly above 2048px, up to 65535px!)
    eye_sharp = ctx.sharpness(2480, 1190, 420, 195)

    print("Full:", full_sharp, "| Center:", center_sharp, "| Eye ROI:", eye_sharp)
    if eye_sharp >= 0.65:
        print("Keeper: tack-sharp eye focus!")
    elif eye_sharp < 0.30:
        print("Reject: missed focus / motion blur")
finally:
    ctx.close()
```

---

## 3. Automated Scene Analysis & Auto-Grading (`analyze_scene`)

`ctx.analyze_scene(iso_hint = 0)` samples a `~128×128` grid across the active image to inspect tonal exposure, highlight/shadow clipping, center-vs-border backlighting, sensor noise floor, and gray-world white balance.

### Returned Dictionary Schema (10 Fields)

| Key | Range / Units | Computation & Meaning |
| :--- | :---: | :--- |
| `"mean_luma"` | `0.0 – 1.0` | Average perceptual luminance (`0.299R + 0.587G + 0.114B`); ideal neutral target is `0.47` |
| `"shadow_clip_pct"` | `0.0 – 100.0` | Percentage of sampled pixels crushed below `luma < 0.04` |
| `"highlight_clip_pct"` | `0.0 – 100.0` | Percentage of sampled pixels blown above `luma > 0.96` |
| `"backlit_score"` | `0.0 – 1.0` | `max(0, border_mean_luma - center_mean_luma)`; `> 0.14` signals a backlit subject |
| `"noise_floor"` | `0.0 – 1.0` | Combines flat-region pixel variance with `iso_hint` (`>= 1600` adds up to `0.60`) |
| `"wb_r_gain"` | `0.80 – 1.25` | 40%-damped gray-world Red channel white-balance correction factor |
| `"wb_b_gain"` | `0.80 – 1.25` | 40%-damped gray-world Blue channel white-balance correction factor |
| `"suggested_ev"` | `-0.85 – +0.95` | Recommended exposure stop delta targeting `0.47` mean luma |
| `"suggested_shadows"` | `0.0 – 0.65` | Recommended shadow lift (triggers strongly on backlit scenes or `> 12%` shadow clip) |
| `"suggested_highlights"` | `-0.35` or `0.0` | Recommended highlight recovery (`-0.35` when `highlight_clip_pct > 5%`) |

### One-Click Auto-Grading Recipe Generation

```kirana
from kiranaimg import create_image_context

def auto_grade_photo(in_path: str, out_path: str) -> dict:
    ctx = create_image_context()
    try:
        meta = ctx.probe_exif(in_path)
        iso = meta["iso"] if meta.contains("iso") else 0

        # Fast analysis pass at 480px
        ctx.decode(in_path, 480)
        scene = ctx.analyze_scene(iso)

        # Convert damped WB gains into a gentle linear temp offset
        temp_shift = (scene["wb_r_gain"] - scene["wb_b_gain"]) * 0.45
        recipe = {
            "exposure": scene["suggested_ev"],
            "shadows": scene["suggested_shadows"],
            "highlights": scene["suggested_highlights"],
            "temp": temp_shift,
            "contrast": 0.12,
            "clarity": 0.12,
            "vibrance": 0.16,
            "skin_polish": 0.15 if scene["noise_floor"] < 0.45 else 0.0
        }

        # Replay exact recipe at full resolution for export
        ctx.decode(in_path, 0)
        ctx.apply_recipe(recipe)
        ctx.save_jpg(out_path, 94)
        return recipe
    finally:
        ctx.close()
```

---

## 4. 1024-Bin RGBA+Luma Histogram (`histogram_rgba`)

`ctx.histogram_rgba()` returns a contiguous `i32` `kirana.buffers` buffer of length `1024` (`4,096` bytes) containing four 256-bin histograms:

| Slice Range | Channel | Calculation |
| :--- | :---: | :--- |
| `0 .. 255` | **Red** | Raw 8-bit `R` channel distribution |
| `256 .. 511` | **Green** | Raw 8-bit `G` channel distribution |
| `512 .. 767` | **Blue** | Raw 8-bit `B` channel distribution |
| `768 .. 1023` | **Luminance** | Fast integer Rec. 601 luma `(77*R + 150*G + 29*B) >> 8` |

For very large images, KiranaIMG automatically strides across ~160,000 evenly distributed pixels so histogram computation finishes in **< 0.3 ms** regardless of megapixel count.

```kirana
from kirana.buffers import alloc, get as buf_get, set as buf_set
from kiranaimg import create_image_context

# Build a compact 16-dim color signature vector from the 1024-bin histogram
def histogram_color_signature(hist_i32):
    vec = alloc("f32", 16)
    i = 0
    while i < 16:
        acc = 0.0
        base = i * 64
        j = 0
        while j < 64:
            acc = acc + float(buf_get(hist_i32, base + j))
            j = j + 1
        buf_set(vec, i, acc)
        i = i + 1
    return vec

ctx = create_image_context()
try:
    ctx.decode("hampi_original.jpg", 480)
    hist = ctx.histogram_rgba()
    luma_shadows = buf_get(hist, 768) + buf_get(hist, 769) + buf_get(hist, 770)
    sig = histogram_color_signature(hist)
    print("Deep shadow pixel count:", luma_shadows)
finally:
    ctx.close()
```

---

## 5. Zero-Copy Bilinear ONNX Letterbox Tensors (`to_tensor_f32`)

`ctx.to_tensor_f32(target_size = 224)` converts the active RGBA surface directly into a contiguous `f32` `kirana.buffers` tensor ready for **[KiranaONNX](https://rvanveshana.github.io/kiranaonnx/)** without Python/NumPy copies:

- **Layout**: Planar **NCHW** (`[1, 3, target_size, target_size]`):
  - Plane 0 (`0 .. S² - 1`): Red channel
  - Plane 1 (`S² .. 2S² - 1`): Green channel
  - Plane 2 (`2S² .. 3S² - 1`): Blue channel
- **Bilinear Aspect-Preserving Letterboxing**: Scales the longest edge to `target_size` using pixel-center-aligned **bilinear interpolation** (eliminating nearest-neighbor jagged edges that degrade vision embeddings), centers the image, and pads unused borders with normalized **mid-gray (`0.5`)**.
- **CLIP / Vision Normalization**: Applies standard OpenAI CLIP channel statistics:
  - `mean = [0.48145466, 0.4578275, 0.40821073]`
  - `std  = [0.26862954, 0.26130258, 0.27577711]`
  - `out = (pixel / 255.0 - mean[c]) / std[c]`

```kirana
from kiranaimg import create_image_context
from kiranaonnx import create_runtime

img = create_image_context()
try:
    img.decode("hampi_original.jpg", 640)
    tensor = img.to_tensor_f32(224)   # Contiguous f32[3 * 224 * 224] (602,112 bytes)
finally:
    img.close()

rt = create_runtime()
if rt.available():
    sess = rt.load_session("models/mobileclip_s2_image.onnx")
    sess.bind_f32("image", [1, 3, 224, 224], tensor)
    embedding = sess.run_f32("image_embeddings", 512)
    print("Embedding floats:", sess.last_output_len())
    sess.close()
rt.close()
```

---

## 6. Direct RGBA Transfer into `KiranaUI` (`copy_rgba` & `set_rgba`)

Desktop apps built with **[KiranaUI](https://rvanveshana.github.io/kiranaui/)** avoid encoding/decoding temporary PNG or JPEG files during live slider grading by transferring raw RGBA8 buffers directly to GPU textures:

```kirana
from kiranaimg import create_image_context

def update_studio_viewport(viewport, photo_path: str, recipe: dict):
    ctx = create_image_context()
    try:
        ctx.decode(photo_path, 1280)
        ctx.apply_recipe(recipe)
        rgba = ctx.copy_rgba()                  # u8 buffer of width * height * 4 bytes
        viewport.upload_rgba(ctx.width(), ctx.height(), rgba)
    finally:
        ctx.close()
```

You can also push procedurally generated or cached RGBA buffers *into* `KiranaIMG` using `ctx.set_rgba(width, height, rgba_buf)` — for instance, loading a cached `480 px` RGBA thumbnail from **[KiranaDB](https://rvanveshana.github.io/kiranadb/)** `BlobCache`, applying a live studio look in memory, and uploading the result straight back into `KiranaUI` in under `2 ms`.
