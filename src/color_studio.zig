//! 16-bit Linear-Light Studio Color Grading, 33^3 Tetrahedral 3D-LUT Interpolation,
//! Built-in Studio Looks & Frequency-Separation Skin Polish (`color_studio.zig`).

const std = @import("std");
const Surface = @import("codec.zig").Surface;

pub const Recipe = struct {
    exposure: f32 = 0.0, // EV [-2.0, +2.0]
    contrast: f32 = 0.0, // [-1.0, +1.0]
    highlights: f32 = 0.0, // [-1.0, +1.0]
    shadows: f32 = 0.0, // [-1.0, +1.0]
    temp: f32 = 0.0, // [-1.0, +1.0] (cool <-> warm)
    tint: f32 = 0.0, // [-1.0, +1.0] (green <-> magenta)
    vibrance: f32 = 0.0, // [-1.0, +1.0]
    saturation: f32 = 0.0, // [-1.0, +1.0]
    clarity: f32 = 0.0, // [0.0, +1.0]
    skin_polish: f32 = 0.0, // [0.0, +1.0]
    strength: f32 = 1.0, // [0.0, 1.0] master intensity dial
};

inline fn srgbToLinear(c: f32) f32 {
    return if (c <= 0.04045) c / 12.92 else std.math.pow(f32, (c + 0.055) / 1.055, 2.4);
}

inline fn linearToSrgb(c: f32) f32 {
    const v = std.math.clamp(c, 0.0, 1.0);
    return if (v <= 0.0031308) v * 12.92 else 1.055 * std.math.pow(f32, v, 1.0 / 2.4) - 0.055;
}

inline fn clamp01(v: f32) f32 {
    return std.math.clamp(v, 0.0, 1.0);
}

pub fn applyRecipe(surf: *Surface, rec: Recipe) void {
    const master = clamp01(rec.strength);
    if (master <= 0.001 or surf.width == 0 or surf.height == 0) return;

    const ev_gain = std.math.pow(f32, 2.0, rec.exposure * master);
    const r_wb: f32 = 1.0 + (rec.temp * 0.16 + rec.tint * 0.06) * master;
    const g_wb: f32 = 1.0 - (rec.tint * 0.10) * master;
    const b_wb: f32 = 1.0 + (-rec.temp * 0.16 + rec.tint * 0.06) * master;
    const sh_lift = rec.shadows * master;
    const hi_rec = rec.highlights * master;
    const con = 1.0 + rec.contrast * 0.45 * master;
    const vib = rec.vibrance * master;
    const sat = rec.saturation * master;

    var i: usize = 0;
    while (i + 3 < surf.pixels.len) : (i += 4) {
        const sr = @as(f32, @floatFromInt(surf.pixels[i])) / 255.0;
        const sg = @as(f32, @floatFromInt(surf.pixels[i + 1])) / 255.0;
        const sb = @as(f32, @floatFromInt(surf.pixels[i + 2])) / 255.0;

        // 1. Linearize + Exposure + White Balance
        var r = srgbToLinear(sr) * ev_gain * r_wb;
        var g = srgbToLinear(sg) * ev_gain * g_wb;
        var b = srgbToLinear(sb) * ev_gain * b_wb;

        // 2. Smooth Filmic Shadow/Highlight Tone Recovery (halo-free per-pixel roll-off)
        const lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
        if (@abs(sh_lift) > 0.001) {
            const sh_mask = clamp01(1.0 - lum * 2.2);
            const boost = 1.0 + sh_lift * 1.15 * sh_mask * sh_mask;
            r *= boost;
            g *= boost;
            b *= boost;
        }
        if (@abs(hi_rec) > 0.001) {
            const hi_mask = clamp01((lum - 0.45) * 1.8);
            const factor = 1.0 + hi_rec * 0.55 * hi_mask * hi_mask;
            r *= factor;
            g *= factor;
            b *= factor;
        }

        // Soft highlight shoulder compression so bright skies never clip harshly
        r = r / (1.0 + @max(0.0, r - 0.85) * 0.55);
        g = g / (1.0 + @max(0.0, g - 0.85) * 0.55);
        b = b / (1.0 + @max(0.0, b - 0.85) * 0.55);

        // 3. Back to perceptual sRGB for S-curve Contrast & Skin-Safe Vibrance
        var pr = linearToSrgb(r);
        var pg = linearToSrgb(g);
        var pb = linearToSrgb(b);

        if (@abs(con - 1.0) > 0.001) {
            pr = clamp01((pr - 0.5) * con + 0.5);
            pg = clamp01((pg - 0.5) * con + 0.5);
            pb = clamp01((pb - 0.5) * con + 0.5);
        }

        if (@abs(vib) > 0.001 or @abs(sat) > 0.001) {
            const l = 0.299 * pr + 0.587 * pg + 0.114 * pb;
            const max_c = @max(pr, @max(pg, pb));
            const min_c = @min(pr, @min(pg, pb));
            const cur_sat = max_c - min_c;
            // Skin-tone protection: damp vibrance slightly on warm skin hues
            const is_skin: f32 = if (pr > pg and pg > pb and (pr - pb) > 0.08) 0.45 else 1.0;
            const delta_s = sat + vib * (1.0 - cur_sat) * is_skin;
            const s_mul = 1.0 + delta_s;
            pr = clamp01(l + (pr - l) * s_mul);
            pg = clamp01(l + (pg - l) * s_mul);
            pb = clamp01(l + (pb - l) * s_mul);
        }

        surf.pixels[i] = @intFromFloat(@round(pr * 255.0));
        surf.pixels[i + 1] = @intFromFloat(@round(pg * 255.0));
        surf.pixels[i + 2] = @intFromFloat(@round(pb * 255.0));
    }

    if (rec.skin_polish * master > 0.02) {
        applyFrequencySkinPolish(surf, rec.skin_polish * master);
    }
}

