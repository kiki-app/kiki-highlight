const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Lib
    _ = b.addModule("kh", .{ .root_source_file = b.path("src/highlight.zig"), .target = target, .optimize = optimize });

    // Cli
    const exe_mod = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize });
    const exe = b.addExecutable(.{ .name = "kh", .root_module = exe_mod });
    b.installArtifact(exe);
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run kh");
    run_step.dependOn(&run_cmd.step);

    // C library (links libc so kh_scan is exported on all platforms)
    const c_lib_mod = b.createModule(.{
        .root_source_file = b.path("src/highlight.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const static_lib = b.addLibrary(.{ .name = "kh", .root_module = c_lib_mod, .linkage = .static });
    const shared_lib = b.addLibrary(.{ .name = "kh", .root_module = c_lib_mod, .linkage = .dynamic });
    b.installArtifact(static_lib);
    b.installArtifact(shared_lib);
    b.installFile("include/kh.h", "include/kh.h");

    // Tests (pure Zig + C API)
    const test_mod = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize });
    const tests = b.addTest(.{ .root_module = test_mod });
    const c_tests = b.addTest(.{ .root_module = c_lib_mod });
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    test_step.dependOn(&b.addRunArtifact(c_tests).step);

    // Benchmark
    const bench_mod = b.createModule(.{ .root_source_file = b.path("src/bench.zig"), .target = target, .optimize = .fast });
    const bench_exe = b.addExecutable(.{ .name = "bench", .root_module = bench_mod });
    const bench_run = b.addRunArtifact(bench_exe);
    bench_run.setCwd(b.path("."));
    bench_run.addPassthruArgs();
    const bench_step = b.step("bench", "Run benchmark");
    bench_step.dependOn(&bench_run.step);
}
