# Visual Studio Color Grading & Before/After Gallery

**KiranaIMG** embeds a complete **LUT-accelerated linear-light studio color engine**, **local midtone clarity**, **5 built-in look presets**, **33×33×33 tetrahedral 3D-LUT interpolation**, and **zero-smear frequency-separation portrait skin polish** directly inside **KiranaLang**. Every visual example below is rendered natively in KiranaLang on a golden-hour Karnataka reference photograph of the **Hampi Vittala Temple Stone Chariot**.

---

## 1. Visual Before/After Gallery (Hampi Vittala Temple)

### 1.1 Original Reference Decode (`960×540` Shrink-on-Load)

Decoding with `max_dim = 960` gives a crisp loupe-resolution working buffer (`~2.07 MB` RGBA8) with automatic EXIF orientation and instant perceptual metrics.

```kirana
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    ctx.decode("hampi_vittala.jpg", 960)
    print("Dimensions:", ctx.width(), "x", ctx.height())
    print("pHash64:", ctx.phash_hex())
    print("dHash64:", ctx.dhash_hex())
    print("Sharpness:", ctx.sharpness())
    ctx.save_jpg("hampi_original.jpg", 92)
finally:
    ctx.close()
```

![Original Hampi Vittala Temple Reference (960x540)](assets/hampi_original.jpg)

---

### 1.2 Linear-Light Exposure, Shadows Lift & Highlights Recovery

Lifting shadowed granite carvings in naive 8-bit sRGB washes out contrast and shifts warm sandstone toward gray. KiranaIMG converts pixels to linear light via a `comptime` IEC 61966-2-1 LUT, applies physical `2^EV` exposure gain, lifts shadows with a quadratic roll-off mask, and softly compresses highlights above `0.85` linear so sunset clouds never clip harshly.

```kirana
ctx.decode("hampi_vittala.jpg", 960)
ctx.apply_recipe({
    "exposure": 0.55,
    "shadows": 0.50,
    "highlights": -0.35,
    "contrast": 0.14,
    "clarity": 0.15
})
ctx.save_jpg("hampi_exposure_shadows.jpg", 92)
```

![After KiranaIMG Linear-Light Exposure (+0.55 EV), Shadows Lift (+0.50) & Highlights Recovery (-0.35)](assets/hampi_exposure_shadows.jpg)

---

### 1.3 Golden-Hour Temperature (`temp` / `warmth`) & Skin-Safe Perceptual Vibrance

Use `temp` (or its JSON alias `"warmth"`, `-1.0` cool blue to `+1.0` warm amber) alongside `vibrance` to enrich sandstone highlights and foliage while automatically damping chroma gain (`0.45×`) on warm skin-tone hues so portraits never turn neon orange.

```kirana
ctx.decode("hampi_vittala.jpg", 960)
ctx.apply_recipe({
    "exposure": 0.30,
    "shadows": 0.30,
    "temp": 0.25,
    "vibrance": 0.38,
    "contrast": 0.12
})
ctx.save_jpg("hampi_vibrance_golden.jpg", 92)
```

![After KiranaIMG Golden-Hour Warmth (temp +0.25) & Vibrance (+0.38)](assets/hampi_vibrance_golden.jpg)

---

### 1.4 Studio Look Preset & 33×33×33 Tetrahedral 3D-LUT Grading

Apply either a built-in look preset via `apply_look(look_name, strength_pct)` or a custom `33×33×33` neural/cinema `.cube` 3D-LUT via `apply_lut3d(lut_f32_buf)` for rich cinema color separation.

```kirana
# Built-in named studio look at 85% blend intensity
ctx.decode("hampi_vittala.jpg", 960)
ctx.apply_look("warm_film", 85)
ctx.save_jpg("hampi_cinematic_lut.jpg", 92)
```

![After KiranaIMG Studio Look & 33x33x33 Tetrahedral 3D-LUT Grading](assets/hampi_cinematic_lut.jpg)

---

### 1.5 Ultra-Fast Shrink-on-Load Gallery Thumbnail (`360px`)

When rendering contact sheets or 10,000-photo virtual grids, pass `max_dim = 360` directly to `decode()` to produce clean area-averaged thumbnails (`~26 KB` at JPEG quality `88`) with minimal memory footprint.

```kirana
ctx.decode("hampi_vittala.jpg", 360)
ctx.save_jpg("hampi_thumb_360.jpg", 88)
```

