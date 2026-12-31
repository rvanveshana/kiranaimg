# Batch Pipelines, Multi-Core Concurrency & Performance

**KiranaIMG** is designed for predictable, constant-memory execution across **10,000+ RAW and JPEG files** in **KiranaLang** VM and Native AOT binaries. Because `ImageContext` owns deterministic native allocations outside any garbage-collected pixel heap, following a few core lifecycle patterns unlocks linear multi-core throughput with flat RAM usage.

---

## 1. Reusing `ImageContext` & Deterministic `close()`

Every `ImageContext` manages three native resources:
1. The active decoded RGBA8 `Surface` buffer (freed and replaced cleanly on every `decode()` or `set_rgba()`).
2. A reusable scratch JSON buffer for `probe_exif()`, `analyze_scene()`, `phash_hex()`, and `dhash_hex()`.
3. A fixed 256-byte error diagnostic buffer inspected via `last_error()`.

**Always reuse one `ImageContext` per loop or worker thread**, and wrap it in `try / finally` with `ctx.close()` (which is safe to call multiple times):

```kirana
# GOOD: Single reused ImageContext — flat memory across 5,000 files
from kiranaimg import create_image_context

def generate_thumbnails(paths: list, out_dir: str) -> int:
    ctx = create_image_context()
    done = 0
    try:
        for p in paths:
            try:
                ctx.decode(p, 360)
                if ctx.save_jpg(out_dir + "/thumb_" + str(done) + ".jpg", 86) == 0:
                    done = done + 1
            except err:
                print("Skipped", p, "->", ctx.last_error(), "|", err)
    finally:
        ctx.close()
    return done
```

> [!WARNING]
> **Never share one `ImageContext` concurrently across multiple `async` threads.** `ImageContext` holds a single mutable working surface. Instead, allocate **one `ImageContext` per worker task**—each context adds only a few hundred bytes of overhead and executes completely lock-free.

---

## 2. Multi-Core Async Batch Processing with `kirana.tasks`

In KiranaLang, `async` tasks run on isolated-heap OS worker threads with **zero Global Interpreter Lock (GIL)** contention. Pairing `kirana.tasks` bounded channels (`channel`, `send`, `receive`) and atomic flags (`shared_int`, `shared_get`) with per-worker `ImageContext` instances saturates all CPU cores cleanly.

```mermaid
flowchart LR
    Main["Coordinator<br/>Scans RAW Folder"] --> WorkCh["Bounded Work Channel<br/>(File Paths)"]
    WorkCh --> W1["Worker 1<br/>Own ImageContext"]
    WorkCh --> W2["Worker 2<br/>Own ImageContext"]
    WorkCh --> WN["Worker N<br/>Own ImageContext"]
    W1 --> ResCh["Result Channel<br/>(JSON Metadata + Hashes)"]
    W2 --> ResCh
    WN --> ResCh
    ResCh --> Sink["KiranaDB Bulk Insert / UI Progress"]
```

### Complete Multi-Core Photo Ingestion Pool

```kirana
# kirana: language=en
# parallel_ingest.krn — Lock-free multi-core RAW/JPEG ingestion with KiranaIMG + kirana.tasks.

from kirana.tasks import (
    cpu_count, channel, send, receive, close as ch_close,
    shared_int, shared_get, shared_set
)
from kirana.json import encode as json_encode, decode as json_decode
from kirana.time import now_ms
from kiranaimg import create_image_context

def ingest_worker(worker_id: int, work_ch, result_ch, cancel_flag, max_dim: int) -> int:
    # Each OS worker owns its own ImageContext for zero-lock parallelism
    ctx = create_image_context()
    processed = 0
    try:
        while shared_get(cancel_flag) == 0:
            item = receive(work_ch)
            if item == none:
                break
            fpath = str(item)
            if fpath == "__EOF__":
                break
            try:
                meta = ctx.probe_exif(fpath)
                ctx.decode(fpath, max_dim)
                w = ctx.width()
                h = ctx.height()
                iso = meta["iso"] if meta.contains("iso") else 0
                scene = ctx.analyze_scene(iso)
                record = {
                    "ok": true,
                    "path": fpath,
                    "format": meta["format"] if meta.contains("format") else "unknown",
                    "model": meta["model"] if meta.contains("model") else "",
                    "iso": iso,
                    "w": w,
                    "h": h,
                    "phash": ctx.phash_hex(),
                    "sharpness": ctx.sharpness(w // 6, h // 6, (w * 2) // 3, (h * 2) // 3),
                    "suggested_ev": scene["suggested_ev"]
                }
                send(result_ch, json_encode(record))
                processed = processed + 1
            except err:
                send(result_ch, json_encode({
                    "ok": false,
                    "path": fpath,
                    "error": ctx.last_error() if ctx.last_error() != "" else str(err)
                }))
    finally:
        ctx.close()
    return processed

def run_parallel_ingest(file_paths: list, max_dim: int = 480) -> list:
    t0 = now_ms()
    cores = cpu_count()
    workers_n = cores if cores <= 8 else 8
    if workers_n < 1:
        workers_n = 1

    work_ch = channel(64)
    result_ch = channel(128)
    cancel_flag = shared_int(0)

    # Spawn worker pool
    tasks = []
    wid = 0
    while wid < workers_n:
        tasks.append(async ingest_worker(wid, work_ch, result_ch, cancel_flag, max_dim))
        wid = wid + 1

    # Feed work in a background producer so channels never deadlock
    def feed_jobs(paths: list, ch, n_workers: int):
        for p in paths:
            send(ch, p)
        i = 0
        while i < n_workers:
            send(ch, "__EOF__")
            i = i + 1
        return paths.length()

    feeder = async feed_jobs(file_paths, work_ch, workers_n)

    # Drain all results
    results = []
    expected = file_paths.length()
    got = 0
    while got < expected:
        raw = receive(result_ch)
        if raw == none:
            break
        results.append(json_decode(str(raw)))
        got = got + 1

    await feeder
    for t in tasks:
        await t

    ch_close(work_ch)
    ch_close(result_ch)
    print("Ingested", results.length(), "photos across", workers_n, "workers in", now_ms() - t0, "ms")
    return results
```

