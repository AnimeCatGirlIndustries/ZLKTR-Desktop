//! The plays other devices report of this computer's files, kept in a text file in the
//! application's directory: Core's log, a play a line (`core.plays.kept`,
//! zlktr-core/docs/spec/plays.md, docs/contracts/plays-kept.md). The decision is Core's too; this is
//! the file, and the turn each report takes. The file is read at the first report, and again where
//! it is not as this left it. No audio file is written.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");

const Uid = core.ids.Uid;
const kept = core.plays.kept;

const Plays = @This();

pub const file_name = "plays.log";

/// What is told of the log.
pub const Said = union(enum) {
    /// A play could not be put on the disk, and was refused `busy`: the device asks again. Told
    /// at the first of a run of them.
    unkept: anyerror,
    /// Lines of the log that are no play, passed over: told each time it is read.
    wrong: u32,
};

/// A file of this computer's as a report names it.
pub const File = struct {
    root: Uid,
    /// Below the root.
    path: []const u8,
    /// Its version now.
    version: u32,
};

io: Io,
gpa: std.mem.Allocator,
/// The application's directory: the host's, which outlives this.
dir: Io.Dir,
/// One report at a time: whether a play is known is asked in the turn that writes it.
turn: Io.Mutex = .init,
/// The log, once it is read: what is below is its own.
log: ?Io.File = null,
/// Every play in it.
known: std.AutoHashMapUnmanaged(Uid, void) = .empty,
/// Its length, which is the end of its last whole line and where the next entry goes.
end: u64 = 0,
failing: bool = false,

/// After the last report.
pub fn deinit(self: *Plays) void {
    if (self.log) |log| log.close(self.io);
    self.known.deinit(self.gpa);
}

/// A play reported by `by`, decided and, where it is to be kept, on the disk when this returns
/// null. `file` is the file the report names: null where there is none, and an error where that
/// cannot be told now, for which the device asks again. The turn is taken whole
/// though the connection ends meanwhile: an entry is never left half written for that.
pub fn take(self: *Plays, played: core.ctl.Played, by: Uid, ours: Uid, file: anyerror!?File, said: *?Said) ?core.Refusal {
    const protection = self.io.swapCancelProtection(.blocked);
    defer _ = self.io.swapCancelProtection(protection);
    self.turn.lockUncancelable(self.io);
    defer self.turn.unlock(self.io);
    self.read(said) catch |e| return self.failed(e, said);
    const there = file catch null;
    switch (kept.answer(played, ours, self.known.contains(played.play), if (there) |f| f.version else null)) {
        .kept => return null,
        .refused => |why| {
            if (why == .unknown_item) _ = file catch |e| return self.failed(e, said);
            return why;
        },
        .keep => {},
    }
    const now = Io.Clock.real.now(self.io).nanoseconds;
    self.append(.{
        .at = .from(@intCast(@max(@divFloor(now, std.time.ns_per_ms), 0))),
        .by = by,
        .play = played.play,
        .root = there.?.root,
        .version = there.?.version,
        .path = there.?.path,
    }) catch |e| return self.failed(e, said);
    self.failing = false;
    return null;
}

fn failed(self: *Plays, why: anyerror, said: *?Said) core.Refusal {
    // one thing is told a report: after the log's wrong lines, this is at the next
    // a connection's end is no fault of the disk's
    if (why != error.Canceled and !self.failing and said.* == null) {
        said.* = .{ .unkept = why };
        self.failing = true;
    }
    return .busy;
}

/// The log read, if it is not yet, or if the file there now is another or of another length: a
/// person's editor, a removal, or an entry that was not kept whole. None is an empty one. An
/// entry cut short at its end is cut away, and the rest is on the disk when this returns: what
/// is answered as known is.
fn read(self: *Plays, said: *?Said) !void {
    if (self.log) |log| {
        if (self.stands(log)) return;
        log.close(self.io);
        self.log = null;
    }
    const file = try self.dir.createFile(self.io, file_name, .{ .read = true, .truncate = false });
    errdefer file.close(self.io);
    const room = std.math.cast(usize, try file.length(self.io)) orelse return error.OutOfMemory;
    const bytes = try self.gpa.alloc(u8, room);
    defer self.gpa.free(bytes);
    const len = try file.readPositionalAll(self.io, bytes, 0);
    var log: kept.Log = .{ .bytes = bytes[0..len] };
    self.known.clearRetainingCapacity();
    while (log.next()) |entry| try self.known.put(self.gpa, entry.play, {});
    if (log.whole != len) try file.setLength(self.io, log.whole);
    try file.sync(self.io);
    if (log.wrong != 0) said.* = .{ .wrong = log.wrong };
    self.end = log.whole;
    self.log = file;
}

