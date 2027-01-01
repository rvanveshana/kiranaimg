# How to Build High-Throughput Batch Pipelines

Process thousands of RAW and JPEG photos across all CPU cores with `kirana.tasks`, deterministic `ImageContext` reuse, and bounded memory usage.

Every `ImageContext` allocates native pixel buffers outside any garbage-collected heap. Structuring your batch pipeline around per-worker contexts, `try / finally` teardown, and shrink-on-load keeps memory flat across 10,000+ photos with linear multi-core speedup.

## Rule 1: Reuse One `ImageContext` Per Worker and Close Deterministically

An `ImageContext` holds four native allocations: the active RGBA8 `Surface` (freed and replaced on each `decode()` / `set_rgba()`), a reusable UTF-8 JSON scratch buffer, a 256-byte error buffer, and a `std.Io.Threaded` file I/O backend.

Do **not** create and destroy an `ImageContext` inside an inner per-photo loop, and do **not** skip `ctx.close()`. Always pair construction with `try / finally`:

```kirana
# kirana: language=en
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
                else:
                    print("Save failed for", p, "->", ctx.last_error())
            except err:
                print("Skipped", p, "->", ctx.last_error(), "|", err)
    finally:
        ctx.close()
    return done
```

`ImageContext.close()` is idempotent (calling it twice is safe), and any method invoked on a closed context raises `"KiranaIMG: ImageContext is closed"` rather than risking native use-after-free.

> [!WARNING]
> **Never share one `ImageContext` across concurrent `async` workers.** Each context mutates a single internal surface and JSON scratch buffer without locks. Allocate **one `ImageContext` per worker task** so all workers run completely lock-free.

## Rule 2: Fan Out Across Cores With `kirana.tasks` Channels

KiranaLang `async` tasks run on isolated OS worker threads with no Global Interpreter Lock (GIL). Combine bounded channels (`channel`, `send`, `receive`) and an atomic cancellation flag (`shared_int`, `shared_get`) with one `ImageContext` per worker:

```mermaid
flowchart LR
    Coord["Coordinator<br/>Scans Shoot Folder"] --> WorkCh["Bounded Work Channel<br/>(64 slots)"]
    WorkCh --> W1["Worker 1<br/>Own ImageContext"]
    WorkCh --> W2["Worker 2<br/>Own ImageContext"]
    WorkCh --> WN["Worker N<br/>Own ImageContext"]
    W1 --> ResCh["Result Channel<br/>(128 slots)"]
    W2 --> ResCh
    WN --> ResCh
    ResCh --> Sink["Catalog DB / UI Progress"]
```

```kirana
# kirana: language=en
from kirana.tasks import (
    cpu_count, channel, send, receive, close as ch_close,
    shared_int, shared_get
)
from kirana.json import encode as json_encode, decode as json_decode
from kirana.time import now_ms
from kiranaimg import create_image_context

def ingest_worker(worker_id: int, work_ch, result_ch, cancel_flag, max_dim: int) -> int:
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
                msg = ctx.last_error()
                send(result_ch, json_encode({
                    "ok": false,
                    "path": fpath,
                    "error": msg if msg != "" else str(err)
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

    tasks = []
    wid = 0
    while wid < workers_n:
        tasks.append(async ingest_worker(wid, work_ch, result_ch, cancel_flag, max_dim))
        wid = wid + 1

    def feed_jobs(paths: list, ch, n_workers: int):
        for p in paths:
            send(ch, p)
        i = 0
        while i < n_workers:
            send(ch, "__EOF__")
            i = i + 1
        return paths.length()

    feeder = async feed_jobs(file_paths, work_ch, workers_n)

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

### Tuning Worker Count for Desktop UI vs. Headless CLI

- **Headless CLI / server ingestion**: Use `min(cpu_count(), 8)` (beyond 8 workers on NVMe, disk I/O and JPEG Huffman decode typically saturate before additional threads help).
- **Interactive `KiranaUI` desktop app**: Cap background ingestion to `max(1, cpu_count() - 2)` so the UI render thread and SQLite writer stay responsive at 60 fps, and flip `cancel_flag` via `shared_set` when the user closes or switches projects.

## Rule 3: Use a Two-Tier Resolution Pipeline

Never decode full-resolution embedded previews (`max_dim = 0`) during ingestion, culling, or interactive slider editing:

1. **Ingest & telemetry pass (`max_dim = 480`)**: ~614 KB per worker surface; plenty of resolution for `phash_hex()`, `dhash_hex()`, `analyze_scene()`, and initial focus screening.
2. **Interactive UI loupe (`max_dim = 960` or `1280`)**: ~2.4–4.4 MB per surface; `apply_recipe()` runs in `0.8–2.5 ms`.
3. **Final master export (`max_dim = 0`)**: Re-decode only selected keeper frames at native resolution, replay the saved recipe dictionary and optional 33³ LUT buffer, and call `save_jpg(out_path, 94)`.

## Rule 4: Pin Native Library Discovery in Packaged Deployments

`create_image_context(lib_path = "")` resolves the shared library via `lib/kiranaimg/loader.krn` in strict priority order:

1. Explicit `lib_path` argument when non-empty.
2. `KIRANAIMG_LIB` environment variable when set.
3. `kirana.ffi.open("kiranaimg")` platform auto-discovery (`.dll` / `lib*.so` / `lib*.dylib` across the executable directory, `KIRANA_LIB_DIRS`, `dist/lib`, `zig-out/bin`, `zig-out/lib`, and sibling packages).

Loaded FFI library handles are cached internally by `kirana.ffi`, so spawning 8 workers does not reload the shared library 8 times. In single-folder packaged apps, either place `kiranaimg.dll` / `libkiranaimg.so` next to your executable or pass `lib_path` explicitly.

## Throughput and Memory Reference

Measured on an 8-core x86_64 workstation with NVMe storage using `zig build -Doptimize=ReleaseSafe -Dcpu=baseline` on 24–45 MP camera RAW/JPEG shoots:

| Operation | Typical Single-Core Latency | Peak Surface RAM |
| :--- | :---: | :---: |
| `probe_exif()` (JPEG / PNG / RAW header) | `0.05 – 0.20 ms` | `<= 256 KB` transient |
| `decode(path, 360)` (thumbnail) | `4 – 12 ms` | `~345 KB` |
| `decode(path, 480)` + `phash` + `sharpness` + `analyze_scene` | `8 – 18 ms` | `~614 KB` |
| `dhash_hex()` / `phash_hex()` | `< 0.04 ms` / `< 0.08 ms` | `0 B` extra |
| `histogram_rgba()` | `< 0.30 ms` | `4 KB` (`i32[1024]`) |
| `to_tensor_f32(224)` | `~0.60 ms` | `602 KB` (`f32[150528]`) |
| `apply_recipe()` @ `960×640` | `0.8 – 2.5 ms` | In-place (`+1–2 ms` with `clarity`/`skin_polish`) |
| `apply_lut3d()` @ `960×640` | `4 – 8 ms` | In-place (`+431 KB` reused LUT) |
| **1,000 RAW files (8 workers, `480 px` ingest)** | **`~1.5 – 2.5 sec`** | **`~15 – 25 MB` total** |

## Related Documentation

- Learn how native memory, C-ABI guards, and zero-copy buffer transfers work in [Architecture and Native Core](../topics/architecture-and-native-core.md).
- Inspect every error code and safety bound in the [ImageContext API Reference](../reference/image-context-api.md).
