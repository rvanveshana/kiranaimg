# Color Grading Parameters Reference

Exact keys, ranges, clamping rules, defaults, pipeline stage order, built-in look preset matrices, and 33×33×33 3D-LUT specifications for KiranaIMG.

All parameters documented here map directly to `Recipe`, `applyRecipe()`, `presetLook()`, and `applyLut3D()` in `src/color_studio.zig` and `RecipeJson` in `src/c_api.zig`.

## `apply_recipe(recipe: dict)` Parameter Table

Unknown keys in `recipe` are ignored (`ignore_unknown_fields = true`). Omitted keys or non-finite floats (`NaN`, `±Inf`) default to their neutral values. If `temp` and its JSON alias `warmth` are both supplied, `temp` takes precedence (`v.temp orelse v.warmth`).

| Key | Recommended Range | Internal Clamp / Activation Threshold | Neutral Default | Pipeline Stage & Formula |
| :--- | :---: | :--- | :---: | :--- |
| `"exposure"` | `-2.0` to `+2.0` | Clamped to `[-4.0, +4.0]` before scaling by `strength` | `0.0` | Stage 2 (linear): multiplies RGB by $2^{\text{exposure} \cdot m}$ |
| `"temp"` (alias `"warmth"`) | `-1.0` to `+1.0` | Unclamped float scaled by `0.16 * m` | `0.0` | Stage 2 (linear): $R_{\text{wb}} += 0.16 \cdot \text{temp} \cdot m$, $B_{\text{wb}} -= 0.16 \cdot \text{temp} \cdot m$ |
| `"tint"` | `-1.0` to `+1.0` | Unclamped float scaled by `m` | `0.0` | Stage 2 (linear): $R_{\text{wb}}, B_{\text{wb}} += 0.06 \cdot \text{tint} \cdot m$; $G_{\text{wb}} -= 0.10 \cdot \text{tint} \cdot m$ |
| `"shadows"` | `-1.0` to `+1.0` | Active when `|shadows * m| > 0.001` | `0.0` | Stage 3 (linear): mask $M_{\text{sh}} = \text{clamp}_{0,1}(1 - 2.2Y)$, boost $\max(0, 1 + 1.15 \cdot \text{shadows} \cdot m \cdot M_{\text{sh}}^2)$ |
| `"highlights"` | `-1.0` to `+1.0` | Active when `|highlights * m| > 0.001` | `0.0` | Stage 3 (linear): mask $M_{\text{hi}} = \text{clamp}_{0,1}((Y - 0.45) \cdot 1.8)$, factor $\max(0, 1 + 0.55 \cdot \text{highlights} \cdot m \cdot M_{\text{hi}}^2)$ |
| `"contrast"` | `-1.0` to `+1.0` | Active when `|contrast * 0.45 * m| > 0.001` | `0.0` | Stage 4 (sRGB): $\text{clamp}_{0,1}((c - 0.5) \cdot (1 + 0.45 \cdot \text{contrast} \cdot m) + 0.5)$ |
| `"vibrance"` | `-1.0` to `+1.0` | Active when `|vib| > 0.001` or `|sat| > 0.001` | `0.0` | Stage 4 (sRGB): weighted by $(1 - (\max - \min)) \cdot w_{\text{skin}}$ where $w_{\text{skin}} = 0.45$ on warm skin hues (`R > G > B` and `R - B > 0.08`), else `1.0` |
| `"saturation"` | `-1.0` to `+1.0` | Active when `|vib| > 0.001` or `|sat| > 0.001` | `0.0` | Stage 4 (sRGB): uniform chroma delta (`-1.0` yields monochrome Rec. 601 luminance) |
| `"clarity"` | `-1.0` to `+1.0` | Clamped to `[-1.0, +1.0]`; active when `|clarity * m| > 0.005` and surface `>= 3×3` | `0.0` | Stage 5 (sRGB): `7×7` separable box-blur unsharp mask (`gain = clarity * m * 0.85`), weighted by $4L(1 - L)$ |
| `"bg_exposure"` | `-1.5` to `+1.5` | Clamped to `[-1.5, +1.5]`; active when `|bg_exposure * m| > 0.01` | `0.0` | Stage 6 (subject-protected): multiplies background RGB by $2^{0.85 \cdot \text{bg\_exposure} \cdot m}$ weighted by $(1 - M_{\text{subj}})$ |
| `"bg_denoise"` | `0.0` to `+1.0` | Clamped to `[0.0, 1.0]`; active when `bg_denoise * m > 0.01` | `0.0` | Stage 6 (subject-protected): edge-gated radius-2 background grain suppression preserving structural lines |
| `"bg_soften"` | `0.0` to `+1.0` | Clamped to `[0.0, 1.0]`; active when `bg_soften * m > 0.01` | `0.0` | Stage 6 (subject-protected): two-pass resolution-scaled Gaussian background softening (`up to 88%` mix) |
| `"bg_vibrance"` | `-1.0` to `+1.0` | Clamped to `[-1.0, +1.0]`; active when `|bg_vibrance * m| > 0.01` | `0.0` | Stage 6 (subject-protected): adjusts background saturation around Rec. 601 luminance |
| `"skin_tone"` | `0.0` to `+1.0` | Clamped to `[0.0, 1.0]`; active when `skin_tone * m > 0.01` | `0.0` | Stage 7 (YCbCr): two-pass subject-adaptive redness & hue-cast normalization weighted by smooth $P_{\text{skin}}$ |
| `"skin_warmth"` | `-1.0` to `+1.0` | Clamped to `[-1.0, +1.0]`; active when `|skin_warmth * m| > 0.01` | `0.0` | Stage 7 (YCbCr): shifts skin $C_b$ (`-6.5`) and $C_r$ (`+3.5`) along warm-golden axis weighted by $P_{\text{skin}}$ |
| `"skin_brighten"` | `-0.5` to `+0.5` | Clamped to `[-0.5, +0.5]`; active when `|skin_brighten * m| > 0.01` | `0.0` | Stage 7 (YCbCr): midtone-weighted skin luminance lift (`4Y(1-Y)` highlight protection) |
| `"skin_polish"` | `0.0` to `+1.0` | Clamped to `[0.0, 1.0]`; active when `skin_polish * m > 0.02` and surface `>= 5×5` | `0.0` | Stage 7 (sRGB): resolution-scaled edge-preserving bilateral filter on unmodified source + high-frequency texture re-injection |
| `"deblur"` | `0.0` to `+1.0` | Clamped to `[0.0, 1.0]`; active when `deblur * m > 0.01` and surface `>= 5×5` | `0.0` | Stage 8 (luminance): 4–10 iteration damped Richardson-Lucy deconvolution with noise-floor deadzone and `±0.24` ringing clamp |
| `"deblur_radius"` | `0.8` to `3.0` | Clamped to `[0.8, 3.0]` px | `1.5` | Stage 8 (luminance): Gaussian PSF radius (`sigma = 0.65 + 0.45 * radius`) used by `deblur` |
| `"sharpen"` | `0.0` to `+1.0` | Clamped to `[0.0, 1.0]`; active when `sharpen * m > 0.01` | `0.0` | Stage 8 (luminance): noise-gated (`> 0.012`), midtone-tapered unsharp detail recovery (`±0.18` clamp) |
| `"strength"` | `0.0` to `1.0` | Clamped to `[0.0, 1.0]`; early exit when `<= 0.001` | `1.0` | Master intensity multiplier $m$ applied to every other parameter |