> [!TIP]
> **Keep desktop UIs at 60 fps**: When embedding a batch pipeline inside a `KiranaUI` app, cap worker count to `max(1, cpu_count() - 2)` so the UI render thread and SQLite writer always have headroom, and pass a `shared_int` `cancel_flag` so closing a project aborts immediately between frames.

---

## 3. Native Library Discovery & Error Handling

### Automatic `kiranaimg` Shared Library Resolution (`lib/kiranaimg/loader.krn`)

When you call `create_image_context(lib_path = "")`, KiranaIMG searches in this exact order (cached automatically by `kirana.ffi`):
1. Explicit `lib_path` argument (if non-empty)
2. `KIRANAIMG_LIB` environment variable
3. Windows candidates: `kiranaimg.dll`, `dist/lib/kiranaimg.dll`, `dist/kiranaimg.dll`, `.kirana/deps/kiranaimg.dll`, `zig-out/bin/kiranaimg.dll`, `../kiranaimg/dist/lib/kiranaimg.dll`, `../kiranaimg/zig-out/bin/kiranaimg.dll`, `../../kiranaimg/zig-out/bin/kiranaimg.dll`, `bin/kiranaimg.dll`
4. Linux candidates: `libkiranaimg.so`, `dist/lib/libkiranaimg.so`, `zig-out/lib/libkiranaimg.so`
5. macOS candidates: `libkiranaimg.dylib`, `dist/lib/libkiranaimg.dylib`, `zig-out/lib/libkiranaimg.dylib`

### Resilient Error Handling with `last_error()`

Production photo directories inevitably contain 0-byte camera writes, truncated SD card files, or non-image sidecars. Combine `try / except` with `ctx.last_error()` so a single damaged file never aborts a 5,000-photo batch:

```kirana
ctx = create_image_context()
try:
    try:
        ctx.decode("corrupt_card_frame.CR3", 480)
    except err:
        # Inspect native diagnostic message (e.g. "failed to read image file" or "decode failed")
        print("Native reason:", ctx.last_error())
        print("Exception:", err)

    # Check return codes on save/apply operations
    if ctx.width() > 0:
        rc = ctx.save_jpg("out/frame.jpg", 94)
        if rc != 0:
            print("Export failed with code:", rc)
finally:
    ctx.close()
```

Note also that `kimg` enforces a **512 MB** per-file read safety guard inside `readAllFile()` (`src/c_api.zig`) so malformed giant files cannot trigger out-of-memory crashes.

---

## 4. Performance & Memory Reference

Measured on a standard desktop workstation (8-core x86_64, NVMe SSD, ReleaseFast native build) across 24–45 MP camera RAW/JPEG shoots:

| Operation | Typical Latency (Single Core) | Peak Context Surface RAM | Notes |
| :--- | :---: | :---: | :--- |
| `probe_exif()` (RAW / JPEG / PNG) | **0.08 – 0.25 ms** | `< 4 KB` (JSON scratch) | Single-pass header/IFD walk; zero pixel decode |
| `decode(path, 360)` (Thumbnail) | **4 – 12 ms** | **~345 KB** | Embedded RAW JPEG decode + SIMD area downsample + auto-orient |
| `decode(path, 480)` + `phash` + `sharpness` + `analyze_scene` | **8 – 18 ms** | **~614 KB** | Full culling telemetry pass per frame |
| `dhash_hex()` | **< 0.05 ms** | `0 B` extra | `9×8` grayscale gradient |
| `phash_hex()` | **~0.15 ms** | `0 B` extra | `32×32` separable 2D DCT |
| `histogram_rgba()` | **< 0.30 ms** | **4 KB** (`i32[1024]`) | Adaptive ~160K pixel sampling |
| `to_tensor_f32(224)` | **~0.50 ms** | **602 KB** (`f32[150528]`) | Letterbox + CLIP normalization directly into `kirana.buffers` |
| `apply_recipe()` @ `960×640` | **3 – 6 ms** | In-place (`0 B` extra) | Linear light + shadow/highlight + skin-safe vibrance |
| `apply_lut3d()` @ `960×640` | **4 – 8 ms** | In-place (+431 KB LUT) | 33³ tetrahedral simplex interpolation |
| **1,000 RAW files (8 workers, `480px` ingest)** | **~1.5 – 2.5 sec** | **~15 – 25 MB total** | Linear multi-core scaling with zero GIL contention |

### Practical Tuning Checklist

1. **Two-tier resolution strategy**: Ingest & analyze at `max_dim = 480`; render interactive UI loupe at `max_dim = 1280`; decode at `max_dim = 0` strictly during final export.
2. **Cache decoded thumbnails in `KiranaDB.BlobCache`**: Store `ctx.copy_rgba()` once per photo so scrolling a 5,000-photo grid reads RGBA frames from SQLite WAL in `< 1 ms` without touching camera RAW files again.
3. **Reuse LUT buffers across frames**: Allocate or predict a `33×33×33` LUT buffer once and pass it to `ctx.apply_lut3d(lut)` for every photo in an album.
