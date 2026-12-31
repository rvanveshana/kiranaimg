# KiranaIMG — Native RAW/EXIF Parser, Perceptual Hashing & 16-Bit Studio Color Engine

[![Docs](https://img.shields.io/badge/docs-GitHub%20Pages-14b8a6.svg)](https://rvanveshana.github.io/kiranaimg/) [![Sponsor: RV Anveshana](https://img.shields.io/badge/sponsor-RV%20Anveshana-8b5cf6.svg)](https://rvanveshana.com)

**Author:** Ravikirana Byadarahalli · **Sponsor:** [RV Anveshana](https://rvanveshana.com) · **[Documentation & API Reference](https://rvanveshana.github.io/kiranaimg/)**

![KiranaIMG 16-Bit Studio Grading on Hampi Vittala Temple, Karnataka](docs/assets/hampi_exposure_shadows.jpg)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Color: 16-bit Linear + 33^3 LUT](https://img.shields.io/badge/Color-16--bit%20Linear%20%2B%2033%C2%B3%20LUT-f59e0b.svg)](docs/architecture.md)
[![Runtime: KiranaLang VM + AOT](https://img.shields.io/badge/KiranaLang-VM%20%2B%20Native%20AOT-10b981.svg)](https://rvanveshana.github.io/kiranalang/)

**KiranaIMG** is a compact (~528 KB), zero-external-dependency native imaging library built for **KiranaLang** (with a compact native core, reusable via C ABI) (and reusable via C ABI from Python, C, and Rust). It unifies **sub-millisecond universal RAW/EXIF extraction**, **shrink-on-load decoding**, **perceptual hashing & sharpness scoring**, **ONNX tensor preparation**, and a **16-bit linear-light Studio Color Grading + 33³ Tetrahedral 3D-LUT + Frequency-Separation skin retouch engine**.

---

## Why KiranaIMG?

| Capability | KiranaIMG | Pillow (PIL) | OpenCV | LibRaw + Pillow |
| :--- | :---: | :---: | :---: | :---: |
| **Single ~528 KB native library** | **Yes** | Multi-MB wheel | 60+ MB wheel | Multiple C++ libs |
| **Single-pass RAW preview + sub-second EXIF (CR3/CR2/NEF/ARW/DNG/RAF/ORF/RW2)** | **Built-in (<0.2 ms)** | No RAW | No RAW | Separate pipeline |
| **No 4 MB EXIF/preview scan truncation** | **Full-file fallback** | N/A | N/A | Slow full demosaic |
| **64-bit DCT `pHash` + `dHash` + Eye-ROI Tenengrad sharpness** | **Built-in** | External lib | Manual | Manual |
| **16-bit linear color grading + 33³ Tetrahedral 3D LUT + Skin Polish** | **Built-in** | 8-bit only | Manual | Manual |
| **Zero-copy `f32` NCHW ONNX letterbox tensor export** | **Built-in** | NumPy copy | NumPy copy | NumPy copy |

---

## Architecture Overview

```mermaid
flowchart LR
    File["RAW / JPEG / PNG File"] --> Parser["Single-Pass RAW & EXIF Parser"]
    Parser --> Meta["EXIF JSON (ISO, f-stop, focal, subsec, orientation)"]
    Parser --> Codec["Shrink-on-Load Decoder + Auto-Orientation"]
    Codec --> Vision["Analysis: pHash64, dHash64, Eye-ROI Sharpness, 4x256 Histogram, Scene EV/WB"]
    Codec --> Tensor["Zero-Copy f32 NCHW Letterbox Tensor -> KiranaONNX"]
    Codec --> Studio["16-bit Linear Color Studio: EV, Shadows/Highlights, 33^3 3D-LUT, Skin Polish"]
    Studio --> Out["RGBA Buffer (KiranaUI) or JPEG / PNG Export"]
```

---

## Quick Start

```kirana
from kiranaimg import create_image_context

ctx = create_image_context()
meta = ctx.probe_exif("portrait.CR3")
ctx.decode("portrait.CR3", 640)

phash = ctx.phash_hex()
sharp = ctx.sharpness()
scene = ctx.analyze_scene(meta["iso"])

ctx.apply_recipe({
    "exposure": scene["suggested_ev"],
    "shadows": scene["suggested_shadows"],
    "highlights": scene["suggested_highlights"],
    "vibrance": 0.14,
    "skin_polish": 0.22
})
ctx.save_jpg("portrait_studio.jpg", 94)
ctx.close()
```

---

## Documentation

| Guide | Description |
| :--- | :--- |
| [Architecture & Color Science](docs/architecture.md) | Single-pass RAW parser, shrink-on-load math, Tenengrad sharpness, 16-bit linear grading, tetrahedral 3D-LUTs |
| [Complete API Reference](https://rvanveshana.github.io/kiranaimg/latest/api/kiranaimg/) | Every `ImageContext` method, JSON schemas, buffer layouts, and C-ABI signatures |
| [Use Cases & Advantages](docs/use-cases-and-advantages.md) | Photo culling studios, local AI vision pipelines, batch RAW processors, and polyglot C-ABI reuse |

---

## Build & Test

```powershell
zig build -Doptimize=ReleaseFast
zig build test

$env:KIRANA_LIB_DIRS = "lib"
kirana run tests/kiranaimg_test.krn
```

---

## Part of the KiranaLang Official Ecosystem

- [KiranaLang](https://github.com/rvanveshana/kiranalang) · [KiranaUI](https://github.com/rvanveshana/kiranaui) · [KiranaDB](https://github.com/rvanveshana/kiranadb) · [KiranaONNX](https://github.com/rvanveshana/kiranaonnx) · [KiranaVec](https://github.com/rvanveshana/kiranavec) · [kproc](https://github.com/rvanveshana/kproc)

---

## Documentation, Author & Sponsor

- **Documentation & API Reference**: [https://rvanveshana.github.io/kiranaimg/](https://rvanveshana.github.io/kiranaimg/)
- **Author**: Ravikirana Byadarahalli
- **Sponsored by**: **[RV Anveshana](https://rvanveshana.com)** ([https://rvanveshana.com](https://rvanveshana.com))
- **License**: MIT
---

## Sponsors & Support

**KiranaIMG** is free, open-source software maintained independently by **Ravikirana Byadarahalli**. Sponsors receive visible logo, name, and link credit across our documentation sites, repository READMEs, and releases.

| Tier | Sponsors | How to Sponsor |
| :--- | :--- | :--- |
| **Founding & Platinum** | **[RV Anveshana](https://rvanveshana.com)** — *Open-Source Systems & AI Research* | [Contact RV Anveshana](https://rvanveshana.com/contact/) *(corporate sponsorship, invoices & priority support)* |
| **Gold & Community Backers** | *Your name or company logo here!* | [Support via Razorpay (UPI / Card)](https://razorpay.me/@ravikiranabyadarahalli) |

## Contributing

Contributions of every kind — bug fixes, new features, tests, benchmarks, documentation improvements, and examples — are warmly welcomed! See **[CONTRIBUTING.md](CONTRIBUTING.md)** to get started, or support the project for free by starring the repository and sharing your feedback.