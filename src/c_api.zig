//! Exported C-ABI (`c_api.zig`) for KiranaIMG.
//! Reusable from KiranaLang (`kirana.ffi`), Python (`ctypes`), C, and Rust.

const std = @import("std");
const core = @import("kiranaimg_core");
const raw_parser = core.raw_parser;
const codec = core.codec;
const analysis = core.analysis;
const color_studio = core.color_studio;

const alloc = std.heap.c_allocator;
const max_file_bytes: usize = 512 * 1024 * 1024;
const probe_prefix_bytes: usize = 256 * 1024;

const ImgCtx = struct {
    surf: codec.Surface = .{},
    subject_mask: std.ArrayListUnmanaged(u8) = .empty,
    json_buf: std.ArrayListUnmanaged(u8) = .empty,
    err_buf: [256]u8 = @splat(0),
    io_threaded: std.Io.Threaded = undefined,
    roi_x: usize = 0,
    roi_y: usize = 0,
    roi_w: usize = 0,
    roi_h: usize = 0,

    fn io(self: *ImgCtx) std.Io {
        return self.io_threaded.io();
    }

    fn clearErr(self: *ImgCtx) void {
        self.err_buf[0] = 0;
    }

    fn setErr(self: *ImgCtx, msg: []const u8) void {
        const n = @min(msg.len, self.err_buf.len - 1);
        @memcpy(self.err_buf[0..n], msg[0..n]);
        self.err_buf[n] = 0;
    }

    fn setJson(self: *ImgCtx, text: []const u8) [*:0]const u8 {
        self.json_buf.clearRetainingCapacity();
        self.json_buf.ensureTotalCapacity(alloc, text.len + 1) catch return "{}";
        self.json_buf.appendSliceAssumeCapacity(text);
        self.json_buf.appendAssumeCapacity(0);
        return @ptrCast(self.json_buf.items.ptr);
    }

    fn deinit(self: *ImgCtx) void {
        self.surf.deinit(alloc);
        self.subject_mask.deinit(alloc);
        self.json_buf.deinit(alloc);
        self.io_threaded.deinit();
        alloc.destroy(self);
    }
};

fn readRange(io: std.Io, file: std.Io.File, offset: u64, count: usize) ![]u8 {
    if (count == 0) return error.EmptyFile;
    const buf = try alloc.alloc(u8, count);
    errdefer alloc.free(buf);
    var got: usize = 0;
    while (got < count) {
        const n = file.readPositional(io, &.{buf[got..]}, offset + got) catch return error.ReadFailed;
        if (n == 0) break;
        got += n;
    }
    if (got == 0) return error.ReadFailed;
    if (got < count) {
        return alloc.realloc(buf, got) catch buf[0..got];
    }
    return buf;
}

/// Reads an entire UTF-8 path (Windows CreateFileW / POSIX openat via `std.Io`).
fn readAllFile(ctx: *ImgCtx, path_slice: []const u8) ![]u8 {
    if (path_slice.len == 0) return error.InvalidPath;
    const io = ctx.io();
    const file = std.Io.Dir.cwd().openFile(io, path_slice, .{ .mode = .read_only }) catch return error.OpenFailed;
    defer file.close(io);
    const sz_u64 = file.length(io) catch return error.StatFailed;
    if (sz_u64 == 0) return error.EmptyFile;
    if (sz_u64 > max_file_bytes) return error.FileTooLarge;
    return readRange(io, file, 0, @intCast(sz_u64));
}

