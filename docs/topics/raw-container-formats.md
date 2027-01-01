# RAW Container Formats

How KiranaIMG parses TIFF/IFD, Canon ISO-BMFF CR3, Fujifilm RAF, Olympus ORF, Panasonic RW2, JPEG APP1, and PNG IHDR containers in a bounded single pass.

Camera manufacturers wrap sensor data, EXIF metadata, and embedded full-size JPEG previews inside three main container families: TIFF/IFD derivatives, ISO-BMFF box trees, and vendor-prefixed binary headers. `src/raw_parser.zig` inspects all of them with zero heap allocations during byte parsing and explicit bounds checks against malformed files.

## Format Detection Order (`inspectBytes`)

When `inspectBytes(data)` receives a byte slice (either the initial 256 KB header prefix during `probe_exif()` or full file bytes during `decode()`), it classifies the container in this exact order:

```mermaid
flowchart TD
    Bytes["Input Bytes (&gt;= 16 B)"] --> Jpg{"Starts with FF D8?"}
    Jpg -- Yes --> JpgP["format = 'jpeg'<br/>parseJpegExif() APP1 + SOF0/SOF2"]
    Jpg -- No --> Png{"Starts with 89 PNG?"}
    Png -- Yes --> PngP["format = 'png'<br/>Read IHDR width/height @ 16..24"]
    Png -- No --> Raf{"Starts with FUJIFILMCCD-RAW?"}
    Raf -- Yes --> RafP["format = 'raf'<br/>JPEG offset @ 84, len @ 88 + EXIF"]
    Raf -- No --> Bmff{"Bytes 4..8 == 'ftyp'?"}
    Bmff -- Yes --> BmffP["format = 'cr3' if 'crx ' else 'isobmff'<br/>parseIsoBmff() + fallback JPEG scan"]
    Bmff -- No --> Tiff{"Valid TIFF header<br/>II/MM + 42/0x55/0x4F52/0x5352?"}
    Tiff -- Yes --> TiffP["format = 'rw2'/'orf'/'tiff_raw'<br/>parseIfd() + fallback JPEG scan"]
    Tiff -- No --> Fall["format = 'unknown'<br/>fallbackScanLargestJpeg()"]
```

## Container Family 1: TIFF / IFD / SubIFD (`CR2`, `NEF`, `ARW`, `DNG`, `ORF`, `RW2`, `PEF`, `SRW`)

Most DSLR and mirrorless RAW formats inherit the TIFF binary structure:

- **Byte order header**: `'II'` (little-endian) or `'MM'` (big-endian) at offset `0..2`.
- **Vendor magic at offset `2..4`**:
  - `42` (`0x002A`): Standard TIFF — Canon `.CR2`, Nikon `.NEF`, Sony `.ARW`, Adobe `.DNG`, Pentax `.PEF`, Samsung `.SRW` (`format = "tiff_raw"`).
  - `0x0055`: Panasonic `.RW2` (`format = "rw2"`).
  - `0x4F52` (`"RO"`) or `0x5352` (`"RS"`): Olympus / OM System `.ORF` (`format = "orf"`).
- **IFD walking (`parseIfd`)**: Follows the 32-bit offset to IFD0, reads up to 256 12-byte directory entries per IFD, follows `ExifIFD` (`0x8769`), `SubIFDs` (`0x014A`, single offset or array up to 8 pointers), and chained next-IFD pointers up to recursion depth `4`.
- **Preview location**: Evaluates `JPEGInterchangeFormat` / `JPEGInterchangeFormatLength` (`0x0201` / `0x0202`), `StripOffsets` / `StripByteCounts` (`0x0111` / `0x0117`), and Panasonic `JpgFromRaw` (`0x002E`). Whenever a candidate starts with JPEG SOI (`0xFF 0xD8`), `considerPreview()` retains the largest preview seen so full-resolution previews beat tiny thumbnails.

## Container Family 2: ISO-BMFF (`CR3`, `HEIC`, `AVIF`)

Canon's modern mirrorless format (`.CR3`) abandons TIFF at the outer container level in favor of ISO Base Media File Format boxes (`ftyp` brand `"crx "`):

