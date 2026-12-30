//! Exported C-ABI (`c_api.zig`) for KiranaIMG.
//! Reusable from KiranaLang (`kirana.ffi`), Python (`ctypes`), C, and Rust.

const std = @import("std");
const core = @import("kiranaimg_core");
const raw_parser = core.raw_parser;
const codec = core.codec;
const analysis = core.analysis;
const color_studio = core.color_studio;

const alloc = std.heap.c_allocator;

const ImgCtx = struct {
    surf: codec.Surface = .{},
    json_buf: std.ArrayListUnmanaged(u8) = .empty,
    err_buf: [256]u8 = @splat(0),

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
        self.json_buf.deinit(alloc);
        alloc.destroy(self);
    }
};

extern "c" fn fseek(stream: *std.c.FILE, offset: c_long, origin: c_int) c_int;
extern "c" fn ftell(stream: *std.c.FILE) c_long;

fn readAllFile(path: [*:0]const u8) ![]u8 {
    const f = std.c.fopen(path, "rb") orelse return error.OpenFailed;
    defer _ = std.c.fclose(f);
    if (fseek(f, 0, 2) != 0) return error.SeekFailed; // SEEK_END = 2
    const sz_raw = ftell(f);
    if (sz_raw <= 0) return error.EmptyFile;
    _ = fseek(f, 0, 0); // SEEK_SET = 0
    const sz: usize = @intCast(sz_raw);
    if (sz > 512 * 1024 * 1024) return error.FileTooLarge;
    const buf = try alloc.alloc(u8, sz);
    errdefer alloc.free(buf);
    const got = std.c.fread(buf.ptr, 1, sz, f);
    if (got != sz) return error.ReadFailed;
    return buf;
}

fn writeJsonStr(out: *std.ArrayListUnmanaged(u8), s: []const u8) void {
    out.append(alloc, '"') catch return;
    for (s) |ch| {
        if (ch == '"' or ch == '\\') {
            out.append(alloc, '\\') catch return;
            out.append(alloc, ch) catch return;
        } else if (ch >= 32 and ch < 127) {
            out.append(alloc, ch) catch return;
        }
    }
    out.append(alloc, '"') catch return;
}

fn parseRecipeField(json: []const u8, key: []const u8, fallback: f32) f32 {
    var needle_buf: [64]u8 = undefined;
    const needle = std.fmt.bufPrint(&needle_buf, "\"{s}\"", .{key}) catch return fallback;
    const idx = std.mem.indexOf(u8, json, needle) orelse return fallback;
    const after = json[idx + needle.len ..];
    const colon = std.mem.indexOfScalar(u8, after, ':') orelse return fallback;
    const rest = std.mem.trimStart(u8, after[colon + 1 ..], " \t\r\n");
    var end: usize = 0;
    while (end < rest.len) : (end += 1) {
        const ch = rest[end];
        if ((ch >= '0' and ch <= '9') or ch == '-' or ch == '+' or ch == '.' or ch == 'e' or ch == 'E') continue;
        break;
    }
    if (end == 0) return fallback;
    return std.fmt.parseFloat(f32, rest[0..end]) catch fallback;
}

export fn kimg_version() [*:0]const u8 {
    return core.version;
}

export fn kimg_ctx_create() ?*anyopaque {
    const ctx = alloc.create(ImgCtx) catch return null;
    ctx.* = .{};
    return @ptrCast(ctx);
}

export fn kimg_ctx_destroy(raw: ?*anyopaque) void {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return));
    ctx.deinit();
}

export fn kimg_ctx_last_error(raw: ?*anyopaque) [*:0]const u8 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return ""));
    return @ptrCast(&ctx.err_buf[0]);
}

