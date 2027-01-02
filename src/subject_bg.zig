//! Subject-Aware Background Pixel Correction (`subject_bg.zig`).
//! Separates subject from background using either an optional external AI matte (`u8` alpha)
//! or a fast built-in edge-guided portrait/saliency mask, then applies background-only
//! exposure, chroma/luma denoise, optical softening, and color balance without touching the subject.

const std = @import("std");
const Surface = @import("codec.zig").Surface;
const skin_studio = @import("skin_studio.zig");

inline fn clamp01(v: f32) f32 {
    return std.math.clamp(v, 0.0, 1.0);
}

fn boxBlurPlane(src: []const f32, tmp: []f32, dst: []f32, w: usize, h: usize, radius: usize) void {
    if (radius == 0 or w == 0 or h == 0) {
        @memcpy(dst, src);
        return;
    }
    const r = @min(radius, @max(w, h) - 1);
    const span_f: f32 = @floatFromInt(r * 2 + 1);
    const r_i: isize = @intCast(r);

    // Horizontal pass
    for (0..h) |y| {
        const row = y * w;
        var sum: f32 = 0.0;
        var k: isize = -r_i;
        while (k <= r_i) : (k += 1) {
            const sx: usize = @intCast(std.math.clamp(k, 0, @as(isize, @intCast(w - 1))));
            sum += src[row + sx];
        }
        tmp[row] = sum / span_f;
        for (1..w) |x| {
            const add_x = @min(w - 1, x + r);
            const sub_x = if (x > r) x - 1 - r else 0;
            sum += src[row + add_x] - src[row + sub_x];
            tmp[row + x] = sum / span_f;
        }
    }

    // Vertical pass
    for (0..w) |x| {
        var sum: f32 = 0.0;
        var k: isize = -r_i;
        while (k <= r_i) : (k += 1) {
            const sy: usize = @intCast(std.math.clamp(k, 0, @as(isize, @intCast(h - 1))));
            sum += tmp[sy * w + x];
        }
        dst[x] = sum / span_f;
        for (1..h) |y| {
            const add_y = @min(h - 1, y + r);
            const sub_y = if (y > r) y - 1 - r else 0;
            sum += tmp[add_y * w + x] - tmp[sub_y * w + x];
            dst[y * w + x] = sum / span_f;
        }
    }
}

/// Builds a smooth `[0.0, 1.0]` foreground/subject mask (`1.0` = subject, `0.0` = background)
/// combining border-color distance, skin presence, local focus/edge detail, and portrait prior,
/// refined via an O(1) luminance-guided edge filter so boundaries stay halo-free.
pub fn buildAutoSubjectMask(surf: *const Surface, out_mask: []f32) void {
    const w = surf.width;
    const h = surf.height;
    const total = w * h;
    if (total == 0 or out_mask.len < total) return;

    const c_alloc = std.heap.c_allocator;
    const luma = c_alloc.alloc(f32, total) catch {
        @memset(out_mask[0..total], 0.5);
        return;
    };
    defer c_alloc.free(luma);
    const coarse = c_alloc.alloc(f32, total) catch {
        @memset(out_mask[0..total], 0.5);
        return;
    };
    defer c_alloc.free(coarse);
    const tmp = c_alloc.alloc(f32, total) catch {
        @memset(out_mask[0..total], 0.5);
        return;
    };
    defer c_alloc.free(tmp);

    // 1. Sample average color around outer 6% frame border to estimate background color
    var br_sum: f64 = 0;
    var bg_sum: f64 = 0;
    var bb_sum: f64 = 0;
    var b_cnt: f64 = 0;
    const bx_m = @max(@as(usize, 1), w / 16);
    const by_m = @max(@as(usize, 1), h / 16);
    for (0..h) |y| {
        const is_by = y < by_m or y >= h - by_m;
        const row = y * w;
        for (0..w) |x| {
            const o = (row + x) * 4;
            const rf: f32 = @floatFromInt(surf.pixels[o]);
            const gf: f32 = @floatFromInt(surf.pixels[o + 1]);
            const bf: f32 = @floatFromInt(surf.pixels[o + 2]);
            luma[row + x] = (0.299 * rf + 0.587 * gf + 0.114 * bf) / 255.0;
            if (is_by or x < bx_m or x >= w - bx_m) {
                br_sum += rf;
                bg_sum += gf;
                bb_sum += bf;
                b_cnt += 1.0;
            }
        }
    }
    const bg_r: f32 = @floatCast(br_sum / @max(b_cnt, 1.0));
    const bg_g: f32 = @floatCast(bg_sum / @max(b_cnt, 1.0));
    const bg_b: f32 = @floatCast(bb_sum / @max(b_cnt, 1.0));

    // 2. Per-pixel subject score: border color contrast + skin probability + local detail + center prior
    const fw: f32 = @floatFromInt(w);
    const fh: f32 = @floatFromInt(h);
    for (0..h) |y| {
        const ny = ((@as(f32, @floatFromInt(y)) / fh) - 0.52) * 2.0; // slight lower-center portrait bias
        const row = y * w;
        for (0..w) |x| {
            const nx = ((@as(f32, @floatFromInt(x)) / fw) - 0.5) * 2.0;
            const radial = @sqrt(nx * nx * 1.15 + ny * ny * 0.85);
            const prior = clamp01(1.15 - radial * 0.92);

            const o = (row + x) * 4;
            const rf: f32 = @floatFromInt(surf.pixels[o]);
            const gf: f32 = @floatFromInt(surf.pixels[o + 1]);
            const bf: f32 = @floatFromInt(surf.pixels[o + 2]);

            const skin = skin_studio.skinProbability(rf, gf, bf);
            const dr = (rf - bg_r) / 255.0;
            const dg = (gf - bg_g) / 255.0;
            const db = (bf - bg_b) / 255.0;
            const color_dist = @sqrt(dr * dr + dg * dg + db * db);
            const color_fg = clamp01((color_dist - 0.14) * 2.2);

            // Local sharpness/edge cue (in-focus subject vs out-of-focus background)
            var edge: f32 = 0.0;
            if (x > 0 and x + 1 < w and y > 0 and y + 1 < h) {
                const gx = @abs(luma[row + x + 1] - luma[row + x - 1]);
                const gy = @abs(luma[(y + 1) * w + x] - luma[(y - 1) * w + x]);
                edge = clamp01((gx + gy - 0.04) * 4.0);
            }

            // Soft combine: skin strongly locks foreground; border-matching flat edges push to background
            var fg = color_fg * 0.52 + prior * 0.34 + edge * 0.14;
            if (skin > 0.15) fg = @max(fg, 0.55 + skin * 0.45);
            // Attenuate outer corners that match background color
            if (radial > 0.92 and color_dist < 0.22) fg *= 0.25;
            coarse[row + x] = clamp01((fg - 0.36) * 2.4);
        }
    }

    // 3. Fast separable guided-style smoothing: smooth mask with radius scaled to resolution
    const rad = @max(@as(usize, 4), @min(@as(usize, 24), @max(w, h) / 48));
    boxBlurPlane(coarse, tmp, out_mask[0..total], w, h, rad);
    // Second pass produces clean Gaussian-like soft feathering
    boxBlurPlane(out_mask[0..total], tmp, coarse, w, h, rad);
    @memcpy(out_mask[0..total], coarse);
}

