//! The roots' files as their last scans found them, in memory, in the order a person chose
//! (docs/spec/library.md, Before the database). A scan's task writes here (`Scan.zig`) and the
//! owner reads a window of it to publish; the lock is held for work on memory alone.
//!
//! Each scan has a number, given by `begin`. What one says of a root is taken while its number
//! is the root's last, so a scan of a root removed, or one begun again, changes nothing.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const State = @import("State.zig");

const Files = @This();
const Uid = core.ids.Uid;
const Refusal = core.Refusal;
const Column = State.Files.Column;

/// The most files held: past it a scan passes files over and says how many.
pub const files_most = 200_000;

io: Io,
gpa: std.mem.Allocator,
mutex: Io.Mutex = .init,
/// Every file, first to last by `column`; those that have a value are shown from the last when
/// `down`.
order: std.ArrayList(*Row) = .empty,
by_path: std.StringHashMapUnmanaged(*Row) = .empty,
/// Files held at the most; a test's own is smaller.
most: usize = files_most,
column: Column = .title,
down: bool = false,
roots: [State.roots_most]?Found = @splat(null),
/// One more at each change of anything here.
changes: u32 = 0,
begun: u32 = 0,

const Found = struct { uid: Uid, name: State.RootName, scan: u32, files: u32 = 0 };

/// What tells one state of a file from another, taken before it is read: its size, and its time
/// to the millisecond as a row of the library holds it.
pub const Version = struct {
    bytes: u64,
    modified_ms: i64,

    pub fn of(st: Io.File.Stat) Version {
        return .{ .bytes = st.size, .modified_ms = @intCast(@divFloor(st.mtime.nanoseconds, std.time.ns_per_ms)) };
    }
};

/// Folders of a root, by their paths below it; the root's own is empty.
pub const Folders = std.StringHashMapUnmanaged(void);

/// What a file's header and tags gave.
pub const Facts = struct {
    title: []const u8 = "",
    artist: []const u8 = "",
    album: []const u8 = "",
    tempo_micro_bpm: ?u32 = null,
    rating: u8 = 0,
    length_ms: ?u64 = null,
    format: ?core.model.enums.Container = null,
    rate_hz: u32 = 0,
    bits: u8 = 0,
    /// Why no deck plays it; null for one that plays, as far as its header says.
    refusal: ?Refusal = null,
};

const Row = struct {
    root: Uid,
    /// Null for a file whose facts are not those of any version: it is read at the next scan.
    version: ?Version,
    /// The last scan that met it.
    scan: u32,
    facts: Facts,
    /// It has nothing in the column: it is after every row that has, whichever way that goes.
    none: bool = false,
    /// `makeKey`: rows are in the order of these, then of their names.
    key: [key_most]u8 = undefined,
    key_len: u8 = 0,
    /// The root's uid as text and then the path below the root: its name in `by_path`. The
    /// texts of `facts` lie after it.
    name: []const u8,
    bytes: []u8,

    fn path(self: *const Row) []const u8 {
        return self.name[Uid.text_bytes..];
    }

    fn before(_: void, a: *const Row, b: *const Row) bool {
        if (a.none != b.none) return b.none;
        return switch (std.mem.order(u8, a.key[0..a.key_len], b.key[0..b.key_len])) {
            .lt => true,
            .gt => false,
            .eq => std.mem.lessThan(u8, a.name, b.name),
        };
    }
};

const key_most = core.sortkey.max_bytes;
/// What is kept of a text: as much as is shown.
const text_most = State.Files.Shown.max;
const name_most = Uid.text_bytes + core.constants.files.path_bytes;

pub fn init(io: Io, gpa: std.mem.Allocator) Files {
    return .{ .io = io, .gpa = gpa };
}

pub fn deinit(self: *Files) void {
    for (self.order.items) |row| self.destroy(row);
    self.order.deinit(self.gpa);
    self.by_path.deinit(self.gpa);
}

/// A scan of a root begins, in place of any under way: its number, from 1. The files known of the root stay as they are.
pub fn begin(self: *Files, uid: Uid, name: State.RootName) u32 {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    self.begun += 1;
    if (self.found(uid)) |root| root.scan = self.begun else for (&self.roots) |*slot| if (slot.* == null) {
        slot.* = .{ .uid = uid, .name = name, .scan = self.begun };
        break;
    };
    return self.begun;
}

