# RAW & EXIF Engine: Formats, Bounded Metadata Probing & Shrink-on-Load

**KiranaIMG** gives **KiranaLang** applications a native, zero-external-dependency RAW and EXIF engine built for high-volume photography workflows, digital asset managers (DAM), and local AI vision pipelines. In a single ~530 KB shared library, `ImageContext` inspects camera metadata across 11+ RAW and raster formats using **bounded 256 KB header reads** (falling back to full-file scanning only when needed), handles **UTF-8 paths natively on Windows, Linux, and macOS**, applies **automatic EXIF orientation (`1..8`)**, and downsamples directly on decode via **shrink-on-load** so indexing thousands of 50 MP frames never spikes RAM.

```mermaid
flowchart LR
    Disk["RAW / JPEG / PNG / BMP<br/>(UTF-8 Path)"] --> Probe["probe_exif(path)<br/>Bounded 256 KB Header & IFD Parser"]
    Probe --> Dict["14-Field UTF-8 EXIF Dict<br/>format, make, model, iso, fnumber, subsec..."]
    Disk --> Decode["decode(path, max_dim)"]
    Decode --> Extract["Embedded Preview Locator<br/>(CR3 UUID/PRVW · TIFF IFD · RAF · Marker-Aware Fallback)"]
    Extract --> Resize["SIMD Area-Averaged Shrink-on-Load"]
    Resize --> Orient["Auto EXIF Orientation (1..8)"]
    Orient --> Surface["Active RGBA8 Surface in ImageContext"]
```

---

## 1. Supported Formats & Container Parsers

Unlike general-purpose image stacks that require separate `LibRaw`, `ExifTool`, and `Pillow` installations, KiranaIMG inspects container headers natively in a single pass (`src/raw_parser.zig`):

| Format / Extension | Container Architecture | `meta["format"]` Value | Metadata & Preview Strategy |
| :--- | :--- | :---: | :--- |
| **Canon `.CR3`** | ISO-BMFF (`ftyp` + `crx `) | `"cr3"` | Walks `moov`/`trak`/`mdia`/`minf` with overflow-safe box bounds and verifies Canon CR3 metadata/preview UUIDs before parsing `CMT1`/`CMT2` EXIF and `PRVW` JPEG previews |
| **Canon `.CR2`** | TIFF / IFD / SubIFD | `"tiff_raw"` | Parses IFD0/ExifIFD/SubIFD tags (`0x0111`/`0x0117` strips & `0x0201`/`0x0202` JPEG interchange) |
| **Nikon `.NEF`** | TIFF / IFD / SubIFD | `"tiff_raw"` | Walks SubIFD arrays (`0x014A`) to locate full-resolution embedded JPEG preview + ExifIFD |
| **Sony `.ARW`** | TIFF / IFD / SubIFD | `"tiff_raw"` | Parses TIFF little-endian IFD chains and selects largest valid JPEG preview |
| **Adobe `.DNG`** | TIFF / IFD / SubIFD | `"tiff_raw"` | Standard DNG TIFF/EP IFD + SubIFD extraction with marker-aware full-file preview fallback |
| **Fujifilm `.RAF`** | Proprietary RAF Header | `"raf"` | Reads magic `"FUJIFILMCCD-RAW "`, extracts big-endian preview offset (`byte 84`) and length (`byte 88`), and reads a positional 64 KB chunk for embedded JPEG APP1 EXIF |
| **Olympus `.ORF`** | Olympus TIFF (`0x4F52` / `0x5352`) | `"orf"` | Recognizes Olympus TIFF magic numbers alongside standard TIFF `42`, extracts IFDs + largest embedded preview |
| **Panasonic `.RW2`** | Panasonic TIFF (`0x0055`) | `"rw2"` | Recognizes RW2 magic `0x0055` and Panasonic `JpgFromRaw` tag (`0x002E`) |
| **JPEG (`.JPG`, `.JPEG`)** | JFIF / EXIF APP1 (`0xFFE1`) | `"jpeg"` | Reads only the first 256 KB during `probe_exif()`, skipping consecutive `0xFF` fill bytes to parse `Exif\0\0` APP1 TIFF blocks and SOF0/SOF2 (`0xC0`/`0xC2`) dimensions |
| **PNG (`.PNG`)** | PNG IHDR Chunk | `"png"` | Reads big-endian `width` (`byte 16`) and `height` (`byte 20`) directly from the IHDR header within the first 256 KB |
| **BMP (`.BMP`)** | Windows Bitmap | `"unknown"` | Decoded directly through the native codec into RGBA8 |
| **Other TIFF/ISO-BMFF RAWs** | `.PEF`, `.SRW`, `.HEIC`, `.AVIF` | `"tiff_raw"` / `"isobmff"` | Parsed by the generic TIFF IFD or ISO-BMFF walker; falls back to marker-aware full-file JPEG scanning when previews are non-standard |

### Why Bounded Probing + Marker-Aware Full-File Fallback Beats Naive Parsers

