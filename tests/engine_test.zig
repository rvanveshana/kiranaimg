const std = @import("std");
const core = @import("kiranaimg_core");
const c_api = @import("kiranaimg_c_api");
const c_hdr = @import("kiranaimg_h");

const raw_parser = core.raw_parser;
const codec = core.codec;
const analysis = core.analysis;
const color_studio = core.color_studio;

fn assertMatchingSignature(comptime ZigFn: type, comptime HeaderFn: type) void {
    const zi = @typeInfo(ZigFn).@"fn";
    const hi = @typeInfo(HeaderFn).@"fn";
    comptime {
        if (!std.meta.eql(zi.attrs.@"callconv", hi.attrs.@"callconv")) @compileError("calling convention mismatch");
        if (zi.param_types.len != hi.param_types.len) @compileError("parameter count mismatch");
        if (@sizeOf(zi.return_type.?) != @sizeOf(hi.return_type.?)) @compileError("return size mismatch");
        for (zi.param_types, hi.param_types) |zp, hp| {
            const zt = zp.?;
            const ht = hp.?;
            if (@sizeOf(zt) != @sizeOf(ht)) @compileError("param size mismatch");
            const z_is_ptr = (@typeInfo(zt) == .pointer) or (@typeInfo(zt) == .optional and @typeInfo(@typeInfo(zt).optional.child) == .pointer);
            const h_is_ptr = (@typeInfo(ht) == .pointer) or (@typeInfo(ht) == .optional and @typeInfo(@typeInfo(ht).optional.child) == .pointer);
            if (z_is_ptr != h_is_ptr) @compileError("pointer vs scalar parameter mismatch (possible swapped args!)");
            const z_is_float = @typeInfo(zt) == .float;
            const h_is_float = @typeInfo(ht) == .float;
            if (z_is_float != h_is_float) @compileError("float vs integer parameter mismatch");
        }
    }
}

test "C-ABI header kiranaimg.h matches src/c_api.zig 1:1" {
    comptime {
        assertMatchingSignature(@TypeOf(c_api.kimg_version), @TypeOf(c_hdr.kimg_version));
        assertMatchingSignature(@TypeOf(c_api.kimg_ctx_create), @TypeOf(c_hdr.kimg_ctx_create));
        assertMatchingSignature(@TypeOf(c_api.kimg_ctx_destroy), @TypeOf(c_hdr.kimg_ctx_destroy));
        assertMatchingSignature(@TypeOf(c_api.kimg_ctx_last_error), @TypeOf(c_hdr.kimg_ctx_last_error));
        assertMatchingSignature(@TypeOf(c_api.kimg_probe_json), @TypeOf(c_hdr.kimg_probe_json));
        assertMatchingSignature(@TypeOf(c_api.kimg_probe_into), @TypeOf(c_hdr.kimg_probe_into));
        assertMatchingSignature(@TypeOf(c_api.kimg_probe_result), @TypeOf(c_hdr.kimg_probe_result));
        assertMatchingSignature(@TypeOf(c_api.kimg_decode), @TypeOf(c_hdr.kimg_decode));
        assertMatchingSignature(@TypeOf(c_api.kimg_load_rgba), @TypeOf(c_hdr.kimg_load_rgba));
        assertMatchingSignature(@TypeOf(c_api.kimg_set_dims), @TypeOf(c_hdr.kimg_set_dims));
        assertMatchingSignature(@TypeOf(c_api.kimg_width), @TypeOf(c_hdr.kimg_width));
        assertMatchingSignature(@TypeOf(c_api.kimg_height), @TypeOf(c_hdr.kimg_height));
        assertMatchingSignature(@TypeOf(c_api.kimg_copy_rgba), @TypeOf(c_hdr.kimg_copy_rgba));
        assertMatchingSignature(@TypeOf(c_api.kimg_to_tensor_f32), @TypeOf(c_hdr.kimg_to_tensor_f32));
        assertMatchingSignature(@TypeOf(c_api.kimg_phash64), @TypeOf(c_hdr.kimg_phash64));
        assertMatchingSignature(@TypeOf(c_api.kimg_dhash64), @TypeOf(c_hdr.kimg_dhash64));
        assertMatchingSignature(@TypeOf(c_api.kimg_phash_hex), @TypeOf(c_hdr.kimg_phash_hex));
        assertMatchingSignature(@TypeOf(c_api.kimg_dhash_hex), @TypeOf(c_hdr.kimg_dhash_hex));
        assertMatchingSignature(@TypeOf(c_api.kimg_set_roi), @TypeOf(c_hdr.kimg_set_roi));
        assertMatchingSignature(@TypeOf(c_api.kimg_sharpness_roi), @TypeOf(c_hdr.kimg_sharpness_roi));
        assertMatchingSignature(@TypeOf(c_api.kimg_analyze_scene_json), @TypeOf(c_hdr.kimg_analyze_scene_json));
        assertMatchingSignature(@TypeOf(c_api.kimg_histogram_u32), @TypeOf(c_hdr.kimg_histogram_u32));
        assertMatchingSignature(@TypeOf(c_api.kimg_set_subject_mask), @TypeOf(c_hdr.kimg_set_subject_mask));
        assertMatchingSignature(@TypeOf(c_api.kimg_clear_subject_mask), @TypeOf(c_hdr.kimg_clear_subject_mask));
        assertMatchingSignature(@TypeOf(c_api.kimg_apply_recipe_json), @TypeOf(c_hdr.kimg_apply_recipe_json));
        assertMatchingSignature(@TypeOf(c_api.kimg_apply_lut3d), @TypeOf(c_hdr.kimg_apply_lut3d));
        assertMatchingSignature(@TypeOf(c_api.kimg_apply_look), @TypeOf(c_hdr.kimg_apply_look));
        assertMatchingSignature(@TypeOf(c_api.kimg_save_png), @TypeOf(c_hdr.kimg_save_png));
        assertMatchingSignature(@TypeOf(c_api.kimg_save_jpg), @TypeOf(c_hdr.kimg_save_jpg));
    }
}

