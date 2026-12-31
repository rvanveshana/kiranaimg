# Visual Studio Color Grading & Before/After Gallery

All visual examples below are processed directly in **KiranaLang** using **KiranaIMG** on a golden-hour Karnataka reference photograph of the **Hampi Vittala Temple Stone Chariot**.

## 1. Original Reference Image (`960x540` Shrink-on-Load Decode)

```kirana
from kiranaimg import create_image_context

ctx = create_image_context()
ctx.decode("hampi_vittala.jpg", 960)
print("Dimensions:", ctx.width(), "x", ctx.height())
print("pHash64:", ctx.phash_hex())       # e56e0cb2bee14518
print("dHash64:", ctx.dhash_hex())       # a3e27ab6d5146214
print("Sharpness:", ctx.sharpness())     # 0.2074
ctx.save_jpg("hampi_original.jpg", 92)
ctx.close()
```

![Original Hampi Vittala Temple Reference (960x540, pHash e56e0cb2bee14518)](assets/hampi_original.jpg)

---

## 2. 16-Bit Exposure, Shadows Lift & Highlights Recovery

KiranaIMG lifts deep granite temple shadows in **16-bit linear light** while protecting golden sunset cloud highlights from clipping.

```kirana
ctx.decode("hampi_vittala.jpg", 960)
ctx.apply_recipe({
    "exposure": 0.55,
    "shadows": 0.50,
    "highlights": -0.35,
    "contrast": 0.14
})
ctx.save_jpg("hampi_exposure_shadows.jpg", 92)
```

![After KiranaIMG 16-bit Exposure (+0.55 EV), Shadows Lift (+0.50) & Highlights Recovery (-0.35)](assets/hampi_exposure_shadows.jpg)

---

## 3. Golden-Hour Warmth & Perceptual Vibrance

Use `warmth` and `vibrance` to enrich sandstone tones and palm greenery without oversaturating skin tones or skies.

```kirana
ctx.decode("hampi_vittala.jpg", 960)
ctx.apply_recipe({
    "exposure": 0.30,
    "shadows": 0.30,
    "warmth": 0.25,
    "vibrance": 0.38,
    "contrast": 0.12
})
ctx.save_jpg("hampi_vibrance_golden.jpg", 92)
```

![After KiranaIMG Golden-Hour Warmth (+0.25) & Vibrance (+0.38)](assets/hampi_vibrance_golden.jpg)

---

## 4. 33x33x33 Tetrahedral 3D-LUT Look Preset

Built-in cinematic and editorial looks execute via trilinear/tetrahedral interpolation in linear light with configurable `strength_pct` (`0`–`100`).

```kirana
ctx.decode("hampi_vittala.jpg", 960)
ctx.apply_look("cinematic_teal_orange", 85)
ctx.save_jpg("hampi_cinematic_lut.jpg", 92)
```

![After KiranaIMG 33x33x33 3D-LUT Look (cinematic_teal_orange at 85%)](assets/hampi_cinematic_lut.jpg)

---

## 5. Ultra-Fast Shrink-on-Load Thumbnailing (`360px`)

When building photo galleries or culling 10,000+ images, pass `max_dim = 360` directly to `decode()` to skip full-resolution allocation and produce crisp bilinear thumbnails (~26 KB) in milliseconds.

```kirana
ctx.decode("hampi_vittala.jpg", 360)
ctx.save_jpg("hampi_thumb_360.jpg", 88)
```

![KiranaIMG Shrink-on-Load 360px Gallery Thumbnail (26 KB)](assets/hampi_thumb_360.jpg)

---

## Recipe Parameter Reference

| Parameter | Range | Default | Effect |
| :--- | :---: | :---: | :--- |
| `exposure` | `-3.0` to `+3.0` | `0.0` | Exposure compensation in photographic EV stops (`2^EV`) |
| `shadows` | `-1.0` to `+1.0` | `0.0` | Lifts or deepens shadow tonal curve without crushing midtones |
| `highlights` | `-1.0` to `+1.0` | `0.0` | Recovers blown bright sky/specular regions |
| `contrast` | `-1.0` to `+1.0` | `0.0` | S-curve tonal contrast around middle gray (`0.18` linear) |
| `warmth` | `-1.0` to `+1.0` | `0.0` | White-balance temperature shift (cool blue to warm amber) |
| `tint` | `-1.0` to `+1.0` | `0.0` | Green/magenta white-balance tint correction |
| `vibrance` | `-1.0` to `+1.0` | `0.0` | Smart saturation favoring muted colors while protecting skin tones |
| `skin_polish` | `0.0` to `1.0` | `0.0` | Edge-preserving frequency-separation portrait smoothing |
