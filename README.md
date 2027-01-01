# KiranaIMG — Native RAW/EXIF Parser, Perceptual Hashing & Linear-Light Studio Color Engine

[![Docs](https://img.shields.io/badge/docs-GitHub%20Pages-14b8a6.svg)](https://rvanveshana.github.io/kiranaimg/)
[![Sponsor: RV Anveshana](https://img.shields.io/badge/sponsor-RV%20Anveshana-8b5cf6.svg)](https://rvanveshana.com)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Color: Linear Light + 33^3 LUT](https://img.shields.io/badge/Color-Linear%20Light%20%2B%2033%C2%B3%20LUT-f59e0b.svg)](docs/tutorials/02-studio-color-grading.md)
[![Runtime: KiranaLang VM + AOT](https://img.shields.io/badge/KiranaLang-VM%20%2B%20Native%20AOT-10b981.svg)](https://rvanveshana.github.io/kiranalang/)

**Author:** Ravikirana Byadarahalli · **Sponsor:** [RV Anveshana](https://rvanveshana.com) · **[Online Documentation & API Reference](https://rvanveshana.github.io/kiranaimg/)**

![KiranaIMG Linear-Light Studio Grading on Hampi Vittala Temple, Karnataka](docs/assets/hampi_exposure_shadows.jpg)

**KiranaIMG** is a compact (~530 KB), zero-external-dependency native imaging engine built for **KiranaLang** and exposed through a compile-time-verified C ABI (`include/kiranaimg.h`) for C, C++, Python (`ctypes`), and Rust. It combines **bounded 256 KB camera RAW/EXIF inspection** (`CR3`, `CR2`, `NEF`, `ARW`, `DNG`, `RAF`, `ORF`, `RW2`), **SIMD area-averaged shrink-on-load decoding** with automatic EXIF orientation (`1..8`), **box-averaged `pHash64` / `dHash64` perceptual hashing**, **65,535 px ROI Tenengrad focus scoring**, **bilinear CLIP-normalized NCHW ONNX tensor export**, and a **LUT-accelerated linear-light Studio Color Grading + 33³ tetrahedral 3D-LUT + midtone clarity + frequency-separation skin polish engine**.

---

## First steps

New to KiranaIMG? Build the native library and run your first inspection and grading scripts in minutes:

- **Build, inspect EXIF, and generate thumbnails**: [Tutorial 1: Load, Inspect, and Generate Thumbnails](docs/tutorials/01-load-inspect-and-thumbnail.md)
- **Grade photos in linear light with recipes and looks**: [Tutorial 2: Studio Color Grading](docs/tutorials/02-studio-color-grading.md)
- **Quick build & test**:

```powershell
# Build ReleaseSafe native shared + static libraries (portable baseline CPU)
zig build -Doptimize=ReleaseSafe -Dcpu=baseline

# Run Zig core, parser, color science, and compile-time C-ABI verification tests
zig build test -Dcpu=baseline

# Run end-to-end KiranaLang test suite
kirana test

# Verify source file line-count budgets
./tools/check_src_sizes.ps1
```

### Quick Start (KiranaLang)

`create_image_context()` auto-discovers the native `kiranaimg` shared library via `kirana.ffi.open("kiranaimg")` (or `KIRANAIMG_LIB` when set). Reuse one `ImageContext` per worker loop and always release it in a `finally` block:

```kirana
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    meta = ctx.probe_exif("portrait.CR3")
    iso = meta["iso"] if meta.contains("iso") else 0

    ctx.decode("portrait.CR3", 960)
    phash = ctx.phash_hex()
    sharp = ctx.sharpness()
    scene = ctx.analyze_scene(iso)

    ctx.apply_recipe({
        "exposure": scene["suggested_ev"],
        "shadows": scene["suggested_shadows"],
        "highlights": scene["suggested_highlights"],
        "temp": 0.12,
        "clarity": 0.18,
        "vibrance": 0.14,
        "skin_polish": 0.22
    })
    ctx.save_jpg("portrait_studio.jpg", 94)
finally:
    ctx.close()
```

### Quick Start (C / C++ via `include/kiranaimg.h`)

All 27 exported functions in `src/c_api.zig` are verified 1:1 against `include/kiranaimg.h` at compile time during `zig build test`:

```c
#include "kiranaimg.h"
#include <stdio.h>

int main(void) {
    void* ctx = kimg_ctx_create();
    if (!ctx) return 1;

    printf("EXIF: %s\n", kimg_probe_json(ctx, "docs/assets/hampi_original.jpg"));
    if (kimg_decode(ctx, 960, "docs/assets/hampi_original.jpg") > 0) {
        kimg_apply_look(ctx, 85, "warm_film");
        kimg_save_jpg(ctx, 94, "hampi_graded.jpg");
    }

    kimg_ctx_destroy(ctx);
    return 0;
}
```

---

## Documentation

KiranaIMG's documentation is organized into four sections depending on what you need.

### Tutorials

Hands-on walkthroughs building real scripts with the bundled Hampi Vittala Temple reference frames:

- [Tutorial 1: Load, Inspect, and Generate Thumbnails](docs/tutorials/01-load-inspect-and-thumbnail.md) — Build the native library, probe EXIF without decoding pixels, decode at `960 px`, and write crisp `360 px` shrink-on-load thumbnails.
- [Tutorial 2: Studio Color Grading](docs/tutorials/02-studio-color-grading.md) — Step-by-step exposure, shadow/highlight recovery, golden-hour warmth, skin-safe vibrance, built-in looks, and automatic scene-metered grading.

### How-to guides

Task-oriented recipes for production photo pipelines, LUTs, vision telemetry, and multi-core throughput:

- [How to Extract RAW Previews and EXIF Metadata](docs/how-to/extract-raw-previews-and-exif.md) — Bounded 256 KB EXIF probing across `CR3`/`CR2`/`NEF`/`ARW`/`DNG`/`RAF`/`ORF`/`RW2`, sub-second burst sorting, recursive folder auditing, and auto-orientation.
- [How to Apply .cube 3D-LUTs](docs/how-to/apply-cube-3d-luts.md) — Parse 33×33×33 `.cube` files into R-fastest `kirana.buffers`, blend LUT opacity cleanly, build procedural split-tone cubes, and chain primary recipes before LUTs.
- [How to Compute Perceptual Hashes, Sharpness, and AI Tensors](docs/how-to/compute-phash-sharpness-and-tensors.md) — Deduplicate bursts with `pHash64`/`dHash64` + `KiranaVec`, score 65,535 px eye-ROI Tenengrad focus, inspect 1024-bin histograms, and export bilinear CLIP NCHW `f32` tensors for `KiranaONNX`.
- [How to Build High-Throughput Batch Pipelines](docs/how-to/build-high-throughput-batch-pipelines.md) — Scale across CPU cores with `kirana.tasks`, reuse per-worker `ImageContext` handles safely, keep memory flat, and tune worker counts.

### Topic guides

Architecture, color math, and binary container internals:

- [Architecture and Native Core](docs/topics/architecture-and-native-core.md) — Zig module layout, `ImgCtx` session state, zero-copy `kirana.buffers` exchange, safety guards, compile-time C-ABI verification, and C/Python integration.
- [Linear Color Science and 3D-LUTs](docs/topics/linear-color-science-and-luts.md) — Comptime IEC 61966-2-1 transfer tables, quadratic shadow/highlight masks, soft highlight shoulder, $O(1)$ midtone clarity, zero-smear frequency-separation skin polish, and 6-tetrahedra LUT math.
- [RAW Container Formats](docs/topics/raw-container-formats.md) — TIFF/IFD/SubIFD, Canon CR3 ISO-BMFF UUID verification, Fujifilm RAF positional EXIF reads, Olympus ORF, Panasonic RW2, and marker-aware full-file JPEG fallback scanning.

### Reference

Exact specifications for every API, parameter, EXIF key, metric, and C symbol:

- [ImageContext API Reference](docs/reference/image-context-api.md) — Every method on `ImageContext`, `create_image_context`, `load_native`, diagnostic strings, and all 27 verified `kimg_*` C-ABI functions.
- [Color Grading Parameters Reference](docs/reference/color-grading-parameters.md) — All 11 recipe dials (`exposure` through `strength` plus `"warmth"` alias), exact execution order, all 5 built-in look preset matrices, and 33³ LUT layout.
- [EXIF and Analysis Fields Reference](docs/reference/exif-and-analysis-fields.md) — All 14 `probe_exif()` keys, EXIF orientation `1..8` table, 10 `analyze_scene()` fields, `pHash64`/`dHash64` bit layouts, Tenengrad sharpness formula, histogram bins, and CLIP tensor normalization.

### API reference

Full module-by-module KDoc reference is generated directly from KEP-002 `##` comments in `lib/` and published on the **[KiranaIMG Docs Site](https://rvanveshana.github.io/kiranaimg/latest/api/kiranaimg/)**:

- `kiranaimg` — `ImageContext` (`__init__`, `version`, `last_error`, `probe_exif`, `decode`, `set_rgba`, `width`, `height`, `copy_rgba`, `to_tensor_f32`, `phash_hex`, `dhash_hex`, `sharpness`, `analyze_scene`, `histogram_rgba`, `apply_recipe`, `apply_lut3d`, `apply_look`, `save_png`, `save_jpg`, `close`) and `create_image_context`
- `kiranaimg.loader` — Cross-OS shared library resolver (`load_native`)

---

## Part of the KiranaLang Official Ecosystem

- [KiranaLang](https://github.com/rvanveshana/kiranalang) · [KiranaUI](https://github.com/rvanveshana/kiranaui) · [KiranaDB](https://github.com/rvanveshana/kiranadb) · [KiranaONNX](https://github.com/rvanveshana/kiranaonnx) · [KiranaVec](https://github.com/rvanveshana/kiranavec) · [kproc](https://github.com/rvanveshana/kproc)

---

## Sponsors & Support

**KiranaIMG** is free, open-source software maintained independently by **Ravikirana Byadarahalli** and licensed under the [MIT License](LICENSE).

| Tier | Sponsors | How to Sponsor |
| :--- | :--- | :--- |
| **Founding & Platinum** | **[RV Anveshana](https://rvanveshana.com)** — *Open-Source Systems & AI Research* | [Contact RV Anveshana](https://rvanveshana.com/contact/) *(corporate sponsorship, invoices & priority support)* |
| **Gold & Community Backers** | *Your name or company logo here!* | [Support via Razorpay (UPI / Card)](https://razorpay.me/@ravikiranabyadarahalli) |

## Contributing

Bug reports, camera format tests, performance improvements, and documentation refinements are welcome. See **[CONTRIBUTING.md](CONTRIBUTING.md)** to get started.