test "phash, dhash, sharpness, studio grading, clarity and unaligned LUT/tensor" {
    var surf = try codec.Surface.alloc(std.testing.allocator, 64, 64);
    defer surf.deinit(std.testing.allocator);

    // Draw sharp checkerboard pattern with natural studio lighting gradient
    for (0..64) |y| {
        for (0..64) |x| {
            const idx = (y * 64 + x) * 4;
            const on = ((x / 4) + (y / 4)) % 2 == 0;
            const grad: u8 = @intCast(((63 - x) * 40) / 64);
            surf.pixels[idx] = (if (on) @as(u8, 180) else @as(u8, 25)) + grad;
            surf.pixels[idx + 1] = (if (on) @as(u8, 160) else @as(u8, 30)) + grad;
            surf.pixels[idx + 2] = (if (on) @as(u8, 130) else @as(u8, 35)) + grad;
            surf.pixels[idx + 3] = 255;
        }
    }

    const p1 = analysis.phash64(&surf);
    const d1 = analysis.dhash64(&surf);
    try std.testing.expect(p1 != 0);
    try std.testing.expect(d1 != 0);

    const sharp = analysis.sharpnessRoi(&surf, 0, 0, 64, 64);
    try std.testing.expect(sharp > 0.35);

    const scene = analysis.analyzeScene(&surf, 400);
    try std.testing.expect(scene.mean_luma > 0.2 and scene.mean_luma < 0.8);

    // Unaligned byte buffer (offset by +1 byte) must work safely with no alignment UB
    const tensor_backing = try std.testing.allocator.alloc(u8, 3 * 32 * 32 * 4 + 1);
    defer std.testing.allocator.free(tensor_backing);
    const written = try codec.toLetterboxTensorF32(&surf, 32, tensor_backing[1..]);
    try std.testing.expectEqual(@as(usize, 3 * 32 * 32 * 4), written);

    // Identity 33^3 3D-LUT in an unaligned byte buffer should preserve image identically
    const dim: usize = 33;
    const lut_backing = try std.testing.allocator.alloc(u8, dim * dim * dim * 3 * 4 + 1);
    defer std.testing.allocator.free(lut_backing);
    const lut_f32: [*]align(1) f32 = @ptrCast(lut_backing[1..].ptr);
    for (0..dim) |b| {
        for (0..dim) |g| {
            for (0..dim) |r| {
                const o = ((b * dim + g) * dim + r) * 3;
                lut_f32[o] = @as(f32, @floatFromInt(r)) / 32.0;
                lut_f32[o + 1] = @as(f32, @floatFromInt(g)) / 32.0;
                lut_f32[o + 2] = @as(f32, @floatFromInt(b)) / 32.0;
            }
        }
    }
    const orig_r0 = surf.pixels[0];
    try color_studio.applyLut3D(&surf, lut_backing[1..]);
    try std.testing.expectEqual(orig_r0, surf.pixels[0]);

    // Clarity increases midtone local edge separation
    var clar_surf = try codec.Surface.alloc(std.testing.allocator, 32, 32);
    defer clar_surf.deinit(std.testing.allocator);
    for (0..32) |y| {
        for (0..32) |x| {
            const idx = (y * 32 + x) * 4;
            const v: u8 = if (x < 16) 100 else 155;
            clar_surf.pixels[idx] = v;
            clar_surf.pixels[idx + 1] = v;
            clar_surf.pixels[idx + 2] = v;
            clar_surf.pixels[idx + 3] = 255;
        }
    }
    const edge_left_before = clar_surf.pixels[(16 * 32 + 15) * 4];
    const edge_right_before = clar_surf.pixels[(16 * 32 + 16) * 4];
    color_studio.applyRecipe(&clar_surf, .{ .clarity = 0.8, .strength = 1.0 });
    try std.testing.expect(clar_surf.pixels[(16 * 32 + 15) * 4] < edge_left_before);
    try std.testing.expect(clar_surf.pixels[(16 * 32 + 16) * 4] > edge_right_before);

    // Positive exposure increases brightness
    color_studio.applyRecipe(&surf, .{ .exposure = 0.5, .strength = 1.0 });
    try std.testing.expect(surf.pixels[0] >= orig_r0);
}