/// A root's scan is to end where it is: what it says from now on is not taken.
pub fn halt(self: *Files, uid: Uid) void {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    if (self.found(uid)) |root| root.scan = 0;
}

/// Whether a scan is the root's still.
pub fn isUnderWay(self: *Files, scan: u32, uid: Uid) bool {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    return self.current(scan, uid) != null;
}

/// A root is a root no longer: its files leave, and no scan of it says more.
pub fn forget(self: *Files, uid: Uid) void {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    for (&self.roots) |*slot| if (slot.*) |root| if (root.uid == uid) {
        slot.* = null;
    };
    self.sweep(uid, null, &.empty);
}

/// How many files are known of a root.
pub fn countOf(self: *Files, uid: Uid) u32 {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    return if (self.found(uid)) |root| root.files else 0;
}

/// What a scan is to do with a file it met: null when the scan is no longer the root's. One there
/// is no room for need not be read.
pub fn met(self: *Files, scan: u32, uid: Uid, path: []const u8, version: Version) ?enum { known, new, no_room } {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    _ = self.current(scan, uid) orelse return null;
    var buffer: [name_most]u8 = undefined;
    const row = self.by_path.get(nameOf(&buffer, uid, path)) orelse return if (self.order.items.len >= self.most) .no_room else .new;
    row.scan = scan;
    return if (row.version != null and std.meta.eql(row.version.?, version)) .known else .new;
}

/// A file as it was read, in place of what was known at its path. False when the scan is no
/// longer the root's.
pub fn put(self: *Files, scan: u32, uid: Uid, path: []const u8, version: Version, facts: Facts) error{ OutOfMemory, Full }!bool {
    return self.keep(scan, uid, path, version, facts);
}

/// A file that could not be read: what was known at its path stays, with the word for it.
pub fn unread(self: *Files, scan: u32, uid: Uid, path: []const u8) error{ OutOfMemory, Full }!bool {
    {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        _ = self.current(scan, uid) orelse return false;
        var buffer: [name_most]u8 = undefined;
        if (self.by_path.get(nameOf(&buffer, uid, path))) |row| {
            row.scan = scan;
            row.version = null;
            row.facts.refusal = .read_failed;
            self.changes += 1;
            return true;
        }
    }
    return self.keep(scan, uid, path, null, .{ .refusal = .read_failed });
}

fn keep(self: *Files, scan: u32, uid: Uid, path: []const u8, version: ?Version, facts: Facts) error{ OutOfMemory, Full }!bool {
    const row = try self.create(uid, path, version, facts);
    errdefer self.destroy(row);
    row.scan = scan;
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    const root = self.current(scan, uid) orelse {
        self.destroy(row);
        return false;
    };
    const old = self.by_path.get(row.name);
    if (old == null and self.order.items.len >= self.most) return error.Full;
    try self.order.ensureUnusedCapacity(self.gpa, 1);
    try self.by_path.ensureUnusedCapacity(self.gpa, 1);
    if (old) |known| {
        _ = self.order.orderedRemove(self.placeOf(known));
        _ = self.by_path.remove(known.name);
        self.destroy(known);
    } else root.files += 1;
    self.makeKey(row, root);
    self.order.insertAssumeCapacity(self.placeOf(row), row);
    self.by_path.putAssumeCapacityNoClobber(row.name, row);
    self.changes += 1;
    return true;
}

/// A scan met every name of its root but what lies below the folders of `unread_folders`: a file
/// it did not meet is gone. False when the scan is no longer the root's.
pub fn finish(self: *Files, scan: u32, uid: Uid, unread_folders: *const Folders) bool {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    _ = self.current(scan, uid) orelse return false;
    self.sweep(uid, scan, unread_folders);
    return true;
}

/// The order the files are in from now on.
pub fn sort(self: *Files, column: Column, down: bool) void {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    self.down = down;
    self.changes += 1;
    if (column == self.column) return;
    self.column = column;
    for (self.order.items) |row| self.makeKey(row, self.found(row.root).?);
    std.sort.pdq(*Row, self.order.items, {}, Row.before);
}

