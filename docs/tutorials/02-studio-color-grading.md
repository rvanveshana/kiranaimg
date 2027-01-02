# Tutorial 2: Studio Color Grading

Grade a photograph step by step in linear light using exposure, shadow/highlight recovery, golden-hour warmth, skin-safe vibrance, and look presets.

In this tutorial you will take the Hampi Vittala Temple reference photograph through four concrete grading stages — tone recovery, golden-hour color work, named studio look presets, and custom 33×33×33 tetrahedral 3D-LUTs — while keeping edits non-destructive between previews.

## Starting Reference Frame

Every grading operation in `ImageContext` modifies the active RGBA8 surface **in place**. When comparing multiple recipes or looks on the same source photo, call `ctx.decode(path, 960)` before each variant so adjustments do not accumulate unintentionally.

![Original Hampi Vittala Temple Reference (960x540)](assets/hampi_original.jpg)

## Step 1: Linear-Light Exposure, Shadow Lift, and Highlight Recovery

Lifting dark carved granite directly in gamma-encoded 8-bit sRGB washes out contrast and shifts neutral shadows toward gray. `ctx.apply_recipe()` converts sRGB bytes to linear light via a compile-time IEC 61966-2-1 lookup table, multiplies by physical $2^{\text{EV}}$ exposure gain, applies smooth quadratic shadow/highlight masks, and compresses bright values above `0.85` linear so sunset clouds keep detail instead of hard-clipping.

Create `grade_hampi.krn` and start with a tone-recovery recipe:

```kirana
# kirana: language=en
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    src = "docs/assets/hampi_original.jpg"
    ctx.decode(src, 960)

    rc = ctx.apply_recipe({
        "exposure": 0.55,
        "shadows": 0.50,
        "highlights": -0.35,
        "contrast": 0.14,
        "clarity": 0.15
    })
    if rc != 0:
        raise "Recipe failed: " + ctx.last_error()

    ctx.save_jpg("out_exposure_shadows.jpg", 92)
    print("Wrote out_exposure_shadows.jpg")
finally:
    ctx.close()
```

What each parameter does in this pass:

- `"exposure": 0.55` brightens linear values by $2^{0.55} \approx 1.464\times$.
- `"shadows": 0.50` lifts deep stone recesses ($Y < 0.45$) using a quadratic roll-off mask without bright halos.
- `"highlights": -0.35` pulls down upper sky luminance ($Y > 0.45$) before the soft shoulder roll-off.
- `"contrast": 0.14` adds midpoint tonal separation in perceptual sRGB.
- `"clarity": 0.15` runs an $O(1)$-per-pixel `7×7` separable luminance unsharp mask weighted by $4L(1-L)$ so carved midtone reliefs stay crisp while deep blacks stay clean.

![After KiranaIMG Linear-Light Exposure (+0.55 EV), Shadows Lift (+0.50) and Highlights Recovery (-0.35)](assets/hampi_exposure_shadows.jpg)

## Step 2: Golden-Hour Temperature and Skin-Safe Vibrance

Next, re-decode the source frame and emphasize warm sandstone light with `temp` (you can also pass the JSON alias `"warmth"`) and `vibrance`. Unlike uniform `saturation`, `vibrance` prioritizes muted colors and automatically damps saturation gain to `0.45×` on warm skin chromaticities (`R > G > B` and `R - B > 0.08`) so portraits in the same scene do not turn orange.

```kirana
# kirana: language=en
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    src = "docs/assets/hampi_original.jpg"
    ctx.decode(src, 960)

    rc = ctx.apply_recipe({
        "exposure": 0.30,
        "shadows": 0.30,
        "temp": 0.25,
        "vibrance": 0.38,
        "contrast": 0.12
    })
    if rc != 0:
        raise "Recipe failed: " + ctx.last_error()

    ctx.save_jpg("out_vibrance_golden.jpg", 92)
    print("Wrote out_vibrance_golden.jpg")
finally:
    ctx.close()
```

![After KiranaIMG Golden-Hour Warmth (temp +0.25) and Vibrance (+0.38)](assets/hampi_vibrance_golden.jpg)

## Step 3: Apply a Built-in Studio Look Preset

For one-line repeatable grading across an entire album, use `ctx.apply_look(look_name, strength_pct)`. Five built-in presets are compiled into `src/color_studio.zig`: `"editorial_clean"`, `"warm_film"`, `"airy_bright"`, `"rich_moody"`, and `"classic_bw"` (any unrecognized string applies a balanced universal enhance).