test "frequency skin polish is symmetric (zero directional smear)" {
    var surf = try codec.Surface.alloc(std.testing.allocator, 15, 15);
    defer surf.deinit(std.testing.allocator);
    for (0..15) |y| {
        for (0..15) |x| {
            const idx = (y * 15 + x) * 4;
            // Symmetric warm skin gradient with a slight central blemish
            const dx = if (x > 7) x - 7 else 7 - x;
            const dy = if (y > 7) y - 7 else 7 - y;
            const bump: u8 = if (dx + dy <= 2) 14 else 0;
            surf.pixels[idx] = 190 - bump;
            surf.pixels[idx + 1] = 138 - bump;
            surf.pixels[idx + 2] = 105 - bump;
            surf.pixels[idx + 3] = 255;
        }
    }
    color_studio.applyRecipe(&surf, .{ .skin_polish = 1.0, .strength = 1.0 });
    // Left/right and top/bottom mirrors must match bit-for-bit (proves scratch buffer eliminated in-place smear)
    for (1..14) |y| {
        for (1..14) |x| {
            const a = (y * 15 + x) * 4;
            const b = (y * 15 + (14 - x)) * 4;
            const c = ((14 - y) * 15 + x) * 4;
            try std.testing.expectEqual(surf.pixels[a], surf.pixels[b]);
            try std.testing.expectEqual(surf.pixels[a], surf.pixels[c]);
        }
    }
}