/// How many times anything here has changed.
pub fn changed(self: *Files) u32 {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    return self.changes;
}

/// How the files stand, and those from the one at `first` on, as many as `out` has room for;
/// none of them with no `first`.
pub fn window(self: *Files, first: ?u32, out: *State.Files) void {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    const all = self.order.items;
    const from = @min(first orelse 0, all.len);
    const len = if (first == null) 0 else @min(all.len - from, out.rows.len);
    out.* = .{ .count = @intCast(all.len), .first = @intCast(from), .len = @intCast(len), .column = self.column, .down = self.down };
    const valued = if (self.down) std.sort.partitionPoint(*Row, all, {}, hasValue) else 0;
    for (out.rows[0..len], from..) |*into, i| self.show(all[if (i < valued) valued - 1 - i else i], into);
}

fn hasValue(_: void, row: *Row) bool {
    return !row.none;
}

fn show(self: *Files, row: *const Row, into: *State.File) void {
    const facts = &row.facts;
    const file = std.fs.path.basenamePosix(row.path());
    into.* = .{
        .tempo_micro_bpm = facts.tempo_micro_bpm orelse 0,
        .length_ms = facts.length_ms,
        .rate_hz = facts.rate_hz,
        .bits = facts.bits,
        .rating = facts.rating,
    };
    set(&into.title, "{s}", .{if (facts.title.len != 0) facts.title else file});
    set(&into.artist, "{s}", .{facts.artist});
    set(&into.album, "{s}", .{facts.album});
    set(&into.file, "{s}", .{file});
    const root = self.found(row.root).?;
    const folder = std.fs.path.dirnamePosix(row.path()) orelse "";
    set(&into.folder, "{s}{s}{s}", .{ root.name.slice(), if (folder.len != 0) "/" else "", folder });
    if (facts.format) |format| set(&into.format, "{s}", .{@tagName(format)});
    if (facts.refusal) |refusal| set(&into.refusal, "{s}", .{@tagName(refusal)});
}

fn set(text: anytype, comptime format: []const u8, args: anytype) void {
    text.len = @intCast(State.words(&text.bytes, format, args).len);
}

// ---- with the lock held

fn found(self: *Files, uid: Uid) ?*Found {
    for (&self.roots) |*slot| if (slot.*) |*root| if (root.uid == uid) return root;
    return null;
}

fn current(self: *Files, scan: u32, uid: Uid) ?*Found {
    const root = self.found(uid) orelse return null;
    return if (root.scan == scan) root else null;
}

/// Where a row is in the order, or is to be.
fn placeOf(self: *const Files, row: *const Row) usize {
    var from: usize = 0;
    var to = self.order.items.len;
    while (from < to) {
        const middle = from + (to - from) / 2;
        if (Row.before({}, self.order.items[middle], row)) from = middle + 1 else to = middle;
    }
    return from;
}

/// A root's rows let go: all, or those that `scan` did not meet and could have.
fn sweep(self: *Files, uid: Uid, scan: ?u32, unread_folders: *const Folders) void {
    var kept: usize = 0;
    for (self.order.items) |row| {
        const gone = row.root == uid and (scan == null or (row.scan != scan.? and !isBelow(row.path(), unread_folders)));
        if (!gone) {
            self.order.items[kept] = row;
            kept += 1;
            continue;
        }
        _ = self.by_path.remove(row.name);
        self.destroy(row);
    }
    if (kept == self.order.items.len) return;
    if (self.found(uid)) |root| root.files -= @intCast(self.order.items.len - kept);
    self.order.items.len = kept;
    self.changes += 1;
}

fn isBelow(path: []const u8, folders: *const Folders) bool {
    if (folders.count() == 0) return false;
    if (folders.contains("")) return true;
    var from: usize = 0;
    while (std.mem.indexOfScalarPos(u8, path, from, '/')) |slash| : (from = slash + 1) if (folders.contains(path[0..slash])) return true;
    return false;
}