/// Whether the log's file is the one read, as it was left.
fn stands(self: *Plays, log: Io.File) bool {
    const held = log.stat(self.io) catch return false;
    const there = self.dir.statFile(self.io, file_name, .{}) catch return false;
    return there.inode == held.inode and there.size == self.end;
}

/// The entry after the last, on the disk when this returns. What a failure leaves of it is cut
/// away now, or where that fails too, when the log is read again for it.
fn append(self: *Plays, entry: kept.Entry) !void {
    var buffer: [kept.Entry.bytes_most]u8 = undefined;
    const line = entry.write(&buffer).?; // `ctl`'s grammar takes no path a line cannot hold
    try self.known.ensureUnusedCapacity(self.gpa, 1);
    errdefer self.log.?.setLength(self.io, self.end) catch {};
    try self.log.?.writePositionalAll(self.io, line, self.end);
    try self.log.?.sync(self.io);
    self.end += line.len;
    self.known.putAssumeCapacity(entry.play, {});
}

const testing = std.testing;
const library: Uid = .from(0x11B);
const deck: Uid = .from(0xDE);

fn report(play: u64) core.ctl.Played {
    return .{ .library = library, .play = .from(play), .what = .{ .file = .{ .version = 7, .path = "Music/a.wav" } } };
}

/// The start of an entry, longer than any the tests keep: one written over it does not hide it.
const cut_short = "1798000000000 00000000000000de " ++ @as([300]u8, @splat('0'));

const a_wav: File = .{ .root = .from(0xF0), .path = "a.wav", .version = 7 };

/// The plays the log holds, in order, every line of it one.
fn expectLog(dir: Io.Dir, plays: []const u64) !void {
    const bytes = try dir.readFileAlloc(testing.io, file_name, testing.allocator, .unlimited);
    defer testing.allocator.free(bytes);
    var log: kept.Log = .{ .bytes = bytes };
    for (plays) |play| {
        const entry = log.next() orelse return error.PlayMissing;
        try testing.expectEqual(Uid.from(play), entry.play);
        try testing.expectEqual(deck, entry.by);
        try testing.expectEqual(a_wav.root, entry.root);
        try testing.expectEqual(a_wav.version, entry.version);
        try testing.expectEqualStrings(a_wav.path, entry.path);
        try testing.expect(entry.at.value() > 0);
    }
    try testing.expectEqual(null, log.next());
    try testing.expectEqual(bytes.len, log.whole);
    try testing.expectEqual(0, log.wrong);
}

test "an entry cut short goes before the next is written, and a line that is no play is said and left" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var said: ?Said = null;
    {
        var plays: Plays = .{ .io = io, .gpa = testing.allocator, .dir = tmp.dir };
        defer plays.deinit();
        for ([_]u64{ 1, 2 }) |play| try testing.expectEqual(null, plays.take(report(play), deck, library, a_wav, &said));
        try testing.expectEqual(null, said);
    }
    // the power went while a third was written
    {
        const log = try tmp.dir.openFile(io, file_name, .{ .mode = .read_write });
        defer log.close(io);
        try log.writePositionalAll(io, cut_short, try log.length(io));
    }
    {
        var plays: Plays = .{ .io = io, .gpa = testing.allocator, .dir = tmp.dir };
        defer plays.deinit();
        for ([_]u64{ 1, 3, 2, 4, 3 }) |play| try testing.expectEqual(null, plays.take(report(play), deck, library, a_wav, &said));
        try testing.expectEqual(null, said);
    }
    try expectLog(tmp.dir, &.{ 1, 2, 3, 4 });

    try tmp.dir.writeFile(io, .{ .sub_path = file_name, .data = "a person's note\n" });
    var plays: Plays = .{ .io = io, .gpa = testing.allocator, .dir = tmp.dir };
    defer plays.deinit();
    try testing.expectEqual(null, plays.take(report(4), deck, library, a_wav, &said));
    try testing.expectEqual(Said{ .wrong = 1 }, said.?);
    const bytes = try tmp.dir.readFileAlloc(io, file_name, testing.allocator, .unlimited);
    defer testing.allocator.free(bytes);
    try testing.expect(std.mem.startsWith(u8, bytes, "a person's note\n"));
}