test "raf, cr3 uuid verification, overflow safety and jpeg segment fallback scan" {
    // 1. RAF header detection
    var raf: [160]u8 = @splat(0);
    @memcpy(raf[0..16], "FUJIFILMCCD-RAW ");
    std.mem.writeInt(u32, raf[84..88], 128, .big);
    std.mem.writeInt(u32, raf[88..92], 24, .big);
    raf[128] = 0xFF;
    raf[129] = 0xD8;
    const m = raw_parser.inspectBytes(&raf);
    try std.testing.expectEqualStrings("raf", m.format);
    try std.testing.expectEqual(@as(usize, 128), m.preview_offset);
    try std.testing.expectEqual(@as(usize, 24), m.preview_len);

    // 2. Malicious ISO-BMFF 64-bit box size overflow must terminate safely
    var bad_bmff: [48]u8 = @splat(0);
    std.mem.writeInt(u32, bad_bmff[0..4], 16, .big);
    @memcpy(bad_bmff[4..8], "ftyp");
    @memcpy(bad_bmff[8..12], "crx ");
    std.mem.writeInt(u32, bad_bmff[16..20], 1, .big);
    @memcpy(bad_bmff[20..24], "moov");
    std.mem.writeInt(u64, bad_bmff[24..32], 0xFFFFFFFFFFFFFFFF, .big);
    const bad_m = raw_parser.inspectBytes(&bad_bmff);
    try std.testing.expectEqualStrings("cr3", bad_m.format);

    // 3. Non-Canon UUID (e.g. XMP) must NOT be descended as ISO-BMFF; Canon UUID must be parsed
    var cr3: [128]u8 = @splat(0);
    std.mem.writeInt(u32, cr3[0..4], 16, .big);
    @memcpy(cr3[4..8], "ftyp");
    @memcpy(cr3[8..12], "crx ");
    // Fake XMP uuid box containing a bogus PRVW inside
    std.mem.writeInt(u32, cr3[16..20], 64, .big);
    @memcpy(cr3[20..24], "uuid");
    @memcpy(cr3[24..40], "\xBE\x7A\xCF\xCB\x97\xA9\x42\xE8\x9C\x71\x99\x94\x91\xE3\xAF\xAC");
    std.mem.writeInt(u32, cr3[40..44], 40, .big);
    @memcpy(cr3[44..48], "PRVW");
    std.mem.writeInt(u32, cr3[60..64], 16, .big);
    cr3[64] = 0xFF;
    cr3[65] = 0xD8;
    const xmp_m = raw_parser.inspectBytes(&cr3);
    try std.testing.expectEqual(@as(usize, 0), xmp_m.preview_len);

    // 4. fallbackScanLargestJpeg skips APP1 embedded EXIF thumbnail EOI (0xFF 0xD9) and handles 0xFF fill bytes
    const total_len: usize = 20 * 1024;
    const blob = try std.testing.allocator.alloc(u8, total_len);
    defer std.testing.allocator.free(blob);
    @memset(blob, 0x11);
    const j_start: usize = 128;
    var p: usize = j_start;
    // SOI
    blob[p] = 0xFF;
    blob[p + 1] = 0xD8;
    p += 2;
    // Consecutive 0xFF fill bytes + APP1 containing an embedded thumbnail with 0xFF 0xD9!
    blob[p] = 0xFF;
    blob[p + 1] = 0xFF;
    blob[p + 2] = 0xE1;
    std.mem.writeInt(u16, blob[p + 3 ..][0..2], 24, .big);
    blob[p + 10] = 0xFF;
    blob[p + 11] = 0xD8;
    blob[p + 16] = 0xFF;
    blob[p + 17] = 0xD9; // inner EXIF thumbnail EOI that naive scanners wrongly stop at!
    p += 3 + 24;
    // SOS marker
    blob[p] = 0xFF;
    blob[p + 1] = 0xDA;
    std.mem.writeInt(u16, blob[p + 2 ..][0..2], 4, .big);
    p += 6;
    // Byte-stuffed 0xFF 0x00 inside scan data
    blob[p + 100] = 0xFF;
    blob[p + 101] = 0x00;
    // Real EOI near end of blob
    const j_end = total_len - 16;
    blob[j_end - 2] = 0xFF;
    blob[j_end - 1] = 0xD9;

    const scan_m = raw_parser.inspectBytes(blob);
    try std.testing.expectEqual(j_start, scan_m.preview_offset);
    try std.testing.expectEqual(j_end - j_start, scan_m.preview_len);
}

