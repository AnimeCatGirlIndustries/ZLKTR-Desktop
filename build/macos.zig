//! The macOS shell and the application's bundle (docs/spec/macos.md, The build). AppKit in
//! Objective-C, compiled by Zig's C compiler as sources of the shell's module; `zig build`
//! makes `zig-out/ZLKTR.app`. No Xcode project.
const std = @import("std");

const dir = "platforms/macos/";
const bundle = "ZLKTR.app/Contents/";

/// The shell's module: `Shell.zig`, the Objective-C beside it, and the frameworks.
pub fn shell(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    app: *std.Build.Module,
    platform_network: *std.Build.Module,
) *std.Build.Module {
    // The bridge's header, translated: Shell.zig is compiled against what the header says.
    const header = b.addTranslateC(.{
        .root_source_file = b.path(dir ++ "zlktr.h"),
        .target = target,
        .optimize = optimize,
    });
    const module = b.createModule(.{
        .root_source_file = b.path(dir ++ "Shell.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "app", .module = app },
            .{ .name = "platform_network", .module = platform_network },
            .{ .name = "zlktr_h", .module = header.createModule() },
        },
    });
    module.addCSourceFiles(.{
        .files = &.{dir ++ "main.m"},
        .flags = &.{ "-fobjc-arc", "-Wall", "-Wextra", "-Werror" },
    });
    module.addIncludePath(b.path(dir));
    // Off the host's own architecture Zig is not given the SDK and must be told.
    if (b.option([]const u8, "macos-sdk", "The macOS SDK's root, for a macOS target that is not this host's")) |sdk| {
        module.addSystemFrameworkPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "System/Library/Frameworks" }) });
        module.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
        module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/lib" }) });
    }
    module.linkFramework("AppKit", .{});
    return module;
}

/// The bundle, installed under the prefix: the program and its Info.plist. The oldest
/// system the plist names is the one the program was built for.
pub fn install(b: *std.Build, exe: *std.Build.Step.Compile, target: std.Build.ResolvedTarget) void {
    const oldest = target.result.os.version_range.semver.min;
    const files = b.addWriteFiles();
    const plist = files.add("Info.plist", b.fmt(info_plist, .{ oldest.major, oldest.minor }));
    const program = b.addInstallFileWithDir(exe.getEmittedBin(), .prefix, bundle ++ "MacOS/zlktr");
    const info = b.addInstallFileWithDir(plist, .prefix, bundle ++ "Info.plist");
    b.getInstallStep().dependOn(&program.step);
    b.getInstallStep().dependOn(&info.step);
}

/// The two local-network keys are what the system's permission prompt needs
/// (docs/spec/macos.md, Info.plist).
const info_plist =
    \\<?xml version="1.0" encoding="UTF-8"?>
    \\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    \\<plist version="1.0">
    \\<dict>
    \\    <key>CFBundleDevelopmentRegion</key>
    \\    <string>en</string>
    \\    <key>CFBundleExecutable</key>
    \\    <string>zlktr</string>
    \\    <key>CFBundleIdentifier</key>
    \\    <string>com.zlktr.desktop</string>
    \\    <key>CFBundleInfoDictionaryVersion</key>
    \\    <string>6.0</string>
    \\    <key>CFBundleName</key>
    \\    <string>ZLKTR</string>
    \\    <key>CFBundlePackageType</key>
    \\    <string>APPL</string>
    \\    <key>CFBundleShortVersionString</key>
    \\    <string>0.0.0</string>
    \\    <key>CFBundleVersion</key>
    \\    <string>0</string>
    \\    <key>LSMinimumSystemVersion</key>
    \\    <string>{d}.{d}</string>
    \\    <key>NSHighResolutionCapable</key>
    \\    <true/>
    \\    <key>NSPrincipalClass</key>
    \\    <string>NSApplication</string>
    \\    <key>NSLocalNetworkUsageDescription</key>
    \\    <string>ZLKTR finds controllers on your local network and serves your music to them.</string>
    \\    <key>NSBonjourServices</key>
    \\    <array>
    \\    <string>_zlktr._tcp</string>
    \\    </array>
    \\</dict>
    \\</plist>
    \\
;

/// The program started with `--smoke`: its window built and filled, never shown.
pub fn smoke(b: *std.Build, exe: *std.Build.Step.Compile) *std.Build.Step {
    const run = b.addRunArtifact(exe);
    run.addArg("--smoke");
    run.expectExitCode(0);
    return &run.step;
}
