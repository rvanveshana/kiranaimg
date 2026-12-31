//! Linear-Light Studio Color Grading, Comptime sRGB LUTs, Local Midtone Clarity,
//! 33^3 Tetrahedral 3D-LUT Interpolation, Built-in Studio Looks & Frequency-Separation Skin Polish (`color_studio.zig`).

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
    clarity: f32 = 0.0, // [-1.0, +1.0] local midtone micro-contrast
    skin_polish: f32 = 0.0, // [0.0, +1.0] frequency-separation portrait smoothing
    strength: f32 = 1.0, // [0.0, 1.0] master intensity dial
};

const lin_lut_size: usize = 4096;

/// Comptime 256-entry IEC 61966-2-1 sRGB byte -> linear float LUT.
const srgb_to_lin_lut: [256]f32 = blk: {
    @setEvalBranchQuota(10_000);
    var tbl: [256]f32 = undefined;
    for (0..256) |i| {
        const c: f64 = @as(f64, @floatFromInt(i)) / 255.0;
        const lin: f64 = if (c <= 0.04045) c / 12.92 else @exp(@log((c + 0.055) / 1.055) * 2.4);
        tbl[i] = @floatCast(lin);
    }
    break :blk tbl;
};

/// Comptime 4097-entry linear [0, 1] -> sRGB float LUT (interpolated for <1e-6 accuracy).
const lin_to_srgb_lut: [lin_lut_size + 1]f32 = blk: {
    @setEvalBranchQuota(20_000);
    var tbl: [lin_lut_size + 1]f32 = undefined;
    for (0..lin_lut_size + 1) |i| {
        const v: f64 = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(lin_lut_size));
        const srgb: f64 = if (v <= 0.0031308) v * 12.92 else 1.055 * @exp(@log(v) / 2.4) - 0.055;
        tbl[i] = @floatCast(std.math.clamp(srgb, 0.0, 1.0));
    }
    break :blk tbl;
};

inline fn srgbByteToLinear(b: u8) f32 {
    return srgb_to_lin_lut[b];
}

inline fn linearToSrgb(c: f32) f32 {
    const v = std.math.clamp(c, 0.0, 1.0);
    const scaled = v * @as(f32, @floatFromInt(lin_lut_size));
    const idx: usize = @min(lin_lut_size - 1, @as(usize, @intFromFloat(scaled)));
    const frac = scaled - @as(f32, @floatFromInt(idx));
    return lin_to_srgb_lut[idx] + (lin_to_srgb_lut[idx + 1] - lin_to_srgb_lut[idx]) * frac;
}

inline fn clamp01(v: f32) f32 {
    return std.math.clamp(v, 0.0, 1.0);
}

pub fn applyRecipe(surf: *Surface, rec: Recipe) void {
    const master = clamp01(rec.strength);
    if (master <= 0.001 or surf.width == 0 or surf.height == 0) return;

    const ev_gain = std.math.pow(f32, 2.0, std.math.clamp(rec.exposure, -4.0, 4.0) * master);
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
        // 1. Linearize via comptime LUT + Exposure + White Balance
        var r = srgbByteToLinear(surf.pixels[i]) * ev_gain * r_wb;
        var g = srgbByteToLinear(surf.pixels[i + 1]) * ev_gain * g_wb;
        var b = srgbByteToLinear(surf.pixels[i + 2]) * ev_gain * b_wb;

        // 2. Smooth Filmic Shadow/Highlight Tone Recovery (halo-free per-pixel roll-off)
        const lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
        if (@abs(sh_lift) > 0.001) {
            const sh_mask = clamp01(1.0 - lum * 2.2);
            const boost = @max(0.0, 1.0 + sh_lift * 1.15 * sh_mask * sh_mask);
            r *= boost;
            g *= boost;
            b *= boost;
        }
        if (@abs(hi_rec) > 0.001) {
            const hi_mask = clamp01((lum - 0.45) * 1.8);
            const factor = @max(0.0, 1.0 + hi_rec * 0.55 * hi_mask * hi_mask);
            r *= factor;
            g *= factor;
            b *= factor;
        }

        // Soft highlight shoulder compression so bright skies never clip harshly
        r = @max(0.0, r) / (1.0 + @max(0.0, r - 0.85) * 0.55);
        g = @max(0.0, g) / (1.0 + @max(0.0, g - 0.85) * 0.55);
        b = @max(0.0, b) / (1.0 + @max(0.0, b - 0.85) * 0.55);

        // 3. Back to perceptual sRGB via 4096-entry LUT for Contrast & Skin-Safe Vibrance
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
            const s_mul = @max(0.0, 1.0 + delta_s);
            pr = clamp01(l + (pr - l) * s_mul);
            pg = clamp01(l + (pg - l) * s_mul);
            pb = clamp01(l + (pb - l) * s_mul);
        }

        surf.pixels[i] = @intFromFloat(@round(pr * 255.0));
        surf.pixels[i + 1] = @intFromFloat(@round(pg * 255.0));
        surf.pixels[i + 2] = @intFromFloat(@round(pb * 255.0));
    }

    const clarity_eff = std.math.clamp(rec.clarity, -1.0, 1.0) * master;
    if (@abs(clarity_eff) > 0.005) {
        applyClarity(surf, clarity_eff);
    }

    const skin_eff = clamp01(rec.skin_polish) * master;
    if (skin_eff > 0.02) {
        applyFrequencySkinPolish(surf, skin_eff);
    }
}

