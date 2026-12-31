//! SIMD-Accelerated Decode, Auto-Orientation, Shrink-on-Load Resize & Tensor Export (`codec.zig`).

const std = @import("std");
const raw_parser = @import("raw_parser.zig");

pub const max_dimension: usize = 65536;

extern "c" fn kimg_stbi_load_mem(data: [*]const u8, len: c_int, w: *c_int, h: *c_int, comp: *c_int, req_comp: c_int) ?[*]u8;
extern "c" fn kimg_stbi_free(ptr: ?*anyopaque) void;
extern "c" fn kimg_stbi_write_png(path: [*:0]const u8, w: c_int, h: c_int, comp: c_int, data: [*]const u8, stride: c_int) c_int;
extern "c" fn kimg_stbi_write_jpg(path: [*:0]const u8, w: c_int, h: c_int, comp: c_int, data: [*]const u8, quality: c_int) c_int;

pub const Surface = struct {
    width: usize = 0,
    height: usize = 0,
    pixels: []u8 = &.{}, // RGBA8

    pub fn deinit(self: *Surface, allocator: std.mem.Allocator) void {
        if (self.pixels.len > 0) allocator.free(self.pixels);
        self.* = .{};
    }

    pub fn alloc(allocator: std.mem.Allocator, w: usize, h: usize) !Surface {
        if (w == 0 or h == 0 or w > max_dimension or h > max_dimension) return error.InvalidDimensions;
        const px_count = std.math.mul(usize, w, h) catch return error.Overflow;
        const byte_count = std.math.mul(usize, px_count, 4) catch return error.Overflow;
        const bytes = try allocator.alloc(u8, byte_count);
        return .{ .width = w, .height = h, .pixels = bytes };
    }
};

pub fn decodeImageOrRaw(allocator: std.mem.Allocator, file_bytes: []const u8, max_dim: usize) !struct { surf: Surface, meta: raw_parser.ExifMeta } {
    const meta = raw_parser.inspectBytes(file_bytes);
    const payload: []const u8 = if (meta.preview_len > 0 and meta.preview_offset <= file_bytes.len and meta.preview_len <= file_bytes.len - meta.preview_offset)
        file_bytes[meta.preview_offset .. meta.preview_offset + meta.preview_len]
    else
        file_bytes;

    if (payload.len == 0 or payload.len > std.math.maxInt(c_int)) return error.DecodeFailed;

    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    const raw_ptr = kimg_stbi_load_mem(payload.ptr, @intCast(payload.len), &w, &h, &comp, 4) orelse return error.DecodeFailed;
    defer kimg_stbi_free(@ptrCast(raw_ptr));

    if (w <= 0 or h <= 0) return error.InvalidDimensions;
    const sw: usize = @intCast(w);
    const sh: usize = @intCast(h);
    if (sw > max_dimension or sh > max_dimension) return error.InvalidDimensions;
    const px_count = std.math.mul(usize, sw, sh) catch return error.Overflow;
    const byte_count = std.math.mul(usize, px_count, 4) catch return error.Overflow;
    const src_slice = raw_ptr[0..byte_count];

    // Shrink-on-load resize before orientation if max_dim requested
    var resized = if (max_dim > 0 and (sw > max_dim or sh > max_dim))
        try resizeAreaRgba(allocator, src_slice, sw, sh, @min(max_dim, max_dimension))
    else blk: {
        const copy = try allocator.dupe(u8, src_slice);
        break :blk Surface{ .width = sw, .height = sh, .pixels = copy };
    };
    errdefer resized.deinit(allocator);

    if (meta.orientation >= 2 and meta.orientation <= 8) {
        const oriented = try applyOrientation(allocator, &resized, meta.orientation);
        resized.deinit(allocator);
        resized = oriented;
    }

    return .{ .surf = resized, .meta = meta };
}

