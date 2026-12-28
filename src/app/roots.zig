//! What is decided of the folders a person adds (docs/spec/library.md, Roots): the name one
//! is served under, and whether one lies in another. Text alone, nothing asked of the disk.
const std = @import("std");
const core = @import("zlktr_core");
const State = @import("State.zig");
const value = @import("value.zig");

/// The folder's own name, without what hides one or a line of the settings drops at its start,
/// where that can be one under `audio/`; else `Folder`. A number follows it where `taken` has
/// one alike: a list on a deck shows no two that a person would read as one.
pub fn nameFor(path: []const u8, taken: []const State.RootName) State.RootName {
    const own = std.mem.trimStart(u8, std.fs.path.basenamePosix(path), ". \t");
    const base = if (isName(own)) own else "Folder";
    var name = State.RootName.of(base).?;
    var number: usize = 2;
    while (isTaken(name.slice(), taken)) : (number += 1) {
        var buffer: [24]u8 = undefined;
        const after = std.fmt.bufPrint(&buffer, " {d}", .{number}) catch unreachable;
        var room: [State.RootName.max]u8 = undefined;
        // cut at a character's end, so what is made is a name still
        var keep = @min(base.len, room.len - after.len);
        while (keep != 0 and keep < base.len and base[keep] & 0xC0 == 0x80) keep -= 1;
        @memcpy(room[0..keep], base[0..keep]);
        @memcpy(room[keep..][0..after.len], after);
        name = State.RootName.of(room[0 .. keep + after.len]).?;
    }
    return name;
}

pub fn isTaken(name: []const u8, taken: []const State.RootName) bool {
    for (taken) |*other| if (isAlike(other.slice(), name)) return true;
    return false;
}

/// Whether a person would read two names as one: by Core's sort key, which folds case,
/// accents, the ways Unicode has of writing one letter, and most punctuation. A key as long as
/// one may be says nothing of what was past it: the names are then alike by their bytes alone,
/// the case of a to z aside.
fn isAlike(a: []const u8, b: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(a, b)) return true;
    const sortkey = core.sortkey;
    var rooms: [2][sortkey.max_bytes]u8 = undefined;
    const one = sortkey.key(a, &sortkey.Articles.none, &rooms[0]) catch return false;
    const other = sortkey.key(b, &sortkey.Articles.none, &rooms[1]) catch return false;
    // cut before a character that did not fit, so within four bytes of the most
    return one.len <= sortkey.max_bytes - 4 and std.mem.eql(u8, one, other);
}

/// Whether a folder may be served under a name, and the settings give the name back the same.
pub fn isName(name: []const u8) bool {
    return core.files.op.isName(name) and !core.listing.hidden(name) and std.unicode.utf8ValidateSlice(name) and value.carried(name);
}

/// Whether one folder is the other or lies in it, by their paths as the system gives them.
pub fn nested(a: []const u8, b: []const u8) bool {
    const outer, const inner = if (a.len <= b.len) .{ a, b } else .{ b, a };
    if (!std.mem.startsWith(u8, inner, outer)) return false;
    return inner.len == outer.len or std.mem.endsWith(u8, outer, "/") or inner[outer.len] == '/';
}

test "a root is called by its folder, or as near as a deck's list can show, and no two alike" {
    const t = std.testing;
    const most = State.RootName.max;
    const long: [most]u8 = @splat('a');
    const wide: [70]u8 = @splat('w');
    // an odd most: the last character that fits whole ends one byte short of it
    comptime std.debug.assert(most % 2 == 1);
    const pairs: [most / 2][2]u8 = @splat("é".*);
    const accents: [most - 1]u8 = @bitCast(pairs);
    for ([_]struct { path: []const u8, taken: []const []const u8 = &.{}, name: []const u8 }{
        .{ .path = "/Volumes/Crate/My Music", .name = "My Music" },
        .{ .path = "/a/Music", .taken = &.{ "music", "Other" }, .name = "Music 2" },
        .{ .path = "/a/Music", .taken = &.{ "Music", "Music 2" }, .name = "Music 3" },
        .{ .path = "/", .name = "Folder" },
        .{ .path = "/a/.hidden", .name = "hidden" },
        .{ .path = "/a/...", .name = "Folder" },
        .{ .path = "/a/ .. Sets", .name = "Sets" },
        .{ .path = "/a/b\xff", .name = "Folder" },
        .{ .path = "/a/b\nc", .name = "Folder" },
        .{ .path = "/b/\xff", .taken = &.{"Folder"}, .name = "Folder 2" },
        // one letter in the two ways Unicode writes it, both of which macOS gives
        .{ .path = "/a/Caf\u{e9}", .taken = &.{"Cafe\u{301}"}, .name = "Caf\u{e9} 2" },
        .{ .path = "/a/\u{c9}T\u{c9}", .taken = &.{"e\u{301}te\u{301}"}, .name = "\u{c9}T\u{c9} 2" },
        .{ .path = "/a/The Crate", .taken = &.{"Crate"}, .name = "The Crate" },
        // alike as far as a key goes, and not past it
        .{ .path = "/a/" ++ &wide ++ "b", .taken = &.{&wide ++ "a"}, .name = &wide ++ "b" },
        .{ .path = "/a/" ++ &wide, .taken = &.{&wide}, .name = &wide ++ " 2" },
        // a name whose number a key has no room for
        .{ .path = "/a/" ++ wide[0..62], .taken = &.{ wide[0..62], wide[0..62] ++ " 2" }, .name = wide[0..62] ++ " 3" },
        .{ .path = "/a/" ++ &long, .taken = &.{&long}, .name = long[0 .. most - 2] ++ " 2" },
        .{ .path = "/a/" ++ &accents, .taken = &.{&accents}, .name = accents[0 .. most - 3] ++ " 2" },
    }) |case| {
        errdefer std.debug.print("path: {s}\n", .{case.path});
        var taken: [2]State.RootName = undefined;
        for (case.taken, taken[0..case.taken.len]) |name, *into| into.* = State.RootName.of(name).?;
        const name = nameFor(case.path, taken[0..case.taken.len]);
        try t.expectEqualStrings(case.name, name.slice());
        try t.expect(isName(name.slice()));
    }
}

test "one folder lies in another by whole names" {
    const t = std.testing;
    for ([_]struct { []const u8, []const u8, bool }{
        .{ "/a/b", "/a/b", true },
        .{ "/a", "/a/b", true },
        .{ "/a/b/c", "/a/b", true },
        .{ "/", "/a", true },
        .{ "/a/b", "/a/bc", false },
        .{ "/a/b", "/a/c", false },
    }) |case| {
        try t.expectEqual(case[2], nested(case[0], case[1]));
        try t.expectEqual(case[2], nested(case[1], case[0]));
    }
}
