//! Perceptual Hashing (DCT pHash + dHash), Eye/Subject-ROI Tenengrad Focus,
//! 256-bin RGB+Luma Histogram & Studio Scene/Lighting/Noise Analyzer (`analysis.zig`).

const std = @import("std");
const Surface = @import("codec.zig").Surface;
const skin_studio = @import("skin_studio.zig");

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

fn patchSharpness(surf: *const Surface, x0: usize, y0: usize, x1: usize, y1: usize) f64 {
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
    return @min(1.0, raw_tenengrad / 6.5);
}

/// Subject-aware Tenengrad sharpness over ROI: subdivides into a 4x4 patch grid and averages
/// the top 3 sharpest patches so natural portrait bokeh in the background never falsely flags
/// a crisp subject as blurry, while genuinely blurred frames still score low across all patches.
pub fn sharpnessRoi(surf: *const Surface, rx: usize, ry: usize, rw: usize, rh: usize) f64 {
    if (surf.width < 4 or surf.height < 4) return 0.0;
    const x0 = @max(@as(usize, 1), @min(rx, surf.width - 2));
    const y0 = @max(@as(usize, 1), @min(ry, surf.height - 2));
    const x1 = @min(surf.width - 1, x0 +| @max(@as(usize, 2), rw));
    const y1 = @min(surf.height - 1, y0 +| @max(@as(usize, 2), rh));
    if (x1 <= x0 or y1 <= y0) return 0.0;

    const span_x = x1 - x0;
    const span_y = y1 - y0;
    if (span_x < 24 or span_y < 24) {
        return patchSharpness(surf, x0, y0, x1, y1);
    }

    var scores: [16]f64 = @splat(0.0);
    var idx: usize = 0;
    for (0..4) |ty| {
        const py0 = y0 + (ty * span_y) / 4;
        const py1 = y0 + ((ty + 1) * span_y) / 4;
        for (0..4) |tx| {
            const px0 = x0 + (tx * span_x) / 4;
            const px1 = x0 + ((tx + 1) * span_x) / 4;
            scores[idx] = patchSharpness(surf, px0, py0, px1, py1);
            idx += 1;
        }
    }
    std.mem.sort(f64, &scores, {}, std.sort.desc(f64));
    return (scores[0] + scores[1] + scores[2]) / 3.0;
}

pub const SceneStats = struct {
    mean_luma: f64,
    p98_luma: f64 = 0.5,
    shadow_clip_pct: f64,
    highlight_clip_pct: f64,
    backlit_score: f64,
    noise_floor: f64,
    wb_r_gain: f64,
    wb_b_gain: f64,
    skin_coverage: f64 = 0.0,
    skin_luma: f64 = 0.5,
    skin_cast: f64 = 0.0,
    suggested_ev: f64,
    suggested_shadows: f64,
    suggested_highlights: f64,
    suggested_skin_brighten: f64 = 0.0,
    suggested_skin_tone: f64 = 0.0,
    suggested_bg_exposure: f64 = 0.0,
};

