//! Blur Removal & Detail Recovery Engine (`deblur.zig`).
//! Combines luminance-only damped Richardson-Lucy deconvolution (with TV-style edge
//! regularization to prevent bright-edge ringing halos) and noise-gated micro-detail
//! sharpening for mild-to-moderate defocus blur, soft lenses, and light camera shake.

const std = @import("std");
const Surface = @import("codec.zig").Surface;

inline fn clamp01(v: f32) f32 {
    return std.math.clamp(v, 0.0, 1.0);
}

fn buildGaussianKernel(radius: usize, sigma: f32, out: []f32) usize {
    const r = @min(radius, 4);
    const len = r * 2 + 1;
    var sum: f32 = 0.0;
    const inv_2s2 = 1.0 / (2.0 * sigma * sigma);
    for (0..len) |i| {
        const d: f32 = @as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(r));
        const v = @exp(-(d * d) * inv_2s2);
        out[i] = v;
        sum += v;
    }
    for (0..len) |i| out[i] /= sum;
    return len;
}

fn convolveSeparable(src: []const f32, tmp: []f32, dst: []f32, w: usize, h: usize, kernel: []const f32, radius: usize) void {
    const r_i: isize = @intCast(radius);
    // Horizontal pass
    for (0..h) |y| {
        const row = y * w;
        for (0..w) |x| {
            const xi: isize = @intCast(x);
            var acc: f32 = 0.0;
            var k: isize = -r_i;
            while (k <= r_i) : (k += 1) {
                const sx: usize = @intCast(std.math.clamp(xi + k, 0, @as(isize, @intCast(w - 1))));
                acc += src[row + sx] * kernel[@intCast(k + r_i)];
            }
            tmp[row + x] = acc;
        }
    }
    // Vertical pass
    for (0..h) |y| {
        const yi: isize = @intCast(y);
        const row = y * w;
        for (0..w) |x| {
            var acc: f32 = 0.0;
            var k: isize = -r_i;
            while (k <= r_i) : (k += 1) {
                const sy: usize = @intCast(std.math.clamp(yi + k, 0, @as(isize, @intCast(h - 1))));
                acc += tmp[sy * w + x] * kernel[@intCast(k + r_i)];
            }
            dst[row + x] = acc;
        }
    }
}

/// Applies luminance-only damped Richardson-Lucy deconvolution (`deblur`) and/or
/// noise-gated unsharp detail recovery (`sharpen`), keeping chroma untouched to avoid color fringes.
pub fn applyDeblurAndSharpen(
    surf: *Surface,
    deblur_amount: f32,
    sharpen_amount: f32,
    deblur_radius: f32,
) void {
    const deb = clamp01(deblur_amount);
    const shp = clamp01(sharpen_amount);
    if (deb <= 0.01 and shp <= 0.01) return;

    const w = surf.width;
    const h = surf.height;
    const total = w * h;
    if (w < 5 or h < 5) return;

    const c_alloc = std.heap.c_allocator;
    const y_obs = c_alloc.alloc(f32, total) catch return;
    defer c_alloc.free(y_obs);
    const y_cur = c_alloc.alloc(f32, total) catch return;
    defer c_alloc.free(y_cur);
    const tmp = c_alloc.alloc(f32, total) catch return;
    defer c_alloc.free(tmp);
    const conv = c_alloc.alloc(f32, total) catch return;
    defer c_alloc.free(conv);

    // Extract normalized luminance [0.004, 1.0] (strictly positive for stable R-L division)
    for (0..total) |p| {
        const o = p * 4;
        const r: f32 = @floatFromInt(surf.pixels[o]);
        const g: f32 = @floatFromInt(surf.pixels[o + 1]);
        const b: f32 = @floatFromInt(surf.pixels[o + 2]);
        const yv = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0;
        y_obs[p] = @max(0.004, yv);
        y_cur[p] = y_obs[p];
    }

    // Stage 1: Damped Richardson-Lucy deconvolution with noise-floor damping & overshoot guard
    if (deb > 0.01) {
        const rad_f = std.math.clamp(if (deblur_radius > 0.1) deblur_radius else 1.5, 0.8, 3.0);
        const rad_u: usize = @min(@as(usize, 4), @max(@as(usize, 1), @as(usize, @intFromFloat(@ceil(rad_f)))));
        const sigma: f32 = 0.65 + rad_f * 0.45;
        var kernel_buf: [9]f32 = undefined;
        const klen = buildGaussianKernel(rad_u, sigma, &kernel_buf);
        const kernel = kernel_buf[0..klen];

        const ratio = c_alloc.alloc(f32, total) catch return;
        defer c_alloc.free(ratio);
        const corr = c_alloc.alloc(f32, total) catch return;
        defer c_alloc.free(corr);

        const iters: usize = 4 + @as(usize, @intFromFloat(@round(deb * 6.0)));
        const damp_eps: f32 = 0.008; // suppresses flat-area grain amplification while recovering soft edges

        for (0..iters) |_| {
            convolveSeparable(y_cur, tmp, conv, w, h, kernel, rad_u);
            for (0..total) |p| {
                const est = @max(0.004, conv[p]);
                const diff = y_obs[p] - est;
                // Soft deadzone around tiny sensor noise deviations
                const gated = if (@abs(diff) < damp_eps) diff * (@abs(diff) / damp_eps) else diff;
                ratio[p] = std.math.clamp((est + gated) / est, 0.65, 1.45);
            }
            convolveSeparable(ratio, tmp, corr, w, h, kernel, rad_u);
            for (0..total) |p| {
                // Clamp deviation from observed pixel to prevent bright-edge ringing halos
                const next_y = y_cur[p] * corr[p];
                const lo = @max(0.004, y_obs[p] - 0.24);
                const hi = @min(1.0, y_obs[p] + 0.24);
                y_cur[p] = std.math.clamp(next_y, lo, hi);
            }
        }

        // Blend deconvolved luminance with original by `deb`
        for (0..total) |p| {
            y_cur[p] = y_obs[p] * (1.0 - deb) + y_cur[p] * deb;
        }
    }

    // Stage 2: Noise-gated halo-free detail sharpen on luminance
    if (shp > 0.01) {
        var sk_buf: [9]f32 = undefined;
        const sklen = buildGaussianKernel(1, 0.85, &sk_buf);
        convolveSeparable(y_cur, tmp, conv, w, h, sk_buf[0..sklen], 1);
        const gain = shp * 1.15;
        const noise_gate: f32 = 0.012;
        for (0..total) |p| {
            const detail = y_cur[p] - conv[p];
            const ad = @abs(detail);
            if (ad <= noise_gate) continue;
            const weight = clamp01((ad - noise_gate) / 0.035);
            // Midtone taper prevents hard white/black clipping halos
            const mid = clamp01(1.0 - @abs(y_cur[p] - 0.5) * 1.35);
            const delta = std.math.clamp(detail * gain * weight * (0.45 + 0.55 * mid), -0.18, 0.18);
            y_cur[p] = clamp01(y_cur[p] + delta);
        }
    }

    // Apply luminance delta back onto RGB preserving original chroma cleanly
    for (0..total) |p| {
        const delta_255 = (y_cur[p] - y_obs[p]) * 255.0;
        if (@abs(delta_255) < 0.25) continue;
        const o = p * 4;
        surf.pixels[o] = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(surf.pixels[o])) + delta_255), 0.0, 255.0));
        surf.pixels[o + 1] = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(surf.pixels[o + 1])) + delta_255), 0.0, 255.0));
        surf.pixels[o + 2] = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(surf.pixels[o + 2])) + delta_255), 0.0, 255.0));
    }
}