/// Local midtone micro-contrast (`clarity`) via O(1)-per-pixel separable box-blur unsharp mask.
/// Weighted by `4 * L * (1 - L)` so midtones gain punch while deep blacks and specular highlights stay clean.
fn applyClarity(surf: *Surface, amount: f32) void {
    const w = surf.width;
    const h = surf.height;
    if (w < 3 or h < 3) return;
    const total = w * h;
    const c_alloc = std.heap.c_allocator;

    const luma = c_alloc.alloc(f32, total) catch return;
    defer c_alloc.free(luma);
    const tmp = c_alloc.alloc(f32, total) catch return;
    defer c_alloc.free(tmp);

    for (0..total) |p| {
        const o = p * 4;
        luma[p] = (0.299 * @as(f32, @floatFromInt(surf.pixels[o])) +
            0.587 * @as(f32, @floatFromInt(surf.pixels[o + 1])) +
            0.114 * @as(f32, @floatFromInt(surf.pixels[o + 2]))) / 255.0;
    }

    const radius: usize = 3;
    const span_f: f32 = @floatFromInt(radius * 2 + 1);

    // Horizontal running-sum box blur -> tmp
    for (0..h) |y| {
        const row = y * w;
        var sum: f32 = 0.0;
        var k: isize = -@as(isize, @intCast(radius));
        while (k <= @as(isize, @intCast(radius))) : (k += 1) {
            const sx: usize = @intCast(std.math.clamp(k, 0, @as(isize, @intCast(w - 1))));
            sum += luma[row + sx];
        }
        tmp[row] = sum / span_f;
        for (1..w) |x| {
            const add_x = @min(w - 1, x + radius);
            const sub_x = if (x > radius) x - 1 - radius else 0;
            sum += luma[row + add_x] - luma[row + sub_x];
            tmp[row + x] = sum / span_f;
        }
    }

    // Vertical running-sum box blur + midtone-weighted local contrast boost
    const gain = amount * 0.85;
    for (0..w) |x| {
        var sum: f32 = 0.0;
        var k: isize = -@as(isize, @intCast(radius));
        while (k <= @as(isize, @intCast(radius))) : (k += 1) {
            const sy: usize = @intCast(std.math.clamp(k, 0, @as(isize, @intCast(h - 1))));
            sum += tmp[sy * w + x];
        }
        for (0..h) |y| {
            if (y > 0) {
                const add_y = @min(h - 1, y + radius);
                const sub_y = if (y > radius) y - 1 - radius else 0;
                sum += tmp[add_y * w + x] - tmp[sub_y * w + x];
            }
            const blur_l = sum / span_f;
            const p = y * w + x;
            const orig_l = luma[p];
            const mid_weight = 4.0 * orig_l * (1.0 - orig_l);
            const delta = (orig_l - blur_l) * gain * mid_weight * 255.0;
            const o = p * 4;
            surf.pixels[o] = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(surf.pixels[o])) + delta), 0.0, 255.0));
            surf.pixels[o + 1] = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(surf.pixels[o + 1])) + delta), 0.0, 255.0));
            surf.pixels[o + 2] = @intFromFloat(std.math.clamp(@round(@as(f32, @floatFromInt(surf.pixels[o + 2])) + delta), 0.0, 255.0));
        }
    }
}