![KiranaIMG Shrink-on-Load 360px Gallery Thumbnail (26 KB)](assets/hampi_thumb_360.jpg)

---

## 2. Inside the Linear-Light Color Science Pipeline

Every `apply_recipe()` call executes a deterministic 6-stage optical pipeline (`src/color_studio.zig`) scaled by the master `strength` dial ($m \in [0, 1]$):

```mermaid
flowchart LR
    In["sRGB RGBA8"] --> Lin["1. Comptime LUT sRGB -> Linear<br/>(256-entry IEC 61966-2-1)"]
    Lin --> EV["2. Physical EV Gain & WB<br/>2^(EV·m) · (r_wb, g_wb, b_wb)"]
    EV --> Tone["3. Filmic Shadow/Highlight<br/>Quadratic Masks + Shoulder"]
    Tone --> Percept["4. Interpolated LUT Linear -> sRGB<br/>Contrast & Skin-Safe Vibrance"]
    Percept --> Clar["5. Local Midtone Clarity<br/>(O(1) 7x7 Separable Blur)"]
    Clar --> Skin["6. Zero-Smear Frequency-Separation<br/>Skin Polish (2-Row Scratch)"]
    Skin --> Out["Graded RGBA8 Surface"]
```

1. **Comptime IEC 61966-2-1 Lookup Tables**:
   - `sRGB -> Linear` uses a `comptime` 256-entry `f32` table (`0` runtime `pow()` calls).
   - `Linear -> sRGB` uses a `comptime` 4,097-entry linearly interpolated table (`< 1e-6` precision across `[0, 1]`), delivering a 10–20× speedup over per-pixel `powf()`.
2. **Photographic Exposure & White Balance**:
   - Exposure multiplies all three linear channels equally by $2^{\text{exposure} \cdot m}$.
   - Chromatic adaptation computes channel gains from `temp` (or `"warmth"`) and `tint`:
     - $R_{\text{wb}} = 1 + (0.16 \cdot \text{temp} + 0.06 \cdot \text{tint}) \cdot m$
     - $G_{\text{wb}} = 1 - (0.10 \cdot \text{tint}) \cdot m$
     - $B_{\text{wb}} = 1 + (-0.16 \cdot \text{temp} + 0.06 \cdot \text{tint}) \cdot m$
3. **Halo-Free Filmic Shadow & Highlight Recovery**:
   - Rec. 709 linear luminance $Y = 0.2126R + 0.7152G + 0.0722B$ drives smooth quadratic masks:
     - Shadow mask: $M_{\text{sh}} = \text{clamp}_{0,1}(1 - 2.2Y)$, boost $1 + 1.15 \cdot \text{shadows} \cdot m \cdot M_{\text{sh}}^2$.
     - Highlight mask: $M_{\text{hi}} = \text{clamp}_{0,1}((Y - 0.45) \cdot 1.8)$, factor $1 + 0.55 \cdot \text{highlights} \cdot m \cdot M_{\text{hi}}^2$.
   - **Soft Highlight Shoulder**: Values above `0.85` linear roll off gently via $c' = \frac{c}{1 + 0.55 \cdot \max(0, c - 0.85)}$ to protect bright skies and bridal fabrics from hard RGB clipping.
4. **Perceptual Contrast & Skin-Protected Vibrance**:
   - Converts back to perceptual sRGB before applying midpoint contrast `1.0 + contrast * 0.45 * m`.
   - Computes chroma saturation `cur_sat = max(R,G,B) - min(R,G,B)` and protects warm skin chromaticities (`R > G > B` and `R - B > 0.08`) by scaling vibrance response to `45%` on skin pixels while leaving landscapes, skies, and textiles vivid.
5. **Local Midtone Clarity (`|clarity * m| > 0.005`)**:
   - Runs an O(1)-per-pixel separable `7×7` (radius 3) running-sum box blur on perceptual luminance, then adds `(orig_luma - blur_luma) * clarity * m * 0.85 * 4 * L * (1 - L)`. The parabolic midtone weight `4·L·(1-L)` enhances stone, fabric, and foliage micro-contrast without crushing shadows or blowing out specular highlights. Negative clarity produces a gentle dreamy glow.