/// Bounded EXIF/RAW probe: reads only the first 256 KB header chunk for JPEG/PNG/EXIF,
/// reads a small positional chunk for Fujifilm RAF embedded JPEG EXIF, and falls back to
/// a full-file scan only when RAW metadata or preview sits beyond the first 256 KB.
fn probeFile(ctx: *ImgCtx, path_slice: []const u8) !raw_parser.ExifMeta {
    if (path_slice.len == 0) return error.InvalidPath;
    const io = ctx.io();
    const file = std.Io.Dir.cwd().openFile(io, path_slice, .{ .mode = .read_only }) catch return error.OpenFailed;
    defer file.close(io);
    const sz_u64 = file.length(io) catch return error.StatFailed;
    if (sz_u64 == 0) return error.EmptyFile;
    if (sz_u64 > max_file_bytes) return error.FileTooLarge;
    const file_len: usize = @intCast(sz_u64);

    const initial_len = @min(file_len, probe_prefix_bytes);
    const prefix = try readRange(io, file, 0, initial_len);
    defer alloc.free(prefix);

    var meta = raw_parser.inspectBytes(prefix);
    if (file_len <= initial_len) return meta;

    if (std.mem.eql(u8, meta.format, "jpeg")) {
        meta.preview_offset = 0;
        meta.preview_len = file_len;
        return meta;
    }
    if (std.mem.eql(u8, meta.format, "png")) {
        return meta;
    }
    if (std.mem.eql(u8, meta.format, "raf") and prefix.len >= 92) {
        const j_off: usize = std.mem.readInt(u32, prefix[84..88], .big);
        const j_len: usize = std.mem.readInt(u32, prefix[88..92], .big);
        if (j_len >= 16 and j_off <= file_len and j_len <= file_len - j_off) {
            if (j_off + @min(j_len, 64 * 1024) > prefix.len) {
                const chunk_len = @min(j_len, 64 * 1024);
                if (readRange(io, file, j_off, chunk_len)) |chunk| {
                    defer alloc.free(chunk);
                    if (chunk.len >= 2 and chunk[0] == 0xFF and chunk[1] == 0xD8) {
                        meta.preview_offset = j_off;
                        meta.preview_len = j_len;
                        raw_parser.parseJpegExif(chunk, &meta);
                    }
                } else |_| {}
            }
            return meta;
        }
    }

    // For TIFF/CR3/unknown RAWs, only fall back to full read if EXIF or preview was not resolved in the 256 KB header
    const has_exif = meta.make_len > 0 or meta.model_len > 0 or meta.iso > 0 or meta.width > 0;
    if (has_exif and meta.preview_len > 0) return meta;

    const full = try readRange(io, file, 0, file_len);
    defer alloc.free(full);
    return raw_parser.inspectBytes(full);
}

fn writeJsonStr(out: *std.ArrayListUnmanaged(u8), s: []const u8) void {
    out.append(alloc, '"') catch return;
    const valid_utf8 = std.unicode.utf8ValidateSlice(s);
    for (s) |ch| {
        switch (ch) {
            '"' => out.appendSlice(alloc, "\\\"") catch return,
            '\\' => out.appendSlice(alloc, "\\\\") catch return,
            '\n' => out.appendSlice(alloc, "\\n") catch return,
            '\r' => out.appendSlice(alloc, "\\r") catch return,
            '\t' => out.appendSlice(alloc, "\\t") catch return,
            0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F => {
                var esc: [6]u8 = undefined;
                const txt = std.fmt.bufPrint(&esc, "\\u{x:0>4}", .{ch}) catch return;
                out.appendSlice(alloc, txt) catch return;
            },
            0x80...0xFF => {
                if (valid_utf8) {
                    out.append(alloc, ch) catch return;
                } else {
                    // Transcode legacy Latin-1 EXIF byte to valid 2-byte UTF-8
                    out.append(alloc, 0xC0 | (ch >> 6)) catch return;
                    out.append(alloc, 0x80 | (ch & 0x3F)) catch return;
                }
            },
            else => out.append(alloc, ch) catch return,
        }
    }
    out.append(alloc, '"') catch return;
}

const RecipeJson = struct {
    exposure: ?f32 = null,
    contrast: ?f32 = null,
    highlights: ?f32 = null,
    shadows: ?f32 = null,
    temp: ?f32 = null,
    warmth: ?f32 = null,
    tint: ?f32 = null,
    vibrance: ?f32 = null,
    saturation: ?f32 = null,
    clarity: ?f32 = null,
    skin_polish: ?f32 = null,
    skin_tone: ?f32 = null,
    skin_warmth: ?f32 = null,
    skin_brighten: ?f32 = null,
    bg_exposure: ?f32 = null,
    bg_denoise: ?f32 = null,
    bg_soften: ?f32 = null,
    bg_vibrance: ?f32 = null,
    deblur: ?f32 = null,
    deblur_radius: ?f32 = null,
    sharpen: ?f32 = null,
    strength: ?f32 = null,
};

