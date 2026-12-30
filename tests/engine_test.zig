const std = @import("std");
const core = @import("kiranaimg_core");
const raw_parser = core.raw_parser;
const codec = core.codec;
const analysis = core.analysis;
const color_studio = core.color_studio;

test "phash, dhash, sharpness and studio grading" {
    var surf = try codec.Surface.alloc(std.testing.allocator, 64, 64);
    defer surf.deinit(std.testing.allocator);

    // Draw sharp checkerboard pattern
    for (0..64) |y| {
        for (0..64) |x| {
            const idx = (y * 64 + x) * 4;
            const on = ((x / 4) + (y / 4)) % 2 == 0;
            surf.pixels[idx] = if (on) 220 else 30;
            surf.pixels[idx + 1] = if (on) 190 else 40;
            surf.pixels[idx + 2] = if (on) 150 else 50;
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

    // Identity 33^3 3D-LUT should preserve image identically
    const dim: usize = 33;
    const lut = try std.testing.allocator.alloc(f32, dim * dim * dim * 3);
    defer std.testing.allocator.free(lut);
    for (0..dim) |b| {
        for (0..dim) |g| {
            for (0..dim) |r| {
                const o = ((b * dim + g) * dim + r) * 3;
                lut[o] = @as(f32, @floatFromInt(r)) / 32.0;
                lut[o + 1] = @as(f32, @floatFromInt(g)) / 32.0;
                lut[o + 2] = @as(f32, @floatFromInt(b)) / 32.0;
            }
        }
    }
    const orig_r0 = surf.pixels[0];
    try color_studio.applyLut3D(&surf, std.mem.sliceAsBytes(lut));
    try std.testing.expectEqual(orig_r0, surf.pixels[0]);

    // Positive exposure increases brightness
    color_studio.applyRecipe(&surf, .{ .exposure = 0.5, .strength = 1.0 });
    try std.testing.expect(surf.pixels[0] >= orig_r0);
}

test "raf and cr3 raw header detection" {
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
}