/// Applies background-only exposure, denoise, optical softening, and vibrance/color correction.
/// Uses `external_mask` (`u8` 0..255 per pixel where 255 = subject) when provided, otherwise
/// computes the automatic subject mask.
pub fn applyBackgroundCorrection(
    surf: *Surface,
    external_mask: ?[]const u8,
    bg_exposure: f32,
    bg_denoise: f32,
    bg_soften: f32,
    bg_vibrance: f32,
) void {
    const exp_eff = std.math.clamp(bg_exposure, -1.5, 1.5);
    const denoise_eff = clamp01(bg_denoise);
    const soften_eff = clamp01(bg_soften);
    const vib_eff = std.math.clamp(bg_vibrance, -1.0, 1.0);
    if (@abs(exp_eff) <= 0.01 and denoise_eff <= 0.01 and soften_eff <= 0.01 and @abs(vib_eff) <= 0.01) return;

    const w = surf.width;
    const h = surf.height;
    const total = w * h;
    if (w < 3 or h < 3) return;

    const c_alloc = std.heap.c_allocator;
    const mask = c_alloc.alloc(f32, total) catch return;
    defer c_alloc.free(mask);

    if (external_mask) |em| {
        if (em.len >= total) {
            for (0..total) |p| mask[p] = @as(f32, @floatFromInt(em[p])) / 255.0;
        } else {
            buildAutoSubjectMask(surf, mask);
        }
    } else {
        buildAutoSubjectMask(surf, mask);
    }

    // Optional spatial background denoise / optical softening via separable blur on RGB planes
    if (denoise_eff > 0.01 or soften_eff > 0.01) {
        const plane_r = c_alloc.alloc(f32, total) catch return;
        defer c_alloc.free(plane_r);
        const plane_g = c_alloc.alloc(f32, total) catch return;
        defer c_alloc.free(plane_g);
        const plane_b = c_alloc.alloc(f32, total) catch return;
        defer c_alloc.free(plane_b);
        const tmp = c_alloc.alloc(f32, total) catch return;
        defer c_alloc.free(tmp);
        const blur_r = c_alloc.alloc(f32, total) catch return;
        defer c_alloc.free(blur_r);
        const blur_g = c_alloc.alloc(f32, total) catch return;
        defer c_alloc.free(blur_g);
        const blur_b = c_alloc.alloc(f32, total) catch return;
        defer c_alloc.free(blur_b);

        for (0..total) |p| {
            const o = p * 4;
            plane_r[p] = @floatFromInt(surf.pixels[o]);
            plane_g[p] = @floatFromInt(surf.pixels[o + 1]);
            plane_b[p] = @floatFromInt(surf.pixels[o + 2]);
        }

        // Background optical soften (larger radius, smooth Gaussian via 2 box passes)
        if (soften_eff > 0.01) {
            const base_rad: usize = @max(@as(usize, 2), @min(@as(usize, 18), @as(usize, @intFromFloat(@round(@as(f32, @floatFromInt(@max(w, h))) * 0.008 * soften_eff + 1.5)))));
            boxBlurPlane(plane_r, tmp, blur_r, w, h, base_rad);
            boxBlurPlane(blur_r, tmp, blur_r, w, h, base_rad);
            boxBlurPlane(plane_g, tmp, blur_g, w, h, base_rad);
            boxBlurPlane(blur_g, tmp, blur_g, w, h, base_rad);
            boxBlurPlane(plane_b, tmp, blur_b, w, h, base_rad);
            boxBlurPlane(blur_b, tmp, blur_b, w, h, base_rad);

            const mix_max = clamp01(soften_eff * 0.88);
            for (0..total) |p| {
                const bg_w = (1.0 - mask[p]) * mix_max;
                if (bg_w <= 0.01) continue;
                plane_r[p] = plane_r[p] * (1.0 - bg_w) + blur_r[p] * bg_w;
                plane_g[p] = plane_g[p] * (1.0 - bg_w) + blur_g[p] * bg_w;
                plane_b[p] = plane_b[p] * (1.0 - bg_w) + blur_b[p] * bg_w;
            }
        }

        // Background noise suppression (edge-preserving blend with radius-2 clean mean)
        if (denoise_eff > 0.01) {
            boxBlurPlane(plane_r, tmp, blur_r, w, h, 2);
            boxBlurPlane(plane_g, tmp, blur_g, w, h, 2);
            boxBlurPlane(plane_b, tmp, blur_b, w, h, 2);
            const thresh: f32 = 16.0 + denoise_eff * 28.0;
            for (0..total) |p| {
                const bg_w = 1.0 - mask[p];
                if (bg_w <= 0.02) continue;
                const diff = @abs(plane_r[p] - blur_r[p]) + @abs(plane_g[p] - blur_g[p]) + @abs(plane_b[p] - blur_b[p]);
                // Preserve strong structural edges in the background while removing grain
                const edge_gate = clamp01(1.0 - diff / (thresh * 3.0));
                const blend = bg_w * denoise_eff * 0.78 * edge_gate;
                plane_r[p] = plane_r[p] * (1.0 - blend) + blur_r[p] * blend;
                plane_g[p] = plane_g[p] * (1.0 - blend) + blur_g[p] * blend;
                plane_b[p] = plane_b[p] * (1.0 - blend) + blur_b[p] * blend;
            }
        }

        for (0..total) |p| {
            const o = p * 4;
            surf.pixels[o] = @intFromFloat(std.math.clamp(@round(plane_r[p]), 0.0, 255.0));
            surf.pixels[o + 1] = @intFromFloat(std.math.clamp(@round(plane_g[p]), 0.0, 255.0));
            surf.pixels[o + 2] = @intFromFloat(std.math.clamp(@round(plane_b[p]), 0.0, 255.0));
        }
    }

    // Background exposure & color/vibrance balance
    if (@abs(exp_eff) > 0.01 or @abs(vib_eff) > 0.01) {
        const exp_gain = std.math.pow(f32, 2.0, exp_eff * 0.85);
        for (0..total) |p| {
            const bg_w = 1.0 - mask[p];
            if (bg_w <= 0.01) continue;
            const o = p * 4;
            var r = @as(f32, @floatFromInt(surf.pixels[o])) / 255.0;
            var g = @as(f32, @floatFromInt(surf.pixels[o + 1])) / 255.0;
            var b = @as(f32, @floatFromInt(surf.pixels[o + 2])) / 255.0;

            if (@abs(exp_eff) > 0.01) {
                const gain = 1.0 + (exp_gain - 1.0) * bg_w;
                r = clamp01(r * gain);
                g = clamp01(g * gain);
                b = clamp01(b * gain);
            }
            if (@abs(vib_eff) > 0.01) {
                const l = 0.299 * r + 0.587 * g + 0.114 * b;
                const s_mul = @max(0.0, 1.0 + vib_eff * bg_w);
                r = clamp01(l + (r - l) * s_mul);
                g = clamp01(l + (g - l) * s_mul);
                b = clamp01(l + (b - l) * s_mul);
            }
            surf.pixels[o] = @intFromFloat(@round(r * 255.0));
            surf.pixels[o + 1] = @intFromFloat(@round(g * 255.0));
            surf.pixels[o + 2] = @intFromFloat(@round(b * 255.0));
        }
    }
}