inline fn finiteOr(val: ?f32, fallback: f32) f32 {
    const v = val orelse return fallback;
    return if (std.math.isFinite(v)) v else fallback;
}

fn probeIntoInternal(ctx: *ImgCtx, path_opt: ?[*:0]const u8) bool {
    ctx.clearErr();
    ctx.json_buf.clearRetainingCapacity();

    const path_ptr = path_opt orelse {
        ctx.setErr("null path");
        return false;
    };
    const m = probeFile(ctx, std.mem.span(path_ptr)) catch {
        ctx.setErr("failed to read file");
        return false;
    };

    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(alloc);
    out.appendSlice(alloc, "{\"format\":") catch return false;
    writeJsonStr(&out, m.format);
    out.appendSlice(alloc, ",\"make\":") catch return false;
    writeJsonStr(&out, m.makeSlice());
    out.appendSlice(alloc, ",\"model\":") catch return false;
    writeJsonStr(&out, m.modelSlice());
    out.appendSlice(alloc, ",\"datetime\":") catch return false;
    writeJsonStr(&out, m.datetimeSlice());
    out.appendSlice(alloc, ",\"subsec\":") catch return false;
    writeJsonStr(&out, m.subsecSlice());
    var num_buf: [256]u8 = undefined;
    const tail = std.fmt.bufPrint(
        &num_buf,
        ",\"orientation\":{d},\"iso\":{d},\"fnumber\":{d:.2},\"exposure_s\":{d:.6},\"focal_mm\":{d:.1},\"width\":{d},\"height\":{d},\"preview_offset\":{d},\"preview_len\":{d}}}",
        .{ m.orientation, m.iso, m.fnumber, m.exposure_s, m.focal_mm, m.width, m.height, m.preview_offset, m.preview_len },
    ) catch return false;
    out.appendSlice(alloc, tail) catch return false;
    _ = ctx.setJson(out.items);
    return ctx.json_buf.items.len > 1;
}

pub export fn kimg_version() [*:0]const u8 {
    return core.version;
}

pub export fn kimg_ctx_create() ?*anyopaque {
    const ctx = alloc.create(ImgCtx) catch return null;
    ctx.* = .{
        .io_threaded = std.Io.Threaded.init(alloc, .{}),
    };
    return @ptrCast(ctx);
}

pub export fn kimg_ctx_destroy(raw: ?*anyopaque) void {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return));
    ctx.deinit();
}

pub export fn kimg_ctx_last_error(raw: ?*anyopaque) [*:0]const u8 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return ""));
    return @ptrCast(&ctx.err_buf[0]);
}

pub export fn kimg_probe_json(raw: ?*anyopaque, path: ?[*:0]const u8) [*:0]const u8 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return "{}"));
    if (!probeIntoInternal(ctx, path)) return "{}";
    return @ptrCast(ctx.json_buf.items.ptr);
}

pub export fn kimg_probe_into(raw: ?*anyopaque, path: ?[*:0]const u8) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    if (!probeIntoInternal(ctx, path)) return -1;
    return @intCast(ctx.json_buf.items.len - 1);
}

pub export fn kimg_probe_result(raw: ?*anyopaque) [*:0]const u8 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return "{}"));
    return if (ctx.json_buf.items.len > 1) @ptrCast(ctx.json_buf.items.ptr) else "{}";
}

pub export fn kimg_decode(raw: ?*anyopaque, max_dim: i64, path: ?[*:0]const u8) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    ctx.clearErr();
    const path_ptr = path orelse {
        ctx.setErr("null path");
        return -1;
    };
    const bytes = readAllFile(ctx, std.mem.span(path_ptr)) catch {
        ctx.setErr("failed to read image file");
        return -1;
    };
    defer alloc.free(bytes);
    const dim: usize = if (max_dim > 0) @min(@as(usize, @intCast(max_dim)), codec.max_dimension) else 0;
    const res = codec.decodeImageOrRaw(alloc, bytes, dim) catch {
        ctx.setErr("decode failed");
        return -2;
    };
    ctx.surf.deinit(alloc);
    ctx.surf = res.surf;
    ctx.subject_mask.clearRetainingCapacity();
    return @intCast(ctx.surf.pixels.len);
}

