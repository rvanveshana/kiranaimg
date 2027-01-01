# KiranaIMG — Native RAW/EXIF Parser, Perceptual Hashing & Linear-Light Studio Color Engine

[![Docs](https://img.shields.io/badge/docs-GitHub%20Pages-14b8a6.svg)](https://rvanveshana.github.io/kiranaimg/)
[![Sponsor: RV Anveshana](https://img.shields.io/badge/sponsor-RV%20Anveshana-8b5cf6.svg)](https://rvanveshana.com)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Color: Linear Light + 33^3 LUT](https://img.shields.io/badge/Color-Linear%20Light%20%2B%2033%C2%B3%20LUT-f59e0b.svg)](docs/studio-color-gallery.md)
[![Runtime: KiranaLang VM + AOT](https://img.shields.io/badge/KiranaLang-VM%20%2B%20Native%20AOT-10b981.svg)](https://rvanveshana.github.io/kiranalang/)

**Author:** Ravikirana Byadarahalli · **Sponsor:** [RV Anveshana](https://rvanveshana.com) · **[Documentation & API Reference](https://rvanveshana.github.io/kiranaimg/)**

![KiranaIMG Linear-Light Studio Grading on Hampi Vittala Temple, Karnataka](docs/assets/hampi_exposure_shadows.jpg)

**KiranaIMG** is a compact (~530 KB), zero-external-dependency native imaging engine built for **KiranaLang** and exposed through a compile-time-verified C ABI (`include/kiranaimg.h`) for C, Python (`ctypes`), and Rust. It unifies **bounded single-pass camera RAW/EXIF inspection**, **SIMD area-averaged shrink-on-load decoding**, **box-averaged perceptual hashing (`pHash64` / `dHash64`)**, **Eye-ROI Tenengrad focus sharpness up to 65,535 px**, **bilinear NCHW ONNX tensor preparation**, and a **LUT-accelerated linear-light Studio Color Grading + 33³ Tetrahedral 3D-LUT + Local Midtone Clarity + Frequency-Separation Skin Polish engine**.

---

## Why KiranaIMG?

| Capability | KiranaIMG | Pillow (PIL) | OpenCV | LibRaw + Pillow |
| :--- | :---: | :---: | :---: | :---: |
| **Single ~530 KB zero-dependency binary** | **Yes** | Multi-MB wheel | 60+ MB wheel | Multiple C++ libs |
| **Bounded 256 KB EXIF + full-file RAW preview fallback (`CR3`/`CR2`/`NEF`/`ARW`/`DNG`/`RAF`/`ORF`/`RW2`)** | **Built-in (<0.2 ms)** | No RAW | No RAW | Separate pipeline |
| **Full Unicode / UTF-8 file paths on Windows, Linux & macOS** | **Built-in (`CreateFileW` + `STBIW_WINDOWS_UTF8`)** | Partial | Locale-dependent | Platform-dependent |
| **Box-averaged `pHash64` (comptime DCT) + `dHash64` + 65,535 px ROI Tenengrad sharpness** | **Built-in** | External lib | Manual | Manual |
| **LUT-accelerated linear-light color grading, Clarity, 33³ Tetrahedral LUT & Skin Polish** | **Built-in** | 8-bit only | Manual | Manual |
| **Zero-copy bilinear `f32` NCHW ONNX letterbox tensor export** | **Built-in** | NumPy copy | NumPy copy | NumPy copy |

---

## Architecture Overview

```mermaid
flowchart LR
    File["RAW / JPEG / PNG / BMP<br/>(UTF-8 Paths)"] --> Parser["Bounded 256 KB RAW & EXIF Parser<br/>(Full-File Fallback, CR3 UUID Check)"]
    Parser --> Meta["14-Field UTF-8 EXIF JSON<br/>(make, model, iso, fnumber, subsec...)"]
    Parser --> Codec["Shrink-on-Load SIMD Decoder<br/>+ Auto EXIF Orientation (1..8)"]
    Codec --> Vision["Analysis: Box pHash64/dHash64,<br/>65,535px ROI Sharpness, Histogram, Scene EV/WB"]
    Codec --> Tensor["Bilinear Letterbox NCHW f32 Tensor<br/>-> KiranaONNX"]
    Codec --> Studio["Linear-Light Color Studio:<br/>Comptime LUTs, Clarity, 33^3 LUT, Skin Polish"]
    Studio --> Out["RGBA8 Buffer (KiranaUI)<br/>or UTF-8 JPEG / PNG Export"]
```

---

## Quick Start (KiranaLang)

`create_image_context()` automatically discovers the native `kiranaimg` shared library via `kirana.ffi.open("kiranaimg")` (or `KIRANAIMG_LIB` if set). Reuse one `ImageContext` across loops and always release it in a `finally` block:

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

Every exported symbol in `src/c_api.zig` is compile-time verified against `include/kiranaimg.h`:

```c
#include "kiranaimg.h"
#include <stdio.h>

int main(void) {
    void* ctx = kimg_ctx_create();
    if (!ctx) return 1;

    printf("EXIF: %s\n", kimg_probe_json(ctx, "hampi_original.jpg"));
    if (kimg_decode(ctx, 960, "hampi_original.jpg") > 0) {
        kimg_apply_look(ctx, 85, "warm_film");
        kimg_save_jpg(ctx, 94, "hampi_graded.jpg");
    }

    kimg_ctx_destroy(ctx);
    return 0;
}
```

---

## Documentation Guides

| Guide | Description |
| :--- | :--- |
| [Architecture & Color Science](docs/architecture.md) | Bounded RAW/EXIF parser, shrink-on-load math, comptime LUTs & DCT tables, clarity, tetrahedral 3D-LUTs, and compile-time C-ABI verification |
| [RAW & EXIF Engine](docs/raw-and-exif-engine.md) | All 11+ camera formats, Canon CR3 UUID verification, marker-aware JPEG scanning, 14-field EXIF schema, auto-orientation, and folder auditing |
| [Visual Studio Color Gallery](docs/studio-color-gallery.md) | Hampi Vittala Temple before/after visual gallery, linear-light math, all 11 recipe dials (`clarity`, `warmth` alias, `skin_polish`), 5 built-in looks, and 33³ LUTs |
| [Analysis, Hashing & AI Tensors](docs/analysis-hashing-and-ai-tensors.md) | Box-averaged `pHash64`/`dHash64`, 65,535 px Eye-ROI Tenengrad sharpness, 10-field scene metering, 1024-bin histograms, and bilinear ONNX tensors |
| [Batch Pipelines & Performance](docs/batch-pipelines-and-performance.md) | Deterministic `ImageContext` lifecycle, lock-free multi-core `kirana.tasks` ingestion, `kirana.ffi.open("kiranaimg")` discovery, and latency/RAM benchmarks |
| [Use Cases & Advantages](docs/use-cases-and-advantages.md) | Photo culling apps, offline semantic search, automated studio grading, and C / Python (`ctypes`) / Rust integration |
| [Complete API Reference](https://rvanveshana.github.io/kiranaimg/latest/api/kiranaimg/) | Generated KDoc reference for every `ImageContext` method, parameter, return type, and exception |

---

## Build & Test

Requires Zig `0.17.1+` and (for KiranaLang tests) the `kirana` toolchain:

```powershell
# Build ReleaseSafe native shared + static libraries (portable baseline CPU)
zig build -Doptimize=ReleaseSafe -Dcpu=baseline

# Run Zig core, parser, color science, and compile-time C-ABI verification tests
zig build test

# Run end-to-end KiranaLang test suite (UTF-8 paths, large ROI, tensors, UAF guards)
kirana test

# Verify source file line-count budgets
./tools/check_src_sizes.ps1
```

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

Contributions of every kind — bug fixes, camera format tests, performance improvements, and documentation refinements — are warmly welcomed! See **[CONTRIBUTING.md](CONTRIBUTING.md)** to get started.