pub fn resizeAreaRgba(allocator: std.mem.Allocator, src: []const u8, sw: usize, sh: usize, max_dim: usize) !Surface {
    if (sw == 0 or sh == 0 or max_dim == 0 or sw > max_dimension or sh > max_dimension) return error.InvalidDimensions;
    const need_src = std.math.mul(usize, std.math.mul(usize, sw, sh) catch return error.Overflow, 4) catch return error.Overflow;
    if (src.len < need_src) return error.InvalidDimensions;

    const scale: f64 = @as(f64, @floatFromInt(max_dim)) / @as(f64, @floatFromInt(@max(sw, sh)));
    const dw: usize = @max(1, @min(max_dimension, @as(usize, @intFromFloat(@round(@as(f64, @floatFromInt(sw)) * scale)))));
    const dh: usize = @max(1, @min(max_dimension, @as(usize, @intFromFloat(@round(@as(f64, @floatFromInt(sh)) * scale)))));
    var dst = try Surface.alloc(allocator, dw, dh);
    errdefer dst.deinit(allocator);

    const sx_step: f32 = @as(f32, @floatFromInt(sw)) / @as(f32, @floatFromInt(dw));
    const sy_step: f32 = @as(f32, @floatFromInt(sh)) / @as(f32, @floatFromInt(dh));
    const sub_x: usize = @max(1, @as(usize, @intFromFloat(sx_step)) / 3);
    const sub_y: usize = @max(1, @as(usize, @intFromFloat(sy_step)) / 3);

    for (0..dh) |dy| {
        const y0: usize = @min(sh - 1, @as(usize, @intFromFloat(@as(f32, @floatFromInt(dy)) * sy_step)));
        const y1: usize = @min(sh, @max(y0 + 1, @as(usize, @intFromFloat(@as(f32, @floatFromInt(dy + 1)) * sy_step))));
        for (0..dw) |dx| {
            const x0: usize = @min(sw - 1, @as(usize, @intFromFloat(@as(f32, @floatFromInt(dx)) * sx_step)));
            const x1: usize = @min(sw, @max(x0 + 1, @as(usize, @intFromFloat(@as(f32, @floatFromInt(dx + 1)) * sx_step))));
            var acc: @Vector(4, u32) = .{ 0, 0, 0, 0 };
            var count: u32 = 0;
            var sy = y0;
            while (sy < y1) : (sy += sub_y) {
                const row_off = sy * sw * 4;
                var sx = x0;
                while (sx < x1) : (sx += sub_x) {
                    const o = row_off + sx * 4;
                    acc += .{ src[o], src[o + 1], src[o + 2], src[o + 3] };
                    count += 1;
                }
            }
            const inv = @max(count, 1);
            const di = (dy * dw + dx) * 4;
            dst.pixels[di] = @intCast(acc[0] / inv);
            dst.pixels[di + 1] = @intCast(acc[1] / inv);
            dst.pixels[di + 2] = @intCast(acc[2] / inv);
            dst.pixels[di + 3] = @intCast(acc[3] / inv);
        }
    }
    return dst;
}

fn applyOrientation(allocator: std.mem.Allocator, src: *const Surface, orient: u16) !Surface {
    const sw = src.width;
    const sh = src.height;
    const swap_wh = orient >= 5 and orient <= 8;
    const dw = if (swap_wh) sh else sw;
    const dh = if (swap_wh) sw else sh;
    var dst = try Surface.alloc(allocator, dw, dh);
    for (0..sh) |y| {
        for (0..sw) |x| {
            const p = switch (orient) {
                2 => .{ sw - 1 - x, y },
                3 => .{ sw - 1 - x, sh - 1 - y },
                4 => .{ x, sh - 1 - y },
                5 => .{ y, x },
                6 => .{ sh - 1 - y, x },
                7 => .{ sh - 1 - y, sw - 1 - x },
                8 => .{ y, sw - 1 - x },
                else => .{ x, y },
            };
            const si = (y * sw + x) * 4;
            const di = (p[1] * dw + p[0]) * 4;
            dst.pixels[di..][0..4].* = src.pixels[si..][0..4].*;
        }
    }
    return dst;
}