export fn kimg_probe_json(raw: ?*anyopaque, path: [*:0]const u8) [*:0]const u8 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return "{}"));
    const bytes = readAllFile(path) catch {
        ctx.setErr("failed to read file");
        return "{}";
    };
    defer alloc.free(bytes);
    const m = raw_parser.inspectBytes(bytes);

    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(alloc);
    out.appendSlice(alloc, "{\"format\":") catch return "{}";
    writeJsonStr(&out, m.format);
    out.appendSlice(alloc, ",\"make\":") catch return "{}";
    writeJsonStr(&out, m.makeSlice());
    out.appendSlice(alloc, ",\"model\":") catch return "{}";
    writeJsonStr(&out, m.modelSlice());
    out.appendSlice(alloc, ",\"datetime\":") catch return "{}";
    writeJsonStr(&out, m.datetimeSlice());
    out.appendSlice(alloc, ",\"subsec\":") catch return "{}";
    writeJsonStr(&out, m.subsecSlice());
    var num_buf: [256]u8 = undefined;
    const tail = std.fmt.bufPrint(
        &num_buf,
        ",\"orientation\":{d},\"iso\":{d},\"fnumber\":{d:.2},\"exposure_s\":{d:.6},\"focal_mm\":{d:.1},\"width\":{d},\"height\":{d},\"preview_offset\":{d},\"preview_len\":{d}}}",
        .{ m.orientation, m.iso, m.fnumber, m.exposure_s, m.focal_mm, m.width, m.height, m.preview_offset, m.preview_len },
    ) catch return "{}";
    out.appendSlice(alloc, tail) catch return "{}";
    return ctx.setJson(out.items);
}

export fn kimg_probe_into(raw: ?*anyopaque, path: [*:0]const u8) i64 {
    _ = kimg_probe_json(raw, path);
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    return @intCast(ctx.json_buf.items.len);
}

export fn kimg_probe_result(raw: ?*anyopaque) [*:0]const u8 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return "{}"));
    return if (ctx.json_buf.items.len > 0) @ptrCast(ctx.json_buf.items.ptr) else "{}";
}

export fn kimg_decode(raw: ?*anyopaque, max_dim: i64, path: [*:0]const u8) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    const bytes = readAllFile(path) catch {
        ctx.setErr("failed to read image file");
        return -1;
    };
    defer alloc.free(bytes);
    const dim: usize = if (max_dim > 0) @intCast(max_dim) else 0;
    const res = codec.decodeImageOrRaw(alloc, bytes, dim) catch {
        ctx.setErr("decode failed");
        return -2;
    };
    ctx.surf.deinit(alloc);
    ctx.surf = res.surf;
    return @intCast(ctx.surf.pixels.len);
}

export fn kimg_set_dims(raw: ?*anyopaque, width: i64, height: i64) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    if (width <= 0 or height <= 0) return -1;
    ctx.surf.deinit(alloc);
    ctx.surf = codec.Surface.alloc(alloc, @intCast(width), @intCast(height)) catch return -2;
    return @intCast(ctx.surf.pixels.len);
}

export fn kimg_load_rgba(raw: ?*anyopaque, rgba: ?[*]const u8, byte_len: usize) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    const src = rgba orelse return -1;
    if (byte_len != ctx.surf.pixels.len) return -2;
    @memcpy(ctx.surf.pixels, src[0..byte_len]);
    return @intCast(byte_len);
}

export fn kimg_width(raw: ?*anyopaque) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return 0));
    return @intCast(ctx.surf.width);
}

export fn kimg_height(raw: ?*anyopaque) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return 0));
    return @intCast(ctx.surf.height);
}

export fn kimg_copy_rgba(raw: ?*anyopaque, out_rgba: ?[*]u8, byte_len: usize) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    const dst = out_rgba orelse return @intCast(ctx.surf.pixels.len);
    const take = @min(ctx.surf.pixels.len, byte_len);
    if (take > 0) @memcpy(dst[0..take], ctx.surf.pixels[0..take]);
    return @intCast(take);
}

export fn kimg_to_tensor_f32(raw: ?*anyopaque, target_size: i64, out_buf: ?[*]u8, byte_len: usize) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    const dst = out_buf orelse return -1;
    if (target_size <= 0) return -1;
    const n = codec.toLetterboxTensorF32(&ctx.surf, @intCast(target_size), dst[0..byte_len]) catch return -2;
    return @intCast(n);
}

export fn kimg_phash_hex(raw: ?*anyopaque) [*:0]const u8 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return "0000000000000000"));
    const h = analysis.phash64(&ctx.surf);
    var buf: [16]u8 = undefined;
    const txt = std.fmt.bufPrint(&buf, "{x:0>16}", .{h}) catch "0000000000000000";
    return ctx.setJson(txt);
}

