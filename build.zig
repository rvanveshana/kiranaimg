const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const core_mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    core_mod.addIncludePath(b.path("vendor/stb"));
    core_mod.addCSourceFile(.{ .file = b.path("vendor/stb/stb_impl.c"), .flags = &.{"-O3"} });

    const shared_mod = b.createModule(.{
        .root_source_file = b.path("src/c_api.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    shared_mod.addImport("kiranaimg_core", core_mod);

    const shared_lib = b.addLibrary(.{
        .name = "kiranaimg",
        .linkage = .dynamic,
        .root_module = shared_mod,
    });
    b.installArtifact(shared_lib);

    const static_lib = b.addLibrary(.{
        .name = "kiranaimg_static",
        .linkage = .static,
        .root_module = shared_mod,
    });
    b.installArtifact(static_lib);

    b.installFile("include/kiranaimg.h", "include/kiranaimg.h");

    const c_header = b.addTranslateC(.{
        .root_source_file = b.path("include/kiranaimg.h"),
        .target = target,
        .optimize = optimize,
    });

    const test_mod = b.createModule(.{
        .root_source_file = b.path("tests/engine_test.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    test_mod.addImport("kiranaimg_core", core_mod);
    test_mod.addImport("kiranaimg_c_api", shared_mod);
    test_mod.addImport("kiranaimg_h", c_header.createModule());
    test_mod.addIncludePath(b.path("include"));

    const unit_tests = b.addTest(.{ .root_module = test_mod });
    const run_tests = b.addRunArtifact(unit_tests);
    b.step("test", "Run kiranaimg RAW/EXIF, C-ABI, quality, and linear color tests").dependOn(&run_tests.step);
}
