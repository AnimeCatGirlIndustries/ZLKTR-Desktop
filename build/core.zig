//! The shared library, zlktr-core, as the module `zlktr_core`, made once per build.
//!
//! Its checkout is found in this order: `-Dzlktr-core=PATH`; the environment's
//! ZLKTR_CORE; `zlktr-core` beside the main checkout, found through git's common
//! directory, so the same answer comes from the main checkout and from every worktree.
//! (xzii's `zbuild/core.zig` finds it the same way.) It is pinned by path for now and will
//! be pinned by hash later.
const std = @import("std");

var checkout: ?[]const u8 = null;
var made: ?*std.Build.Module = null;

/// The checkout's absolute path.
pub fn path(b: *std.Build) []const u8 {
    if (checkout) |known| return known;
    const found = b.option([]const u8, "zlktr-core", "The shared library's checkout (default: ZLKTR_CORE, else zlktr-core beside the main checkout)") orelse
        b.graph.environ_map.get("ZLKTR_CORE") orelse
        beside(b);
    checkout = found;
    return found;
}

fn beside(b: *std.Build) []const u8 {
    const common = b.run(&.{ "git", "-C", b.root.root_dir.path orelse ".", "rev-parse", "--path-format=absolute", "--git-common-dir" });
    const main_checkout = std.fs.path.dirname(std.mem.trimEnd(u8, common, "\n")) orelse @panic("git's common directory has no parent");
    const projects = std.fs.path.dirname(main_checkout) orelse @panic("the main checkout has no parent");
    return b.pathJoin(&.{ projects, "zlktr-core" });
}

/// The one module instance for this build.
pub fn module(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    if (made) |m| return m;
    const m = b.createModule(.{
        .root_source_file = .{ .cwd_relative = b.pathJoin(&.{ path(b), "src", "root.zig" }) },
        .target = target,
        .optimize = optimize,
    });
    made = m;
    return m;
}