export fn kimg_dhash_hex(raw: ?*anyopaque) [*:0]const u8 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return "0000000000000000"));
    const h = analysis.dhash64(&ctx.surf);
    var buf: [16]u8 = undefined;
    const txt = std.fmt.bufPrint(&buf, "{x:0>16}", .{h}) catch "0000000000000000";
    return ctx.setJson(txt);
}

export fn kimg_sharpness_roi(raw: ?*anyopaque, packed_roi: i64) f64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return 0.0));
    if (packed_roi <= 0) {
        return analysis.sharpnessRoi(&ctx.surf, 0, 0, ctx.surf.width, ctx.surf.height);
    }
    const u: u64 = @bitCast(packed_roi);
    const x: usize = @intCast((u >> 33) & 0x7FF);
    const y: usize = @intCast((u >> 22) & 0x7FF);
    const w: usize = @intCast((u >> 11) & 0x7FF);
    const h: usize = @intCast(u & 0x7FF);
    return analysis.sharpnessRoi(&ctx.surf, x, y, w, h);
}

export fn kimg_analyze_scene_json(raw: ?*anyopaque, iso_hint: i64) [*:0]const u8 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return "{}"));
    const s = analysis.analyzeScene(&ctx.surf, iso_hint);
    var buf: [384]u8 = undefined;
    const txt = std.fmt.bufPrint(
        &buf,
        "{{\"mean_luma\":{d:.4},\"shadow_clip_pct\":{d:.2},\"highlight_clip_pct\":{d:.2},\"backlit_score\":{d:.4},\"noise_floor\":{d:.4},\"wb_r_gain\":{d:.4},\"wb_b_gain\":{d:.4},\"suggested_ev\":{d:.4},\"suggested_shadows\":{d:.4},\"suggested_highlights\":{d:.4}}}",
        .{ s.mean_luma, s.shadow_clip_pct, s.highlight_clip_pct, s.backlit_score, s.noise_floor, s.wb_r_gain, s.wb_b_gain, s.suggested_ev, s.suggested_shadows, s.suggested_highlights },
    ) catch return "{}";
    return ctx.setJson(txt);
}

export fn kimg_histogram_u32(raw: ?*anyopaque, out_buf: ?[*]u8, byte_len: usize) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    const dst = out_buf orelse return 4096;
    const n = analysis.computeHistogram(&ctx.surf, dst[0..byte_len]) catch return -1;
    return @intCast(n);
}

export fn kimg_apply_recipe_json(raw: ?*anyopaque, recipe_json: [*:0]const u8) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    const j = std.mem.span(recipe_json);
    const rec = color_studio.Recipe{
        .exposure = parseRecipeField(j, "exposure", 0.0),
        .contrast = parseRecipeField(j, "contrast", 0.0),
        .highlights = parseRecipeField(j, "highlights", 0.0),
        .shadows = parseRecipeField(j, "shadows", 0.0),
        .temp = parseRecipeField(j, "temp", 0.0),
        .tint = parseRecipeField(j, "tint", 0.0),
        .vibrance = parseRecipeField(j, "vibrance", 0.0),
        .saturation = parseRecipeField(j, "saturation", 0.0),
        .clarity = parseRecipeField(j, "clarity", 0.0),
        .skin_polish = parseRecipeField(j, "skin_polish", 0.0),
        .strength = parseRecipeField(j, "strength", 1.0),
    };
    color_studio.applyRecipe(&ctx.surf, rec);
    return 0;
}

export fn kimg_apply_lut3d(raw: ?*anyopaque, lut_bytes: ?[*]const u8, byte_len: usize) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    const src = lut_bytes orelse return -1;
    color_studio.applyLut3D(&ctx.surf, src[0..byte_len]) catch return -2;
    return 0;
}

export fn kimg_apply_look(raw: ?*anyopaque, strength_pct: i64, look_name: [*:0]const u8) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    const rec = color_studio.presetLook(std.mem.span(look_name), strength_pct);
    color_studio.applyRecipe(&ctx.surf, rec);
    return 0;
}

export fn kimg_save_png(raw: ?*anyopaque, path: [*:0]const u8) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    return if (codec.savePng(&ctx.surf, path)) 0 else -1;
}

export fn kimg_save_jpg(raw: ?*anyopaque, quality: i64, path: [*:0]const u8) i64 {
    const ctx: *ImgCtx = @ptrCast(@alignCast(raw orelse return -1));
    return if (codec.saveJpg(&ctx.surf, path, quality)) 0 else -1;
}