6. **Zero-Smear Frequency-Separation Skin Polish (`skin_polish * m > 0.02`)**:
   - Applies a `3×3` edge-preserving chromaticity-gated bilateral pass strictly on skin pixels (`R > 85, G > 40, B > 20, R > G > B, R - G > 12`, neighbor L1 diff `< 38`) using a **2-row sliding scratch buffer** so every pixel reads strictly unmodified neighbors (zero directional smear).
   - Re-injects **65% of the extracted high-frequency residual** (`(pixel - low_freq) * 0.65`) so uneven tonal blotchiness smooths out while natural skin pores, eyelashes, hair, and eyes remain razor sharp.

---

## 3. Complete `apply_recipe()` Parameter Reference

`ctx.apply_recipe(recipe_dict)` parses every key below via `std.json.parseFromSlice` (unknown keys are ignored; malformed JSON returns `-2` and sets `last_error()`):

| Recipe Key | Valid Range | Default | Mathematical Role |
| :--- | :---: | :---: | :--- |
| `"exposure"` | `-2.0` to `+2.0` | `0.0` | Exposure compensation in photographic EV stops (`2^EV` in linear light; clamped safely to `[-4, +4]`) |
| `"contrast"` | `-1.0` to `+1.0` | `0.0` | Perceptual midpoint tonal contrast (`1.0 + contrast * 0.45`) |
| `"highlights"` | `-1.0` to `+1.0` | `0.0` | Recovers (`< 0`) or brightens (`> 0`) upper luminance highlights (`Y > 0.45`) |
| `"shadows"` | `-1.0` to `+1.0` | `0.0` | Lifts (`> 0`) or deepens (`< 0`) deep shadows (`Y < 0.45`) without halos |
| `"temp"` (alias `"warmth"`) | `-1.0` to `+1.0` | `0.0` | White-balance temperature: negative = cooler blue, positive = warmer amber |
| `"tint"` | `-1.0` to `+1.0` | `0.0` | White-balance tint: negative = green shift, positive = magenta shift |
| `"vibrance"` | `-1.0` to `+1.0` | `0.0` | Adaptive saturation favoring muted tones with `45%` skin-hue protection |
| `"saturation"` | `-1.0` to `+1.0` | `0.0` | Uniform chroma saturation (`-1.0` produces pure luminance monochrome) |
| `"clarity"` | `-1.0` to `+1.0` | `0.0` | Local midtone micro-contrast (`> 0` crisp detail punch, `< 0` soft dreamy glow) |
| `"skin_polish"` | `0.0` to `+1.0` | `0.0` | Zero-smear frequency-separation portrait smoothing preserving 65% micro-texture |
| `"strength"` | `0.0` to `1.0` | `1.0` | Master intensity multiplier scaling all parameters proportionally |

---

## 4. Built-in Studio Look Presets (`apply_look`)

`ctx.apply_look(look_name, strength_pct = 80)` applies a curated linear-light recipe (case-insensitive `look_name`, `strength_pct` clamped to `0`–`100`):

| Preset Name | `exposure` | `contrast` | `highlights` | `shadows` | `temp` | `tint` | `vibrance` | `saturation` | `clarity` | `skin_polish` | Ideal For |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| `"editorial_clean"` | `0.00` | `+0.18` | `-0.22` | `+0.18` | `0.00` | `0.00` | `+0.12` | `0.00` | `+0.08` | `0.25` | Fashion, portraits, commercial weddings |
| `"warm_film"` | `+0.08` | `+0.12` | `0.00` | `+0.22` | `+0.22` | `+0.04` | `+0.15` | `0.00` | `0.00` | `0.00` | Golden-hour travel, architecture, sunset |
| `"airy_bright"` | `+0.25` | `-0.06` | `-0.30` | `+0.42` | `+0.08` | `0.00` | `+0.08` | `0.00` | `0.00` | `0.00` | High-key bridal, lifestyle, bright interiors |
| `"rich_moody"` | `-0.10` | `+0.28` | `-0.18` | `-0.12` | `-0.06` | `0.00` | `+0.20` | `0.00` | `+0.14` | `0.00` | Dramatic landscapes, evening concerts |
| `"classic_bw"` | `0.00` | `+0.30` | `-0.15` | `+0.15` | `0.00` | `0.00` | `0.00` | `-1.00` | `+0.18` | `0.00` | High-contrast silver monochrome prints |
| *(any other name)* | `+0.05` | `+0.10` | `-0.15` | `+0.20` | `0.00` | `0.00` | `+0.14` | `0.00` | `0.00` | `0.18` | Balanced universal auto-enhance fallback |

