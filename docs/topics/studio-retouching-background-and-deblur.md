# Portrait Skin Correction, Background Isolation & Blur Removal

How KiranaIMG goes beyond global tone and color grading with feathered YCbCr skin chromaticity balancing, subject-protected background pixel correction, and luminance-only damped Richardson-Lucy blur removal.

Global sliders (`exposure`, `shadows`, `highlights`, `temp`, `vibrance`) adjust the entire image uniformly. Real-world studio portraits, wedding shoots, and handheld event photographs often need localized repairs: calming flushed red cheeks without turning a blue backdrop green, cleaning noisy or distracting backgrounds without softening the subject, and recovering detail from slight misfocus or mild camera shake without adding bright halos.

KiranaIMG compiles all three localized engines directly into the native Zig core (`src/skin_studio.zig`, `src/subject_bg.zig`, and `src/deblur.zig`) with zero external dependencies and runs them automatically as part of `ctx.apply_recipe(...)`.

## Full Studio Enhancement Pipeline

```mermaid
flowchart LR
    In["sRGB RGBA8 Surface"] --> Tone["Stages 1-3<br/>Linear Exposure, WB,<br/>Shadows/Highlights & Clarity"]
    Tone --> BG["Stage 4: Subject-Aware<br/>Background Correction<br/>(Auto Mask or External Matte)"]
    BG --> Skin["Stage 5: YCbCr Skin Balance &<br/>Multi-Scale Frequency Polish"]
    Skin --> Deblur["Stage 6: Luminance Damped R-L<br/>Deblur + Noise-Gated Sharpen"]
    Deblur --> Out["Enhanced RGBA8 Surface"]
```

Every parameter scales with the master `strength` dial (`[0.0, 1.0]`, default `1.0`), and inactive stages (`<= 0.01`) are skipped with zero overhead.

## 1. Studio Skin Color Correction & Frequency-Separation Polish

Naive global color shifts or hard RGB skin thresholds produce harsh edge cutouts around jawlines, lips, and shadows, and fail across diverse skin tones. `src/skin_studio.zig` computes a **smooth, feathered skin probability** $P_{\text{skin}} \in [0, 1]$ per pixel in perceptual YCbCr space:

- **Feathered YCbCr locus**: Combines smoothstep ramps over $C_b \in [70, 134]$, $C_r \in [130, 196]$ (extended upper shoulder catches flushed/reddish patches), luminance $Y \in [26, 252]$, and warmth gates ($R - G$ and $R - B$). Because transitions are smooth cubics rather than binary cutoffs, light, medium, and deep complexions blend seamlessly into hair, eyes, teeth, and clothing.
- **Subject-adaptive two-pass color balancing (`skin_tone`)**:
  1. Pass 1 computes the weighted mean $(C_b, C_r)$ across all high-confidence skin pixels in *this* image, clamped gently into the natural healthy skin locus ($C_b \in [94, 118]$, $C_r \in [140, 158]$). This respects the subject's actual complexion instead of forcing every person toward one fixed color.
  2. Pass 2 pulls outlier redness (excess $C_r$) and green/magenta hue drift smoothly toward that subject baseline, scaled by $P_{\text{skin}}$.
- **Portrait warmth & highlight-safe lift (`skin_warmth`, `skin_brighten`)**: Shifts $C_b / C_r$ subtly along the warm-golden axis and lifts midtone skin luminance via $4Y(1 - Y)$ so highlights never clip.
- **Multi-scale frequency-separation polish (`skin_polish`)**: Runs a resolution-adaptive edge-preserving bilateral filter on unmodified source pixels (zero directional smear) and re-injects high-frequency micro-texture so blotches even out while pores, eyelashes, and eyebrows stay sharp.

![Before and After KiranaIMG Skin Color Correction and Frequency-Separation Polish](assets/skin_correction_before_after.png)

```kirana
# kirana: language=en
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    ctx.decode("portrait.CR3", 1280)
    ctx.apply_recipe({
        "skin_tone": 0.65,      # Reduces flushed redness & uneven skin patches
        "skin_warmth": 0.12,    # Gentle golden warmth on skin only
        "skin_brighten": 0.08,  # Highlight-safe midtone lift on face/skin
        "skin_polish": 0.40     # Frequency-separation smoothing preserving texture
    })
    ctx.save_jpg("portrait_skin_balanced.jpg", 94)
finally:
    ctx.close()
```

## 2. Subject-Aware Background Pixel Correction

Cluttered, bright, or high-ISO grainy backgrounds pull attention away from the subject. `src/subject_bg.zig` separates foreground subject pixels from background pixels and lets you darken, denoise, optically soften, or desaturate the background while keeping the subject completely crisp.

### Two Masking Modes

