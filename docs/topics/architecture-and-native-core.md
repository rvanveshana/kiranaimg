# Architecture and Native Core

How KiranaIMG structures its ~530 KB Zig imaging kernel, compile-time-verified C ABI, zero-copy `kirana.buffers` integration, and deterministic resource management.

KiranaIMG consolidates four traditionally separate native dependencies — camera RAW/EXIF parsing, image decoding/resizing, computer-vision quality/tensor primitives, and linear-light color grading — into one self-contained shared library (`kiranaimg.dll`, `libkiranaimg.so`, or `libkiranaimg.dylib`) and static archive (`kiranaimg_static`).

## Module Architecture

```mermaid
flowchart LR
    Krn["KiranaLang Wrapper<br/>lib/kiranaimg.krn<br/>lib/kiranaimg/loader.krn"] --> FFI["C ABI Boundary<br/>src/c_api.zig &lt;=&gt; include/kiranaimg.h"]
    Poly["C / C++ / Python ctypes / Rust"] --> FFI
    FFI --> Raw["src/raw_parser.zig<br/>TIFF/IFD, ISO-BMFF CR3, RAF, JPEG/PNG"]
    FFI --> Codec["src/codec.zig + vendor/stb<br/>Decode, Shrink-on-Load, Orient, Tensor, Save"]
    FFI --> Vision["src/analysis.zig<br/>pHash64, dHash64, Tenengrad ROI, Scene, Hist"]
    FFI --> Color["src/color_studio.zig<br/>Linear LUTs, Clarity, Skin Polish, 33^3 LUT"]
```

### Native Source Layout (`src/` and `vendor/`)

| File | Responsibility |
| :--- | :--- |
| `src/raw_parser.zig` | Single-pass EXIF & RAW container parser (`ExifMeta`, TIFF/IFD/SubIFD, ISO-BMFF CR3 with Canon UUID checks, Fujifilm RAF, Olympus ORF, Panasonic RW2, PNG IHDR, JPEG APP1/SOF, marker-aware fallback JPEG scanner) |
| `src/codec.zig` | `Surface` RGBA8 allocation with overflow checks, `decodeImageOrRaw`, SIMD `@Vector(4, u32)` area-averaged shrink-on-load (`resizeAreaRgba`), EXIF orientation (`1..8`), bilinear CLIP letterbox `NCHW f32` tensor export, PNG/JPEG export |
| `src/analysis.zig` | Comptime `[8][32]f32` DCT-II `phash64`, box-averaged `dhash64`, contrast-normalized Tenengrad `sharpnessRoi`, 10-field `analyzeScene`, and 1024-bin `computeHistogram` |
| `src/color_studio.zig` | Comptime 256-entry `sRGB -> Linear` and 4097-entry `Linear -> sRGB` LUTs, `applyRecipe`, $O(1)$ separable 7×7 `applyClarity`, 2-row scratch `applyFrequencySkinPolish`, 33³ tetrahedral `applyLut3D`, and 5 built-in `presetLook` profiles |
| `src/c_api.zig` | Stateful `ImgCtx` session struct, bounded 256 KB file probing, UTF-8-safe JSON escaping (with Latin-1 transcoding), and all 27 exported `kimg_*` C symbols |
| `vendor/stb/stb_impl.c` | Vendored `stb_image` (memory decode) and `stb_image_write` (PNG/JPEG write compiled with `STBIW_WINDOWS_UTF8` and `STBI_NO_FAILURE_STRINGS`) |
| `include/kiranaimg.h` | Public C header consumed by C, C++, Python (`ctypes`), and Rust callers |

## Stateful Session Model (`ImgCtx`)

Every `kimg_ctx_create()` allocates one `ImgCtx` via `std.heap.c_allocator`:

- **`surf: codec.Surface`**: Owns the active contiguous `RGBA8` pixel slice (`width * height * 4` bytes). Calling `kimg_decode()` or `kimg_set_dims()` frees the previous buffer and installs the new one cleanly.
- **`json_buf: std.ArrayListUnmanaged(u8)`**: Reusable null-terminated UTF-8 buffer returned by `kimg_probe_json`, `kimg_probe_result`, `kimg_analyze_scene_json`, `kimg_phash_hex`, and `kimg_dhash_hex`. Cleared at the start of every probe so a failed probe never leaks stale metadata from an earlier image.
- **`err_buf: [256]u8`**: Null-terminated diagnostic buffer cleared on entry to fallible calls and read via `kimg_ctx_last_error()`.
- **`io_threaded: std.Io.Threaded`**: Per-context Zig I/O backend using `CreateFileW` on Windows and `openat` on POSIX so UTF-8 paths work uniformly across operating systems.
- **`roi_x`, `roi_y`, `roi_w`, `roi_h`**: Stored 16-bit ROI coordinates configured by `kimg_set_roi()` so KiranaLang's 48-bit VM integers can specify ROIs up to `65535 × 65535` without losing upper bits.

