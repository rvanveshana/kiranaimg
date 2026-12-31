//! Perceptual Hashing (DCT pHash + dHash), Eye/Subject-ROI Tenengrad Focus,
//! 256-bin RGB+Luma Histogram & Studio Scene/Lighting/Noise Analyzer (`analysis.zig`).

const std = @import("std");
const Surface = @import("codec.zig").Surface;

/// Precomputed 8x32 DCT-II cosine basis table (eliminates 10,240 runtime `cosf` calls per pHash).
const dct_cos_table: [8][32]f32 = blk: {
    @setEvalBranchQuota(16000);
    var tbl: [8][32]f32 = undefined;
    const pi_32: f64 = std.math.pi / 32.0;
    for (0..8) |u| {
        for (0..32) |x| {
            tbl[u][x] = @floatCast(@cos((@as(f64, @floatFromInt(x)) + 0.5) * @as(f64, @floatFromInt(u)) * pi_32));
        }
    }
    break :blk tbl;
};

inline fn lumaAt(surf: *const Surface, x: usize, y: usize) f32 {
    const i = (y * surf.width + x) * 4;
    return 0.299 * @as(f32, @floatFromInt(surf.pixels[i])) +
        0.587 * @as(f32, @floatFromInt(surf.pixels[i + 1])) +
        0.114 * @as(f32, @floatFromInt(surf.pixels[i + 2]));
}

/// Box-averaged luma downsample over `[x0, x1) x [y0, y1)` for aliasing-resistant hashing.
fn boxLuma(surf: *const Surface, x0: usize, x1_raw: usize, y0: usize, y1_raw: usize) f32 {
    const x1 = @min(surf.width, @max(x0 + 1, x1_raw));
    const y1 = @min(surf.height, @max(y0 + 1, y1_raw));
    const step_x = @max(@as(usize, 1), (x1 - x0) / 8);
    const step_y = @max(@as(usize, 1), (y1 - y0) / 8);
    var sum: f32 = 0.0;
    var count: f32 = 0.0;
    var sy = y0;
    while (sy < y1) : (sy += step_y) {
        const row_off = sy * surf.width * 4;
        var sx = x0;
        while (sx < x1) : (sx += step_x) {
            const o = row_off + sx * 4;
            sum += 0.299 * @as(f32, @floatFromInt(surf.pixels[o])) +
                0.587 * @as(f32, @floatFromInt(surf.pixels[o + 1])) +
                0.114 * @as(f32, @floatFromInt(surf.pixels[o + 2]));
            count += 1.0;
        }
    }
    return sum / @max(count, 1.0);
}

/// 64-bit Difference Hash (dHash) on box-averaged 9x8 grayscale downsample (<0.05ms).
pub fn dhash64(surf: *const Surface) u64 {
    if (surf.width < 2 or surf.height < 2) return 0;
    var grid: [8][9]f32 = undefined;
    for (0..8) |y| {
        const y0 = (y * surf.height) / 8;
        const y1 = ((y + 1) * surf.height) / 8;
        for (0..9) |x| {
            const x0 = (x * surf.width) / 9;
            const x1 = ((x + 1) * surf.width) / 9;
            grid[y][x] = boxLuma(surf, x0, x1, y0, y1);
        }
    }
    var bits: u64 = 0;
    var shift: u6 = 0;
    for (0..8) |y| {
        for (0..8) |x| {
            if (grid[y][x] > grid[y][x + 1]) bits |= (@as(u64, 1) << shift);
            shift +%= 1;
        }
    }
    return bits;
}

/// 64-bit Perceptual Hash (box-averaged 32x32 -> separable 2D DCT top-left 8x8 low-frequency coefficients).
pub fn phash64(surf: *const Surface) u64 {
    if (surf.width < 2 or surf.height < 2) return 0;
    var small: [32][32]f32 = undefined;
    for (0..32) |y| {
        const y0 = (y * surf.height) / 32;
        const y1 = ((y + 1) * surf.height) / 32;
        for (0..32) |x| {
            const x0 = (x * surf.width) / 32;
            const x1 = ((x + 1) * surf.width) / 32;
            small[y][x] = boxLuma(surf, x0, x1, y0, y1);
        }
    }
    // Separable 1D DCT along rows then columns using comptime cosine table
    var row_dct: [32][8]f32 = undefined;
    for (0..32) |y| {
        for (0..8) |u| {
            var sum: f32 = 0.0;
            const basis = dct_cos_table[u];
            for (0..32) |x| {
                sum += small[y][x] * basis[x];
            }
            row_dct[y][u] = sum;
        }
    }
    var coeffs: [64]f32 = undefined;
    for (0..8) |v| {
        const basis = dct_cos_table[v];
        for (0..8) |u| {
            var sum: f32 = 0.0;
            for (0..32) |y| {
                sum += row_dct[y][u] * basis[y];
            }
            coeffs[v * 8 + u] = sum;
        }
    }
    // Median of the 63 AC coefficients (skip DC at index 0)
    var ac: [63]f32 = coeffs[1..64].*;
    std.mem.sort(f32, &ac, {}, std.sort.asc(f32));
    const med = ac[31];
    var bits: u64 = 0;
    for (0..64) |i| {
        if (i > 0 and coeffs[i] > med) bits |= (@as(u64, 1) << @as(u6, @intCast(i)));
    }
    return bits;
}

