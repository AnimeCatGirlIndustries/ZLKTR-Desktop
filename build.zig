//! Targets and steps only; one file a concern under build/ (docs/architecture.md).
//!
//! | Step              | Makes                                                         |
//! |-------------------|---------------------------------------------------------------|
//! | `zig build`       | `zlktr`, the application with the target's shell              |
//! | `zig build test`  | the tests on the host (loopback only); the program compiled   |
//!
//! The platform is chosen from the target, never the build host.
const std = @import("std");
const core = @import("build/core.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const zlktr_core = core.module(b, target, optimize);

    const app = b.addModule("app", .{
        .root_source_file = b.path("src/app/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zlktr_core", .module = zlktr_core },
        },
    });

    const platform_network = b.createModule(.{
        .imports = &.{
            .{ .name = "zlktr_core", .module = zlktr_core },
            .{ .name = "app", .module = app },
        },
        .root_source_file = b.path(switch (target.result.os.tag) {
            .macos, .linux => "platforms/posix/Network.zig",
            else => "platforms/unsupported/Network.zig",
        }),
        .target = target,
        .optimize = optimize,
        .link_libc = switch (target.result.os.tag) {
            .macos, .linux => true,
            else => null,
        },
    });
    if (target.result.os.tag == .macos or target.result.os.tag == .linux) {
        const declarations = b.addTranslateC(.{
            .root_source_file = b.path("platforms/posix/network.h"),
            .target = target,
            .optimize = optimize,
        });
        platform_network.addImport("network_c", declarations.createModule());
    }

    // The shell is chosen from the target. One exists so far, with no window.
    const shell = b.createModule(.{
        .root_source_file = b.path("platforms/headless/Shell.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "app", .module = app },
            .{ .name = "platform_network", .module = platform_network },
        },
    });

    const exe = b.addExecutable(.{
        .name = "zlktr",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "app", .module = app },
                .{ .name = "shell", .module = shell },
            },
        }),
    });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());
    b.step("run", "Run zlktr").dependOn(&run.step);

    const test_step = b.step("test", "Run the tests on this host");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = app })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = platform_network })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = shell })).step);
    // the program's entry has no test of its own; it is compiled with them
    test_step.dependOn(&exe.step);
}