## Zero-Copy Buffer Exchange With `kirana.buffers`

The KiranaLang wrapper (`lib/kiranaimg.krn`) avoids marshaling pixel arrays through high-level lists or strings:

- **`copy_rgba()`**: Allocates one `bytes_alloc(w * h * 4)` buffer and copies directly from `ctx.surf.pixels` via `kimg_copy_rgba`.
- **`set_rgba(w, h, rgba_buf)`**: Copies directly from a caller-owned `u8` buffer into `ctx.surf.pixels`.
- **`to_tensor_f32(target_size)`**: Allocates `alloc("f32", 3 * target_size * target_size)` and writes planar NCHW floats directly into that buffer via alignment-safe `[*]align(1) f32` stores.
- **`histogram_rgba()`**: Allocates `alloc("i32", 1024)` and writes `4,096` bytes directly into it.
- **`apply_lut3d(lut_f32_buf)`**: Reads the caller's `33^3 × 3` `f32` buffer directly via `[*]align(1) const f32` without copying the cube.

## Safety Guards and Resource Bounds

KiranaIMG enforces explicit defensive limits at the C ABI boundary so hostile or corrupted files cannot crash host applications:

| Guard | Value / Mechanism | Enforcement Point |
| :--- | :--- | :--- |
| Max input file size | `512 MB` (`512 * 1024 * 1024` bytes) | `readAllFile` & `probeFile` in `src/c_api.zig` |
| Initial probe read | `256 KB` (`256 * 1024` bytes) | `probeFile` in `src/c_api.zig` |
| Max image axis dimension | `65,536 px` (`1..65536`) | `codec.max_dimension` & checked `std.math.mul` |
| Null pointer safety | Every `kimg_*` checks `?*anyopaque` / `?[*]const u8` / `?[*:0]const u8` | All 27 exports in `src/c_api.zig` |
| Non-finite recipe floats | `NaN` / `±Inf` fall back to neutral defaults via `finiteOr()` | `kimg_apply_recipe_json` in `src/c_api.zig` |
| Use-after-free protection | `self.closed` check before every native FFI dispatch; idempotent `close()` | `_require_open()` in `lib/kiranaimg.krn` |
| Unaligned buffer access | `[*]align(1) f32` / `[*]align(1) const f32` for tensors and LUTs | `src/codec.zig`, `src/color_studio.zig` |

## Compile-Time Verified C ABI (`include/kiranaimg.h`)

A common failure mode in polyglot native libraries is silent signature drift between the C header and compiled exports (for example, swapped arguments or changed integer widths). `build.zig` feeds `include/kiranaimg.h` through Zig's `addTranslateC`, and `tests/engine_test.zig` runs a `comptime` check (`assertMatchingSignature`) over all 27 exported functions verifying:

1. Calling convention match (`callconv(.c)`).
2. Exact parameter count.
3. Exact byte size of every parameter and return type.
4. Exact pointer-vs-scalar and float-vs-integer category for every parameter.

If `src/c_api.zig` and `include/kiranaimg.h` ever diverge, `zig build test` refuses to compile.

### Calling the Same Binary From C or Python (`ctypes`)

Because all 27 symbols are verified against `include/kiranaimg.h`, C, C++, Rust, and Python callers can load the exact same `kiranaimg` shared library:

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
    meta = json.loads(lib.kimg_probe_json(ctx, b"docs/assets/hampi_original.jpg").decode("utf-8"))
    if lib.kimg_decode(ctx, 960, b"docs/assets/hampi_original.jpg") > 0:
        lib.kimg_apply_look(ctx, 85, b"warm_film")
        lib.kimg_save_jpg(ctx, 94, b"hampi_python_out.jpg")
finally:
    lib.kimg_ctx_destroy(ctx)
```

## Related Documentation

- Explore the color-science stages inside `src/color_studio.zig` in [Linear Color Science and 3D-LUTs](../topics/linear-color-science-and-luts.md).
- Explore RAW container parsing in [RAW Container Formats](../topics/raw-container-formats.md).
- View every KiranaLang method and C-ABI symbol in the [ImageContext API Reference](../reference/image-context-api.md).