## Exact Pipeline Execution Order

When `apply_recipe()` runs on a non-empty surface with `clamp01(strength) > 0.001`, stages always execute in this fixed order:

1. **sRGB → Linear** (`256`-entry comptime IEC 61966-2-1 LUT).
2. **Exposure & White Balance** (`ev_gain * wb_gain`).
3. **Shadow Lift & Highlight Recovery** (Rec. 709 linear luminance quadratic masks) + **Soft Highlight Shoulder** above `0.85` linear ($c / (1 + 0.55 \cdot \max(0, c - 0.85))$).
4. **Linear → sRGB** (`4097`-entry linearly interpolated comptime LUT), followed by **Contrast**, then **Vibrance + Saturation**, rounded back to `u8`.
5. **Local Midtone Clarity** (`applyClarity`) — separate spatial pass over the updated surface.
6. **Subject-Aware Background Pixel Correction** (`subject_bg.applyBackgroundCorrection`) — uses attached `set_subject_mask()` matte when present or computes automatic edge-guided subject mask.
7. **Studio Skin Color Correction & Frequency-Separation Polish** (`skin_studio.applySkinColorCorrection` + `skin_studio.applyFrequencySkinPolish`) — feathered YCbCr skin balancing followed by multi-scale texture-preserving smoothing.
8. **Blur Removal & Detail Sharpening** (`deblur.applyDeblurAndSharpen`) — luminance-only damped Richardson-Lucy deconvolution plus noise-gated detail sharpen.

