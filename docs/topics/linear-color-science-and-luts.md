# Linear Color Science and 3D-LUTs

Why KiranaIMG performs tonal grading in IEC 61966-2-1 linear light with comptime lookup tables, how clarity and frequency-separation skin polish work, and why 6-tetrahedra 3D-LUT interpolation beats trilinear interpolation.

Every pixel stored in a JPEG, PNG, or embedded camera preview is encoded with the nonlinear sRGB transfer function so 8-bit integers allocate more precision to dark tones where human vision is sensitive. Scaling or adding exposure directly on gamma-encoded sRGB values breaks optical linearity: shadows turn muddy, warm highlights shift hue, and white balance gains distort saturation.

`src/color_studio.zig` coordinates a deterministic multi-stage pipeline that performs physical light operations in linear space, perceptual adjustments in sRGB space, subject-aware background isolation (`src/subject_bg.zig`), feathered YCbCr skin balancing & polish (`src/skin_studio.zig`), and luminance-only blur removal (`src/deblur.zig`).

## The `apply_recipe()` Pipeline

```mermaid
flowchart LR
    In["sRGB RGBA8"] --> S1["1. sRGB -> Linear<br/>256-entry Comptime LUT"]
    S1 --> S2["2. Exposure (2^EV) &<br/>Temp/Tint White Balance"]
    S2 --> S3["3. Quadratic Shadow/Highlight<br/>Masks + 0.85 Shoulder"]
    S3 --> S4["4. Linear -> sRGB (4097 LUT)<br/>Contrast, Vibrance & Clarity"]
    S4 --> S5["5. Subject-Aware Background<br/>Exposure, Denoise & Soften"]
    S5 --> S6["6. Feathered YCbCr Skin<br/>Balance & Multi-Scale Polish"]
    S6 --> S7["7. Damped R-L Deblur &<br/>Noise-Gated Sharpen"]
    S7 --> Out["Graded RGBA8 Surface"]
```

All dials are scaled proportionally by the master intensity multiplier $m = \text{clamp}_{0,1}(\text{strength})$. If $m \le 0.001$ or the surface is empty, `applyRecipe()` returns immediately with zero pixel writes.

### Stage 1: Comptime IEC 61966-2-1 Transfer Tables

Calling `powf()` six times per pixel dominates CPU time in naive linear-light editors. KiranaIMG precomputes both halves of the IEC 61966-2-1 transfer curve at Zig `comptime`:

- **Decode (`srgb_to_lin_lut[256]`)**: Exact `f32` linear value for every 8-bit sRGB input $c = i / 255$:
  $$L(c) = \begin{cases} c / 12.92 & c \le 0.04045 \\ \left(\frac{c + 0.055}{1.055}\right)^{2.4} & c > 0.04045 \end{cases}$$
- **Encode (`lin_to_srgb_lut[4097]`)**: 4,096 intervals across `[0.0, 1.0]` with linear interpolation between adjacent table entries, achieving $< 10^{-6}$ precision with zero runtime `powf()` calls — roughly 10–20× faster than transcendental per-pixel conversion.

### Stage 2: Physical Exposure and White Balance

Exposure is applied as an optical power-of-two multiplier on linear light (clamped to `[-4.0, +4.0]` EV before scaling by $m$):

$$g_{\text{ev}} = 2^{\text{clamp}(\text{exposure}, -4, 4) \cdot m}$$

White balance adapts the three linear channels using `temp` (or JSON alias `"warmth"`) and `tint`:

$$R_{\text{wb}} = 1 + (0.16 \cdot \text{temp} + 0.06 \cdot \text{tint}) \cdot m$$
$$G_{\text{wb}} = 1 - (0.10 \cdot \text{tint}) \cdot m$$
$$B_{\text{wb}} = 1 + (-0.16 \cdot \text{temp} + 0.06 \cdot \text{tint}) \cdot m$$

### Stage 3: Quadratic Shadow/Highlight Recovery and Soft Shoulder

Using Rec. 709 linear luminance $Y = 0.2126R + 0.7152G + 0.0722B$, smooth per-pixel quadratic masks avoid the bright edge halos produced by aggressive spatial tone-mappers:

- **Shadows** ($|\text{shadows} \cdot m| > 0.001$):
  $$M_{\text{sh}} = \text{clamp}_{0,1}(1 - 2.2Y), \quad \text{boost} = \max\left(0,\; 1 + 1.15 \cdot \text{shadows} \cdot m \cdot M_{\text{sh}}^2\right)$$
- **Highlights** ($|\text{highlights} \cdot m| > 0.001$):
  $$M_{\text{hi}} = \text{clamp}_{0,1}((Y - 0.45) \cdot 1.8), \quad \text{factor} = \max\left(0,\; 1 + 0.55 \cdot \text{highlights} \cdot m \cdot M_{\text{hi}}^2\right)$$
- **Soft highlight shoulder**: Every linear channel above `0.85` rolls off asymptotically instead of hard-clipping at `1.0`:
  $$c' = \frac{\max(0, c)}{1 + 0.55 \cdot \max(0, c - 0.85)}$$

### Stage 4: Perceptual Contrast and Skin-Protected Vibrance

After returning to perceptual sRGB via `linearToSrgb()`:

- **Contrast** scales around the `0.5` perceptual midpoint: $c' = \text{clamp}_{0,1}\bigl((c - 0.5) \cdot (1 + 0.45 \cdot \text{contrast} \cdot m) + 0.5\bigr)$.
- **Vibrance & Saturation** compute Rec. 601 perceptual luma $l = 0.299R + 0.587G + 0.114B$ and current chroma spread $s_{\text{cur}} = \max(R, G, B) - \min(R, G, B)$. Warm skin chromaticities (`R > G > B` and `R - B > 0.08`) receive a `0.45×` damping factor on `vibrance`:
  $$\Delta s = \text{sat} \cdot m + \text{vib} \cdot m \cdot (1 - s_{\text{cur}}) \cdot w_{\text{skin}}$$
  $$c' = \text{clamp}_{0,1}\bigl(l + (c - l) \cdot \max(0, 1 + \Delta s)\bigr)$$

Because `saturation` is not damped by $w_{\text{skin}}$, setting `"saturation": -1.0` produces pure luminance monochrome cleanly (as used by the `"classic_bw"` preset).

### Stage 5: Local Midtone Clarity (`clarity`)

When $|\text{clamp}(\text{clarity}, -1, 1) \cdot m| > 0.005$ on surfaces at least `3 × 3` pixels:

1. Extracts normalized perceptual luminance $L \in [0, 1]$ into a temporary float plane.
2. Runs a separable horizontal then vertical running-sum box blur with radius `3` (`7 × 7` kernel) in $O(1)$ arithmetic per pixel.
3. Adds the high-pass luminance residual back to RGB weighted by the parabolic midtone envelope $4L(1 - L)$:
   $$\Delta = (L - L_{\text{blur}}) \cdot (\text{clarity} \cdot m \cdot 0.85) \cdot 4L(1 - L) \cdot 255$$

Because $4L(1 - L)$ equals `1.0` at $L = 0.5$ and drops smoothly to `0.0` at pure black ($L = 0$) and pure white ($L = 1$), positive clarity sharpens stone, fabric, and foliage texture without crushing blacks or haloing bright rims. Negative clarity produces a gentle soft-focus glow.

### Stage 6: Feathered YCbCr Skin Correction & Multi-Scale Polish (`skin_tone`, `skin_warmth`, `skin_brighten`, `skin_polish`)

`src/skin_studio.zig` replaces hard RGB skin thresholds with a smooth feathered YCbCr skin probability mask $P_{\text{skin}} \in [0, 1]$ covering light, medium, and deep skin tones plus flushed red casts. Two-pass subject-adaptive chromaticity normalization evens out redness/tint patches without altering eyes, teeth, hair, or clothing, and resolution-scaled edge-preserving bilateral filtering reads strictly from an unmodified source buffer (zero directional smear) while re-injecting high-frequency pore detail.

For full diagrams and before/after visuals covering skin correction, subject-protected background processing, and Richardson-Lucy blur removal, see [Portrait Skin Correction, Background Isolation & Blur Removal](studio-retouching-background-and-deblur.md).

## 33×33×33 Tetrahedral vs. Trilinear 3D-LUT Interpolation

A 3D color LUT quantizes the RGB unit cube into a discrete `33 × 33 × 33` lattice (`32` cells per axis). When evaluating an input pixel inside a cell $[r_0, r_0+1] \times [g_0, g_0+1] \times [b_0, b_0+1]$ with fractional offsets $(\Delta r, \Delta g, \Delta b)$:

- **Trilinear interpolation** blends all 8 cube corners, which couples perpendicular axes across the neutral diagonal and can introduce slight chroma shifts or banding on smooth sky and skin gradients.
- **Tetrahedral interpolation** (`applyLut3D` in `src/color_studio.zig`) partitions each cube cell into **6 non-overlapping tetrahedra** sharing the neutral gray diagonal from `c000` to `c111`, selected by ordering $(\Delta r, \Delta g, \Delta b)$:

| Simplex Ordering | Vertices Sampled | Linear Formula |
| :--- | :--- | :--- |
| $\Delta r \ge \Delta g \ge \Delta b$ | `c000`, `c100`, `c110`, `c111` | `c000 + dr*(c100-c000) + dg*(c110-c100) + db*(c111-c110)` |
| $\Delta r \ge \Delta b > \Delta g$ | `c000`, `c100`, `c101`, `c111` | `c000 + dr*(c100-c000) + db*(c101-c100) + dg*(c111-c101)` |
| $\Delta b > \Delta r \ge \Delta g$ | `c000`, `c001`, `c101`, `c111` | `c000 + db*(c001-c000) + dr*(c101-c001) + dg*(c111-c101)` |
| $\Delta b \ge \Delta g > \Delta r$ | `c000`, `c001`, `c011`, `c111` | `c000 + db*(c001-c000) + dg*(c011-c001) + dr*(c111-c011)` |
| $\Delta g > \Delta b \ge \Delta r$ | `c000`, `c010`, `c011`, `c111` | `c000 + dg*(c010-c000) + db*(c011-c010) + dr*(c111-c011)` |
| $\Delta g > \Delta r > \Delta b$ | `c000`, `c010`, `c110`, `c111` | `c000 + dg*(c010-c000) + dr*(c110-c010) + db*(c111-c110)` |

Evaluating only 4 vertices per pixel with Zig `@Vector(3, f32)` arithmetic preserves neutral gray ramps accurately, avoids cross-hue artifacts, and keeps 3D-LUT evaluation at `4–8 ms` on a `960 × 640` frame.

## Related Documentation

- Walk through visual examples on Hampi Vittala Temple in [Tutorial 2: Studio Color Grading](../tutorials/02-studio-color-grading.md).
- Parse and apply external `.cube` LUT files in [How to Apply .cube 3D-LUTs](../how-to/apply-cube-3d-luts.md).
- Look up exact parameter bounds and preset values in the [Color Grading Parameters Reference](../reference/color-grading-parameters.md).