test "dimension bounds, C-ABI NULL safety, stale EXIF clearing, 16-bit ROI and recipe JSON" {
    try std.testing.expectError(error.InvalidDimensions, codec.Surface.alloc(std.testing.allocator, 0, 10));
    try std.testing.expectError(error.InvalidDimensions, codec.Surface.alloc(std.testing.allocator, 70000, 10));

    const ctx = c_api.kimg_ctx_create() orelse return error.OutOfMemory;
    defer c_api.kimg_ctx_destroy(ctx);

    // NULL string arguments must fail gracefully without crashing
    try std.testing.expectEqual(@as(i64, -1), c_api.kimg_probe_into(ctx, null));
    try std.testing.expectEqualStrings("{}", std.mem.span(c_api.kimg_probe_result(ctx)));
    try std.testing.expectEqual(@as(i64, -1), c_api.kimg_decode(ctx, 0, null));
    try std.testing.expectEqual(@as(i64, -1), c_api.kimg_apply_recipe_json(ctx, null));
    try std.testing.expectEqual(@as(i64, -1), c_api.kimg_apply_look(ctx, 50, null));
    try std.testing.expectEqual(@as(i64, -1), c_api.kimg_save_png(ctx, null));
    try std.testing.expectEqual(@as(i64, -1), c_api.kimg_save_jpg(ctx, 90, null));

    // Large image (> 2048px wide) with sharp pattern ONLY on the right side (x >= 2200)
    const w: i64 = 2500;
    const h: i64 = 32;
    try std.testing.expectEqual(w * h * 4, c_api.kimg_set_dims(ctx, w, h));
    const px = try std.testing.allocator.alloc(u8, @intCast(w * h * 4));
    defer std.testing.allocator.free(px);
    for (0..@as(usize, @intCast(h))) |y| {
        for (0..@as(usize, @intCast(w))) |x| {
            const idx = (y * @as(usize, @intCast(w)) + x) * 4;
            const v: u8 = if (x >= 2200 and (((x / 2) + (y / 2)) % 2 == 0)) 240 else if (x >= 2200) 20 else 128;
            px[idx] = v;
            px[idx + 1] = v;
            px[idx + 2] = v;
            px[idx + 3] = 255;
        }
    }
    try std.testing.expectEqual(w * h * 4, c_api.kimg_load_rgba(ctx, px.ptr, px.len));

    // Direct 16-bit packed ROI (x=2200, y=2, w=250, h=28)
    const packed_right: i64 = @bitCast((@as(u64, 2200) << 48) | (@as(u64, 2) << 32) | (@as(u64, 250) << 16) | @as(u64, 28));
    const packed_left: i64 = @bitCast((@as(u64, 10) << 48) | (@as(u64, 2) << 32) | (@as(u64, 250) << 16) | @as(u64, 28));
    const sharp_right = c_api.kimg_sharpness_roi(ctx, packed_right);
    const sharp_left = c_api.kimg_sharpness_roi(ctx, packed_left);
    try std.testing.expect(sharp_right > 0.3);
    try std.testing.expect(sharp_left < 0.05);

    // Stored ROI via kimg_set_roi + kimg_sharpness_roi(ctx, -1) matches identically
    try std.testing.expectEqual(@as(i64, 0), c_api.kimg_set_roi(ctx, (2200 * 65536) + 2, (250 * 65536) + 28));
    try std.testing.expectApproxEqAbs(sharp_right, c_api.kimg_sharpness_roi(ctx, -1), 1e-9);

    // Recipe JSON supports "warmth" alias and rejects malformed JSON
    try std.testing.expectEqual(@as(i64, -2), c_api.kimg_apply_recipe_json(ctx, "{bad json"));
    try std.testing.expectEqual(@as(i64, 0), c_api.kimg_apply_recipe_json(ctx, "{\"warmth\": 0.25, \"clarity\": 0.2}"));

    // Hash integer and hex exports match
    const ph_int: u64 = @bitCast(c_api.kimg_phash64(ctx));
    const dh_int: u64 = @bitCast(c_api.kimg_dhash64(ctx));
    var expected_ph: [16]u8 = undefined;
    var expected_dh: [16]u8 = undefined;
    _ = try std.fmt.bufPrint(&expected_ph, "{x:0>16}", .{ph_int});
    _ = try std.fmt.bufPrint(&expected_dh, "{x:0>16}", .{dh_int});
    try std.testing.expectEqualStrings(&expected_ph, std.mem.span(c_api.kimg_phash_hex(ctx)));
    try std.testing.expectEqualStrings(&expected_dh, std.mem.span(c_api.kimg_dhash_hex(ctx)));

    // Missing file probe clears prior json_buf and returns -1 (no stale EXIF!)
    try std.testing.expectEqual(@as(i64, -1), c_api.kimg_probe_into(ctx, "definitely_missing_kiranaimg_test_file_987654.cr3"));
    try std.testing.expectEqualStrings("{}", std.mem.span(c_api.kimg_probe_result(ctx)));
}

