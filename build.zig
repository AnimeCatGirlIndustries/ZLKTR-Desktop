//! Targets and steps only; one file a concern under build/ (docs/architecture.md).
//!
//! | Step              | Makes                                                         |
//! |-------------------|---------------------------------------------------------------|
//! | `zig build`       | the application with the target's shell: on macOS,            |
//! |                   | `zig-out/ZLKTR.app`; elsewhere, or with `-Dshell=headless`,   |
//! |                   | `zig-out/bin/zlktr`                                           |
//! | `zig build test`  | the tests on the host (loopback only); the program built and, |
//! |                   | where it has a window, started with `--smoke`                 |
//!
//! The platform is chosen from the target, never the build host.
const std = @import("std");
const macos = @import("build/macos.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Core's own build.zig makes its modules: one recipe for every consumer.
    const zlktr_core = b.dependency("zlktr_core", .{ .target = target, .optimize = optimize }).module("zlktr_core");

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

    // The shell is chosen from the target, never the build host: the one with windows where
    // the target has one, the headless one elsewhere or when asked for.
    const Choice = enum { native, headless };
    const choice = b.option(Choice, "shell", "The shell: the target's own (default), or the one with no window") orelse .native;
    const headless = b.createModule(.{
        .root_source_file = b.path("platforms/headless/Shell.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "app", .module = app },
            .{ .name = "platform_network", .module = platform_network },
        },
    });
    const windowed = choice == .native and target.result.os.tag == .macos;
    const shell = if (windowed) macos.shell(b, target, optimize, app, platform_network) else headless;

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
    if (windowed) macos.install(b, exe, target) else b.installArtifact(exe);

    const test_step = b.step("test", "Run the tests on this host");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = app })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = platform_network })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = headless })).step);
    // the program's entry has no test of its own; it is compiled with them, and where it
    // has a window, started far enough to build it
    test_step.dependOn(if (windowed) macos.smoke(b, exe) else &exe.step);
}