pub export fn kimg_set_dims(raw: ?*anyopaque, width: i64, height: i64) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    ctx.clearErr();
    if (width <= 0 or height <= 0 or width > codec.max_dimension or height > codec.max_dimension) {
        ctx.setErr("invalid dimensions");
        return -1;
    }
    const new_surf = codec.Surface.alloc(alloc, @intCast(width), @intCast(height)) catch {
        ctx.setErr("surface allocation failed");
        return -2;
    };
    ctx.surf.deinit(alloc);
    ctx.surf = new_surf;
    ctx.subject_mask.clearRetainingCapacity();
    return @intCast(ctx.surf.pixels.len);
}

pub export fn kimg_load_rgba(raw: ?*anyopaque, rgba: ?[*]const u8, byte_len: usize) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    ctx.clearErr();
    const src = rgba orelse {
        ctx.setErr("null rgba buffer");
        return -1;
    };
    if (byte_len != ctx.surf.pixels.len) {
        ctx.setErr("rgba buffer size mismatch");
        return -2;
    }
    @memcpy(ctx.surf.pixels, src[0..byte_len]);
    return @intCast(byte_len);
}

pub export fn kimg_width(raw: ?*anyopaque) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return 0));
    return @intCast(ctx.surf.width);
}

pub export fn kimg_height(raw: ?*anyopaque) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return 0));
    return @intCast(ctx.surf.height);
}

pub export fn kimg_copy_rgba(raw: ?*anyopaque, out_rgba: ?[*]u8, byte_len: usize) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    const dst = out_rgba orelse return @intCast(ctx.surf.pixels.len);
    const take = @min(ctx.surf.pixels.len, byte_len);
    if (take > 0) @memcpy(dst[0..take], ctx.surf.pixels[0..take]);
    return @intCast(take);
}

pub export fn kimg_to_tensor_f32(raw: ?*anyopaque, target_size: i64, out_buf: ?[*]u8, byte_len: usize) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    ctx.clearErr();
    const dst = out_buf orelse {
        ctx.setErr("null output buffer");
        return -1;
    };
    if (target_size <= 0 or target_size > codec.max_dimension) {
        ctx.setErr("invalid target size");
        return -1;
    }
    const n = codec.toLetterboxTensorF32(&ctx.surf, @intCast(target_size), dst[0..byte_len]) catch {
        ctx.setErr("tensor export failed");
        return -2;
    };
    return @intCast(n);
}

pub export fn kimg_phash64(raw: ?*anyopaque) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return 0));
    return @bitCast(analysis.phash64(&ctx.surf));
}

pub export fn kimg_dhash64(raw: ?*anyopaque) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return 0));
    return @bitCast(analysis.dhash64(&ctx.surf));
}

pub export fn kimg_phash_hex(raw: ?*anyopaque) [*:0]const u8 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return "0000000000000000"));
    const h = analysis.phash64(&ctx.surf);
    var buf: [16]u8 = undefined;
    const txt = std.fmt.bufPrint(&buf, "{x:0>16}", .{h}) catch "0000000000000000";
    return ctx.setJson(txt);
}

pub export fn kimg_dhash_hex(raw: ?*anyopaque) [*:0]const u8 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return "0000000000000000"));
    const h = analysis.dhash64(&ctx.surf);
    var buf: [16]u8 = undefined;
    const txt = std.fmt.bufPrint(&buf, "{x:0>16}", .{h}) catch "0000000000000000";
    return ctx.setJson(txt);
}

/// Sets the active 16-bit ROI `(x, y, w, h)` using two 32-bit packed integers:
/// `packed_xy = (x << 16) | y`, `packed_wh = (w << 16) | h` (supports `0..65535` cleanly in 48-bit VMs).
pub export fn kimg_set_roi(raw: ?*anyopaque, packed_xy: i64, packed_wh: i64) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    if (packed_xy < 0 or packed_wh < 0) return -1;
    const uxy: u64 = @intCast(packed_xy);
    const uwh: u64 = @intCast(packed_wh);
    ctx.roi_x = @intCast((uxy >> 16) & 0xFFFF);
    ctx.roi_y = @intCast(uxy & 0xFFFF);
    ctx.roi_w = @intCast((uwh >> 16) & 0xFFFF);
    ctx.roi_h = @intCast(uwh & 0xFFFF);
    return 0;
}

