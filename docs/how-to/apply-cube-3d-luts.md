# How to Apply .cube 3D-LUTs

Parse standard 33×33×33 `.cube` 3D lookup tables into `kirana.buffers`, blend LUT intensity cleanly, and chain LUTs with linear-light recipes.

KiranaIMG's `ctx.apply_lut3d(lut_f32_buf)` evaluates any `33 × 33 × 33` RGB `f32` cube using **6-tetrahedra simplex interpolation** (`src/color_studio.zig`). Because the engine expects a contiguous `f32` buffer in standard **R-fastest** order, you can feed it buffers parsed from Adobe `.cube` files, procedurally generated split-tone cubes, or neural adaptive LUTs predicted by **KiranaONNX** (`adaint_3dlut` / `seplut`).

## Buffer Layout Contract

`apply_lut3d()` validates that `lut_f32_buf` holds at least `33 * 33 * 33 * 3 = 107,811` floats (`431,244` bytes) in `[0.0, 1.0]` RGB range:

- **Indexing order (R-fastest, matching `.cube`)**:
  $$\text{index}(r, g, b) = \bigl((b \cdot 33 + g) \cdot 33 + r\bigr) \cdot 3$$
- **Memory alignment**: `src/color_studio.zig` uses `[*]align(1) const f32`, so even unaligned slices never trigger alignment faults.
- **Alpha channel**: Preserved untouched on the active RGBA8 surface.
- **Color space**: `apply_lut3d()` samples the active surface's current sRGB bytes (`[0..255] / 255.0 * 32.0`) and clamps interpolated RGB output to `[0.0, 1.0]`.

## Load a Standard 33×33×33 `.cube` File

Adobe `.cube` files list RGB float triplets one per line in R-fastest order (Red increments fastest, then Green, then Blue), preceded by comments (`#`) and metadata keywords (`TITLE`, `LUT_3D_SIZE`, `DOMAIN_MIN`, `DOMAIN_MAX`). Parse the file once at startup and reuse the `f32` buffer across every photo in a batch:

```kirana
# kirana: language=en
from kirana.buffers import alloc, set as buf_set
from kirana.files import read_text
from kiranaimg import create_image_context

def load_cube_lut33(cube_path: str):
    dim = 33
    expected_triplets = dim * dim * dim
    lut = alloc("f32", expected_triplets * 3)
    text = read_text(cube_path)
    lines = text.split("\n")

    size_seen = 0
    idx = 0
    for raw_line in lines:
        line = raw_line.strip()
        if line == "" or line.starts_with("#"):
            continue
        if line.starts_with("TITLE") or line.starts_with("DOMAIN_MIN") or line.starts_with("DOMAIN_MAX"):
            continue
        if line.starts_with("LUT_3D_SIZE"):
            parts = line.split(" ")
            size_seen = int(parts[parts.length() - 1].strip())
            if size_seen != 33:
                raise "KiranaIMG apply_lut3d requires LUT_3D_SIZE 33, got " + str(size_seen)
            continue

        # Parse "R G B" float triplet (collapse extra spaces)
        tokens = []
        for tok in line.split(" "):
            t = tok.strip()
            if t != "":
                tokens.append(t)
        if tokens.length() >= 3 and idx < expected_triplets:
            base = idx * 3
            buf_set(lut, base, float(tokens[0]))
            buf_set(lut, base + 1, float(tokens[1]))
            buf_set(lut, base + 2, float(tokens[2]))
            idx = idx + 1

    if idx != expected_triplets:
        raise "Incomplete .cube file: expected " + str(expected_triplets) + " entries, got " + str(idx)
    return lut

lut = load_cube_lut33("luts/kodak_2383_d65_33.cube")
ctx = create_image_context()
try:
    ctx.decode("docs/assets/hampi_original.jpg", 960)
    rc = ctx.apply_lut3d(lut)
    if rc != 0:
        raise "apply_lut3d failed: " + ctx.last_error()
    ctx.save_jpg("hampi_kodak2383.jpg", 94)
finally:
    ctx.close()
```

> [!NOTE]
> If your creative `.cube` file uses `LUT_3D_SIZE 17` or `LUT_3D_SIZE 65`, resample it offline to `33` lattice points before passing it to `apply_lut3d()`, which is specialized for 33³ tetrahedral lookup.

## Blend LUT Strength Without Extra Image Copies

