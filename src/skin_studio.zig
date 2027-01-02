//! Studio Skin Color Correction & Multi-Scale Edge-Preserving Skin Polish (`skin_studio.zig`).
//! Uses a soft feathered YCbCr + RGB skin probability mask so adjustments work smoothly
//! across light, medium, and deep complexions without harsh edge halos or plastic smoothing.

const std = @import("std");
const Surface = @import("codec.zig").Surface;

inline fn clamp01(v: f32) f32 {
    return std.math.clamp(v, 0.0, 1.0);
}

inline fn smoothstep(edge0: f32, edge1: f32, x: f32) f32 {
    const t = clamp01((x - edge0) / @max(0.0001, edge1 - edge0));
    return t * t * (3.0 - 2.0 * t);
}

/// Returns a smooth `[0.0, 1.0]` probability that pixel `(r, g, b)` (in `0..255`) belongs
/// to human skin, combining YCbCr chromaticity bounds with soft luminance and warmth ramps.
pub fn skinProbability(r: f32, g: f32, b: f32) f32 {
    const y = 0.299 * r + 0.587 * g + 0.114 * b;
    const cb = 128.0 - 0.168736 * r - 0.331264 * g + 0.5 * b;
    const cr = 128.0 + 0.5 * r - 0.418688 * g - 0.081312 * b;

    // Soft feathered YCbCr skin ellipsoid covering diverse skin tones (light to deep)
    // plus flushed/reddish skin casts up to Cr ~194 so redness correction can normalize them.
    const w_cb = smoothstep(70.0, 84.0, cb) * (1.0 - smoothstep(122.0, 134.0, cb));
    const w_cr = smoothstep(130.0, 140.0, cr) * (1.0 - smoothstep(174.0, 196.0, cr));
    const w_y = smoothstep(26.0, 56.0, y) * (1.0 - smoothstep(236.0, 252.0, y));
    // Warmth gate: excludes grey walls, blue skies, and saturated foliage
    const w_rg = smoothstep(4.0, 16.0, r - g);
    const w_rb = smoothstep(8.0, 24.0, r - b);
    return clamp01(w_cb * w_cr * w_y * w_rg * w_rb);
}

/// Corrects uneven skin color casts (redness, magenta/green tint patches) toward the subject's
/// own natural median skin chromaticity, with optional warmth and gentle luminance lift.
pub fn applySkinColorCorrection(
    surf: *Surface,
    skin_tone: f32,
    skin_warmth: f32,
    skin_brighten: f32,
) void {
    const tone_eff = clamp01(skin_tone);
    const warm_eff = std.math.clamp(skin_warmth, -1.0, 1.0);
    const bright_eff = std.math.clamp(skin_brighten, -0.5, 0.5);
    if (tone_eff <= 0.01 and @abs(warm_eff) <= 0.01 and @abs(bright_eff) <= 0.01) return;
    if (surf.width < 2 or surf.height < 2) return;

    // Pass 1: Measure weighted natural skin chromaticity for THIS image's subject(s)
    var sum_w: f64 = 0.0;
    var sum_cb: f64 = 0.0;
    var sum_cr: f64 = 0.0;
    var i: usize = 0;
    while (i + 3 < surf.pixels.len) : (i += 4) {
        const r: f32 = @floatFromInt(surf.pixels[i]);
        const g: f32 = @floatFromInt(surf.pixels[i + 1]);
        const b: f32 = @floatFromInt(surf.pixels[i + 2]);
        const prob = skinProbability(r, g, b);
        if (prob > 0.25) {
            const cb = 128.0 - 0.168736 * r - 0.331264 * g + 0.5 * b;
            const cr = 128.0 + 0.5 * r - 0.418688 * g - 0.081312 * b;
            sum_cb += @as(f64, cb) * @as(f64, prob);
            sum_cr += @as(f64, cr) * @as(f64, prob);
            sum_w += @as(f64, prob);
        }
    }
    if (sum_w < 8.0) return;

    // Target chroma stays close to the subject's actual complexion while gently nudging
    // extreme red/green casts back inside the natural healthy skin locus.
    const raw_cb: f32 = @floatCast(sum_cb / sum_w);
    const raw_cr: f32 = @floatCast(sum_cr / sum_w);
    const target_cb = std.math.clamp(raw_cb, 94.0, 118.0);
    const target_cr = std.math.clamp(raw_cr, 140.0, 158.0);

    // Pass 2: Blend chromaticity normalization, warmth, and highlight-safe skin lift
    i = 0;
    while (i + 3 < surf.pixels.len) : (i += 4) {
        const r: f32 = @floatFromInt(surf.pixels[i]);
        const g: f32 = @floatFromInt(surf.pixels[i + 1]);
        const b: f32 = @floatFromInt(surf.pixels[i + 2]);
        const prob = skinProbability(r, g, b);
        if (prob <= 0.02) continue;

        var y = 0.299 * r + 0.587 * g + 0.114 * b;
        var cb = 128.0 - 0.168736 * r - 0.331264 * g + 0.5 * b;
        var cr = 128.0 + 0.5 * r - 0.418688 * g - 0.081312 * b;

        if (tone_eff > 0.01) {
            // Pull outlier redness (excess Cr) more strongly than normal subtle shading
            const excess_red = @max(0.0, cr - target_cr);
            const red_pull = clamp01(tone_eff * (0.48 + excess_red * 0.018)) * prob;
            const cb_pull = clamp01(tone_eff * 0.42) * prob;
            cr = cr + (target_cr - cr) * red_pull;
            cb = cb + (target_cb - cb) * cb_pull;
        }

        if (@abs(warm_eff) > 0.01) {
            // Warm shifts Cb slightly down (golden) and Cr subtly up; cool reverses
            cb -= warm_eff * 6.5 * prob;
            cr += warm_eff * 3.5 * prob;
        }

        if (@abs(bright_eff) > 0.01) {
            // Midtone-weighted lift so skin brightens evenly without clipping highlights
            const yn = y / 255.0;
            const mid_w = 4.0 * yn * (1.0 - yn);
            y = std.math.clamp(y + bright_eff * 46.0 * (0.35 + 0.65 * mid_w) * prob, 0.0, 255.0);
        }

        const nr = y + 1.402 * (cr - 128.0);
        const ng = y - 0.344136 * (cb - 128.0) - 0.714136 * (cr - 128.0);
        const nb = y + 1.772 * (cb - 128.0);
        surf.pixels[i] = @intFromFloat(std.math.clamp(@round(nr), 0.0, 255.0));
        surf.pixels[i + 1] = @intFromFloat(std.math.clamp(@round(ng), 0.0, 255.0));
        surf.pixels[i + 2] = @intFromFloat(std.math.clamp(@round(nb), 0.0, 255.0));
    }
}

