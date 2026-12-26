//! Targets and steps only; one file a concern under build/ (docs/architecture.md).
//!
//! | Step              | Makes                                                         |
//! |-------------------|---------------------------------------------------------------|
//! | `zig build`       | the program for the target: on macOS, `zig-out/ZLKTR.app`,    |
//! |                   | by Xcode; elsewhere, or with `-Dshell=headless`,              |
//! |                   | `zig-out/bin/zlktr`                                           |
//! | `zig build test`  | the tests on the host (loopback only); on macOS the Xcode     |
//! |                   | project's tests as well                                       |
//! | `zig build lib`   | macOS: `zig-out/lib/libzlktr.a`, which Xcode's build asks for |
//!
//! The platform is chosen from the target's system, never the build host. The macOS
//! program is Xcode's to make: for this computer in a debug build, for both architectures
//! in any other (docs/spec/macos.md).
const std = @import("std");
const macos = @import("build/macos.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Core's own build.zig makes its modules: one recipe for every consumer.
    const core = b.dependency("zlktr_core", .{ .target = target, .optimize = optimize });
    const zlktr_core = core.module("zlktr_core");

    const app = b.addModule("app", .{
        .root_source_file = b.path("src/app/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zlktr_core", .module = zlktr_core },
            // the MP3 decoder, which links C: a module of core's own, for the files
            // converted as they are served
            .{ .name = "zlktr_mp3", .module = core.module("zlktr_mp3") },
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

    // The headless program, for every target: Zig makes it whole.
    const headless = b.createModule(.{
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
                .{ .name = "shell", .module = headless },
            },
        }),
    });

    const test_step = b.step("test", "Run the tests on this host");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = app })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = platform_network })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = headless })).step);
    // the headless program's entry has no test of its own; it is compiled with them
    test_step.dependOn(&exe.step);

    // What is installed is chosen from the target, never the build host: the program with
    // windows where the target has one, the headless one elsewhere or when asked for.
    const Choice = enum { native, headless };
    const choice = b.option(Choice, "shell", "The shell: the target's own (default), or the one with no window") orelse .native;
    // A build's width is the host's to bound, and Zig's own -j does not reach Xcode. Taken
    // by every build, so a host may give it to all alike: it bounds what the Xcode project
    // does and is nothing to a build with no Xcode in it.
    const jobs = b.option(u32, "jobs", "The most tasks Xcode does at once, and the most the Zig it runs for the library does (default: theirs). Give -j as well to bound this build's own steps");
    if (jobs == 0) std.process.fatal("-Djobs is the most tasks done at once: at least 1", .{});
    if (target.result.os.tag != .macos) {
        b.installArtifact(exe);
        return;
    }

    // macOS: the application as a library, and the Xcode project that makes the program
    // from it.
    const library = macos.library(b, target, optimize, app, platform_network);
    b.step("lib", "The application as a static library, as Xcode asks for it: lib/libzlktr.a").dependOn(&b.addInstallArtifact(library, .{}).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = library.root_module })).step);
    if (choice == .headless) {
        b.installArtifact(exe);
        return;
    }
    const xcode: macos.Xcode = .init(b, optimize, core, jobs);
    const program = xcode.install();
    b.getInstallStep().dependOn(program);
    test_step.dependOn(xcode.@"test"(program));
}
