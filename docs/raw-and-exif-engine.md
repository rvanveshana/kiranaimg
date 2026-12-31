# RAW & EXIF Engine: Formats, Single-Pass Metadata & Shrink-on-Load

**KiranaIMG** gives **KiranaLang** applications a native, zero-external-dependency RAW and EXIF engine built for high-volume photography workflows, digital asset managers (DAM), and local AI vision pipelines. In a single ~528 KB shared library, `ImageContext` parses camera metadata across 11+ RAW and raster formats in **under 0.2 ms**, extracts embedded full-resolution previews with **zero 4 MB scan truncation**, applies **automatic EXIF orientation (`1..8`)**, and downsamples directly on decode via **shrink-on-load** so indexing thousands of 50 MP frames never spikes RAM.

```mermaid
flowchart LR
    Disk["RAW / JPEG / PNG / BMP File"] --> Probe["probe_exif(path)<br/>Single-Pass Header & IFD Parser"]
    Probe --> Dict["14-Field EXIF Dict<br/>make, model, iso, fnumber, subsec..."]
    Disk --> Decode["decode(path, max_dim)"]
    Decode --> Extract["Embedded Preview Locator<br/>(CR3 PRVW / TIFF IFD / RAF / Full-File Fallback)"]
    Extract --> Resize["SIMD Area-Averaged Shrink-on-Load"]
    Resize --> Orient["Auto EXIF Orientation (1..8)"]
    Orient --> Surface["Active RGBA8 Surface in ImageContext"]
```

---

## 1. Supported Formats & Container Parsers

Unlike general-purpose image libraries that require separate `LibRaw`, `ExifTool`, and `Pillow` installations, KiranaIMG inspects container headers natively in a single pass (`src/raw_parser.zig`):

| Format / Extension | Container Architecture | `meta["format"]` Value | Metadata & Preview Strategy |
| :--- | :--- | :---: | :--- |
| **Canon `.CR3`** | ISO-BMFF (`ftyp` + `crx `) | `"cr3"` | Walks `moov`/`trak`/`mdia`/`minf` and Canon `uuid` boxes to parse `CMT1`/`CMT2` TIFF EXIF and `PRVW` JPEG previews |
| **Canon `.CR2`** | TIFF / IFD / SubIFD | `"tiff_raw"` | Parses IFD0/ExifIFD/SubIFD tags (`0x0111`/`0x0117` strips & `0x0201`/`0x0202` JPEG interchange) |
| **Nikon `.NEF`** | TIFF / IFD / SubIFD | `"tiff_raw"` | Walks SubIFD arrays (`0x014A`) to locate full-resolution embedded JPEG preview + ExifIFD |
| **Sony `.ARW`** | TIFF / IFD / SubIFD | `"tiff_raw"` | Parses TIFF little-endian IFD chains and selects largest valid JPEG preview |
| **Adobe `.DNG`** | TIFF / IFD / SubIFD | `"tiff_raw"` | Standard DNG TIFF/EP IFD + SubIFD extraction with full-file preview fallback |
| **Fujifilm `.RAF`** | Proprietary RAF Header | `"raf"` | Reads magic `"FUJIFILMCCD-RAW "`, extracts big-endian preview offset (`byte 84`) and length (`byte 88`), then parses embedded JPEG APP1 EXIF |
| **Olympus `.ORF`** | Olympus TIFF (`0x4F52` / `0x5352`) | `"orf"` | Recognizes Olympus TIFF magic numbers alongside standard TIFF `42`, extracts IFDs + largest embedded preview |
| **Panasonic `.RW2`** | Panasonic TIFF (`0x0055`) | `"rw2"` | Recognizes RW2 magic `0x0055` and Panasonic `JpgFromRaw` tag (`0x002E`) |
| **JPEG (`.JPG`, `.JPEG`)** | JFIF / EXIF APP1 (`0xFFE1`) | `"jpeg"` | Scans up to 256 KB of markers for `Exif\0\0` APP1 TIFF blocks and SOF0/SOF2 (`0xC0`/`0xC2`) dimensions |
| **PNG (`.PNG`)** | PNG IHDR Chunk | `"png"` | Reads big-endian `width` (`byte 16`) and `height` (`byte 20`) directly from the IHDR header |
| **BMP (`.BMP`)** | Windows Bitmap | `"unknown"` | Decoded directly through the native codec into RGBA8 |
| **Other TIFF/ISO-BMFF RAWs** | `.PEF`, `.SRW`, `.HEIC`, `.AVIF` | `"tiff_raw"` / `"isobmff"` | Parsed by the generic TIFF IFD or ISO-BMFF walker; falls back to full-file JPEG SOI/EOI scan for embedded previews |