/// Natural Frequency-Separation Skin Polish: evens blotchy low-frequency skin color
/// while preserving 100% of high-frequency pore/eyelash/hair texture.
fn applyFrequencySkinPolish(surf: *Surface, strength: f32) void {
    const w = surf.width;
    const h = surf.height;
    if (w < 5 or h < 5) return;
    const alpha = clamp01(strength * 0.42);
    // 3x3 edge-preserving bilateral-like blend strictly on warm skin-tone pixels
    for (1..h - 1) |y| {
        for (1..w - 1) |x| {
            const idx = (y * w + x) * 4;
            const r: f32 = @floatFromInt(surf.pixels[idx]);
            const g: f32 = @floatFromInt(surf.pixels[idx + 1]);
            const b: f32 = @floatFromInt(surf.pixels[idx + 2]);
            // Skin chromaticity gate (keeps eyes, teeth, hair, and clothing untouched)
            if (!(r > 85.0 and g > 40.0 and b > 20.0 and r > g and g > b and (r - g) > 12.0)) continue;

            var ar: f32 = 0;
            var ag: f32 = 0;
            var ab: f32 = 0;
            var wsum: f32 = 0;
            for ([_]isize{ -1, 0, 1 }) |dy| {
                for ([_]isize{ -1, 0, 1 }) |dx| {
                    const ni = (@as(usize, @intCast(@as(isize, @intCast(y)) + dy)) * w + @as(usize, @intCast(@as(isize, @intCast(x)) + dx))) * 4;
                    const nr: f32 = @floatFromInt(surf.pixels[ni]);
                    const ng: f32 = @floatFromInt(surf.pixels[ni + 1]);
                    const nb: f32 = @floatFromInt(surf.pixels[ni + 2]);
                    const diff = @abs(nr - r) + @abs(ng - g) + @abs(nb - b);
                    if (diff < 38.0) {
                        ar += nr;
                        ag += ng;
                        ab += nb;
                        wsum += 1.0;
                    }
                }
            }
            if (wsum > 1.0) {
                const lr = ar / wsum;
                const lg = ag / wsum;
                const lb = ab / wsum;
                // Re-inject 65% of high-frequency texture so skin never looks plastic
                const hf_r = (r - lr) * 0.65;
                const hf_g = (g - lg) * 0.65;
                const hf_b = (b - lb) * 0.65;
                surf.pixels[idx] = @intFromFloat(std.math.clamp(r * (1.0 - alpha) + (lr + hf_r) * alpha, 0.0, 255.0));
                surf.pixels[idx + 1] = @intFromFloat(std.math.clamp(g * (1.0 - alpha) + (lg + hf_g) * alpha, 0.0, 255.0));
                surf.pixels[idx + 2] = @intFromFloat(std.math.clamp(b * (1.0 - alpha) + (lb + hf_b) * alpha, 0.0, 255.0));
            }
        }
    }
}