test "bilinear letterbox tensor produces smooth interpolation" {
    var surf = try codec.Surface.alloc(std.testing.allocator, 2, 2);
    defer surf.deinit(std.testing.allocator);
    // Left column black (0), right column white (255)
    for (0..2) |y| {
        const o0 = (y * 2 + 0) * 4;
        const o1 = (y * 2 + 1) * 4;
        surf.pixels[o0..][0..4].* = .{ 0, 0, 0, 255 };
        surf.pixels[o1..][0..4].* = .{ 255, 255, 255, 255 };
    }
    var out: [3 * 4 * 4 * 4]u8 = undefined;
    _ = try codec.toLetterboxTensorF32(&surf, 4, &out);
    const f: [*]align(1) const f32 = @ptrCast(&out[0]);
    // Columns 0 < 1 < 2 < 3 must strictly increase under bilinear interpolation (nearest would plateau)
    try std.testing.expect(f[0] < f[1]);
    try std.testing.expect(f[1] < f[2]);
    try std.testing.expect(f[2] < f[3]);
}

test "studio skin color correction balances redness while leaving blue background untouched" {
    var surf = try codec.Surface.alloc(std.testing.allocator, 40, 40);
    defer surf.deinit(std.testing.allocator);

    for (0..40) |y| {
        for (0..40) |x| {
            const idx = (y * 40 + x) * 4;
            if (x >= 10 and x < 30 and y >= 10 and y < 30) {
                // Warm natural skin with an overly red cheek patch in center
                const is_red_patch = x >= 17 and x < 23 and y >= 17 and y < 23;
                surf.pixels[idx] = if (is_red_patch) 225 else 198;
                surf.pixels[idx + 1] = if (is_red_patch) 115 else 148;
                surf.pixels[idx + 2] = if (is_red_patch) 96 else 118;
            } else {
                // Cool blue background
                surf.pixels[idx] = 45;
                surf.pixels[idx + 1] = 95;
                surf.pixels[idx + 2] = 175;
            }
            surf.pixels[idx + 3] = 255;
        }
    }

    const patch_idx = (20 * 40 + 20) * 4;
    const bg_idx = (2 * 40 + 2) * 4;
    const red_excess_before: i32 = @as(i32, surf.pixels[patch_idx]) - @as(i32, surf.pixels[patch_idx + 1]);

    color_studio.applyRecipe(&surf, .{ .skin_tone = 0.85, .skin_warmth = 0.0, .strength = 1.0 });

    const red_excess_after: i32 = @as(i32, surf.pixels[patch_idx]) - @as(i32, surf.pixels[patch_idx + 1]);
    try std.testing.expect(red_excess_after < red_excess_before - 10);
    // Blue background pixel must remain untouched
    try std.testing.expectEqual(@as(u8, 45), surf.pixels[bg_idx]);
    try std.testing.expectEqual(@as(u8, 95), surf.pixels[bg_idx + 1]);
    try std.testing.expectEqual(@as(u8, 175), surf.pixels[bg_idx + 2]);
}