1. **Built-in Automatic Subject Mask** *(zero extra setup)*: When no external matte is attached, `buildAutoSubjectMask()` estimates outer border background color, combines border-color distance, skin probability, local edge focus, and a soft portrait center prior, and feathers the matte with a two-pass separable blur so boundaries stay halo-free.
2. **Explicit AI / Custom Subject Matte (`set_subject_mask`)**: Attach any `width * height` 8-bit grayscale mask (`255` = protected subject, `0` = background) — for example from a local ONNX portrait or salient-object segmentation model via `KiranaONNX`. The matte is cleared automatically when `decode()` or `set_rgba()` replaces the image, or manually via `clear_subject_mask()`.

### Background Controls

| Parameter | Range | What It Corrects |
| :--- | :---: | :--- |
| `"bg_exposure"` | `-1.5` to `+1.5` | Darkens distracting bright backdrops or lifts dim studio backgrounds |
| `"bg_denoise"` | `0.0` to `+1.0` | Edge-gated background grain suppression that keeps clean architecture lines intact |
| `"bg_soften"` | `0.0` to `+1.0` | Smooth two-pass Gaussian optical softening (bokeh separation) on background pixels |
| `"bg_vibrance"` | `-1.0` to `+1.0` | Calms loud background colors (negative) or enriches flat backdrops (positive) |

![Before and After KiranaIMG Subject-Aware Background Exposure, Denoise, and Optical Softening](assets/background_correction_before_after.png)

```kirana
# kirana: language=en
from kirana.buffers import bytes_alloc, set as buf_set
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    ctx.decode("docs/assets/hampi_original.jpg", 960)

    # Option A: Use automatic subject detection directly
    ctx.apply_recipe({
        "bg_exposure": -0.35,
        "bg_denoise": 0.65,
        "bg_soften": 0.40,
        "bg_vibrance": -0.20
    })

    # Option B: Supply an exact 8-bit matte from an ONNX segmentation model
    # mask = bytes_alloc(ctx.width() * ctx.height())
    # ctx.set_subject_mask(mask)
    # ctx.apply_recipe({"bg_exposure": -0.55, "bg_denoise": 0.90, "bg_soften": 0.60})
    # ctx.clear_subject_mask()

    ctx.save_jpg("hampi_subject_pop.jpg", 94)
finally:
    ctx.close()
```

## 3. Blur Removal (Damped Richardson-Lucy) & Detail Sharpening

Standard unsharp masks only boost existing contrast and quickly create white/black edge halos and amplified grain when pushed on soft lenses or slightly out-of-focus frames. `src/deblur.zig` operates strictly on **luminance** (leaving chroma untouched so color fringes never appear) in two stages:

1. **Damped Richardson-Lucy Deconvolution (`deblur`, `deblur_radius`)**: Iteratively inverts a Gaussian point-spread function (PSF) of radius `deblur_radius` (`0.8..3.0` px, default `1.5`) for 4–10 iterations depending on `deblur` strength. A soft noise-floor deadzone suppresses flat-area grain amplification, and a per-pixel overshoot clamp around the observed luminance prevents bright-edge ringing halos.
2. **Noise-Gated Detail Sharpen (`sharpen`)**: Extracts fine luminance detail (`sigma = 0.85`), gates out low-amplitude sensor noise below `0.012`, tapers near pure black and pure white so edges never clip, and restores crisp micro-contrast.

> **Practical limits**: Deconvolution works best on mild-to-moderate optical defocus, soft vintage/kit lenses, and light handheld shake (`deblur: 0.25..0.80`). Severely motion-streaked frames with zero surviving high-frequency information cannot be reconstructed deterministically without generative AI synthesis.

![Before and After KiranaIMG Damped Richardson-Lucy Blur Removal and Detail Recovery](assets/deblur_sharpen_before_after.png)

```kirana
# kirana: language=en
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    ctx.decode("slightly_soft_shot.NEF", 0)
    ctx.apply_recipe({
        "deblur": 0.65,         # Damped Richardson-Lucy optical blur removal
        "deblur_radius": 1.6,   # Estimated blur PSF radius in pixels
        "sharpen": 0.35         # Noise-gated fine detail crispness
    })
    ctx.save_jpg("recovered_sharp.jpg", 94)
finally:
    ctx.close()
```

## Combining All Stages Safely

Because `apply_recipe()` runs global tone recovery before background isolation, skin balancing, and finally luminance deblurring/sharpening, you can combine every control in a single JSON dictionary without worrying about stage ordering:

```kirana
ctx.apply_recipe({
    "exposure": 0.20,
    "shadows": 0.30,
    "highlights": -0.25,
    "skin_tone": 0.45,
    "skin_polish": 0.25,
    "bg_exposure": -0.25,
    "bg_denoise": 0.50,
    "bg_soften": 0.30,
    "deblur": 0.40,
    "sharpen": 0.25
})
```

## Related Documentation

- Look up every parameter range and clamp in the [Color Grading Parameters Reference](../reference/color-grading-parameters.md).
- Read the linear-light math and 3D-LUT details in [Linear Color Science and 3D-LUTs](linear-color-science-and-luts.md).
- Follow the hands-on walkthrough in [Tutorial 2: Studio Color Grading](../tutorials/02-studio-color-grading.md).