/// Computes Tenengrad focus sharpness in `[0.0, 1.0]`:
/// - `packed_roi == 0`: full frame
/// - `packed_roi == -1`: uses the ROI previously configured by `kimg_set_roi`
/// - otherwise: 16-bit packed `(x << 48) | (y << 32) | (w << 16) | h` (coordinates `0..65535`).
pub export fn kimg_sharpness_roi(raw: ?*anyopaque, packed_roi: i64) f64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return 0.0));
    if (packed_roi == 0) {
        return analysis.sharpnessRoi(&ctx.surf, 0, 0, ctx.surf.width, ctx.surf.height);
    }
    if (packed_roi == -1) {
        if (ctx.roi_w == 0 or ctx.roi_h == 0) {
            return analysis.sharpnessRoi(&ctx.surf, 0, 0, ctx.surf.width, ctx.surf.height);
        }
        return analysis.sharpnessRoi(&ctx.surf, ctx.roi_x, ctx.roi_y, ctx.roi_w, ctx.roi_h);
    }
    const u: u64 = @bitCast(packed_roi);
    const x: usize = @intCast((u >> 48) & 0xFFFF);
    const y: usize = @intCast((u >> 32) & 0xFFFF);
    const w: usize = @intCast((u >> 16) & 0xFFFF);
    const h: usize = @intCast(u & 0xFFFF);
    return analysis.sharpnessRoi(&ctx.surf, x, y, w, h);
}

pub export fn kimg_analyze_scene_json(raw: ?*anyopaque, iso_hint: i64) [*:0]const u8 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return "{}"));
    const s = analysis.analyzeScene(&ctx.surf, iso_hint);
    var buf: [768]u8 = undefined;
    const txt = std.fmt.bufPrint(
        &buf,
        "{{\"mean_luma\":{d:.4},\"p98_luma\":{d:.4},\"shadow_clip_pct\":{d:.2},\"highlight_clip_pct\":{d:.2},\"backlit_score\":{d:.4},\"noise_floor\":{d:.4},\"wb_r_gain\":{d:.4},\"wb_b_gain\":{d:.4},\"skin_coverage\":{d:.4},\"skin_luma\":{d:.4},\"skin_cast\":{d:.4},\"suggested_ev\":{d:.4},\"suggested_shadows\":{d:.4},\"suggested_highlights\":{d:.4},\"suggested_skin_brighten\":{d:.4},\"suggested_skin_tone\":{d:.4},\"suggested_bg_exposure\":{d:.4}}}",
        .{ s.mean_luma, s.p98_luma, s.shadow_clip_pct, s.highlight_clip_pct, s.backlit_score, s.noise_floor, s.wb_r_gain, s.wb_b_gain, s.skin_coverage, s.skin_luma, s.skin_cast, s.suggested_ev, s.suggested_shadows, s.suggested_highlights, s.suggested_skin_brighten, s.suggested_skin_tone, s.suggested_bg_exposure },
    ) catch return "{}";
    return ctx.setJson(txt);
}

pub export fn kimg_histogram_u32(raw: ?*anyopaque, out_buf: ?[*]u8, byte_len: usize) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    const dst = out_buf orelse return 4096;
    const n = analysis.computeHistogram(&ctx.surf, dst[0..byte_len]) catch return -1;
    return @intCast(n);
}

pub export fn kimg_set_subject_mask(raw: ?*anyopaque, mask_u8: ?[*]const u8, byte_len: usize) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    ctx.clearErr();
    const src = mask_u8 orelse {
        ctx.setErr("null subject mask");
        return -1;
    };
    const expected = ctx.surf.width * ctx.surf.height;
    if (expected == 0 or byte_len != expected) {
        ctx.setErr("subject mask size mismatch");
        return -2;
    }
    ctx.subject_mask.clearRetainingCapacity();
    ctx.subject_mask.ensureTotalCapacity(alloc, byte_len) catch {
        ctx.setErr("subject mask allocation failed");
        return -3;
    };
    ctx.subject_mask.appendSliceAssumeCapacity(src[0..byte_len]);
    return @intCast(byte_len);
}