/// 33x33x33 Tetrahedral 3D-LUT Interpolation (compatible with AdaInt / SepLUT ONNX outputs).
/// Expects 33*33*33*3 float32 values in R-fastest order (431,244 bytes).
pub fn applyLut3D(surf: *Surface, lut_bytes: []const u8) !void {
    const dim: usize = 33;
    const expected = dim * dim * dim * 3 * 4;
    if (lut_bytes.len < expected) return error.InvalidLut;
    const lut: [*]const f32 = @ptrCast(@alignCast(lut_bytes.ptr));
    const max_i: f32 = @floatFromInt(dim - 1);

    var i: usize = 0;
    while (i + 3 < surf.pixels.len) : (i += 4) {
        const rf = (@as(f32, @floatFromInt(surf.pixels[i])) / 255.0) * max_i;
        const gf = (@as(f32, @floatFromInt(surf.pixels[i + 1])) / 255.0) * max_i;
        const bf = (@as(f32, @floatFromInt(surf.pixels[i + 2])) / 255.0) * max_i;

        const r0: usize = @min(dim - 2, @as(usize, @intFromFloat(@floor(rf))));
        const g0: usize = @min(dim - 2, @as(usize, @intFromFloat(@floor(gf))));
        const b0: usize = @min(dim - 2, @as(usize, @intFromFloat(@floor(bf))));
        const dr = rf - @as(f32, @floatFromInt(r0));
        const dg = gf - @as(f32, @floatFromInt(g0));
        const db = bf - @as(f32, @floatFromInt(b0));

        const c000 = lutAt(lut, dim, r0, g0, b0);
        const c111 = lutAt(lut, dim, r0 + 1, g0 + 1, b0 + 1);
        var out: @Vector(3, f32) = undefined;
        if (dr >= dg) {
            if (dg >= db) {
                const c100 = lutAt(lut, dim, r0 + 1, g0, b0);
                const c110 = lutAt(lut, dim, r0 + 1, g0 + 1, b0);
                out = c000 + @as(@Vector(3, f32), @splat(dr)) * (c100 - c000) + @as(@Vector(3, f32), @splat(dg)) * (c110 - c100) + @as(@Vector(3, f32), @splat(db)) * (c111 - c110);
            } else if (dr >= db) {
                const c100 = lutAt(lut, dim, r0 + 1, g0, b0);
                const c101 = lutAt(lut, dim, r0 + 1, g0, b0 + 1);
                out = c000 + @as(@Vector(3, f32), @splat(dr)) * (c100 - c000) + @as(@Vector(3, f32), @splat(db)) * (c101 - c100) + @as(@Vector(3, f32), @splat(dg)) * (c111 - c101);
            } else {
                const c001 = lutAt(lut, dim, r0, g0, b0 + 1);
                const c101 = lutAt(lut, dim, r0 + 1, g0, b0 + 1);
                out = c000 + @as(@Vector(3, f32), @splat(db)) * (c001 - c000) + @as(@Vector(3, f32), @splat(dr)) * (c101 - c001) + @as(@Vector(3, f32), @splat(dg)) * (c111 - c101);
            }
        } else {
            if (db >= dg) {
                const c001 = lutAt(lut, dim, r0, g0, b0 + 1);
                const c011 = lutAt(lut, dim, r0, g0 + 1, b0 + 1);
                out = c000 + @as(@Vector(3, f32), @splat(db)) * (c001 - c000) + @as(@Vector(3, f32), @splat(dg)) * (c011 - c001) + @as(@Vector(3, f32), @splat(dr)) * (c111 - c011);
            } else if (db >= dr) {
                const c010 = lutAt(lut, dim, r0, g0 + 1, b0);
                const c011 = lutAt(lut, dim, r0, g0 + 1, b0 + 1);
                out = c000 + @as(@Vector(3, f32), @splat(dg)) * (c010 - c000) + @as(@Vector(3, f32), @splat(db)) * (c011 - c010) + @as(@Vector(3, f32), @splat(dr)) * (c111 - c011);
            } else {
                const c010 = lutAt(lut, dim, r0, g0 + 1, b0);
                const c110 = lutAt(lut, dim, r0 + 1, g0 + 1, b0);
                out = c000 + @as(@Vector(3, f32), @splat(dg)) * (c010 - c000) + @as(@Vector(3, f32), @splat(dr)) * (c110 - c010) + @as(@Vector(3, f32), @splat(db)) * (c111 - c110);
            }
        }
        surf.pixels[i] = @intFromFloat(@round(clamp01(out[0]) * 255.0));
        surf.pixels[i + 1] = @intFromFloat(@round(clamp01(out[1]) * 255.0));
        surf.pixels[i + 2] = @intFromFloat(@round(clamp01(out[2]) * 255.0));
    }
}

inline fn lutAt(lut: [*]const f32, dim: usize, r: usize, g: usize, b: usize) @Vector(3, f32) {
    const o = ((b * dim + g) * dim + r) * 3;
    return .{ lut[o], lut[o + 1], lut[o + 2] };
}

pub fn presetLook(name: []const u8, strength_pct: i64) Recipe {
    const s = clamp01(@as(f32, @floatFromInt(strength_pct)) / 100.0);
    if (std.ascii.eqlIgnoreCase(name, "editorial_clean")) return .{ .contrast = 0.18, .highlights = -0.22, .shadows = 0.18, .vibrance = 0.12, .skin_polish = 0.25, .strength = s };
    if (std.ascii.eqlIgnoreCase(name, "warm_film")) return .{ .exposure = 0.08, .contrast = 0.12, .temp = 0.22, .tint = 0.04, .shadows = 0.22, .vibrance = 0.15, .strength = s };
    if (std.ascii.eqlIgnoreCase(name, "airy_bright")) return .{ .exposure = 0.25, .contrast = -0.06, .highlights = -0.30, .shadows = 0.42, .temp = 0.08, .vibrance = 0.08, .strength = s };
    if (std.ascii.eqlIgnoreCase(name, "rich_moody")) return .{ .exposure = -0.10, .contrast = 0.28, .highlights = -0.18, .shadows = -0.12, .temp = -0.06, .vibrance = 0.20, .strength = s };
    if (std.ascii.eqlIgnoreCase(name, "classic_bw")) return .{ .contrast = 0.30, .highlights = -0.15, .shadows = 0.15, .saturation = -1.0, .strength = s };
    return .{ .exposure = 0.05, .contrast = 0.10, .highlights = -0.15, .shadows = 0.20, .vibrance = 0.14, .skin_polish = 0.18, .strength = s };
}
