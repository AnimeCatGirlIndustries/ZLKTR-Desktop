//! Targets and steps only; one file a concern under build/ (docs/spec/platform.md).
//!
//! | Step              | Makes                                                         |
//! |-------------------|---------------------------------------------------------------|
//! | `zig build`       | `zlktr`, the command-line program, for the target             |
//! | `zig build test`  | the app's tests on the host (loopback only)                   |
//!
//! The platform is chosen from the target, never the build host. There is no native
//! application yet; `-Dnative-app` is reserved for it.
const std = @import("std");
const core = @import("build/core.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    _ = b.option(bool, "native-app", "Build the platform's application (none exists yet)") orelse false;

    const zlktr_core = core.module(b, target, optimize);

    // The loopback test needs zlktr-core's server machine (core plan step 16). Missing, it
    // fails rather than skips, so a green run cannot hide that nothing was proven; a build
    // against a core without it says so out loud with -Dwithout-server-machine.
    const options = b.addOptions();
    options.addOption(bool, "without_server_machine", b.option(bool, "without-server-machine", "Accept a zlktr-core with no server machine: the loopback test is then skipped, not failed") orelse false);

    const app = b.addModule("app", .{
        .root_source_file = b.path("src/app/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zlktr_core", .module = zlktr_core },
            .{ .name = "build_options", .module = options.createModule() },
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

    const cli = b.addExecutable(.{
        .name = "zlktr",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/cli/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "app", .module = app },
                .{ .name = "zlktr_core", .module = zlktr_core },
                .{ .name = "platform_network", .module = platform_network },
            },
        }),
    });
    b.installArtifact(cli);

    const run = b.addRunArtifact(cli);
    run.step.dependOn(b.getInstallStep());
    run.addPassthruArgs();
    b.step("run", "Run zlktr").dependOn(&run.step);

    const test_step = b.step("test", "Run the app's tests on this host");
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = app })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = cli.root_module })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = platform_network })).step);
}