pub export fn kimg_clear_subject_mask(raw: ?*anyopaque) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    ctx.clearErr();
    ctx.subject_mask.clearRetainingCapacity();
    return 0;
}

pub export fn kimg_apply_recipe_json(raw: ?*anyopaque, recipe_json: ?[*:0]const u8) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    ctx.clearErr();
    const json_ptr = recipe_json orelse {
        ctx.setErr("null recipe JSON");
        return -1;
    };
    const j = std.mem.span(json_ptr);
    const parsed = std.json.parseFromSlice(RecipeJson, alloc, j, .{ .ignore_unknown_fields = true }) catch {
        ctx.setErr("invalid recipe JSON");
        return -2;
    };
    defer parsed.deinit();
    const v = parsed.value;
    const rec = color_studio.Recipe{
        .exposure = finiteOr(v.exposure, 0.0),
        .contrast = finiteOr(v.contrast, 0.0),
        .highlights = finiteOr(v.highlights, 0.0),
        .shadows = finiteOr(v.shadows, 0.0),
        .temp = finiteOr(v.temp orelse v.warmth, 0.0),
        .tint = finiteOr(v.tint, 0.0),
        .vibrance = finiteOr(v.vibrance, 0.0),
        .saturation = finiteOr(v.saturation, 0.0),
        .clarity = finiteOr(v.clarity, 0.0),
        .skin_polish = finiteOr(v.skin_polish, 0.0),
        .skin_tone = finiteOr(v.skin_tone, 0.0),
        .skin_warmth = finiteOr(v.skin_warmth, 0.0),
        .skin_brighten = finiteOr(v.skin_brighten, 0.0),
        .bg_exposure = finiteOr(v.bg_exposure, 0.0),
        .bg_denoise = finiteOr(v.bg_denoise, 0.0),
        .bg_soften = finiteOr(v.bg_soften, 0.0),
        .bg_vibrance = finiteOr(v.bg_vibrance, 0.0),
        .deblur = finiteOr(v.deblur, 0.0),
        .deblur_radius = finiteOr(v.deblur_radius, 1.5),
        .sharpen = finiteOr(v.sharpen, 0.0),
        .strength = finiteOr(v.strength, 1.0),
    };
    const expected = ctx.surf.width * ctx.surf.height;
    const ext_mask: ?[]const u8 = if (expected > 0 and ctx.subject_mask.items.len == expected) ctx.subject_mask.items else null;
    color_studio.applyRecipeWithMask(&ctx.surf, rec, ext_mask);
    return 0;
}

pub export fn kimg_apply_lut3d(raw: ?*anyopaque, lut_bytes: ?[*]const u8, byte_len: usize) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    ctx.clearErr();
    const src = lut_bytes orelse {
        ctx.setErr("null lut buffer");
        return -1;
    };
    color_studio.applyLut3D(&ctx.surf, src[0..byte_len]) catch {
        ctx.setErr("invalid 3D-LUT buffer");
        return -2;
    };
    return 0;
}

pub export fn kimg_apply_look(raw: ?*anyopaque, strength_pct: i64, look_name: ?[*:0]const u8) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    ctx.clearErr();
    const name_ptr = look_name orelse {
        ctx.setErr("null look name");
        return -1;
    };
    const rec = color_studio.presetLook(std.mem.span(name_ptr), strength_pct);
    color_studio.applyRecipe(&ctx.surf, rec);
    return 0;
}

pub export fn kimg_save_png(raw: ?*anyopaque, path: ?[*:0]const u8) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    ctx.clearErr();
    const path_ptr = path orelse {
        ctx.setErr("null path");
        return -1;
    };
    if (!codec.savePng(&ctx.surf, path_ptr)) {
        ctx.setErr("failed to save PNG");
        return -1;
    }
    return 0;
}

pub export fn kimg_save_jpg(raw: ?*anyopaque, quality: i64, path: ?[*:0]const u8) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    ctx.clearErr();
    const path_ptr = path orelse {
        ctx.setErr("null path");
        return -1;
    };
    if (!codec.saveJpg(&ctx.surf, path_ptr, quality)) {
        ctx.setErr("failed to save JPEG");
        return -1;
    }
    return 0;
}
