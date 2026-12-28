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
    /// The Core checkout this build was given with `--fork`, which the library Xcode asks
    /// for is then built against as well; null for the commit `build.zig.zon` names. The
    /// build runner says where it is when the command is run.
    fork: ?std.Build.LazyPath,
    /// The most tasks Xcode does at once, and the Zig its build phase runs: null for their
    /// own choice.
    jobs: ?u32,
    /// Done before any `xcodebuild`.
    local: *std.Build.Step,

    const derived = "xcode";

    /// A computer's own settings for Xcode, kept once outside every checkout
    /// (docs/spec/macos.md, Signing): linked into this checkout when it has none.
    const link_local =
        \\set -eu
        \\[ -f "$HOME/.config/zlktr/desktop.xcconfig" ] || exit 0
        \\[ -e "$1/Config/Local.xcconfig" ] || [ -L "$1/Config/Local.xcconfig" ] || ln -s "$HOME/.config/zlktr/desktop.xcconfig" "$1/Config/Local.xcconfig"
    ;

    /// Xcode's tests, with what they said kept in a file: the failures and the count are
    /// shown, and a run that executed no test is a failure.
    const run_tests =
        \\log=$1/test.log
        \\shift
        \\mkdir -p "$(dirname "$log")"
        \\"$@" >"$log" 2>&1
        \\status=$?
        \\if [ $status != 0 ]; then
        \\    grep -E "error:|Test Case .* failed|^\s*Executed [0-9]+ tests" "$log" | grep -v "DVT\|CoreDevice\|CoreSimulator\|com.apple.linkd.autoShortcut" | sort -u
        \\    echo "xcodebuild test failed: see $log" >&2
        \\    exit $status
        \\fi
        \\grep -E "Executed [1-9][0-9]* tests?, with 0 failures" "$log" | tail -1 | sed "s/^[[:space:]]*/Xcode: /" | grep . || { echo "xcodebuild ran no test: see $log" >&2; exit 1; }
    ;

    /// Runs the command after its first argument, a Core checkout or nothing, with that
    /// checkout named whole as ZIG_FORK: Xcode's build phase runs somewhere else. Zig
    /// 0.17.1 keeps a fork's place as it was spelt from the directory of an earlier build,
    /// and gives that again to a build started in another: the checkout is then not
    /// there, and that is said and is a failure, never a build against another Core.
    const with_fork =
        \\set -eu
        \\fork=$1
        \\shift
        \\if [ -n "$fork" ]; then
        \\    whole=$(cd "$fork" 2>/dev/null && pwd) || {
        \\        echo "error: the Core checkout given with --fork was not found at $fork from $PWD: give --fork from the component's root" >&2
        \\        exit 1
        \\    }
        \\    set -- "$@" "ZIG_FORK=$whole"
        \\fi
        \\exec "$@"
    ;

    pub fn init(b: *std.Build, optimize: std.lang.Optimize, core: *std.Build.Dependency, jobs: ?u32) Xcode {
        const local = b.addSystemCommand(&.{ "/bin/sh", "-c", link_local, "link" });
        local.addDirectoryArg(b.path(dir));
        local.has_side_effects = true;
        // A fetched package's directory is named by its hash, wherever packages are kept;
        // any other root is a checkout named by --fork.
        const root = core.builder.root.root_dir.path orelse ".";
        const fetched = std.mem.eql(u8, std.fs.path.basename(root), core.builder.pkg_hash);
        return .{
            .b = b,
            .configuration = if (optimize == .debug) "Debug" else "Release",
            .fork = if (fetched) null else core.path(""),
            .jobs = jobs,
            .local = &local.step,
        };
    }

    fn cached(sub_path: []const u8) std.Build.LazyPath {
        return .{ .relative = .{ .base = .local_cache, .sub_path = sub_path } };
    }

    /// `command`, given `xcodebuild` and its arguments for `action` in `configuration`.
    fn xcodebuild(x: Xcode, command: *std.Build.Step.Run, action: []const u8, configuration: []const u8) void {
        const b = x.b;
        command.addArgs(&.{ "/bin/sh", "-c", with_fork, "fork" });
        if (x.fork) |fork| command.addDirectoryArg(fork) else command.addArg("");
        command.addArgs(&.{ "xcodebuild", action, "-scheme", "ZLKTR", "-configuration", configuration });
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
        if (x.jobs) |jobs| command.addArgs(&.{ "-jobs", b.fmt("{d}", .{jobs}), b.fmt("ZIG_JOBS={d}", .{jobs}) });
        command.has_side_effects = true;
        command.step.dependOn(x.local);
    }

    /// The program built, and put under the install prefix as `ZLKTR.app` with its
    /// signature as Xcode made it.
    pub fn install(x: Xcode) *std.Build.Step {
        const b = x.b;
        const build = b.addSystemCommand(&.{"/usr/bin/env"});
        x.xcodebuild(build, "build", x.configuration);
        build.addArg("-quiet");
        const put = b.addSystemCommand(&.{ "/bin/sh", "-c", "rm -rf \"$2\" && mkdir -p \"$(dirname \"$2\")\" && /usr/bin/ditto \"$1\" \"$2\"", "put" });
        put.addDirectoryArg(cached(b.pathJoin(&.{ derived, "Build/Products", x.configuration, "ZLKTR.app" })));
        put.addDirectoryArg(.{ .relative = .{ .base = .install_prefix, .sub_path = "ZLKTR.app" } });
        put.has_side_effects = true;
        put.step.dependOn(&build.step);
        return &put.step;
    }

    /// The Xcode project's tests, which are of the Debug build whatever is installed,
    /// after `built` so that two builds never write the same directory at once.
    pub fn @"test"(x: Xcode, built: *std.Build.Step) *std.Build.Step {
        const b = x.b;
        const tests = b.addSystemCommand(&.{ "/bin/sh", "-c", run_tests, "test" });
        tests.addDirectoryArg(cached(derived));
        x.xcodebuild(tests, "test", "Debug");
        // The program and its tests, without the linker's map to the object files. At a
        // failure XCTest, inside the program, looks up the call stack's names and opens the
        // files such a map names. On an external drive macOS asks a person first, and the
        // run waits on that answer with nothing said. An assertion's file and line come
        // from the test; an error thrown out of one is said with no place.
        tests.addArg("OTHER_LDFLAGS=$(inherited) -Wl,-S");
        tests.step.dependOn(built);
        return &tests.step;
    }
};