/// What a row is ordered by in the column chosen. A number is its bytes, the largest first.
fn makeKey(self: *Files, row: *Row, root: *const Found) void {
    const facts = &row.facts;
    const file = std.fs.path.basenamePosix(row.path());
    const number: ?u64 = switch (self.column) {
        .title => return textKey(row, if (facts.title.len != 0) facts.title else file),
        .artist => return textKey(row, facts.artist),
        .album => return textKey(row, facts.album),
        .file => return textKey(row, file),
        .folder => {
            var buffer: [State.RootName.max + 1 + core.constants.files.path_bytes]u8 = undefined;
            return textKey(row, std.fmt.bufPrint(&buffer, "{s}/{s}", .{ root.name.slice(), std.fs.path.dirnamePosix(row.path()) orelse "" }) catch unreachable);
        },
        .format => return textKey(row, if (facts.format) |format| @tagName(format) else ""),
        .tempo => if (facts.tempo_micro_bpm) |tempo| tempo else null,
        .rating => if (facts.rating != 0) facts.rating else null,
        .length => facts.length_ms,
        .rate => if (facts.rate_hz != 0) facts.rate_hz else null,
        .bits => if (facts.bits != 0) facts.bits else null,
    };
    row.none = number == null;
    std.mem.writeInt(u64, row.key[0..8], number orelse 0, .big);
    row.key_len = 8;
}

fn textKey(row: *Row, text: []const u8) void {
    row.none = text.len == 0;
    // a text here is a tag's as Core made it fit to store, or a name the server serves: UTF-8
    row.key_len = @intCast((core.sortkey.key(text, &core.sortkey.Articles.english, &row.key) catch unreachable).len);
}

// ---- a row's memory

fn nameOf(buffer: *[name_most]u8, uid: Uid, path: []const u8) []const u8 {
    buffer[0..Uid.text_bytes].* = uid.text();
    @memcpy(buffer[Uid.text_bytes..][0..path.len], path);
    return buffer[0 .. Uid.text_bytes + path.len];
}

fn create(self: *Files, uid: Uid, path: []const u8, version: ?Version, facts: Facts) error{OutOfMemory}!*Row {
    var cut: [3][text_most]u8 = undefined;
    var texts: [3][]const u8 = .{ facts.title, facts.artist, facts.album };
    var total = Uid.text_bytes + path.len;
    for (&texts, &cut) |*text, *room| {
        text.* = State.words(room, "{s}", .{text.*});
        total += text.len;
    }
    const row = try self.gpa.create(Row);
    errdefer self.gpa.destroy(row);
    const bytes = try self.gpa.alloc(u8, total);
    var name: [name_most]u8 = undefined;
    var at: usize = 0;
    const parts: [4][]const u8 = .{ nameOf(&name, uid, path), texts[0], texts[1], texts[2] };
    var held: [4][]const u8 = undefined;
    for (parts, &held) |part, *into| {
        @memcpy(bytes[at..][0..part.len], part);
        into.* = bytes[at..][0..part.len];
        at += part.len;
    }
    row.* = .{ .root = uid, .version = version, .scan = 0, .facts = facts, .name = held[0], .bytes = bytes };
    row.facts.title = held[1];
    row.facts.artist = held[2];
    row.facts.album = held[3];
    return row;
}

fn destroy(self: *Files, row: *Row) void {
    self.gpa.free(row.bytes);
    self.gpa.destroy(row);
}

const t = std.testing;
const version_a: Version = .{ .bytes = 1, .modified_ms = 1 };

fn expectShown(files: *Files, wanted: []const []const u8) !void {
    const shown = try t.allocator.create(State.Files);
    defer t.allocator.destroy(shown);
    files.window(0, shown);
    try t.expectEqual(wanted.len, shown.count);
    for (wanted, shown.rows[0..shown.len]) |title, *row| try t.expectEqualStrings(title, row.title.slice());
}