/// Eye/Subject-ROI Tenengrad (Sobel gradient energy) normalized by local contrast.
/// Eliminates the dead-center-crop & high-ISO grain flaws of naive Laplacian variance.
pub fn sharpnessRoi(surf: *const Surface, rx: usize, ry: usize, rw: usize, rh: usize) f64 {
    if (surf.width < 4 or surf.height < 4) return 0.0;
    const x0 = @max(@as(usize, 1), @min(rx, surf.width - 2));
    const y0 = @max(@as(usize, 1), @min(ry, surf.height - 2));
    const x1 = @min(surf.width - 1, x0 +| @max(@as(usize, 2), rw));
    const y1 = @min(surf.height - 1, y0 +| @max(@as(usize, 2), rh));
    if (x1 <= x0 or y1 <= y0) return 0.0;

    var grad_sum: f64 = 0.0;
    var mean_sum: f64 = 0.0;
    var sq_sum: f64 = 0.0;
    var count: f64 = 0.0;

    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) {
            const tl = lumaAt(surf, x - 1, y - 1);
            const tc = lumaAt(surf, x, y - 1);
            const tr = lumaAt(surf, x + 1, y - 1);
            const ml = lumaAt(surf, x - 1, y);
            const mc = lumaAt(surf, x, y);
            const mr = lumaAt(surf, x + 1, y);
            const bl = lumaAt(surf, x - 1, y + 1);
            const bc = lumaAt(surf, x, y + 1);
            const br = lumaAt(surf, x + 1, y + 1);

            const gx: f64 = (-tl + tr - 2.0 * ml + 2.0 * mr - bl + br);
            const gy: f64 = (-tl - 2.0 * tc - tr + bl + 2.0 * bc + br);
            // Soft noise floor threshold suppresses sensor grain from inflating score
            const mag2 = gx * gx + gy * gy;
            if (mag2 > 400.0) grad_sum += @sqrt(mag2);
            mean_sum += mc;
            sq_sum += @as(f64, mc) * @as(f64, mc);
            count += 1.0;
        }
    }
    if (count < 1.0) return 0.0;
    const mean = mean_sum / count;
    const variance = @max(1.0, (sq_sum / count) - (mean * mean));
    const contrast = @sqrt(variance);
    const raw_tenengrad = (grad_sum / count) / @max(contrast, 18.0);
    // Normalize cleanly into [0.0, 1.0] perceptual sharpness range
    return @min(1.0, raw_tenengrad / 6.5);
}

pub const SceneStats = struct {
    mean_luma: f64,
    shadow_clip_pct: f64,
    highlight_clip_pct: f64,
    backlit_score: f64,
    noise_floor: f64,
    wb_r_gain: f64,
    wb_b_gain: f64,
    suggested_ev: f64,
    suggested_shadows: f64,
    suggested_highlights: f64,
};

