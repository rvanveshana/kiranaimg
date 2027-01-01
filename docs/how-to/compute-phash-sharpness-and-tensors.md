# How to Compute Perceptual Hashes, Sharpness, and AI Tensors

Fingerprint photo bursts with pHash64/dHash64, score eye-ROI optical focus with Tenengrad gradients, inspect histograms, and export CLIP NCHW f32 tensors.

KiranaIMG bundles the vision primitives needed by photo culling apps, duplicate detectors, and offline semantic search directly inside `src/analysis.zig` and `src/codec.zig` — with zero OpenCV, Pillow, or NumPy dependencies.

## Deduplicate Photo Bursts with `phash_hex()` and `dhash_hex()`

Both `ctx.phash_hex()` and `ctx.dhash_hex()` use **box-averaged luminance downsampling** (preventing single-pixel aliasing across resizes) and return a 16-character lowercase hexadecimal string so all 64 bits remain exact on both 48-bit tagged KiranaLang VM integers and 64-bit Native AOT builds:

- **`phash_hex()`**: Downsamples to `32×32`, runs a separable 2D DCT-II into the top-left `8×8` low-frequency block via a compile-time `[8][32]f32` cosine table, and thresholds the 63 AC coefficients against their median (`< 0.08 ms`). Resilient to recompression, resizing, and mild color edits.
- **`dhash_hex()`**: Downsamples to `9×8` and compares adjacent horizontal cells (`grid[y][x] > grid[y][x + 1]`, `< 0.04 ms`). Ideal as a fast first-pass burst filter.

Pair `phash_hex()` with `KiranaVec` (`hamming_hex`, `create_phash_index`) to cluster bursts:

```kirana
# kirana: language=en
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

Typical Hamming distance thresholds for `pHash64`:

| Hamming Distance (`0..64`) | Interpretation |
| :---: | :--- |
| `0` | Visually identical (for example, RAW preview vs. re-saved JPEG) |
| `1 – 8` | Near-duplicate burst frames (same framing, subtle expression change) |
| `9 – 14` | Related angle or minor crop/zoom |
| `> 16` | Distinct photographs |

## Score Optical Focus With Full-Frame and Eye-ROI Tenengrad Sharpness

Naive Laplacian variance sharpness metrics inflate scores on high-ISO shadow grain and penalize shallow-depth-of-field portraits (`f/1.4`) where 85% of the frame is intentional bokeh.

KiranaIMG's `ctx.sharpness(x, y, w, h)` implements **contrast-normalized Tenengrad (3×3 Sobel gradient energy)** instead:

1. Computes horizontal ($G_x$) and vertical ($G_y$) 3×3 Sobel luminance gradients inside the full frame (`w <= 0` or `h <= 0`) or a caller-supplied ROI `(x, y, w, h)`.
2. Gates out squared gradient magnitudes `<= 400.0` to suppress sensor grain.
3. Normalizes mean gradient magnitude by local ROI luminance standard deviation ($\max(\sigma_{\text{luma}}, 18.0)$) and scales by $1 / 6.5$ into `[0.0, 1.0]`.

Coordinates up to `65535 × 65535` are supported on both VM and Native AOT runtimes (dispatched via `kimg_set_roi` + `kimg_sharpness_roi(ctx, -1)`):

```kirana
ctx = create_image_context()
try:
    ctx.decode("bride_portrait.NEF", 0)
    w = ctx.width()
    h = ctx.height()

    full_score = ctx.sharpness()
    center_score = ctx.sharpness(w // 6, h // 6, (w * 2) // 3, (h * 2) // 3)
    # Works cleanly beyond 2048 px on full-resolution 45+ MP previews
    eye_score = ctx.sharpness(2480, 1190, 420, 195)

    print("Full:", full_score, "| Center:", center_score, "| Eye ROI:", eye_score)
    if eye_score >= 0.65:
        print("Keeper: crisp eye focus")
    elif eye_score < 0.30:
        print("Reject: soft focus or motion blur")
finally:
    ctx.close()
```

## Detect Backlighting, Clipping, and Exposure Issues With `analyze_scene()`

Pass the EXIF ISO speed (or `0` if unavailable) into `ctx.analyze_scene(iso_hint)` to sample a `~128×128` grid and inspect lighting quality in one call:

```kirana
ctx = create_image_context()
try:
    meta = ctx.probe_exif("outdoor_portrait.CR3")
    iso = meta["iso"] if meta.contains("iso") else 0

    ctx.decode("outdoor_portrait.CR3", 480)
    scene = ctx.analyze_scene(iso)

    print("Mean luma:", scene["mean_luma"])
    print("Shadow clip %:", scene["shadow_clip_pct"], "| Highlight clip %:", scene["highlight_clip_pct"])
    print("Backlit score:", scene["backlit_score"], "| Noise floor:", scene["noise_floor"])
    print("WB gains (R/B):", scene["wb_r_gain"], scene["wb_b_gain"])
    print("Suggested EV / Shadows / Highlights:",
          scene["suggested_ev"], scene["suggested_shadows"], scene["suggested_highlights"])
finally:
    ctx.close()
```

## Build Color Signatures and Waveform UIs With `histogram_rgba()`

`ctx.histogram_rgba()` returns a contiguous `i32` buffer of `1024` bins (`4,096` bytes): `R[0..255]`, `G[256..511]`, `B[512..767]`, and fast Rec. 601 `Luma[768..1023]` (`(77*R + 150*G + 29*B) >> 8`). On large frames it strides across ~160,000 evenly spaced pixels so runtime stays under `0.3 ms`:

```kirana
from kirana.buffers import alloc, get as buf_get, set as buf_set
from kiranaimg import create_image_context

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
    ctx.decode("docs/assets/hampi_original.jpg", 480)
    hist = ctx.histogram_rgba()
    deep_shadows = buf_get(hist, 768) + buf_get(hist, 769) + buf_get(hist, 770)
    sig16 = histogram_color_signature(hist)
    print("Deep shadow pixels:", deep_shadows)
finally:
    ctx.close()
```

## Export Bilinear CLIP-Normalized `NCHW f32` Tensors for ONNX

`ctx.to_tensor_f32(target_size = 224)` converts the active surface into a contiguous `f32` `kirana.buffers` array of length `3 * target_size * target_size` (`[1, 3, target_size, target_size]`):

- **Bilinear letterboxing**: Preserves aspect ratio, centers the image inside the square frame using pixel-center-aligned bilinear resampling, and fills letterbox margins with normalized mid-gray (`0.5`).
- **CLIP channel normalization**: Applies `(pixel / 255.0 - mean[c]) / std[c]` with `mean = [0.48145466, 0.4578275, 0.40821073]` and `std = [0.26862954, 0.26130258, 0.27577711]`.
- **Direct zero-copy binding**: Pass the returned buffer directly into `KiranaONNX`:

```kirana
from kiranaimg import create_image_context
from kiranaonnx import create_runtime

img = create_image_context()
try:
    # Shrink on load first so we do not decode 50 MP solely for a 224x224 tensor
    img.decode("docs/assets/hampi_original.jpg", 640)
    tensor = img.to_tensor_f32(224)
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

## Transfer Raw RGBA Frames Directly With `copy_rgba()` and `set_rgba()`

Avoid writing temporary JPEGs/PNGs when bridging **KiranaUI** viewports or **KiranaDB** `BlobCache`:

```kirana
ctx = create_image_context()
try:
    ctx.decode("docs/assets/hampi_original.jpg", 1280)
    ctx.apply_recipe({"exposure": 0.25, "clarity": 0.15})
    rgba = ctx.copy_rgba()  # contiguous u8 buffer of width * height * 4 bytes
    # Upload straight to KiranaUI or store in BlobCache
finally:
    ctx.close()
```

When reloading a cached RGBA frame from `BlobCache` back into KiranaIMG, call `ctx.set_rgba(width, height, rgba_buf)` and verify the return value equals `width * height * 4` before running grading or analysis methods.

## Related Documentation

- See exact field definitions, ranges, and memory layouts in [EXIF and Analysis Fields Reference](../reference/exif-and-analysis-fields.md).
- Scale perceptual hashing and tensor extraction across all CPU cores in [How to Build High-Throughput Batch Pipelines](../how-to/build-high-throughput-batch-pipelines.md).
