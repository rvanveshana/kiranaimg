# KiranaIMG Use Cases & Advantages

**KiranaIMG** was engineered specifically for **KiranaLang** desktop, CLI, and server applications that need studio-grade RAW imaging, fast visual deduplication, and local AI tensor preparation without shipping multi-hundred-megabyte native dependencies.

---

## Key Advantages for KiranaLang Developers

| Advantage | Why It Matters in Production |
| :--- | :--- |
| **Single ~528 KB Native Binary** | Replaces Pillow + OpenCV + LibRaw + ExifTool with one self-contained shared library—zero transitive DLL hell and tiny AOT installers. |
| **Real-World Multi-Vendor RAW Support** | Extracts EXIF metadata and full-resolution embedded previews from `CR3`, `CR2`, `NEF`, `ARW`, `DNG`, `RAF`, `ORF`, and `RW2` in `< 0.2 ms` with **no 4 MB truncation cap**. |
| **Linear-Light Color Science & 33³ Tetrahedral LUTs** | Eliminates 8-bit sRGB shadow muddiness, harsh highlight clipping, and trilinear LUT banding; includes 5 built-in looks and frequency-separation skin polish. |
| **Zero-Copy Ecosystem Integration** | Writes directly into `kirana.buffers` for **KiranaONNX** (`to_tensor_f32`), **KiranaUI** (`copy_rgba` → `upload_rgba`), **KiranaVec** (`phash_hex` / histogram vectors), and **KiranaDB** (`BlobCache`). |
| **True Multi-Core Scaling (No GIL)** | Per-worker `ImageContext` instances execute completely lock-free across OS threads with `kirana.tasks`, sustaining flat memory across 10,000+ photos. |
| **Standard C-ABI Portability** | First-class KiranaLang API (`kiranaimg.krn`) backed by a clean C header (`include/kiranaimg.h`) usable from C, Python (`ctypes`), or Rust. |

---

## Ideal Use Cases

### 1. High-Speed Wedding & Event Photo Culling Apps
Ingest 5,000+ mixed Canon/Sony/Nikon RAW files in seconds using [RAW & EXIF Engine](raw-and-exif-engine.md) and `kirana.tasks` workers:
- Extract `datetime` + `subsec` and `phash_hex()` to cluster burst sequences with **KiranaVec**.
- Rank keeper frames automatically using Eye-ROI `sharpness(x, y, w, h)` and `analyze_scene()`.
- Stream `480px` RGBA frames into **KiranaDB** `BlobCache` and **KiranaUI** `ImageViewport` for instant 60 fps browsing.

### 2. Offline AI Semantic Search & Smart Albums
Pair `KiranaIMG.to_tensor_f32(224)` with **[KiranaONNX](https://rvanveshana.github.io/kiranaonnx/)** (`mobileclip_s2_image` / `scrfd_2_5g`) and **[KiranaVec](https://rvanveshana.github.io/kiranavec/)** to build 100% private, offline natural-language photo search and people albums with zero cloud upload costs. See [Analysis, Hashing & AI Tensors](analysis-hashing-and-ai-tensors.md).

### 3. Automated Studio Grading & E-Commerce Asset Pipelines
Standardize lighting across thousands of product or portrait shoots using `analyze_scene()` auto-exposure/WB recipes, brand-consistent `33×33×33` `.cube` 3D-LUTs via `apply_lut3d()`, and multi-resolution JPEG/PNG exports. See the [Visual Studio Color Gallery](studio-color-gallery.md) and [Batch Pipelines & Performance](batch-pipelines-and-performance.md).

### 4. Lightweight CLI Tools & Server Microservices
Compile standalone KiranaLang Native AOT binaries that validate uploaded images, strip/inspect EXIF headers, generate responsive thumbnails via shrink-on-load, and deduplicate user media using `phash_hex()` / `dhash_hex()` with a sub-25 MB RAM footprint.