test "background pixel correction isolates background from protected subject mask" {
    const ctx = c_api.kimg_ctx_create() orelse return error.OutOfMemory;
    defer c_api.kimg_ctx_destroy(ctx);

    const w: usize = 32;
    const h: usize = 32;
    try std.testing.expectEqual(@as(i64, @intCast(w * h * 4)), c_api.kimg_set_dims(ctx, w, h));
    var px: [w * h * 4]u8 = undefined;
    var mask: [w * h]u8 = undefined;
    for (0..h) |y| {
        for (0..w) |x| {
            const p = y * w + x;
            const o = p * 4;
            const is_subj = x >= 10 and x < 22 and y >= 10 and y < 22;
            mask[p] = if (is_subj) 255 else 0;
            // Background has alternating noise around 150; subject is constant 160
            const bg_val: u8 = if ((x + y) % 2 == 0) 170 else 130;
            const v: u8 = if (is_subj) 160 else bg_val;
            px[o] = v;
            px[o + 1] = v;
            px[o + 2] = v;
            px[o + 3] = 255;
        }
    }
    try std.testing.expectEqual(@as(i64, @intCast(px.len)), c_api.kimg_load_rgba(ctx, &px, px.len));
    try std.testing.expectEqual(@as(i64, @intCast(mask.len)), c_api.kimg_set_subject_mask(ctx, &mask, mask.len));
    try std.testing.expectEqual(@as(i64, 0), c_api.kimg_apply_recipe_json(ctx, "{\"bg_exposure\": -0.8, \"bg_denoise\": 0.9, \"bg_soften\": 0.5}"));

    var out: [w * h * 4]u8 = undefined;
    _ = c_api.kimg_copy_rgba(ctx, &out, out.len);

    // Subject center must remain untouched at 160
    const subj_o = (16 * w + 16) * 4;
    try std.testing.expectEqual(@as(u8, 160), out[subj_o]);
    // Background corner must be noticeably darker than original ~150
    const bg_o = (2 * w + 2) * 4;
    try std.testing.expect(out[bg_o] < 120);
    try std.testing.expectEqual(@as(i64, 0), c_api.kimg_clear_subject_mask(ctx));
}

test "deblur and detail sharpen measurably improve sharpness on blurred edges" {
    var surf = try codec.Surface.alloc(std.testing.allocator, 64, 64);
    defer surf.deinit(std.testing.allocator);

    // Create a studio resolution target blurred by a Gaussian PSF (sigma = 1.35)
    var raw_luma: [64 * 64]f32 = undefined;
    for (0..64) |y| {
        for (0..64) |x| {
            const on = ((x / 6) + (y / 6)) % 2 == 0;
            raw_luma[y * 64 + x] = if (on) 185.0 else 75.0;
        }
    }
    const sigma: f32 = 1.35;
    for (0..64) |y| {
        for (0..64) |x| {
            var sum: f32 = 0.0;
            var wsum: f32 = 0.0;
            var dy: isize = -3;
            while (dy <= 3) : (dy += 1) {
                var dx: isize = -3;
                while (dx <= 3) : (dx += 1) {
                    const ny: usize = @intCast(std.math.clamp(@as(isize, @intCast(y)) + dy, 0, 63));
                    const nx: usize = @intCast(std.math.clamp(@as(isize, @intCast(x)) + dx, 0, 63));
                    const d2: f32 = @floatFromInt(dx * dx + dy * dy);
                    const wt = @exp(-d2 / (2.0 * sigma * sigma));
                    sum += raw_luma[ny * 64 + nx] * wt;
                    wsum += wt;
                }
            }
            const v: u8 = @intFromFloat(@round(sum / wsum));
            const o = (y * 64 + x) * 4;
            surf.pixels[o] = v;
            surf.pixels[o + 1] = v;
            surf.pixels[o + 2] = v;
            surf.pixels[o + 3] = 255;
        }
    }

    // Measure RMS edge gradient energy and peak edge transition slope before/after
    var grad2_before: f64 = 0.0;
    var max_slope_before: i32 = 0;
    for (4..60) |y| {
        for (4..59) |x| {
            const a: i32 = surf.pixels[(y * 64 + x) * 4];
            const b: i32 = surf.pixels[(y * 64 + x + 1) * 4];
            const d: i32 = @intCast(@abs(b - a));
            if (d > max_slope_before) max_slope_before = d;
            grad2_before += @as(f64, @floatFromInt(d * d));
        }
    }

    color_studio.applyRecipe(&surf, .{ .deblur = 0.85, .deblur_radius = 1.5, .sharpen = 0.45, .strength = 1.0 });

    var grad2_after: f64 = 0.0;
    var max_slope_after: i32 = 0;
    for (4..60) |y| {
        for (4..59) |x| {
            const a: i32 = surf.pixels[(y * 64 + x) * 4];
            const b: i32 = surf.pixels[(y * 64 + x + 1) * 4];
            const d: i32 = @intCast(@abs(b - a));
            if (d > max_slope_after) max_slope_after = d;
            grad2_after += @as(f64, @floatFromInt(d * d));
        }
    }
    try std.testing.expect(grad2_after > grad2_before * 1.6);
    try std.testing.expect(max_slope_after > max_slope_before + 10);
}