### Why "Zero 4 MB Cap" Matters on Modern Mirrorless Bodies

Many lightweight EXIF parsers only scan the first 2–4 MB of a RAW file to save I/O. On modern 45–61 MP mirrorless cameras (Canon R5, Sony A7R V, Nikon Z8), the high-resolution embedded JPEG preview frequently starts **past the 4 MB mark**, causing truncated parsers to either fail or grab a blurry 160×120 EXIF thumbnail.

KiranaIMG solves this in two stages:
1. **Structured Container Walk**: Follows exact IFD/SubIFD offsets, CR3 `PRVW` boxes, RAF offset tables, and RW2 `0x002E` tags—tracking the **largest** valid JPEG (`0xFFD8`) preview found.
2. **Full-File Fallback Scanner**: If a vendor places a preview outside standard tags, KiranaIMG scans the entire file buffer (up to 512 MB) for valid JPEG SOI/EOI segments (`0xFFD8FF` .. `0xFFD9`), explicitly skipping tiny `< 16 KB` thumbnails so you always get the crisp, full-size camera preview.

---

## 2. Single-Pass EXIF Inspection (`probe_exif`)

Calling `ctx.probe_exif(path)` extracts camera and exposure metadata **without decoding pixels**, making it ideal for instant catalog ingestion, lens analytics, and chronological sorting.

```kirana
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    meta = ctx.probe_exif("shoot/IMG_4821.CR3")
    if meta.contains("format"):
        print("Format:      ", meta["format"])
        print("Camera:      ", meta["make"], meta["model"])
        print("Captured:    ", meta["datetime"], "." + meta["subsec"])
        print("Exposure:    ", meta["exposure_s"], "s | f/", meta["fnumber"], "| ISO", meta["iso"])
        print("Focal Length:", meta["focal_mm"], "mm")
        print("Dimensions:  ", meta["width"], "x", meta["height"], "| Orientation:", meta["orientation"])
        print("Preview:     ", meta["preview_len"], "bytes @ offset", meta["preview_offset"])
finally:
    ctx.close()
```

### Complete EXIF Dictionary Field Reference

Every successful `ctx.probe_exif(path)` call returns a KiranaLang `dict` with these **14 exact keys** (if the file cannot be read, `{}` is returned and `ctx.last_error()` records the diagnostic message):