Many lightweight EXIF parsers fail on modern 45–61 MP mirrorless RAWs in one of two ways: either they unconditionally read entire 80–500 MB RAWs into RAM just to check an ISO tag, or they cap scanning at 4 MB and stop at the first `0xFF 0xD9` byte pair (which is actually a tiny 160×120 EXIF thumbnail embedded inside the main JPEG's `APP1` segment!).

KiranaIMG solves both cleanly:
1. **Bounded 256 KB Header Probe**: `probe_exif()` opens the file via Zig's UTF-8-aware `std.Io` API (`CreateFileW` on Windows, POSIX `openat` on Linux/macOS) and reads at most `256 KB` first. JPEGs and PNGs finish immediately; Fujifilm RAFs do one 64 KB positional read at the preview offset; TIFF/CR3 RAWs only read the rest of the file if EXIF or the embedded preview wasn't resolved in the header.
2. **Marker-Aware Full-File Fallback Scanner**: When scanning raw bytes for an embedded JPEG preview, `fallbackScanLargestJpeg()` properly parses JPEG marker lengths (`APPn`, `COM`, `DQT`, `DHT`, `SOFn`, `SOS`), skips consecutive `0xFF` fill bytes and `0xFF 0x00` byte-stuffed entropy data, and jumps cleanly past embedded EXIF thumbnails inside `APP1` so you always extract the complete, full-resolution camera preview.

---

## 2. Single-Pass EXIF Inspection (`probe_exif`)

Calling `ctx.probe_exif(path)` extracts camera and exposure metadata **without decoding pixels**, making it ideal for instant catalog ingestion, lens analytics, and chronological burst sorting. If the path is missing or unreadable, `probe_exif()` clears its internal result buffer and returns `{}` (never stale metadata from a previously inspected file!), while `ctx.last_error()` records the failure reason.

```kirana
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    meta = ctx.probe_exif("shoot/ಹಂಪಿ_4821.CR3")
    if meta.contains("format"):
        print("Format:      ", meta["format"])
        print("Camera:      ", meta["make"], meta["model"])
        print("Captured:    ", meta["datetime"], "." + meta["subsec"])
        print("Exposure:    ", meta["exposure_s"], "s | f/", meta["fnumber"], "| ISO", meta["iso"])
        print("Focal Length:", meta["focal_mm"], "mm")
        print("Dimensions:  ", meta["width"], "x", meta["height"], "| Orientation:", meta["orientation"])
        print("Preview:     ", meta["preview_len"], "bytes @ offset", meta["preview_offset"])
    else:
        print("Probe failed:", ctx.last_error())
finally:
    ctx.close()
```

### Complete EXIF Dictionary Field Reference

Every successful `ctx.probe_exif(path)` call returns a KiranaLang `dict` with these **14 exact keys** (all string fields are emitted as valid UTF-8 JSON):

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
| `"preview_len"` | `int` | `PRVW` / `0x0202` / `0x0117` / RAF | Byte length of the embedded JPEG preview (full file length for standard JPEGs; `0` if none embedded) |

> [!TIP]
> **Sub-second burst accuracy**: Professional cameras shoot 10–30 frames per second, meaning 20+ consecutive photos share the exact same `datetime` second (`"2026:03:15 17:42:08"`). Combine `meta["datetime"]` with `meta["subsec"]` to sort burst sequences deterministically before running perceptual deduplication.

---

## 3. Automatic EXIF Orientation (`1..8`)

Cameras store portrait shots horizontally in the sensor buffer and write an EXIF orientation tag (`0x0112`) indicating how viewers should rotate or mirror the image.

`ctx.decode(path, max_dim)` **automatically** normalizes all 8 EXIF orientation states right after shrink-on-load resizing — so `ctx.width()`, `ctx.height()`, `ctx.copy_rgba()`, `ctx.sharpness()`, and `ctx.to_tensor_f32()` always operate on upright pixels:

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

Because KiranaIMG applies shrink-on-load **before** rotating pixels, rotating a `480 px` thumbnail moves **100× fewer bytes** than rotating a full 50 MP buffer first.

---

## 4. Shrink-on-Load Decoding & Memory Math

Passing `max_dim > 0` to `ctx.decode(path, max_dim)` scales the longest edge to `max_dim` (capped at `65536 px`) while preserving exact aspect ratio using a SIMD-accelerated (`@Vector(4, u32)`) area-averaging box filter. Pass `max_dim = 0` only when exporting full-resolution masters. `decode()` returns the decoded RGBA8 byte count (`width() * height() * 4`) on success.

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

---

## 5. Scanning 1,000+ RAW Folders in KiranaLang

Here is a runnable KiranaLang utility that recursively scans nested photography directories (including Unicode folder/file names), extracts EXIF metadata via bounded header reads without decoding pixels, summarizes camera bodies and high-ISO frames, and reports broken files cleanly:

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
    except err:
        print("Skipping unreadable directory:", root_dir, err)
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

- Apply LUT-accelerated linear-light studio grading, local clarity, and 3D-LUTs in the [Visual Studio Color Gallery](studio-color-gallery.md).
- Compute perceptual hashes, 65,535 px eye-ROI sharpness, and bilinear ONNX tensors in [Analysis, Hashing & AI Tensors](analysis-hashing-and-ai-tensors.md).
- Scale ingestion across CPU cores with `kirana.tasks` in [Batch Pipelines & Performance](batch-pipelines-and-performance.md).