test "files are in the order of the column chosen, up or down, what a file does not have last, and a file with no title goes by its name" {
    var files: Files = .init(t.io, t.allocator);
    defer files.deinit();
    const root: Uid = .from(1);
    const scan = files.begin(root, State.RootName.of("Music").?);
    for ([_]struct { []const u8, Facts }{
        .{ "b/one.wav", .{ .title = "The Écho", .artist = "Zed", .tempo_micro_bpm = 128_000_000, .length_ms = 1000 } },
        .{ "a/two.wav", .{ .title = "delta", .tempo_micro_bpm = 90_000_000, .length_ms = 300_000 } },
        .{ "Coda 10.wav", .{ .artist = "abba", .length_ms = 70_000 } },
        .{ "Coda 9.wav", .{ .refusal = .unsupported_channels } },
    }) |file| try t.expect(try files.put(scan, root, file[0], version_a, file[1]));
    const by_title = [_][]const u8{ "Coda 9.wav", "Coda 10.wav", "delta", "The Écho" };
    try expectShown(&files, &by_title);
    files.sort(.title, true);
    try expectShown(&files, &.{ by_title[3], by_title[2], by_title[1], by_title[0] });
    for ([_]struct { Column, [4][]const u8 }{
        .{ .artist, .{ "Coda 10.wav", "The Écho", "Coda 9.wav", "delta" } },
        .{ .tempo, .{ "delta", "The Écho", "Coda 10.wav", "Coda 9.wav" } },
        .{ .length, .{ "The Écho", "Coda 10.wav", "delta", "Coda 9.wav" } },
        .{ .folder, .{ "Coda 10.wav", "Coda 9.wav", "delta", "The Écho" } },
        .{ .title, by_title },
    }) |case| {
        files.sort(case[0], false);
        try expectShown(&files, &case[1]);
    }
    // down, what a file has is turned and what it does not have is last still
    for ([_]struct { Column, [4][]const u8 }{
        .{ .artist, .{ "The Écho", "Coda 10.wav", "Coda 9.wav", "delta" } },
        .{ .tempo, .{ "The Écho", "delta", "Coda 10.wav", "Coda 9.wav" } },
        .{ .rating, .{ "Coda 10.wav", "Coda 9.wav", "delta", "The Écho" } },
    }) |case| {
        files.sort(case[0], true);
        try expectShown(&files, &case[1]);
    }
    files.sort(.title, false);
    // a window past the first, and one past the end
    const shown = try t.allocator.create(State.Files);
    defer t.allocator.destroy(shown);
    files.window(3, shown);
    try t.expectEqual(1, shown.len);
    try t.expectEqualStrings("Music/b", shown.rows[0].folder.slice());
    try t.expectEqualStrings("one.wav", shown.rows[0].file.slice());
    files.window(9, shown);
    try t.expectEqual(4, shown.first);
    try t.expectEqual(0, shown.len);
}

test "a file known at its version is not read again, one changed takes the place of what was known, and one that cannot be read keeps it" {
    var files: Files = .init(t.io, t.allocator);
    defer files.deinit();
    const root: Uid = .from(1);
    var scan = files.begin(root, State.RootName.of("Music").?);
    try t.expectEqual(.new, files.met(scan, root, "a.wav", version_a).?);
    try t.expect(try files.put(scan, root, "a.wav", version_a, .{ .title = "First" }));
    try t.expect(try files.unread(scan, root, "b.wav"));
    scan = files.begin(root, State.RootName.of("Music").?);
    try t.expectEqual(.known, files.met(scan, root, "a.wav", version_a).?);
    try t.expectEqual(.new, files.met(scan, root, "a.wav", .{ .bytes = 2, .modified_ms = 1 }).?);
    try t.expectEqual(.new, files.met(scan, root, "a.wav", .{ .bytes = 1, .modified_ms = 2 }).?);
    // one never read has no version to be known by
    try t.expectEqual(.new, files.met(scan, root, "b.wav", version_a).?);
    try t.expect(try files.put(scan, root, "a.wav", .{ .bytes = 2, .modified_ms = 1 }, .{ .title = "Second" }));
    try expectShown(&files, &.{ "b.wav", "Second" });
    try t.expect(try files.unread(scan, root, "a.wav"));
    try expectShown(&files, &.{ "b.wav", "Second" });
    const shown = try t.allocator.create(State.Files);
    defer t.allocator.destroy(shown);
    files.window(0, shown);
    for (shown.rows[0..2]) |*row| try t.expectEqualStrings("read_failed", row.refusal.slice());
    try t.expectEqual(2, files.countOf(root));
}