pub fn analyzeScene(surf: *const Surface, iso_hint: i64) SceneStats {
    if (surf.width == 0 or surf.height == 0) {
        return .{ .mean_luma = 0.5, .shadow_clip_pct = 0, .highlight_clip_pct = 0, .backlit_score = 0, .noise_floor = 0, .wb_r_gain = 1, .wb_b_gain = 1, .suggested_ev = 0, .suggested_shadows = 0, .suggested_highlights = 0 };
    }
    const step_x = @max(@as(usize, 1), surf.width / 128);
    const step_y = @max(@as(usize, 1), surf.height / 128);
    var sum_l: f64 = 0;
    var sum_r: f64 = 0;
    var sum_g: f64 = 0;
    var sum_b: f64 = 0;
    var center_l: f64 = 0;
    var center_n: f64 = 0;
    var border_l: f64 = 0;
    var border_n: f64 = 0;
    var sh_clip: f64 = 0;
    var hi_clip: f64 = 0;
    var flat_diff: f64 = 0;
    var flat_n: f64 = 0;
    var n: f64 = 0;

    var y: usize = 0;
    while (y < surf.height) : (y += step_y) {
        var x: usize = 0;
        while (x < surf.width) : (x += step_x) {
            const i = (y * surf.width + x) * 4;
            const r = @as(f64, @floatFromInt(surf.pixels[i])) / 255.0;
            const g = @as(f64, @floatFromInt(surf.pixels[i + 1])) / 255.0;
            const b = @as(f64, @floatFromInt(surf.pixels[i + 2])) / 255.0;
            const l = 0.299 * r + 0.587 * g + 0.114 * b;
            sum_l += l;
            sum_r += r;
            sum_g += g;
            sum_b += b;
            if (l < 0.04) sh_clip += 1.0;
            if (l > 0.96) hi_clip += 1.0;
            const in_cx = x * 4 >= surf.width and x * 4 <= surf.width * 3;
            const in_cy = y * 4 >= surf.height and y * 4 <= surf.height * 3;
            if (in_cx and in_cy) {
                center_l += l;
                center_n += 1.0;
            } else {
                border_l += l;
                border_n += 1.0;
            }
            if (x + 1 < surf.width) {
                const l2 = @as(f64, lumaAt(surf, x + 1, y)) / 255.0;
                const d = @abs(l - l2);
                if (d < 0.06) {
                    flat_diff += d;
                    flat_n += 1.0;
                }
            }
            n += 1.0;
        }
    }
    const mean_l = sum_l / @max(n, 1.0);
    const avg_r = sum_r / @max(n, 1.0);
    const avg_g = sum_g / @max(n, 1.0);
    const avg_b = sum_b / @max(n, 1.0);
    const c_mean = center_l / @max(center_n, 1.0);
    const b_mean = border_l / @max(border_n, 1.0);
    const backlit = @max(0.0, b_mean - c_mean);
    const noise_est = (flat_diff / @max(flat_n, 1.0)) * 25.0 + (if (iso_hint >= 1600) @min(0.6, @as(f64, @floatFromInt(iso_hint)) / 12800.0) else 0.0);

    // Gray-world damped auto WB (40% strength to preserve natural warm ambience)
    const gray = (avg_r + avg_g + avg_b) / 3.0;
    const wb_r = 1.0 + 0.40 * ((gray / @max(avg_r, 0.05)) - 1.0);
    const wb_b = 1.0 + 0.40 * ((gray / @max(avg_b, 0.05)) - 1.0);

    const target_l: f64 = 0.47;
    const ev = std.math.clamp((target_l - mean_l) * 1.4, -0.85, 0.95);
    const shadows: f64 = if (backlit > 0.14) @min(0.65, backlit * 1.8) else if (sh_clip / @max(n, 1.0) > 0.12) 0.28 else 0.0;
    const highlights: f64 = if (hi_clip / @max(n, 1.0) > 0.05) -0.35 else 0.0;

    return .{
        .mean_luma = mean_l,
        .shadow_clip_pct = (sh_clip / @max(n, 1.0)) * 100.0,
        .highlight_clip_pct = (hi_clip / @max(n, 1.0)) * 100.0,
        .backlit_score = backlit,
        .noise_floor = @min(1.0, noise_est),
        .wb_r_gain = std.math.clamp(wb_r, 0.80, 1.25),
        .wb_b_gain = std.math.clamp(wb_b, 0.80, 1.25),
        .suggested_ev = ev,
        .suggested_shadows = shadows,
        .suggested_highlights = highlights,
    };
}

/// Fills 4 x 256 u32 bins (R, G, B, Luma) into a 4096-byte buffer.
pub fn computeHistogram(surf: *const Surface, out_bytes: []u8) !usize {
    if (out_bytes.len < 4096) return error.BufferTooSmall;
    var bins: [1024]u32 = @splat(0);
    const total = surf.width * surf.height;
    const step = @max(@as(usize, 1), total / 160000);
    var p: usize = 0;
    while (p < total) : (p += step) {
        const i = p * 4;
        const r = surf.pixels[i];
        const g = surf.pixels[i + 1];
        const b = surf.pixels[i + 2];
        const l: u8 = @intCast(@min(255, (@as(u32, r) * 77 + @as(u32, g) * 150 + @as(u32, b) * 29) >> 8));
        bins[@as(usize, r)] += 1;
        bins[256 + @as(usize, g)] += 1;
        bins[512 + @as(usize, b)] += 1;
        bins[768 + @as(usize, l)] += 1;
    }
    const raw = std.mem.sliceAsBytes(&bins);
    @memcpy(out_bytes[0..4096], raw);
    return 4096;
}
