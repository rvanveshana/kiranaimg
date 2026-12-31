# KiranaIMG Use Cases, Advantages & Polyglot C-ABI Integration

**KiranaIMG** was engineered specifically for **KiranaLang** desktop, CLI, and server applications that need studio-grade RAW imaging, fast visual deduplication, and local AI tensor preparation without shipping multi-hundred-megabyte native dependencies. Because its C header (`include/kiranaimg.h`) is verified 1:1 against the compiled shared library at test time, the exact same binary also plugs cleanly into C, C++, Python, and Rust projects.

---

## Key Advantages in Production

| Advantage | Why It Matters in Production |
| :--- | :--- |
| **Single ~530 KB Native Binary** | Replaces Pillow + OpenCV + LibRaw + ExifTool with one self-contained shared library — zero transitive DLL hell and tiny standalone installers. |
| **Bounded Probing + Multi-Vendor RAW Support** | Reads only `256 KB` for standard EXIF probing while still handling `CR3`, `CR2`, `NEF`, `ARW`, `DNG`, `RAF`, `ORF`, and `RW2` embedded previews beyond 4 MB via marker-aware scanning. |
| **Cross-Platform UTF-8 Path Safety** | Uses `CreateFileW` (`std.Io`) and `STBIW_WINDOWS_UTF8` on Windows alongside native UTF-8 on Linux and macOS — international filenames work everywhere out of the box. |
| **LUT-Accelerated Linear Color Science** | Comptime IEC sRGB LUTs, real local midtone `clarity`, zero-smear frequency-separation `skin_polish`, 5 built-in looks, and 33³ tetrahedral 3D-LUTs deliver studio grading in `< 3 ms` at loupe resolution. |
| **Zero-Copy Ecosystem Integration** | Writes directly into `kirana.buffers` for **KiranaONNX** (`to_tensor_f32`), **KiranaUI** (`copy_rgba` → `upload_rgba`), **KiranaVec** (`phash_hex` / histogram vectors), and **KiranaDB** (`BlobCache`). |
| **True Multi-Core Scaling (No GIL)** | Per-worker `ImageContext` instances execute completely lock-free across OS threads with `kirana.tasks`, sustaining flat memory across 10,000+ photos. |
| **Compile-Time-Verified C ABI** | `include/kiranaimg.h` is checked against `src/c_api.zig` during `zig build test`, making signature drift impossible for C, Python (`ctypes`), or Rust consumers. |

---

## Ideal Use Cases

### 1. High-Speed Wedding & Event Photo Culling Apps
Ingest 5,000+ mixed Canon/Sony/Nikon RAW files in seconds using [RAW & EXIF Engine](raw-and-exif-engine.md) and `kirana.tasks` workers:
- Extract `datetime` + `subsec` and box-averaged `phash_hex()` to cluster burst sequences with **KiranaVec**.
- Rank keeper frames automatically using 65,535 px Eye-ROI `sharpness(x, y, w, h)` and `analyze_scene()`.
- Stream `480 px` RGBA frames into **KiranaDB** `BlobCache` and **KiranaUI** `ImageViewport` for instant 60 fps browsing.

### 2. Offline AI Semantic Search & Smart Albums
Pair `KiranaIMG.to_tensor_f32(224)` (bilinear aspect-preserving letterbox + CLIP normalization) with **[KiranaONNX](https://rvanveshana.github.io/kiranaonnx/)** (`mobileclip_s2_image` / `scrfd_2_5g`) and **[KiranaVec](https://rvanveshana.github.io/kiranavec/)** to build 100% private, offline natural-language photo search and people albums with zero cloud upload costs. See [Analysis, Hashing & AI Tensors](analysis-hashing-and-ai-tensors.md).

### 3. Automated Studio Grading & E-Commerce Asset Pipelines
Standardize lighting across thousands of product or portrait shoots using `analyze_scene()` auto-exposure/WB recipes, midtone `clarity`, brand-consistent `33×33×33` `.cube` 3D-LUTs via `apply_lut3d()`, and multi-resolution JPEG/PNG exports. See the [Visual Studio Color Gallery](studio-color-gallery.md) and [Batch Pipelines & Performance](batch-pipelines-and-performance.md).

### 4. Lightweight CLI Tools & Server Microservices
Compile standalone KiranaLang Native AOT binaries that validate uploaded images (bounded by 512 MB file and 65,536 px dimension guards), inspect EXIF headers, generate responsive thumbnails via shrink-on-load, and deduplicate user media using `phash_hex()` / `dhash_hex()` with a sub-25 MB RAM footprint.

---

## Using KiranaIMG from Python (`ctypes`)

Every signature in `include/kiranaimg.h` is plain C ABI — here is a complete Python `ctypes` example matching the verified signatures:

```python
import ctypes, json

lib = ctypes.CDLL("./kiranaimg.dll")  # or "./libkiranaimg.so" / "./libkiranaimg.dylib"

lib.kimg_ctx_create.restype = ctypes.c_void_p
lib.kimg_ctx_destroy.argtypes = [ctypes.c_void_p]
lib.kimg_probe_json.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
lib.kimg_probe_json.restype = ctypes.c_char_p
lib.kimg_decode.argtypes = [ctypes.c_void_p, ctypes.c_int64, ctypes.c_char_p]
lib.kimg_decode.restype = ctypes.c_int64
lib.kimg_apply_look.argtypes = [ctypes.c_void_p, ctypes.c_int64, ctypes.c_char_p]
lib.kimg_apply_look.restype = ctypes.c_int64
lib.kimg_save_jpg.argtypes = [ctypes.c_void_p, ctypes.c_int64, ctypes.c_char_p]
lib.kimg_save_jpg.restype = ctypes.c_int64

ctx = lib.kimg_ctx_create()
try:
    meta = json.loads(lib.kimg_probe_json(ctx, b"hampi_original.jpg").decode("utf-8"))
    print("Detected:", meta["format"], meta["width"], "x", meta["height"])
    if lib.kimg_decode(ctx, 960, b"hampi_original.jpg") > 0:
        lib.kimg_apply_look(ctx, 85, b"warm_film")
        lib.kimg_save_jpg(ctx, 94, b"hampi_python_out.jpg")
finally:
    lib.kimg_ctx_destroy(ctx)
```