| Key | Kirana Type | EXIF / TIFF Source Tag | Description & Default |
| :--- | :---: | :--- | :--- |
| `"format"` | `str` | Magic bytes / `ftyp` | Detected container: `"jpeg"`, `"png"`, `"raf"`, `"cr3"`, `"isobmff"`, `"rw2"`, `"orf"`, `"tiff_raw"`, or `"unknown"` |
| `"make"` | `str` | `0x010F` (`Make`) | Camera manufacturer string (trimmed, up to 64 bytes; `""` if absent) |
| `"model"` | `str` | `0x0110` (`Model`) | Camera body model string (trimmed, up to 64 bytes; `""` if absent) |
| `"datetime"` | `str` | `0x9003` (`DateTimeOriginal`) or `0x0132` (`DateTime`) | Capture timestamp string, typically `"YYYY:MM:DD HH:MM:SS"` (`""` if absent) |
| `"subsec"` | `str` | `0x9291` (`SubSecTimeOriginal`) | Sub-second fraction digits (e.g., `"42"` for `.42s`) for exact burst ordering (`""` if absent) |
| `"orientation"` | `int` | `0x0112` (`Orientation`) | EXIF orientation code `1`–`8` (defaults to `1` = upright) |
| `"iso"` | `int` | `0x8827` (`ISOSpeedRatings`) | Camera ISO sensitivity (e.g., `100`, `3200`; `0` if absent) |
| `"fnumber"` | `float` | `0x829D` (`FNumber`) | Lens aperture f-stop rational rounded to 2 decimals (e.g., `1.8`, `2.8`; `0.0` if absent) |
| `"exposure_s"` | `float` | `0x829A` (`ExposureTime`) | Shutter duration in seconds (e.g., `0.001000` for `1/1000s`; `0.0` if absent) |
| `"focal_mm"` | `float` | `0x920A` (`FocalLength`) | Lens focal length in millimeters (e.g., `85.0`; `0.0` if absent) |
| `"width"` | `int` | `0x0100` / SOF / PNG IHDR | Reported sensor or image width in pixels (`0` if not in headers) |
| `"height"` | `int` | `0x0101` / SOF / PNG IHDR | Reported sensor or image height in pixels (`0` if not in headers) |
| `"preview_offset"` | `int` | `PRVW` / `0x0201` / `0x0111` / `0x002E` / RAF | Byte offset of the embedded JPEG preview (`0` for standard JPEGs) |
| `"preview_len"` | `int` | `PRVW` / `0x0202` / `0x0117` / RAF | Byte length of the embedded JPEG preview (`0` if none embedded) |

> [!TIP]
> **Sub-second burst accuracy**: Professional cameras shoot 10–30 frames per second, meaning 20+ consecutive photos share the exact same `datetime` second (`"2026:03:15 17:42:08"`). Combine `meta["datetime"]` with `meta["subsec"]` to sort burst sequences deterministically before running perceptual deduplication or temporal clustering.

---

## 3. Automatic EXIF Orientation (`1..8`)

Cameras store portrait shots horizontally in the sensor buffer and write an EXIF orientation tag (`0x0112`) indicating how viewers should rotate or mirror the image.

`ctx.decode(path, max_dim)` **automatically** normalizes all 8 EXIF orientation states right after shrink-on-load resizing—so `ctx.width()`, `ctx.height()`, `ctx.copy_rgba()`, `ctx.sharpness()`, and `ctx.to_tensor_f32()` always operate on upright pixels:

| EXIF Orientation | Camera Transform | Dimensions Swapped? |
| :---: | :--- | :---: |
| `1` | Normal (0°, no flip) | No |
| `2` | Horizontal mirror | No |
| `3` | Rotate 180° | No |
| `4` | Vertical mirror | No |
| `5` | Transpose (mirror + rotate 90° CCW) | **Yes** (`w ↔ h`) |
| `6` | Rotate 90° CW (standard vertical grip) | **Yes** (`w ↔ h`) |
| `7` | Transverse (mirror + rotate 90° CW) | **Yes** (`w ↔ h`) |
| `8` | Rotate 270° CW / 90° CCW | **Yes** (`w ↔ h`) |

Because KiranaIMG applies shrink-on-load **before** rotating pixels, rotating a `480px` thumbnail moves **100× fewer bytes** than rotating a full 50 MP buffer first.

---

## 4. Shrink-on-Load Decoding & Memory Math

Passing `max_dim > 0` to `ctx.decode(path, max_dim)` scales the longest edge to `max_dim` while preserving exact aspect ratio using a SIMD-accelerated (`@Vector(4, u32)`) area-averaging box filter—eliminating the aliasing/moiré artifacts of naive nearest-neighbor thumbnails. Pass `max_dim = 0` only when exporting full-resolution masters.

### Working Surface Memory Formula

$$\text{Surface RAM (bytes)} = W_{\text{out}} \times H_{\text{out}} \times 4 \text{ (RGBA8)}$$

For a standard `3:2` camera frame (`8192 × 5464`, 44.8 MP RAW preview):

