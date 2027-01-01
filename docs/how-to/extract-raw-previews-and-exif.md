# How to Extract RAW Previews and EXIF Metadata

Read EXIF tags and decode embedded JPEG previews from CR3, CR2, NEF, ARW, DNG, RAF, ORF, and RW2 files without loading full RAWs unnecessarily.

KiranaIMG parses camera containers natively in `src/raw_parser.zig` with no `LibRaw` or `ExifTool` dependency. Use these recipes to audit shoot folders, handle portrait EXIF rotations accurately, and recover cleanly from corrupt SD-card files.

## Probe EXIF Without Decoding Pixels

Call `ctx.probe_exif(path)` when you only need camera metadata, capture timestamps, dimensions, or preview byte offsets. On JPEG and PNG files, KiranaIMG reads at most the first `256 KB`. On Fujifilm `.RAF` files, it adds a single positional `64 KB` read at the embedded JPEG offset. On TIFF/CR3 RAWs, it falls back to a full-file read (capped at `512 MB`) only if EXIF tags or the embedded preview are not resolved within the initial `256 KB`.

```kirana
# kirana: language=en
from kiranaimg import create_image_context

ctx = create_image_context()
try:
    meta = ctx.probe_exif("shoots/ಹಂಪಿ_4821.CR3")
    if meta.contains("format"):
        print("Format:      ", meta["format"])
        print("Camera:      ", meta["make"], meta["model"])
        print("Timestamp:   ", meta["datetime"], "." + meta["subsec"])
        print("Settings:    ", meta["exposure_s"], "s | f/", meta["fnumber"], "| ISO", meta["iso"])
        print("Focal Length:", meta["focal_mm"], "mm")
        print("Size/Orient: ", meta["width"], "x", meta["height"], "| orient =", meta["orientation"])
        print("Preview:     ", meta["preview_len"], "bytes @ offset", meta["preview_offset"])
    else:
        print("Unreadable file:", ctx.last_error())
finally:
    ctx.close()
```

### Guarding Against Missing or Corrupt Files

Before reading a new path, `kimg_probe_into` clears the context's internal JSON scratch buffer. If a path does not exist, is empty, exceeds `512 MB`, or fails to open, `probe_exif()` returns `{}` — it never leaks stale EXIF fields from an earlier successful call. Always check `meta.contains("format")` before indexing fields.

## Sort High-Speed Camera Bursts Using Sub-Second Timestamps

Modern mirrorless bodies fire 10–30 frames per second, producing dozens of frames with identical `DateTimeOriginal` strings (such as `"2026:03:15 17:42:08"`). Combine `meta["datetime"]` with `meta["subsec"]` (`ExifTag 0x9291`, `SubSecTimeOriginal`) to construct a deterministic chronological sort key:

```kirana
def burst_sort_key(meta: dict, fallback_path: str) -> str:
    dt = meta["datetime"] if meta.contains("datetime") else ""
    sub = meta["subsec"] if meta.contains("subsec") else ""
    if dt == "":
        return "9999:99:99 99:99:99.000|" + fallback_path
    while sub.length() < 3:
        sub = sub + "0"
    return dt + "." + sub + "|" + fallback_path
```

## Audit a Nested Shoot Folder Across Mixed Camera Formats

This script recursively discovers supported RAW and raster extensions, collects per-format and per-camera counts, counts high-ISO (`>= 3200`) and portrait-oriented (`orientation` in `5..8`) frames, and skips unreadable files safely:

```kirana
# kirana: language=en
from kirana.path import exists, is_dir, list_dir, path_join, extension
from kirana.time import now_ms
from kiranaimg import create_image_context

RAW_EXTS = [
    ".cr3", ".cr2", ".nef", ".arw", ".dng",
    ".raf", ".orf", ".rw2", ".jpg", ".jpeg", ".png", ".bmp"
]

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
    files = []
    collect_photos(folder, 0, 6, files)

    ctx = create_image_context()
    cameras = {}
    formats = {}
    high_iso = 0
    portraits = 0
    errors = 0

    t0 = now_ms()
    try:
        for fpath in files:
            meta = ctx.probe_exif(fpath)
            if not meta.contains("format"):
                errors = errors + 1
                continue
            fmt = meta["format"]
            formats[fmt] = (formats[fmt] + 1) if formats.contains(fmt) else 1

            model = meta["model"] if meta["model"] != "" else "Unknown Camera"
            cameras[model] = (cameras[model] + 1) if cameras.contains(model) else 1

            if meta["iso"] >= 3200:
                high_iso = high_iso + 1
            if meta["orientation"] >= 5 and meta["orientation"] <= 8:
                portraits = portraits + 1
    finally:
        ctx.close()

    print("Probed", files.length() - errors, "files in", now_ms() - t0, "ms (errors:", errors, ")")
    print("Formats:", formats)
    print("Cameras:", cameras)
    print("High-ISO (>= 3200):", high_iso, "| Portrait (orient 5..8):", portraits)
```

## Decode Embedded RAW Previews With Auto-Orientation

Calling `ctx.decode(raw_path, max_dim)` locates the largest valid embedded JPEG preview inside the RAW container (`PRVW` in Canon `.CR3`, IFD/SubIFD `0x0201`/`0x0111` in `.CR2`/`.NEF`/`.ARW`/`.DNG`/`.ORF`, `0x002E` in `.RW2`, byte `84..92` in `.RAF`, or marker-aware full-file JPEG scanning when non-standard), decodes it via `stb_image`, shrinks it to `max_dim` first, and then applies EXIF orientation (`1..8`).

> [!NOTE]
> `decode()` extracts and decodes the camera's **embedded JPEG preview** rather than demosaicing raw Bayer CFA sensor data. This makes culling, hashing, and loupe rendering orders of magnitude faster and matches camera color profiles out of the box.

Because downsampling runs *before* EXIF orientation rotation, portrait frames with `orientation` `5`, `6`, `7`, or `8` automatically swap `ctx.width()` and `ctx.height()` while moving far fewer pixels:

```kirana
ctx = create_image_context()
try:
    meta = ctx.probe_exif("vertical_portrait.NEF")
    ctx.decode("vertical_portrait.NEF", 960)
    print("EXIF orientation:", meta["orientation"])
    print("Upright surface:", ctx.width(), "x", ctx.height())
    ctx.save_jpg("vertical_portrait_preview.jpg", 90)
finally:
    ctx.close()
```

### Choosing `max_dim` for Embedded Previews

| Use Case | Recommended `max_dim` | Typical RGBA8 Surface (`3:2`) |
| :--- | :---: | :---: |
| Vision tensor / perceptual hash only | `256` | ~175 KB |
| Contact-sheet gallery thumbnail | `360` | ~345 KB |
| Culling (sharpness + scene + pHash) | `480` | ~614 KB |
| Fast desktop loupe preview | `960` | ~2.46 MB |
| High-DPI split-screen loupe | `1280` | ~4.37 MB |
| Full embedded preview export | `0` | Native preview width × height × 4 |

## Troubleshooting Missing Previews or Failed Probes

- **`probe_exif()` returns `{}`**: Check `ctx.last_error()`. Common causes are a missing file, insufficient permissions, a 0-byte file, or a file larger than the `512 MB` safety cap.
- **`meta["preview_len"] == 0` on a RAW file**: Either the file is an uncompressed TIFF/DNG without an embedded JPEG preview, or its embedded preview is smaller than `16 KB` (which the fallback scanner ignores to avoid tiny EXIF thumbnails).
- **`decode()` raises `"decode failed"`**: The file or extracted preview is truncated, uses an unsupported codec (such as lossless JPEG-2000 or HEVC inside an ISOBMFF container without an embedded JPEG preview), or exceeds `65536 px` on either axis.

## Related Documentation

- Understand the binary container formats and parser safety bounds in [RAW Container Formats](../topics/raw-container-formats.md).
- See every key in the 14-field EXIF dictionary in [EXIF and Analysis Fields Reference](../reference/exif-and-analysis-fields.md).
- Parallelize RAW folder ingestion across CPU cores in [How to Build High-Throughput Batch Pipelines](../how-to/build-high-throughput-batch-pipelines.md).
