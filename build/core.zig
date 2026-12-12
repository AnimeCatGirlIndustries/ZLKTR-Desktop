//! The shared library, zlktr-core, as the module `zlktr_core`, made once per build.
//!
//! Core is taken at the commit `core.lock` names, out of core's repository, into the build's
//! cache: never from whatever a checkout of core happens to hold. So a change on core's main
//! reaches this project only in the commit that moves `core.lock`, checked like any change;
//! two builds of one commit of this project are of one core; and this program and the
//! controller's, which pins core the same way, can be shown to share a wire.
//!
//! The repository is found through a checkout of it, in this order (core's docs/design.md,
//! Builds): `-Dzlktr-core=PATH`; the environment's ZLKTR_CORE; inside the umbrella
//! repository, which holds every component as a submodule, the umbrella's `zlktr-core`;
//! standalone, `zlktr-core` beside the main checkout. The last two are found through git,
//! so the same answer comes from a checkout and from every worktree of it. Any checkout or
//! worktree of core serves, since they share their commits.
const std = @import("std");

var checkout: ?[]const u8 = null;
var made: ?*std.Build.Module = null;

/// A checkout of core's repository: its absolute path.
pub fn path(b: *std.Build) []const u8 {
    if (checkout) |known| return known;
    const found = b.option([]const u8, "zlktr-core", "A checkout of zlktr-core's repository (default: ZLKTR_CORE, else zlktr-core beside the main checkout)") orelse
        b.graph.environ_map.get("ZLKTR_CORE") orelse
        beside(b);
    checkout = found;
    return found;
}

fn beside(b: *std.Build) []const u8 {
    const root = b.root.root_dir.path orelse ".";
    // A submodule of the umbrella: git names the umbrella's working tree.
    const umbrella = std.mem.trimEnd(u8, b.run(&.{ "git", "-C", root, "rev-parse", "--show-superproject-working-tree" }), "\n");
    if (umbrella.len != 0) return b.pathJoin(&.{ umbrella, "zlktr-core" });
    const common = std.mem.trimEnd(u8, b.run(&.{ "git", "-C", root, "rev-parse", "--path-format=absolute", "--git-common-dir" }), "\n");
    // A worktree of such a submodule: its common directory is the umbrella's
    // `.git/modules/<name>`, and git names no superproject from it.
    if (std.mem.indexOf(u8, common, "/.git/modules/")) |at| return b.pathJoin(&.{ common[0..at], "zlktr-core" });
    // Standalone: the common directory is the main checkout's `.git`, and core lies
    // beside that checkout.
    const main_checkout = std.fs.path.dirname(common) orelse @panic("git's common directory has no parent");
    const projects = std.fs.path.dirname(main_checkout) orelse @panic("the main checkout has no parent");
    return b.pathJoin(&.{ projects, "zlktr-core" });
}

/// What takes core's sources: the locked commit's `src` out of the repository into a
/// directory of the cache. It runs again only when `core.lock` changes.
const take_script =
    \\repo=$0; lock=$1; out=$2
    \\commit=$(cat "$lock")
    \\git -C "$repo" cat-file -e "$commit^{commit}" 2>/dev/null || {
    \\    echo "core.lock names $commit, which the repository at $repo does not hold" >&2
    \\    exit 1
    \\}
    \\git -C "$repo" archive "$commit" src | tar -x -C "$out"
;

/// The one module instance for this build.
pub fn module(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    if (made) |m| return m;
    const take = b.addSystemCommand(&.{ "sh", "-euc", take_script, path(b) });
    take.addFileArg(b.path("core.lock"));
    const sources = take.addOutputDirectoryArg("zlktr-core");
    const m = b.createModule(.{
        .root_source_file = sources.path(b, "src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    made = m;
    return m;
}
