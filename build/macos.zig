//! The macOS program (docs/spec/macos.md, The build): Zig makes the application as a static
//! library, and the Xcode project under `platforms/macos` makes the program from it. Xcode
//! asks for the library itself (`platforms/macos/build-library.sh`), so the project opened
//! in Xcode and `zig build` here make the same thing the same way.
const std = @import("std");

const dir = "platforms/macos/";
const project = dir ++ "ZLKTR.xcodeproj";
const scheme = "ZLKTR";

/// `libzlktr.a`: the application, Core and the bridge in one archive, with what Zig's own
/// code needs of its runtime, so that Xcode's linker needs nothing else of Zig's.
pub fn library(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    app: *std.Build.Module,
    platform_network: *std.Build.Module,
) *std.Build.Step.Compile {
    // The header, translated: Bridge.zig is compiled against what the header says.
    const header = b.addTranslateC(.{
        .root_source_file = b.path(dir ++ "zlktr.h"),
        .target = target,
        .optimize = optimize,
    });
    const made = b.addLibrary(.{
        .name = "zlktr",
        .linkage = .static,
        .root_module = b.createModule(.{
            .root_source_file = b.path(dir ++ "Bridge.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "app", .module = app },
                .{ .name = "platform_network", .module = platform_network },
                .{ .name = "zlktr_h", .module = header.createModule() },
            },
        }),
    });
    made.bundle_compiler_rt = true;
    return made;
}

/// What `xcodebuild` is given for one action. Everything Xcode writes goes under the
/// build's own cache directory, in `xcode/`: a checkout's builds are its own.
pub const Xcode = struct {
    b: *std.Build,
    /// Debug for a debug build; Release, for both architectures, for any other.
    configuration: []const u8,

    const derived = "xcode";

    pub fn init(b: *std.Build, optimize: std.lang.Optimize) Xcode {
        return .{ .b = b, .configuration = if (optimize == .debug) "Debug" else "Release" };
    }

    fn cached(sub_path: []const u8) std.Build.LazyPath {
        return .{ .relative = .{ .base = .local_cache, .sub_path = sub_path } };
    }

    /// A computer's own settings for Xcode, kept once outside every checkout
    /// (docs/spec/macos.md, Signing): linked into this checkout when it has none.
    const link_local =
        \\set -eu
        \\[ -f "$HOME/.config/zlktr/desktop.xcconfig" ] || exit 0
        \\[ -e "$1/Config/Local.xcconfig" ] || [ -L "$1/Config/Local.xcconfig" ] || ln -s "$HOME/.config/zlktr/desktop.xcconfig" "$1/Config/Local.xcconfig"
    ;

    fn run(x: Xcode, action: []const u8) *std.Build.Step.Run {
        const b = x.b;
        const local = b.addSystemCommand(&.{ "/bin/sh", "-c", link_local, "link" });
        local.addDirectoryArg(b.path(dir));
        local.has_side_effects = true;
        const command = b.addSystemCommand(&.{ "xcodebuild", action, "-quiet", "-scheme", "ZLKTR", "-configuration", x.configuration });
        // this computer, by its own architecture: Xcode offers Rosetta's as well
        command.addArgs(&.{ "-destination", b.fmt("platform=macOS,arch={s}", .{switch (b.graph.host.result.cpu.arch) {
            .aarch64 => "arm64",
            else => |arch| @tagName(arch),
        }}) });
        command.addArg("-project");
        command.addDirectoryArg(b.path(dir ++ "ZLKTR.xcodeproj"));
        command.addArg("-derivedDataPath");
        command.addDirectoryArg(cached(derived));
        // the Zig that Xcode's own build phase runs is this one
        command.addPrefixedFileArg("ZIG=", .zig_exe);
        command.has_side_effects = true;
        command.step.dependOn(&local.step);
        return command;
    }

    /// The program built, and put under the install prefix as `ZLKTR.app` with its
    /// signature as Xcode made it.
    pub fn install(x: Xcode) *std.Build.Step {
        const b = x.b;
        const build = x.run("build");
        const put = b.addSystemCommand(&.{ "/bin/sh", "-c", "rm -rf \"$2\" && mkdir -p \"$(dirname \"$2\")\" && /usr/bin/ditto \"$1\" \"$2\"", "put" });
        put.addDirectoryArg(cached(b.pathJoin(&.{ derived, "Build/Products", x.configuration, "ZLKTR.app" })));
        put.addDirectoryArg(.{ .relative = .{ .base = .install_prefix, .sub_path = "ZLKTR.app" } });
        put.has_side_effects = true;
        put.step.dependOn(&build.step);
        return &put.step;
    }

    /// The Xcode project's tests, after `built` so that two builds never write the same
    /// directory at once.
    pub fn @"test"(x: Xcode, built: *std.Build.Step) *std.Build.Step {
        const tests = x.run("test");
        tests.step.dependOn(built);
        return &tests.step;
    }
};