test "highlight-safe backlit scene analysis and bokeh-resistant subject sharpness" {
    const a = std.testing.allocator;

    // 1. Bright sunlit backlit portrait: bright white/cyan border + darker shaded warm skin center
    var backlit = try codec.Surface.alloc(a, 128, 128);
    defer backlit.deinit(a);
    for (0..128) |y| {
        for (0..128) |x| {
            const o = (y * 128 + x) * 4;
            const in_center = x >= 40 and x < 88 and y >= 32 and y < 96;
            if (in_center) {
                // Shaded warm natural skin + crisp high-contrast eye/edge detail
                const eye = (x >= 52 and x < 76 and y >= 48 and y < 68 and (((x / 2) + (y / 2)) % 2 == 0));
                backlit.pixels[o] = if (eye) 30 else 132;
                backlit.pixels[o + 1] = if (eye) 24 else 90;
                backlit.pixels[o + 2] = if (eye) 20 else 70;
            } else {
                // Sunlit white railing + bright ocean background (near clipping!)
                backlit.pixels[o] = if (y < 36) 252 else 185;
                backlit.pixels[o + 1] = if (y < 36) 252 else 235;
                backlit.pixels[o + 2] = if (y < 36) 252 else 250;
            }
            backlit.pixels[o + 3] = 255;
        }
    }
    const st = analysis.analyzeScene(&backlit, 125);
    // Global EV MUST stay capped near 0 (never blow out bright background!)
    try std.testing.expect(st.p98_luma > 0.90);
    try std.testing.expect(st.suggested_ev <= 0.05);
    try std.testing.expect(st.suggested_highlights < -0.10);
    try std.testing.expect(st.suggested_bg_exposure < -0.05);
    try std.testing.expect(st.suggested_skin_brighten > 0.02);
    // Even natural skin should NOT get heavy blanket skin_tone shift
    try std.testing.expect(st.suggested_skin_tone <= 0.05);

    // Subject sharpness across 2/3 ROI stays high despite smooth bokeh background!
    const sharp = analysis.sharpnessRoi(&backlit, 20, 20, 88, 88);
    try std.testing.expect(sharp > 0.40);

    // 2. Genuinely dark indoor scene with plenty of highlight headroom -> positive EV lift
    var dark = try codec.Surface.alloc(a, 64, 64);
    defer dark.deinit(a);
    for (0..64 * 64) |idx| {
        const o = idx * 4;
        dark.pixels[o] = 52;
        dark.pixels[o + 1] = 48;
        dark.pixels[o + 2] = 44;
        dark.pixels[o + 3] = 255;
    }
    const dst = analysis.analyzeScene(&dark, 800);
    try std.testing.expect(dst.p98_luma < 0.30);
    try std.testing.expect(dst.suggested_ev > 0.20);
}