/// Natural Frequency-Separation Skin Polish: evens blotchy low-frequency skin color
/// while preserving 65% of high-frequency pore/eyelash/hair texture.
/// Uses a two-row scratch buffer so every 3x3 neighborhood reads unmodified source pixels (zero directional smear).
fn applyFrequencySkinPolish(surf: *Surface, strength: f32) void {
    const w = surf.width;
    const h = surf.height;
    if (w < 5 or h < 5) return;
    const row_bytes = w * 4;
    const alpha = clamp01(strength * 0.42);

    var stack_buf: [2048 * 4 * 2]u8 = undefined;
    const use_heap = row_bytes * 2 > stack_buf.len;
    const heap_buf: []u8 = if (use_heap) (std.heap.c_allocator.alloc(u8, row_bytes * 2) catch return) else &.{};
    defer if (use_heap) std.heap.c_allocator.free(heap_buf);

    const scratch: []u8 = if (use_heap) heap_buf else stack_buf[0 .. row_bytes * 2];
    var prev_row = scratch[0..row_bytes];
    var curr_row = scratch[row_bytes .. row_bytes * 2];

    @memcpy(prev_row, surf.pixels[0..row_bytes]);
    @memcpy(curr_row, surf.pixels[row_bytes .. row_bytes * 2]);

    // 3x3 edge-preserving bilateral-like blend strictly on warm skin-tone pixels
    for (1..h - 1) |y| {
        const next_row = surf.pixels[(y + 1) * row_bytes .. (y + 2) * row_bytes];
        const dst_row = surf.pixels[y * row_bytes .. (y + 1) * row_bytes];

        for (1..w - 1) |x| {
            const xoff = x * 4;
            const r: f32 = @floatFromInt(curr_row[xoff]);
            const g: f32 = @floatFromInt(curr_row[xoff + 1]);
            const b: f32 = @floatFromInt(curr_row[xoff + 2]);
            // Skin chromaticity gate (keeps eyes, teeth, hair, and clothing untouched)
            if (!(r > 85.0 and g > 40.0 and b > 20.0 and r > g and g > b and (r - g) > 12.0)) continue;

            var ar: f32 = 0;
            var ag: f32 = 0;
            var ab: f32 = 0;
            var wsum: f32 = 0;

            const src_rows = [3][]const u8{ prev_row, curr_row, next_row };
            for (src_rows) |srow| {
                for ([_]usize{ x - 1, x, x + 1 }) |nx| {
                    const no = nx * 4;
                    const nr: f32 = @floatFromInt(srow[no]);
                    const ng: f32 = @floatFromInt(srow[no + 1]);
                    const nb: f32 = @floatFromInt(srow[no + 2]);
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
                dst_row[xoff] = @intFromFloat(std.math.clamp(@round(r * (1.0 - alpha) + (lr + hf_r) * alpha), 0.0, 255.0));
                dst_row[xoff + 1] = @intFromFloat(std.math.clamp(@round(g * (1.0 - alpha) + (lg + hf_g) * alpha), 0.0, 255.0));
                dst_row[xoff + 2] = @intFromFloat(std.math.clamp(@round(b * (1.0 - alpha) + (lb + hf_b) * alpha), 0.0, 255.0));
            }
        }

        // Advance sliding window without copying written output
        const tmp_ptr = prev_row;
        prev_row = curr_row;
        curr_row = tmp_ptr;
        @memcpy(curr_row, next_row);
    }
}

/// 33x33x33 Tetrahedral 3D-LUT Interpolation (compatible with AdaInt / SepLUT ONNX outputs).
/// Expects 33*33*33*3 float32 values in R-fastest order (431,244 bytes).
/// Accepts arbitrarily aligned byte slices safely via `align(1)` element loads.
pub fn applyLut3D(surf: *Surface, lut_bytes: []const u8) !void {
    const dim: usize = 33;
    const expected = dim * dim * dim * 3 * 4;
    if (lut_bytes.len < expected) return error.InvalidLut;
    const lut: [*]align(1) const f32 = @ptrCast(lut_bytes.ptr);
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

inline fn lutAt(lut: [*]align(1) const f32, dim: usize, r: usize, g: usize, b: usize) @Vector(3, f32) {
    const o = ((b * dim + g) * dim + r) * 3;
    return .{ lut[o], lut[o + 1], lut[o + 2] };
}

pub fn presetLook(name: []const u8, strength_pct: i64) Recipe {
    const s = clamp01(@as(f32, @floatFromInt(strength_pct)) / 100.0);
    if (std.ascii.eqlIgnoreCase(name, "editorial_clean")) return .{ .contrast = 0.18, .highlights = -0.22, .shadows = 0.18, .vibrance = 0.12, .clarity = 0.08, .skin_polish = 0.25, .strength = s };
    if (std.ascii.eqlIgnoreCase(name, "warm_film")) return .{ .exposure = 0.08, .contrast = 0.12, .temp = 0.22, .tint = 0.04, .shadows = 0.22, .vibrance = 0.15, .strength = s };
    if (std.ascii.eqlIgnoreCase(name, "airy_bright")) return .{ .exposure = 0.25, .contrast = -0.06, .highlights = -0.30, .shadows = 0.42, .temp = 0.08, .vibrance = 0.08, .strength = s };
    if (std.ascii.eqlIgnoreCase(name, "rich_moody")) return .{ .exposure = -0.10, .contrast = 0.28, .highlights = -0.18, .shadows = -0.12, .temp = -0.06, .vibrance = 0.20, .clarity = 0.14, .strength = s };
    if (std.ascii.eqlIgnoreCase(name, "classic_bw")) return .{ .contrast = 0.30, .highlights = -0.15, .shadows = 0.15, .saturation = -1.0, .clarity = 0.18, .strength = s };
    return .{ .exposure = 0.05, .contrast = 0.10, .highlights = -0.15, .shadows = 0.20, .vibrance = 0.14, .skin_polish = 0.18, .strength = s };
}