/// Aspect-preserving bilinear letterbox resize into NCHW f32 tensor (CLIP normalized: (x - mean) / std).
/// Accepts arbitrarily aligned byte buffers safely via `align(1)` element access.
pub fn toLetterboxTensorF32(surf: *const Surface, target: usize, out_bytes: []u8) !usize {
    if (target == 0 or target > max_dimension) return error.InvalidDimensions;
    const plane = std.math.mul(usize, target, target) catch return error.Overflow;
    const need_floats = std.math.mul(usize, 3, plane) catch return error.Overflow;
    const need_bytes = std.math.mul(usize, need_floats, 4) catch return error.Overflow;
    if (out_bytes.len < need_bytes) return error.BufferTooSmall;
    if (surf.width == 0 or surf.height == 0) return error.EmptyImage;

    const out_f32: [*]align(1) f32 = @ptrCast(out_bytes.ptr);
    const mean = [3]f32{ 0.48145466, 0.4578275, 0.40821073 };
    const inv_std = [3]f32{ 1.0 / 0.26862954, 1.0 / 0.26130258, 1.0 / 0.27577711 };

    // Fill with neutral mid-gray normalized value
    const pad = [3]f32{ (0.5 - mean[0]) * inv_std[0], (0.5 - mean[1]) * inv_std[1], (0.5 - mean[2]) * inv_std[2] };
    for (0..plane) |i| {
        out_f32[i] = pad[0];
        out_f32[plane + i] = pad[1];
        out_f32[2 * plane + i] = pad[2];
    }

    const scale: f32 = @as(f32, @floatFromInt(target)) / @as(f32, @floatFromInt(@max(surf.width, surf.height)));
    const nw: usize = @max(1, @min(target, @as(usize, @intFromFloat(@round(@as(f32, @floatFromInt(surf.width)) * scale)))));
    const nh: usize = @max(1, @min(target, @as(usize, @intFromFloat(@round(@as(f32, @floatFromInt(surf.height)) * scale)))));
    const ox = (target - nw) / 2;
    const oy = (target - nh) / 2;

    const sw_f: f32 = @floatFromInt(surf.width);
    const sh_f: f32 = @floatFromInt(surf.height);
    const nw_f: f32 = @floatFromInt(nw);
    const nh_f: f32 = @floatFromInt(nh);
    const max_x_f: f32 = @floatFromInt(surf.width - 1);
    const max_y_f: f32 = @floatFromInt(surf.height - 1);
    const inv255: f32 = 1.0 / 255.0;

    for (0..nh) |dy| {
        const fy = std.math.clamp(((@as(f32, @floatFromInt(dy)) + 0.5) * sh_f / nh_f) - 0.5, 0.0, max_y_f);
        const y0: usize = @intFromFloat(@floor(fy));
        const y1: usize = @min(surf.height - 1, y0 + 1);
        const wy = fy - @as(f32, @floatFromInt(y0));
        const wy0 = 1.0 - wy;
        const row0 = y0 * surf.width * 4;
        const row1 = y1 * surf.width * 4;
        const dst_row = (oy + dy) * target + ox;

        for (0..nw) |dx| {
            const fx = std.math.clamp(((@as(f32, @floatFromInt(dx)) + 0.5) * sw_f / nw_f) - 0.5, 0.0, max_x_f);
            const x0: usize = @intFromFloat(@floor(fx));
            const x1: usize = @min(surf.width - 1, x0 + 1);
            const wx = fx - @as(f32, @floatFromInt(x0));
            const wx0 = 1.0 - wx;

            const w00 = wx0 * wy0;
            const w10 = wx * wy0;
            const w01 = wx0 * wy;
            const w11 = wx * wy;

            const o00 = row0 + x0 * 4;
            const o10 = row0 + x1 * 4;
            const o01 = row1 + x0 * 4;
            const o11 = row1 + x1 * 4;

            const r = (w00 * @as(f32, @floatFromInt(surf.pixels[o00])) +
                w10 * @as(f32, @floatFromInt(surf.pixels[o10])) +
                w01 * @as(f32, @floatFromInt(surf.pixels[o01])) +
                w11 * @as(f32, @floatFromInt(surf.pixels[o11]))) * inv255;
            const g = (w00 * @as(f32, @floatFromInt(surf.pixels[o00 + 1])) +
                w10 * @as(f32, @floatFromInt(surf.pixels[o10 + 1])) +
                w01 * @as(f32, @floatFromInt(surf.pixels[o01 + 1])) +
                w11 * @as(f32, @floatFromInt(surf.pixels[o11 + 1]))) * inv255;
            const b = (w00 * @as(f32, @floatFromInt(surf.pixels[o00 + 2])) +
                w10 * @as(f32, @floatFromInt(surf.pixels[o10 + 2])) +
                w01 * @as(f32, @floatFromInt(surf.pixels[o01 + 2])) +
                w11 * @as(f32, @floatFromInt(surf.pixels[o11 + 2]))) * inv255;

            const di = dst_row + dx;
            out_f32[di] = (r - mean[0]) * inv_std[0];
            out_f32[plane + di] = (g - mean[1]) * inv_std[1];
            out_f32[2 * plane + di] = (b - mean[2]) * inv_std[2];
        }
    }
    return need_bytes;
}

pub fn savePng(surf: *const Surface, path: [*:0]const u8) bool {
    if (surf.width == 0 or surf.height == 0 or surf.width > max_dimension or surf.height > max_dimension) return false;
    return kimg_stbi_write_png(path, @intCast(surf.width), @intCast(surf.height), 4, surf.pixels.ptr, @intCast(surf.width * 4)) != 0;
}

pub fn saveJpg(surf: *const Surface, path: [*:0]const u8, quality: i64) bool {
    if (surf.width == 0 or surf.height == 0 or surf.width > max_dimension or surf.height > max_dimension) return false;
    const q: c_int = @intCast(@max(1, @min(quality, 100)));
    return kimg_stbi_write_jpg(path, @intCast(surf.width), @intCast(surf.height), 4, surf.pixels.ptr, q) != 0;
}