/// Multi-scale edge-preserving frequency-separation skin polish.
/// Smooths uneven skin blotches and minor blemishes while preserving fine pore/eye/hair detail.
pub fn applyFrequencySkinPolish(surf: *Surface, strength: f32) void {
    const w = surf.width;
    const h = surf.height;
    const s = clamp01(strength);
    if (s <= 0.02 or w < 5 or h < 5) return;

    const total = w * h;
    const c_alloc = std.heap.c_allocator;
    const src = c_alloc.alloc(u8, surf.pixels.len) catch return;
    defer c_alloc.free(src);
    @memcpy(src, surf.pixels);

    // Scale bilateral radius cleanly with image resolution (2px on 480px, 3-4px on 1280px+)
    const max_dim = @max(w, h);
    const radius: isize = if (max_dim >= 1200) 4 else if (max_dim >= 640) 3 else 2;
    const step: isize = if (radius >= 4) 2 else 1;
    const range_sigma: f32 = 26.0 + s * 20.0;
    const inv_2sig2: f32 = 1.0 / (2.0 * range_sigma * range_sigma);
    const alpha = clamp01(s * 0.62);
    const hf_keep: f32 = 0.55 - s * 0.15;

    for (0..h) |y| {
        const yi: isize = @intCast(y);
        const row = y * w;
        for (0..w) |x| {
            const o = (row + x) * 4;
            const r: f32 = @floatFromInt(src[o]);
            const g: f32 = @floatFromInt(src[o + 1]);
            const b: f32 = @floatFromInt(src[o + 2]);
            const prob = skinProbability(r, g, b);
            if (prob <= 0.04) continue;

            var ar: f32 = 0.0;
            var ag: f32 = 0.0;
            var ab: f32 = 0.0;
            var wsum: f32 = 0.0;

            const xi: isize = @intCast(x);
            var dy: isize = -radius;
            while (dy <= radius) : (dy += step) {
                const ny: usize = @intCast(std.math.clamp(yi + dy, 0, @as(isize, @intCast(h - 1))));
                const nrow = ny * w;
                var dx: isize = -radius;
                while (dx <= radius) : (dx += step) {
                    const nx: usize = @intCast(std.math.clamp(xi + dx, 0, @as(isize, @intCast(w - 1))));
                    const no = (nrow + nx) * 4;
                    const nr: f32 = @floatFromInt(src[no]);
                    const ng: f32 = @floatFromInt(src[no + 1]);
                    const nb: f32 = @floatFromInt(src[no + 2]);
                    const dr = nr - r;
                    const dg = ng - g;
                    const db = nb - b;
                    const dist2 = dr * dr + dg * dg + db * db;
                    const wt = @exp(-dist2 * inv_2sig2);
                    ar += nr * wt;
                    ag += ng * wt;
                    ab += nb * wt;
                    wsum += wt;
                }
            }

            if (wsum > 0.001) {
                const lr = ar / wsum;
                const lg = ag / wsum;
                const lb = ab / wsum;
                const blend = alpha * prob;
                const fr = lr + (r - lr) * hf_keep;
                const fg = lg + (g - lg) * hf_keep;
                const fb = lb + (b - lb) * hf_keep;
                surf.pixels[o] = @intFromFloat(std.math.clamp(@round(r * (1.0 - blend) + fr * blend), 0.0, 255.0));
                surf.pixels[o + 1] = @intFromFloat(std.math.clamp(@round(g * (1.0 - blend) + fg * blend), 0.0, 255.0));
                surf.pixels[o + 2] = @intFromFloat(std.math.clamp(@round(b * (1.0 - blend) + fb * blend), 0.0, 255.0));
            }
        }
    }
    _ = total;
}
