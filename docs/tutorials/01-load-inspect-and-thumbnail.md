# Tutorial 1: Load, Inspect, and Generate Thumbnails

Build a working KiranaIMG script that reads EXIF metadata without decoding pixels, decodes a photo with shrink-on-load, and writes a 360 px thumbnail.

By the end of this walkthrough, you will have built and verified the native `kiranaimg` shared library, inspected camera metadata with `probe_exif()`, decoded the Hampi Vittala Temple reference photograph at loupe and thumbnail resolutions, and verified clean deterministic memory teardown.

## Prerequisites

- Zig `0.17.1` or newer (to build the native `kiranaimg` shared library).
- The `kirana` toolchain on your `PATH`.
- A checkout of `kiranaimg` (which already ships the Hampi reference images under `docs/assets/`).

## Step 1: Build the Native Shared Library

KiranaIMG compiles its Zig imaging kernel (`src/`) and vendored `stb_image` / `stb_image_write` codecs into a single ~530 KB shared library (`kiranaimg.dll` on Windows, `libkiranaimg.so` on Linux, `libkiranaimg.dylib` on macOS). Build it from the repository root:

```powershell
zig build -Doptimize=ReleaseSafe -Dcpu=baseline
zig build test -Dcpu=baseline
```

Expected output:

```text
All 5 tests passed.
```

The compiled shared library is placed in `zig-out/bin/` (Windows) or `zig-out/lib/` (Linux/macOS), where `create_image_context()` finds it automatically via `kirana.ffi.open("kiranaimg")`.

## Step 2: Inspect EXIF Metadata Without Decoding Pixels

Create a script named `inspect_and_thumb.krn`. Start by opening an `ImageContext`, probing a file's headers with `probe_exif()`, and checking the returned dictionary before decoding a single pixel:

```kirana
# kirana: language=en
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    print("KiranaIMG version:", ctx.version())

    path = "docs/assets/hampi_original.jpg"
    meta = ctx.probe_exif(path)
    if meta.contains("format"):
        print("Format:     ", meta["format"])
        print("Dimensions: ", meta["width"], "x", meta["height"])
        print("Orientation:", meta["orientation"])
        print("Camera:     ", meta["make"], meta["model"])
        print("Exposure:   ", meta["exposure_s"], "s | f/", meta["fnumber"], "| ISO", meta["iso"])
        print("Preview:    ", meta["preview_len"], "bytes @ offset", meta["preview_offset"])
    else:
        print("Probe failed:", ctx.last_error())
finally:
    ctx.close()
```

Run it with `kirana run inspect_and_thumb.krn`. Expected output on the bundled JPEG:

```text
KiranaIMG version: 0.1.0
Format:      jpeg
Dimensions:  960 x 540
Orientation: 1
Camera:       
Exposure:    0 s | f/ 0 | ISO 0
Preview:     ... bytes @ offset 0
```

When run against a camera RAW file (such as a Canon `.CR3`, Nikon `.NEF`, Sony `.ARW`, or Fujifilm `.RAF`), `probe_exif()` reads only the first 256 KB header prefix (falling back to a full-file scan only if EXIF or the embedded preview sits later in the file) and populates `make`, `model`, `datetime`, `subsec`, `iso`, `fnumber`, `exposure_s`, `focal_mm`, `preview_offset`, and `preview_len`.

## Step 3: Decode at Loupe Resolution (`960 px`) and Inspect Quality

Extend the script to decode the image into the context's active RGBA8 surface with `decode(path, 960)`. Passing `max_dim = 960` caps the longest edge at 960 pixels using SIMD area-averaged downsampling and automatically applies EXIF orientation (`1..8`):

```kirana
# kirana: language=en
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    path = "docs/assets/hampi_original.jpg"
    nbytes = ctx.decode(path, 960)
    print("Decoded:", ctx.width(), "x", ctx.height(), "| RGBA8 bytes:", nbytes)
    print("pHash64:", ctx.phash_hex())
    print("dHash64:", ctx.dhash_hex())
    print("Sharpness (0..1):", ctx.sharpness())

    scene = ctx.analyze_scene(0)
    print("Mean luma:", scene["mean_luma"], "| Suggested EV:", scene["suggested_ev"])
finally:
    ctx.close()
```

Expected output:

```text
Decoded: 960 x 540 | RGBA8 bytes: 2073600
pHash64: <16-char lowercase hex>
dHash64: <16-char lowercase hex>
Sharpness (0..1): <float in 0.0..1.0>
Mean luma: <float in 0.0..1.0> | Suggested EV: <float in -0.85..0.95>
```

At `960 × 540`, the working RGBA8 buffer occupies `960 × 540 × 4 = 2,073,600` bytes (~2.0 MB). Here is the reference `960 × 540` frame:

![Original Hampi Vittala Temple Reference (960x540)](assets/hampi_original.jpg)

## Step 4: Generate a Crisp 360 px Shrink-on-Load Thumbnail

Now reuse the same `ImageContext` to decode the image directly at `max_dim = 360` and export a compact JPEG thumbnail at quality `88`:

```kirana
# kirana: language=en
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    src = "docs/assets/hampi_original.jpg"
    ctx.decode(src, 360)
    print("Thumbnail dimensions:", ctx.width(), "x", ctx.height())

    rc = ctx.save_jpg("hampi_thumb_360_out.jpg", 88)
    if rc != 0:
        print("Save failed:", ctx.last_error())
    else:
        print("Saved hampi_thumb_360_out.jpg successfully.")
finally:
    ctx.close()
```

Expected output:

```text
Thumbnail dimensions: 360 x 203
Saved hampi_thumb_360_out.jpg successfully.
```

The resulting 360 px thumbnail uses an area-averaged box filter (`resizeAreaRgba` in `src/codec.zig`) rather than nearest-neighbor skipping, so fine temple stonework stays clean without moire aliasing:

![KiranaIMG Shrink-on-Load 360px Gallery Thumbnail](assets/hampi_thumb_360.jpg)

## Step 5: Verify UTF-8 Paths and Closed-Handle Safety

KiranaIMG uses `CreateFileW` (via Zig's `std.Io`) for file reads and `STBIW_WINDOWS_UTF8` for PNG/JPEG writes on Windows, alongside native UTF-8 paths on Linux and macOS. You can save directly to international filenames such as `"ಹಂಪಿ_ಥಂಬ್.jpg"` without locale conversion.

Always release `ImageContext` inside a `finally` block:

- Calling `ctx.close()` frees the native pixel surface, JSON scratch buffer, and I/O backend deterministically.
- Calling `ctx.close()` a second time is a safe no-op.
- Calling any operational method (such as `ctx.width()` or `ctx.decode()`) after `ctx.close()` raises `"KiranaIMG: ImageContext is closed"` instead of touching freed native memory.

## Next Steps

- Continue to [Tutorial 2: Studio Color Grading](../tutorials/02-studio-color-grading.md) to apply linear-light exposure, shadow/highlight recovery, vibrance, clarity, and 3D-LUT looks.
- Read [How to Extract RAW Previews and EXIF](../how-to/extract-raw-previews-and-exif.md) to scan entire folders of `.CR3`, `.NEF`, `.ARW`, and `.RAF` camera files.
- Consult the [ImageContext API Reference](../reference/image-context-api.md) for every method signature and error contract.