| Workflow Stage | `max_dim` | Output Resolution | Working RGBA Surface | Savings vs Full-Res |
| :--- | :---: | :---: | :---: | :---: |
| **ONNX Vision Tensor Input** | `256` | `256 × 171` | **175 KB** | **1,024× smaller** |
| **Gallery Grid Thumbnail** | `360` | `360 × 240` | **345 KB** | **518× smaller** |
| **Culling / Analysis / Burst Hash** | `480` | `480 × 320` | **614 KB** | **291× smaller** |
| **Fast Loupe Preview** | `960` | `960 × 640` | **2.46 MB** | **73× smaller** |
| **Retina / 4K Split-Screen Loupe** | `1280` | `1280 × 853` | **4.37 MB** | **41× smaller** |
| **Full-Resolution Studio Export** | `0` | `8192 × 5464` | **179.0 MB** | `1×` (native) |

> [!NOTE]
> Keeping `max_dim = 480` during initial folder ingestion lets a single `ImageContext` inspect **1,000+ RAW images** while holding under **1 MB** of persistent RGBA pixel memory between frames.

---

## 5. Scanning 1,000+ RAW Folders in KiranaLang

Here is a complete, runnable KiranaLang utility that recursively scans nested wedding or wildlife photography directories, extracts EXIF metadata in sub-millisecond time without decoding pixels, summarizes camera bodies and high-ISO frames, and flags RAW files ready for batch processing.

```kirana
# kirana: language=en
# raw_folder_audit.krn — High-speed recursive RAW & EXIF metadata scanner.

from kirana.path import exists, is_dir, list_dir, path_join, extension
from kirana.time import now_ms
from kiranaimg import create_image_context

RAW_EXTS = [".cr3", ".cr2", ".nef", ".arw", ".dng", ".raf", ".orf", ".rw2", ".jpg", ".jpeg", ".png", ".bmp"]

def is_supported_image(name: str) -> bool:
    ext = extension(name).lower()
    for allowed in RAW_EXTS:
        if ext == allowed:
            return true
    return false

def collect_photos(root_dir: str, depth: int, max_depth: int, out: list):
    if not exists(root_dir):
        return none
    entries = []
    try:
        entries = list_dir(root_dir)
    except:
        return none
    for entry in entries:
        full = path_join(root_dir, entry)
        if is_dir(full):
            if depth < max_depth:
                collect_photos(full, depth + 1, max_depth, out)
        elif is_supported_image(entry):
            out.append(full)
    return none

def audit_shoot_folder(folder: str):
    t0 = now_ms()
    files = []
    collect_photos(folder, 0, 6, files)
    print("Discovered", files.length(), "image files in", now_ms() - t0, "ms")

    ctx = create_image_context()
    cameras = {}
    formats = {}
    high_iso_count = 0
    portrait_count = 0
    probed = 0
    errors = 0

    t1 = now_ms()
    try:
        for fpath in files:
            meta = ctx.probe_exif(fpath)
            if not meta.contains("format"):
                errors = errors + 1
                continue
            probed = probed + 1

            fmt = meta["format"]
            formats[fmt] = (formats[fmt] + 1) if formats.contains(fmt) else 1

            model = meta["model"] if meta["model"] != "" else "Unknown Camera"
            cameras[model] = (cameras[model] + 1) if cameras.contains(model) else 1

            if meta["iso"] >= 3200:
                high_iso_count = high_iso_count + 1
            if meta["orientation"] >= 5 and meta["orientation"] <= 8:
                portrait_count = portrait_count + 1
    finally:
        ctx.close()

    elapsed = now_ms() - t1
    print("Probed", probed, "files in", elapsed, "ms (errors:", errors, ")")
    print("Formats:", formats)
    print("Cameras:", cameras)
    print("High-ISO (>= 3200):", high_iso_count, "| Portrait-oriented:", portrait_count)

audit_shoot_folder("D:/Shoots/Hampi_2026")
```

### Next Steps

- Apply non-destructive 16-bit linear studio grading & 3D-LUTs in the [Visual Studio Color Gallery](studio-color-gallery.md).
- Compute perceptual hashes, eye-ROI sharpness, and ONNX tensors in [Analysis, Hashing & AI Tensors](analysis-hashing-and-ai-tensors.md).
- Scale ingestion across CPU cores with `kirana.tasks` in [Batch Pipelines & Performance](batch-pipelines-and-performance.md).