test "a play the disk does not take is busy, said once, and kept when it is asked again" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var plays: Plays = .{ .io = io, .gpa = testing.allocator, .dir = tmp.dir };
    defer plays.deinit();
    // the log cannot be opened
    try tmp.dir.createDir(io, file_name, .default_dir);
    for (0..2) |round| {
        var said: ?Said = null;
        try testing.expectEqual(core.Refusal.busy, plays.take(report(1), deck, library, a_wav, &said).?);
        try testing.expectEqual(round == 0, said != null);
    }
    try tmp.dir.deleteDir(io, file_name);
    var said: ?Said = null;
    try testing.expectEqual(null, plays.take(report(1), deck, library, a_wav, &said));
    // it is open, and a write to it fails
    const log = plays.log.?;
    plays.log = try tmp.dir.openFile(io, file_name, .{});
    try testing.expectEqual(core.Refusal.busy, plays.take(report(2), deck, library, a_wav, &said).?);
    try testing.expect(said.? == .unkept);
    // what is known is still answered
    try testing.expectEqual(null, plays.take(report(1), deck, library, a_wav, &said));
    plays.log.?.close(io);
    plays.log = log;
    // half of an entry, which a cut that failed too left behind
    try log.writePositionalAll(io, cut_short, plays.end);
    try testing.expectEqual(null, plays.take(report(2), deck, library, a_wav, &said));
    try expectLog(tmp.dir, &.{ 1, 2 });
}

test "a log removed, emptied or replaced while it is used is read again, and the next play is in the one that is there" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var plays: Plays = .{ .io = io, .gpa = testing.allocator, .dir = tmp.dir };
    defer plays.deinit();
    var said: ?Said = null;
    try testing.expectEqual(null, plays.take(report(1), deck, library, a_wav, &said));
    try tmp.dir.deleteFile(io, file_name);
    try testing.expectEqual(null, plays.take(report(2), deck, library, a_wav, &said));
    try expectLog(tmp.dir, &.{2});
    // a play that went with it is no longer known
    try testing.expectEqual(null, plays.take(report(1), deck, library, a_wav, &said));
    try expectLog(tmp.dir, &.{ 2, 1 });
    try tmp.dir.writeFile(io, .{ .sub_path = file_name, .data = "" });
    try testing.expectEqual(null, plays.take(report(3), deck, library, a_wav, &said));
    try expectLog(tmp.dir, &.{3});
    // another file in its place, of the same length, as an editor saves
    const bytes = try tmp.dir.readFileAlloc(io, file_name, testing.allocator, .unlimited);
    defer testing.allocator.free(bytes);
    try tmp.dir.writeFile(io, .{ .sub_path = "edited", .data = bytes });
    try tmp.dir.rename("edited", tmp.dir, file_name, io);
    try testing.expectEqual(null, plays.take(report(4), deck, library, a_wav, &said));
    try expectLog(tmp.dir, &.{ 3, 4 });
    try testing.expectEqual(null, said);
}

test "a file that cannot be looked at now is busy, and a play known is known without it" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var plays: Plays = .{ .io = io, .gpa = testing.allocator, .dir = tmp.dir };
    defer plays.deinit();
    try tmp.dir.writeFile(io, .{ .sub_path = file_name, .data = "a person's note\n" });
    // what the log has wrong is told at one report, and why this is not kept at the next
    var said: ?Said = null;
    try testing.expectEqual(.busy, plays.take(report(1), deck, library, error.InputOutput, &said).?);
    try testing.expectEqual(Said{ .wrong = 1 }, said.?);
    said = null;
    try testing.expectEqual(.busy, plays.take(report(1), deck, library, error.InputOutput, &said).?);
    try testing.expectEqual(Said{ .unkept = error.InputOutput }, said.?);
    try testing.expectEqual(.unknown_item, plays.take(report(1), deck, library, null, &said).?);
    try testing.expectEqual(null, plays.take(report(1), deck, library, a_wav, &said));
    try testing.expectEqual(null, plays.take(report(1), deck, library, error.InputOutput, &said));
}

test "a report whose connection is ending is kept whole" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var plays: Plays = .{ .io = io, .gpa = testing.allocator, .dir = tmp.dir };
    defer plays.deinit();
    var asked = try io.concurrent(struct {
        fn run(to: *Plays) ?core.Refusal {
            // canceled, and told so again at the next call that can be
            while (true) io.sleep(.fromSeconds(1), .awake) catch break;
            io.recancel();
            var said: ?Said = null;
            return to.take(report(1), deck, library, a_wav, &said);
        }
    }.run, .{&plays});
    try testing.expectEqual(null, asked.cancel(io));
    try expectLog(tmp.dir, &.{1});
}

test "one play reported by many at once is kept once" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var plays: Plays = .{ .io = io, .gpa = testing.allocator, .dir = tmp.dir };
    defer plays.deinit();
    const one = struct {
        fn run(to: *Plays) ?core.Refusal {
            var said: ?Said = null;
            return to.take(report(1), deck, library, a_wav, &said);
        }
    }.run;
    var asked: [8]Io.Future(?core.Refusal) = undefined;
    for (&asked) |*ask| ask.* = try io.concurrent(one, .{&plays});
    for (&asked) |*ask| try testing.expectEqual(null, ask.await(io));
    try expectLog(tmp.dir, &.{1});
}