test "a whole scan lets go of what it did not meet, but not of what lies below a folder it could not read, and a scan that is not its root's last says nothing" {
    var files: Files = .init(t.io, t.allocator);
    defer files.deinit();
    const root: Uid = .from(1);
    const other: Uid = .from(2);
    const old = files.begin(root, State.RootName.of("Music").?);
    const beside = files.begin(other, State.RootName.of("Other").?);
    for ([_][]const u8{ "gone.wav", "here.wav", "shut/a.wav", "shutter.wav" }) |path| try t.expect(try files.put(old, root, path, version_a, .{}));
    try t.expect(try files.put(beside, other, "gone.wav", version_a, .{ .title = "Beside" }));

    const scan = files.begin(root, State.RootName.of("Music").?);
    try t.expectEqual(null, files.met(old, root, "here.wav", version_a));
    try t.expect(!try files.put(old, root, "late.wav", version_a, .{}));
    try t.expect(!try files.unread(old, root, "here.wav"));
    try t.expect(!files.finish(old, root, &.empty));
    try t.expectEqual(5, files.order.items.len);

    try t.expectEqual(.known, files.met(scan, root, "here.wav", version_a).?);
    var shut: Folders = .empty;
    defer shut.deinit(t.allocator);
    try shut.put(t.allocator, "shut", {});
    try t.expect(files.finish(scan, root, &shut));
    try expectShown(&files, &.{ "a.wav", "Beside", "here.wav" });
    // the root's own folder not read: nothing of it is known to be gone
    const blind = files.begin(root, State.RootName.of("Music").?);
    try shut.put(t.allocator, "", {});
    try t.expect(files.finish(blind, root, &shut));
    try t.expectEqual(2, files.countOf(root));

    files.forget(root);
    try expectShown(&files, &.{"Beside"});
    try t.expect(!try files.put(blind, root, "late.wav", version_a, .{}));
    try t.expectEqual(0, files.countOf(root));
}

test "no more files are held than there is room for, and one past them is not to be read" {
    var files: Files = .init(t.io, t.allocator);
    defer files.deinit();
    files.most = 2;
    const root: Uid = .from(1);
    const scan = files.begin(root, State.RootName.of("Music").?);
    for ([_][]const u8{ "a.wav", "b.wav" }) |path| {
        try t.expectEqual(.new, files.met(scan, root, path, version_a).?);
        try t.expect(try files.put(scan, root, path, version_a, .{}));
    }
    try t.expectEqual(.no_room, files.met(scan, root, "c.wav", version_a).?);
    try t.expectError(error.Full, files.put(scan, root, "c.wav", version_a, .{}));
    // one that is held is read again as it changes
    try t.expectEqual(.new, files.met(scan, root, "a.wav", .{ .bytes = 2, .modified_ms = 1 }).?);
    try t.expect(try files.put(scan, root, "a.wav", .{ .bytes = 2, .modified_ms = 1 }, .{}));
    try t.expectEqual(2, files.countOf(root));
}

test "whatever is put, replaced and let go, the order is the sort's and every file is found by its path" {
    var files: Files = .init(t.io, t.allocator);
    defer files.deinit();
    var random: std.Random.DefaultPrng = .init(0x5CA1AB1E);
    const r = random.random();
    const root: Uid = .from(1);
    var scan = files.begin(root, State.RootName.of("Music").?);
    for (0..4000) |i| {
        var path: [16]u8 = undefined;
        var title: [4]u8 = undefined;
        for (&title) |*c| c.* = "aB é"[r.uintLessThan(usize, 2)];
        const named = try std.fmt.bufPrint(&path, "{d}.wav", .{r.uintLessThan(u32, 300)});
        try t.expect(try files.put(scan, root, named, version_a, .{ .title = &title, .rating = r.uintLessThan(u8, 6) }));
        if (i % 400 == 399) {
            files.sort(r.enumValue(Column), r.boolean());
            scan = files.begin(root, State.RootName.of("Music").?);
            for (0..200) |n| _ = files.met(scan, root, try std.fmt.bufPrint(&path, "{d}.wav", .{n}), version_a);
            try t.expect(files.finish(scan, root, &.empty));
        }
        if (i % 50 != 0) continue;
        try t.expect(std.sort.isSorted(*Row, files.order.items, {}, Row.before));
        try t.expectEqual(files.order.items.len, files.by_path.count());
        try t.expectEqual(files.order.items.len, files.countOf(root));
    }
}
