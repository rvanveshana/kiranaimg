//! SIMD-Accelerated Decode, Auto-Orientation, Shrink-on-Load Resize & Tensor Export (`codec.zig`).

const std = @import("std");
const raw_parser = @import("raw_parser.zig");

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
        const bytes = try allocator.alloc(u8, w * h * 4);
        return .{ .width = w, .height = h, .pixels = bytes };
    }
};

pub fn decodeImageOrRaw(allocator: std.mem.Allocator, file_bytes: []const u8, max_dim: usize) !struct { surf: Surface, meta: raw_parser.ExifMeta } {
    const meta = raw_parser.inspectBytes(file_bytes);
    const payload: []const u8 = if (meta.preview_len > 0 and meta.preview_offset + meta.preview_len <= file_bytes.len)
        file_bytes[meta.preview_offset .. meta.preview_offset + meta.preview_len]
    else
        file_bytes;

    var w: c_int = 0;
    var h: c_int = 0;
    var comp: c_int = 0;
    const raw_ptr = kimg_stbi_load_mem(payload.ptr, @intCast(payload.len), &w, &h, &comp, 4) orelse return error.DecodeFailed;
    defer kimg_stbi_free(@ptrCast(raw_ptr));

    const sw: usize = @intCast(w);
    const sh: usize = @intCast(h);
    const src_slice = raw_ptr[0 .. sw * sh * 4];

    // Shrink-on-load resize before orientation if max_dim requested
    var resized = if (max_dim > 0 and (sw > max_dim or sh > max_dim))
        try resizeAreaRgba(allocator, src_slice, sw, sh, max_dim)
    else blk: {
        const copy = try allocator.dupe(u8, src_slice);
        break :blk Surface{ .width = sw, .height = sh, .pixels = copy };
    };

    if (meta.orientation >= 2 and meta.orientation <= 8) {
        const oriented = try applyOrientation(allocator, &resized, meta.orientation);
        resized.deinit(allocator);
        resized = oriented;
    }

    return .{ .surf = resized, .meta = meta };
}

pub fn resizeAreaRgba(allocator: std.mem.Allocator, src: []const u8, sw: usize, sh: usize, max_dim: usize) !Surface {
    const scale: f64 = @as(f64, @floatFromInt(max_dim)) / @as(f64, @floatFromInt(@max(sw, sh)));
    const dw: usize = @max(1, @as(usize, @intFromFloat(@round(@as(f64, @floatFromInt(sw)) * scale))));
    const dh: usize = @max(1, @as(usize, @intFromFloat(@round(@as(f64, @floatFromInt(sh)) * scale))));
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

/// Aspect-preserving letterbox resize into NCHW f32 tensor (ImageNet/CLIP normalized [0, 1] -> (x - mean) / std).
pub fn toLetterboxTensorF32(surf: *const Surface, target: usize, out_bytes: []u8) !usize {
    const need_floats = 3 * target * target;
    const need_bytes = need_floats * 4;
    if (out_bytes.len < need_bytes) return error.BufferTooSmall;
    if (surf.width == 0 or surf.height == 0) return error.EmptyImage;

    const out_f32: [*]f32 = @ptrCast(@alignCast(out_bytes.ptr));
    const plane = target * target;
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

    for (0..nh) |dy| {
        const sy = @min(surf.height - 1, (dy * surf.height) / nh);
        for (0..nw) |dx| {
            const sx = @min(surf.width - 1, (dx * surf.width) / nw);
            const si = (sy * surf.width + sx) * 4;
            const di = (oy + dy) * target + (ox + dx);
            const r = @as(f32, @floatFromInt(surf.pixels[si])) / 255.0;
            const g = @as(f32, @floatFromInt(surf.pixels[si + 1])) / 255.0;
            const b = @as(f32, @floatFromInt(surf.pixels[si + 2])) / 255.0;
            out_f32[di] = (r - mean[0]) * inv_std[0];
            out_f32[plane + di] = (g - mean[1]) * inv_std[1];
            out_f32[2 * plane + di] = (b - mean[2]) * inv_std[2];
        }
    }
    return need_bytes;
}

pub fn savePng(surf: *const Surface, path: [*:0]const u8) bool {
    if (surf.width == 0 or surf.height == 0) return false;
    return kimg_stbi_write_png(path, @intCast(surf.width), @intCast(surf.height), 4, surf.pixels.ptr, @intCast(surf.width * 4)) != 0;
}

pub fn saveJpg(surf: *const Surface, path: [*:0]const u8, quality: i64) bool {
    if (surf.width == 0 or surf.height == 0) return false;
    const q: c_int = @intCast(@max(1, @min(quality, 100)));
    return kimg_stbi_write_jpg(path, @intCast(surf.width), @intCast(surf.height), 4, surf.pixels.ptr, q) != 0;
}