```kirana
# Preview all 5 built-in looks on the same source image
looks = ["editorial_clean", "warm_film", "airy_bright", "rich_moody", "classic_bw"]
ctx = create_image_context()
try:
    for name in looks:
        ctx.decode("hampi_vittala.jpg", 960)
        ctx.apply_look(name, 85)
        ctx.save_jpg("out_" + name + ".jpg", 92)
finally:
    ctx.close()
```

---

## 5. Custom 33×33×33 Tetrahedral 3D-LUTs (`apply_lut3d`)

For cinema grading pipelines or neural adaptive color grading (such as `adaint_3dlut` from **KiranaONNX**), `ctx.apply_lut3d(lut_f32_buf)` evaluates a `33 × 33 × 33` RGB lookup table using **6-tetrahedra simplex interpolation** (`src/color_studio.zig`).

### Why Tetrahedral Beats Trilinear Interpolation

Trilinear interpolation averages all 8 corners of a LUT cube cell, which can cross hue diagonals and introduce subtle color-cast banding in smooth skin gradients and sunset skies. Tetrahedral interpolation partitions each unit cube into **6 non-overlapping tetrahedra** along the neutral gray diagonal `(0,0,0) -> (1,1,1)` and samples only 4 vertices per pixel — preserving neutral grays accurately and eliminating hue-axis banding while staying fast via SIMD `@Vector(3, f32)` ops and alignment-safe `align(1)` loads.

### Exact `lut_f32_buf` Memory Layout

- **Element type**: Contiguous `f32` `kirana.buffers` buffer (`alloc("f32", 33 * 33 * 33 * 3)` = `107,811` floats = `431,244` bytes).
- **Axis order**: **Red-fastest** (matches standard `.cube` files and AdaInt / SepLUT ONNX outputs):
  $$\text{offset}(r, g, b) = \bigl((b \cdot 33 + g) \cdot 33 + r\bigr) \cdot 3$$
- **Value domain**: Normalized RGB floats in `[0.0, 1.0]`.

```kirana
# Build a custom warm-highlight / cool-shadow 33^3 3D-LUT in pure KiranaLang
from kirana.buffers import alloc, set as buf_set
from kiranaimg import create_image_context

def build_split_tone_lut():
    dim = 33
    lut = alloc("f32", dim * dim * dim * 3)
    b = 0
    while b < dim:
        bf = float(b) / 32.0
        g = 0
        while g < dim:
            gf = float(g) / 32.0
            r = 0
            while r < dim:
                rf = float(r) / 32.0
                lum = 0.299 * rf + 0.587 * gf + 0.114 * bf
                # Subtle cool shadows + golden highlights
                out_r = rf + 0.05 * lum - 0.03 * (1.0 - lum)
                out_g = gf + 0.01 * lum
                out_b = bf - 0.04 * lum + 0.05 * (1.0 - lum)
                idx = ((b * dim + g) * dim + r) * 3
                buf_set(lut, idx, out_r)
                buf_set(lut, idx + 1, out_g)
                buf_set(lut, idx + 2, out_b)
                r = r + 1
            g = g + 1
        b = b + 1
    return lut

lut = build_split_tone_lut()
ctx = create_image_context()
try:
    ctx.decode("hampi_vittala.jpg", 960)
    ctx.apply_lut3d(lut)
    ctx.save_jpg("hampi_split_tone_lut.jpg", 94)
finally:
    ctx.close()
```

---

## 6. Exporting Masters: `save_jpg()` & `save_png()`

| Method | Signature | Behavior & Best Use |
| :--- | :--- | :--- |
| **`save_jpg`** | `ctx.save_jpg(path: str, quality: int = 94) -> int` | Writes a baseline JPEG (`quality` clamped to `1..100`) with full UTF-8 path support. Returns `0` on success, `-1` on failure. Use `85–88` for web thumbnails, `92–95` for studio client deliverables. |
| **`save_png`** | `ctx.save_png(path: str) -> int` | Writes a lossless 4-channel RGBA PNG (`stride = width * 4`) with full UTF-8 path support. Returns `0` on success, `-1` on failure. Best for graphics, alpha masks, or archival intermediate frames. |

> [!TIP]
> **Non-destructive master export pattern**: During interactive UI editing, decode at `max_dim = 1280` and apply recipes in `< 3 ms` for instant slider previews. When the user clicks **Export**, re-decode the original file at `max_dim = 0` (full resolution), replay the exact same `recipe` dictionary + optional `apply_lut3d()`, and call `save_jpg(out_path, 94)`.