`apply_lut3d()` always evaluates the supplied cube at 100% intensity. To apply a LUT at partial strength (for example, `60%` opacity) across hundreds of frames with zero per-pixel blending overhead, linearly blend the `33³` LUT entries toward the identity cube once before your loop:

```kirana
from kirana.buffers import alloc, get as buf_get, set as buf_set

def scale_lut_strength(lut, strength: float):
    s = 0.0 if strength < 0.0 else (1.0 if strength > 1.0 else strength)
    dim = 33
    out = alloc("f32", dim * dim * dim * 3)
    b = 0
    while b < dim:
        bf = float(b) / 32.0
        g = 0
        while g < dim:
            gf = float(g) / 32.0
            r = 0
            while r < dim:
                rf = float(r) / 32.0
                o = ((b * dim + g) * dim + r) * 3
                buf_set(out, o, rf + (buf_get(lut, o) - rf) * s)
                buf_set(out, o + 1, gf + (buf_get(lut, o + 1) - gf) * s)
                buf_set(out, o + 2, bf + (buf_get(lut, o + 2) - bf) * s)
                r = r + 1
            g = g + 1
        b = b + 1
    return out
```

Because tetrahedral interpolation is piecewise linear on each simplex, interpolating the lattice vertices toward the identity cube produces the exact same visual result as blending the post-LUT image with the pre-LUT image — while costing only one pass over `107,811` floats regardless of how many megapixels or photos you process.

## Generate a Procedural Split-Tone 33³ LUT in Pure KiranaLang

You can also synthesize domain-specific color cubes directly in memory (for example, cool shadows and golden highlights) with no external `.cube` file:

```kirana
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
                out_r = rf + 0.05 * lum - 0.03 * (1.0 - lum)
                out_g = gf + 0.01 * lum
                out_b = bf - 0.04 * lum + 0.05 * (1.0 - lum)
                o = ((b * dim + g) * dim + r) * 3
                buf_set(lut, o, out_r)
                buf_set(lut, o + 1, out_g)
                buf_set(lut, o + 2, out_b)
                r = r + 1
            g = g + 1
        b = b + 1
    return lut
```

## Chain Primary Corrections Before a Creative 3D-LUT

Always balance exposure, white balance, and highlight/shadow range *before* applying a creative film LUT. Applying a high-contrast print LUT to an underexposed or clipped frame amplifies color casts and crushes dark detail:

```kirana
ctx = create_image_context()
try:
    meta = ctx.probe_exif("wedding_reception.CR3")
    iso = meta["iso"] if meta.contains("iso") else 0

    ctx.decode("wedding_reception.CR3", 960)
    scene = ctx.analyze_scene(iso)

    # 1. Primary linear-light normalization (exposure, WB, shadows/highlights)
    ctx.apply_recipe({
        "exposure": scene["suggested_ev"],
        "shadows": scene["suggested_shadows"],
        "highlights": scene["suggested_highlights"],
        "temp": (scene["wb_r_gain"] - scene["wb_b_gain"]) * 0.40,
        "skin_polish": 0.20
    })

    # 2. Creative look via pre-scaled 33^3 tetrahedral 3D-LUT
    ctx.apply_lut3d(soft_lut)

    ctx.save_jpg("wedding_reception_graded.jpg", 94)
finally:
    ctx.close()
```

## Troubleshooting LUT Issues

- **`apply_lut3d()` returns `-2` (`"invalid 3D-LUT buffer"`)**: The buffer passed to `apply_lut3d()` is smaller than `431,244` bytes. Verify you allocated `alloc("f32", 33 * 33 * 33 * 3)` (not `bytes_alloc`).
- **Inverted red/blue channels**: Your `.cube` loader indexed B-fastest instead of R-fastest. Verify `((b * 33 + g) * 33 + r) * 3` — R must be the inner-most loop.
- **Posterized or clipped output**: Check whether your `.cube` file specifies `DOMAIN_MIN` / `DOMAIN_MAX` outside `0.0..1.0` or expects log-encoded input (such as S-Log3 or C-Log) rather than Rec. 709 / sRGB.

## Related Documentation

- Learn why 6-tetrahedra simplex interpolation avoids trilinear hue banding in [Linear Color Science and 3D-LUTs](../topics/linear-color-science-and-luts.md).
- Review every recipe key and built-in preset in the [Color Grading Parameters Reference](../reference/color-grading-parameters.md).