```kirana
# kirana: language=en
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    src = "docs/assets/hampi_original.jpg"
    ctx.decode(src, 960)
    ctx.apply_look("warm_film", 85)
    ctx.save_jpg("out_cinematic_lut.jpg", 92)
    print("Wrote out_cinematic_lut.jpg")
finally:
    ctx.close()
```

![After KiranaIMG Studio Look and 33x33x33 Tetrahedral 3D-LUT Grading](assets/hampi_cinematic_lut.jpg)

## Step 4: Chain Scene Metering Into an Automatic Grade

Instead of hard-coding exposure values for every photo, inspect the decoded frame with `analyze_scene(iso_hint)` and feed its suggestions directly into `apply_recipe()`:

```kirana
# kirana: language=en
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    src = "docs/assets/hampi_original.jpg"
    meta = ctx.probe_exif(src)
    iso = meta["iso"] if meta.contains("iso") else 0

    # Fast analysis pass at 480 px
    ctx.decode(src, 480)
    scene = ctx.analyze_scene(iso)

    recipe = {
        "exposure": scene["suggested_ev"],
        "shadows": scene["suggested_shadows"],
        "highlights": scene["suggested_highlights"],
        "temp": (scene["wb_r_gain"] - scene["wb_b_gain"]) * 0.45,
        "contrast": 0.12,
        "clarity": 0.12,
        "vibrance": 0.16,
        "skin_polish": 0.15 if scene["noise_floor"] < 0.45 else 0.0
    }

    # Non-destructive replay at full resolution (max_dim = 0)
    ctx.decode(src, 0)
    ctx.apply_recipe(recipe)
    ctx.save_jpg("out_auto_master.jpg", 94)
    print("Exported auto-graded master with recipe:", recipe)
finally:
    ctx.close()
```

This two-tier pattern keeps interactive previews responsive (decoding at `480` or `960` takes a few milliseconds) while exporting full-resolution client files using the exact same recipe dictionary.

## Step 5: Skin Correction, Background Cleanup & Blur Removal

Beyond exposure and color balance, `apply_recipe()` includes localized portrait, background, and optical restoration tools in the same pass:

- **Skin correction** (`skin_tone`, `skin_warmth`, `skin_brighten`, `skin_polish`) uses a feathered YCbCr skin probability mask to balance uneven redness and soften blotches while keeping eyes, hair, and clothing untouched.
- **Background pixel correction** (`bg_exposure`, `bg_denoise`, `bg_soften`, `bg_vibrance`) protects the foreground subject using either built-in automatic masking or an explicit 8-bit matte passed to `ctx.set_subject_mask(mask)`.
- **Blur removal & detail recovery** (`deblur`, `deblur_radius`, `sharpen`) runs luminance-only damped Richardson-Lucy deconvolution plus noise-gated sharpening to restore crisp edges on slightly soft frames without creating color fringes or bright halos.

![Before and After KiranaIMG Subject-Aware Background Pixel Correction](assets/background_correction_before_after.png)

![Before and After KiranaIMG Damped Richardson-Lucy Blur Removal and Sharpening](assets/deblur_sharpen_before_after.png)

```kirana
# kirana: language=en
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    ctx.decode("portrait_soft.CR3", 960)
    ctx.apply_recipe({
        "exposure": 0.15,
        "shadows": 0.25,
        "skin_tone": 0.55,
        "skin_warmth": 0.10,
        "skin_polish": 0.30,
        "bg_exposure": -0.30,
        "bg_denoise": 0.60,
        "bg_soften": 0.35,
        "deblur": 0.55,
        "deblur_radius": 1.6,
        "sharpen": 0.30
    })
    ctx.save_jpg("portrait_studio_enhanced.jpg", 94)
finally:
    ctx.close()
```

## Next Steps

- Explore the algorithms and visual comparisons in [Portrait Skin Correction, Background Isolation & Blur Removal](../topics/studio-retouching-background-and-deblur.md).
- Load external `.cube` cinema LUTs and control blend opacity in [How to Apply .cube 3D-LUTs](../how-to/apply-cube-3d-luts.md).
- Dive into the transfer curves, clarity filter, and tetrahedral simplex math in [Linear Color Science and 3D-LUTs](../topics/linear-color-science-and-luts.md).
- Look up exact parameter ranges, defaults, and preset tables in the [Color Grading Parameters Reference](../reference/color-grading-parameters.md).