pub fn analyzeScene(surf: *const Surface, iso_hint: i64) SceneStats {
    if (surf.width == 0 or surf.height == 0) {
        return .{ .mean_luma = 0.5, .shadow_clip_pct = 0, .highlight_clip_pct = 0, .backlit_score = 0, .noise_floor = 0, .wb_r_gain = 1, .wb_b_gain = 1, .suggested_ev = 0, .suggested_shadows = 0, .suggested_highlights = 0 };
    }
    const step_x = @max(@as(usize, 1), surf.width / 128);
    const step_y = @max(@as(usize, 1), surf.height / 128);
    var luma_hist: [256]u32 = @splat(0);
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
    var skin_w: f64 = 0;
    var skin_n: f64 = 0;
    var skin_l_sum: f64 = 0;
    var skin_cr_sum: f64 = 0;
    var skin_cr2_sum: f64 = 0;
    var skin_red_excess: f64 = 0;
    var n: f64 = 0;

    var y: usize = 0;
    while (y < surf.height) : (y += step_y) {
        var x: usize = 0;
        while (x < surf.width) : (x += step_x) {
            const i = (y * surf.width + x) * 4;
            const r_u8 = surf.pixels[i];
            const g_u8 = surf.pixels[i + 1];
            const b_u8 = surf.pixels[i + 2];
            const r = @as(f64, @floatFromInt(r_u8)) / 255.0;
            const g = @as(f64, @floatFromInt(g_u8)) / 255.0;
            const b = @as(f64, @floatFromInt(b_u8)) / 255.0;
            const l = 0.299 * r + 0.587 * g + 0.114 * b;
            const l_bin: usize = @min(255, @as(usize, @intFromFloat(@round(l * 255.0))));
            luma_hist[l_bin] += 1;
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
            const sp = skin_studio.skinProbability(@floatFromInt(r_u8), @floatFromInt(g_u8), @floatFromInt(b_u8));
            if (sp > 0.30) {
                const sp64: f64 = @floatCast(sp);
                const cr = 128.0 + 0.5 * @as(f64, @floatFromInt(r_u8)) - 0.418688 * @as(f64, @floatFromInt(g_u8)) - 0.081312 * @as(f64, @floatFromInt(b_u8));
                skin_w += sp64;
                skin_n += 1.0;
                skin_l_sum += l * sp64;
                skin_cr_sum += cr * sp64;
                skin_cr2_sum += cr * cr * sp64;
                if (cr > 168.0) skin_red_excess += (cr - 168.0) * sp64;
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
    const denom = @max(n, 1.0);
    const mean_l = sum_l / denom;
    const avg_r = sum_r / denom;
    const avg_g = sum_g / denom;
    const avg_b = sum_b / denom;
    const c_mean = center_l / @max(center_n, 1.0);
    const b_mean = border_l / @max(border_n, 1.0);
    const backlit = @max(0.0, b_mean - c_mean);
    const sh_clip_pct = (sh_clip / denom) * 100.0;
    const hi_clip_pct = (hi_clip / denom) * 100.0;
    const noise_est = (flat_diff / @max(flat_n, 1.0)) * 25.0 + (if (iso_hint >= 1600) @min(0.6, @as(f64, @floatFromInt(iso_hint)) / 12800.0) else 0.0);

    // 98th-percentile luminance measures true highlight headroom so bright skies/water never blow out
    const target_p98: u32 = @intFromFloat(@max(1.0, n * 0.98));
    var acc: u32 = 0;
    var p98_bin: usize = 255;
    for (0..256) |bin| {
        acc += luma_hist[bin];
        if (acc >= target_p98) {
            p98_bin = bin;
            break;
        }
    }
    const p98_luma = @as(f64, @floatFromInt(p98_bin)) / 255.0;

    // Gray-world damped auto WB (35% strength to preserve natural daylight/golden-hour warmth)
    const gray = (avg_r + avg_g + avg_b) / 3.0;
    const wb_r = 1.0 + 0.35 * ((gray / @max(avg_r, 0.05)) - 1.0);
    const wb_b = 1.0 + 0.35 * ((gray / @max(avg_b, 0.05)) - 1.0);

    // Highlight-protected exposure: never push global EV when highlights are already near clipping
    const desired_ev = std.math.clamp((0.45 - mean_l) * 1.15, -0.65, 0.75);
    const max_safe_ev: f64 = if (hi_clip_pct > 2.5 or p98_luma > 0.90)
        std.math.clamp((0.91 - p98_luma) * 2.0 - hi_clip_pct * 0.008, -0.45, 0.04)
    else
        std.math.clamp(@log2(0.92 / @max(p98_luma, 0.20)), -0.65, 0.75);
    const ev = std.math.clamp(@min(desired_ev, max_safe_ev), -0.65, 0.75);

    // Conservative shadow/highlight recovery preserving natural black point & dark hair/clothing
    const shadows: f64 = if (backlit > 0.12)
        std.math.clamp(backlit * 1.05, 0.08, 0.26)
    else if (sh_clip_pct > 15.0 and mean_l < 0.38)
        0.20
    else
        0.0;
    const highlights: f64 = if (hi_clip_pct > 1.5 or p98_luma > 0.86)
        -std.math.clamp((p98_luma - 0.82) * 1.6 + hi_clip_pct * 0.012, 0.12, 0.42)
    else
        0.0;

    // Real skin-pixel statistics (never blindly smooth or shift already-healthy skin)
    const skin_cov = skin_n / denom;
    const skin_l = if (skin_w > 0.5) skin_l_sum / skin_w else mean_l;
    var skin_cast: f64 = 0.0;
    if (skin_w > 2.0) {
        const mean_cr = skin_cr_sum / skin_w;
        const var_cr = @max(0.0, (skin_cr2_sum / skin_w) - (mean_cr * mean_cr));
        const red_score = (skin_red_excess / skin_w) / 14.0;
        skin_cast = std.math.clamp((@sqrt(var_cr) / 16.0) * 0.55 + red_score * 0.45, 0.0, 1.0);
    }

    const sug_skin_brighten: f64 = if (skin_cov >= 0.015 and skin_l < 0.48 and (backlit > 0.08 or ev < 0.12))
        std.math.clamp((0.48 - skin_l) * 0.65, 0.0, 0.16)
    else
        0.0;
    const sug_skin_tone: f64 = if (skin_cov >= 0.015 and skin_cast > 0.24)
        std.math.clamp((skin_cast - 0.20) * 0.70, 0.0, 0.30)
    else
        0.0;
    const sug_bg_ev: f64 = if (backlit > 0.10 and (p98_luma > 0.84 or hi_clip_pct > 2.0))
        -std.math.clamp(backlit * 0.90, 0.08, 0.24)
    else
        0.0;

    return .{
        .mean_luma = mean_l,
        .p98_luma = p98_luma,
        .shadow_clip_pct = sh_clip_pct,
        .highlight_clip_pct = hi_clip_pct,
        .backlit_score = backlit,
        .noise_floor = @min(1.0, noise_est),
        .wb_r_gain = std.math.clamp(wb_r, 0.84, 1.20),
        .wb_b_gain = std.math.clamp(wb_b, 0.84, 1.20),
        .skin_coverage = skin_cov,
        .skin_luma = skin_l,
        .skin_cast = skin_cast,
        .suggested_ev = ev,
        .suggested_shadows = shadows,
        .suggested_highlights = highlights,
        .suggested_skin_brighten = sug_skin_brighten,
        .suggested_skin_tone = sug_skin_tone,
        .suggested_bg_exposure = sug_bg_ev,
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