- **Box walking (`parseIsoBmff`)**: Walks big-endian 32-bit and 64-bit extended (`size == 1`) boxes recursively up to depth `6`, checking `box_size >= hdr` and `box_size <= end - pos` to block integer-overflow traps in corrupt headers.
- **Descended containers**: Recurses into `moov`, `trak`, `mdia`, and `minf`.
- **Strict Canon UUID verification**: When encountering a `uuid` box, `parseIsoBmff()` compares the 16-byte UUID against two exact Canon constants before recursing:
  - Metadata UUID: `85C0B687-820F-11E0-8111-F4CE462B6A48` (holds `CMT1` IFD0 and `CMT2` ExifIFD TIFF blocks).
  - Preview UUID: `EAF42B5E-1C98-4B88-B9FB-B7DC406E4D16` (holds the `PRVW` box with big-endian preview length at payload offset `+12` and JPEG bytes starting at `+16`).
  - Non-Canon UUID boxes (such as XMP XML `BE7ACFCB-97A9-42E8-9C71-999491E3AFAC`) are skipped completely so arbitrary bytes inside XMP cannot be misread as ISO-BMFF sub-boxes.
- **Embedded TIFF EXIF**: `CMT1` and `CMT2` payloads are handed directly to `parseTiffAt()`, reusing the exact same EXIF tag decoder as TIFF-based RAWs.

## Container Family 3: Fujifilm RAF (`.RAF`)

Fujifilm `.RAF` files begin with the 16-byte ASCII signature `"FUJIFILMCCD-RAW "` followed by fixed big-endian header pointers:

- Bytes `84..88`: Big-endian `u32` byte offset to the embedded JPEG preview.
- Bytes `88..92`: Big-endian `u32` byte length of the embedded JPEG preview.

During `probe_exif()`, if the embedded JPEG header lies past the initial 256 KB read, `probeFile()` performs a single positional `64 KB` read at `j_off` (`readRange(io, file, j_off, 64 * 1024)`) and runs `parseJpegExif()` on that chunk — extracting complete EXIF metadata from a 100 MB GFX `.RAF` file while reading only ~320 KB from disk.

## JPEG APP1 EXIF and PNG IHDR Fast Paths

- **JPEG (`parseJpegExif`)**: Walks marker segments within the first 256 KB, skips consecutive `0xFF` fill bytes cleanly, parses `APP1` (`0xE1`) `"Exif\0\0"` TIFF payloads via `parseTiffAt()`, and reads `SOF0` / `SOF2` (`0xC0` / `0xC2`) height and width if EXIF dimensions were absent.
- **PNG**: Checks the 8-byte PNG signature (`\x89PNG\r\n\x1a\n`) and reads big-endian `width` (`bytes 16..20`) and `height` (`bytes 20..24`) directly from the mandatory `IHDR` chunk.

## Bounded Probing vs. Marker-Aware Full-File Fallback

Many RAW cameras place full-resolution previews several megabytes into the file or outside standard IFD tags. KiranaIMG handles both speed and completeness in two layers:

1. **Bounded 256 KB prefix (`probeFile` in `src/c_api.zig`)**: Reads at most `256 KB` first. JPEG and PNG return immediately; RAF does one positional 64 KB read; TIFF/CR3 RAWs only read the remaining file (up to `512 MB`) if EXIF or `preview_len` was not resolved from the header.
2. **Marker-aware fallback scanner (`fallbackScanLargestJpeg` & `measureJpegEnd` in `src/raw_parser.zig`)**: When IFD/ISO-BMFF tags do not reveal a preview, scans the full buffer with **no 4 MB cap** for candidate JPEG SOI markers (`0xFF 0xD8 0xFF <valid marker>`). For each candidate, `measureJpegEnd()`:
   - Walks marker segment lengths (`APPn`, `COM`, `DQT`, `DHT`, `SOFn`) so an embedded 160×120 EXIF thumbnail's `0xFF 0xD9` inside `APP1` is jumped over instead of truncating the full camera preview.
   - Handles consecutive `0xFF` fill bytes, `0xFF 0x00` byte stuffing, and `0xFF 0xD0..0xD7` restart markers inside `SOS` (`0xDA`) entropy-coded data (including multi-scan progressive JPEGs).
   - Accepts only complete streams (`saw_sos == true` ending at real `0xFF 0xD9`) of at least `16 KB`, selecting the largest preview in the file.

## Related Documentation

- Follow practical scanning and extraction recipes in [How to Extract RAW Previews and EXIF Metadata](../how-to/extract-raw-previews-and-exif.md).
- Inspect all 14 EXIF dictionary keys and orientation codes in [EXIF and Analysis Fields Reference](../reference/exif-and-analysis-fields.md).