Alpha bytes (`pixels[i + 3]`) are never modified by any stage.

## Subject Mask Attachment API

| Method / C Symbol | Parameters | Behavior |
| :--- | :--- | :--- |
| `set_subject_mask(mask_u8_buf)` / `kimg_set_subject_mask` | `u8` buffer of length `width * height` (`255` = subject, `0` = background) | Attaches an explicit foreground matte used by `bg_*` recipe keys; automatically cleared by `decode()` and `set_rgba()`. Returns byte length on success or `< 0` on error. |
| `clear_subject_mask()` / `kimg_clear_subject_mask` | none | Detaches any external matte so `bg_*` keys revert to built-in automatic subject masking. Returns `0`. |

## Built-in Studio Look Presets (`apply_look`)

`ctx.apply_look(look_name, strength_pct = 80)` maps `look_name` (ASCII case-insensitive) to the exact recipes below with `strength = clamp01(strength_pct / 100.0)`:

| `look_name` | `exposure` | `contrast` | `highlights` | `shadows` | `temp` | `tint` | `vibrance` | `saturation` | `clarity` | `skin_polish` |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `"editorial_clean"` | `0.00` | `+0.18` | `-0.22` | `+0.18` | `0.00` | `0.00` | `+0.12` | `0.00` | `+0.08` | `0.25` |
| `"warm_film"` | `+0.08` | `+0.12` | `0.00` | `+0.22` | `+0.22` | `+0.04` | `+0.15` | `0.00` | `0.00` | `0.00` |
| `"airy_bright"` | `+0.25` | `-0.06` | `-0.30` | `+0.42` | `+0.08` | `0.00` | `+0.08` | `0.00` | `0.00` | `0.00` |
| `"rich_moody"` | `-0.10` | `+0.28` | `-0.18` | `-0.12` | `-0.06` | `0.00` | `+0.20` | `0.00` | `+0.14` | `0.00` |
| `"classic_bw"` | `0.00` | `+0.30` | `-0.15` | `+0.15` | `0.00` | `0.00` | `0.00` | `-1.00` | `+0.18` | `0.00` |
| *(any other name)* | `+0.05` | `+0.10` | `-0.15` | `+0.20` | `0.00` | `0.00` | `+0.14` | `0.00` | `0.00` | `0.18` |

## 33×33×33 3D-LUT Specification (`apply_lut3d`)

| Property | Exact Specification |
| :--- | :--- |
| Lattice dimensions | `33 × 33 × 33` (`35,937` RGB triplets) |
| Element type | Little-endian IEEE 754 `f32` (`alloc("f32", 107811)`) |
| Minimum byte size | `431,244` bytes (`33 * 33 * 33 * 3 * 4`) |
| Axis order | R-fastest: `offset = ((b * 33 + g) * 33 + r) * 3` |
| Input / Output domain | Normalized sRGB `[0.0, 1.0]` (outputs clamped to `[0.0, 1.0]`) |
| Interpolation method | 6-tetrahedra simplex interpolation along `(0,0,0) -> (1,1,1)` |
| Alignment safety | Unaligned byte slices accepted via `[*]align(1) const f32` |
| Alpha channel | Preserved untouched |
| Return codes | `0` success, `-1` null pointer, `-2` buffer smaller than `431,244` bytes |

## Export Encoder Parameters (`save_jpg` and `save_png`)

| Method | Format | Quality / Channels | Path Encoding |
| :--- | :--- | :--- | :--- |
| `save_jpg(path, quality = 94)` | Baseline JPEG (`stbi_write_jpg`) | `quality` clamped to `1..100`; drops alpha | UTF-8 (`STBIW_WINDOWS_UTF8` on Windows) |
| `save_png(path)` | Lossless RGBA PNG (`stbi_write_png`) | 4 channels (`stride = width * 4`) | UTF-8 (`STBIW_WINDOWS_UTF8` on Windows) |

## Related Documentation

- See visual results on Hampi Vittala Temple in [Tutorial 2: Studio Color Grading](../tutorials/02-studio-color-grading.md).
- Explore skin correction, background masking, and deconvolution in [Portrait Skin Correction, Background Isolation & Blur Removal](../topics/studio-retouching-background-and-deblur.md).
- Read the mathematical derivations in [Linear Color Science and 3D-LUTs](../topics/linear-color-science-and-luts.md).
- Load external `.cube` LUT files in [How to Apply .cube 3D-LUTs](../how-to/apply-cube-3d-luts.md).
