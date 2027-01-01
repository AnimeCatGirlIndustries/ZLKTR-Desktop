//! What the tests of the network need and the program does not: a sink that keeps every
//! report, a controller's side of a pairing, and a file opened, read whole or closed over a
//! `Remote`. Imported by tests alone.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Remote = @import("Remote.zig");
const Server = @import("Server.zig");
const Report = @import("Report.zig");
const Discovery = @import("Discovery.zig");
const Converted = @import("Converted.zig");

const ninep = core.ninep;
const p = ninep.protocol;
const Uid = core.ids.Uid;

pub fn openPath(remote: *Remote, path: []const u8) Remote.Error!ninep.client.Opened {
    return (try remote.request(.{ .open = .{ .path = path, .access = .read } })).opened;
}

/// A file's bytes, or a directory's entries (`core.listing`), whole: read from its start
/// until a read gives nothing. The caller frees them.
pub fn readAll(remote: *Remote, file: ninep.client.File, gpa: std.mem.Allocator) Remote.Error![]u8 {
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    const piece = 64 * 1024;
    while (true) {
        try bytes.ensureUnusedCapacity(gpa, piece);
        const into = bytes.unusedCapacitySlice()[0..piece];
        const n = (try remote.request(.{ .read = .{ .file = file, .offset = bytes.items.len, .into = into } })).read;
        if (n == 0) break;
        bytes.items.len += n;
    }
    return bytes.toOwnedSlice(gpa);
}

/// A file of `remote`'s closed, and the answer waited for.
pub fn close(remote: *Remote, file: ninep.client.File) Remote.Error!void {
    _ = try remote.request(.{ .close = file });
}

/// The bytes at a path on `remote`, whole, its file closed again. The caller frees them with
/// the test's allocator.
pub fn readPath(remote: *Remote, path: []const u8) Remote.Error![]u8 {
    const gpa = std.testing.allocator;
    const opened = try openPath(remote, path);
    const bytes = readAll(remote, opened.file, gpa) catch |e| {
        close(remote, opened.file) catch {};
        return e;
    };
    errdefer gpa.free(bytes);
    try close(remote, opened.file);
    return bytes;
}

/// The most `cache` holds from now on: what is past it goes at the next open or close.
pub fn limit(cache: *Converted, bytes: u64) void {
    cache.mutex.lockUncancelable(cache.io);
    defer cache.mutex.unlock(cache.io);
    cache.limit = bytes;
}

/// The bytes `cache` holds now.
pub fn held(cache: *Converted) u64 {
    cache.mutex.lockUncancelable(cache.io);
    defer cache.mutex.unlock(cache.io);
    return cache.held;
}

/// Every report kept, in order.
pub const Recorder = struct {
    reports: [128]Report.Report = undefined,
    count: usize = 0,
    held: std.atomic.Value(bool) = .init(false),

    pub fn sink(self: *Recorder) Report.Sink {
        return .{ .context = self, .call = record };
    }

    fn record(context: *anyopaque, report: Report.Report) void {
        const self: *Recorder = @ptrCast(@alignCast(context));
        while (self.held.swap(true, .acquire)) std.atomic.spinLoopHint();
        defer self.held.store(false, .release);
        if (self.count < self.reports.len) {
            self.reports[self.count] = report;
            self.count += 1;
        }
    }

    /// Whether a discovery attempt was reported failed at `stage` with `why`, and with the
    /// next `seconds` away when given.
    pub fn retried(self: *Recorder, stage: Discovery.Stage, why: anyerror, seconds: ?u8) bool {
        for (self.reports[0..self.count]) |r| switch (r) {
            .discovery => |d| switch (d) {
                .retrying => |f| if (f.stage == stage and f.why == why and (seconds == null or seconds.? == f.seconds)) return true,
                .announced => {},
            },
            else => {},
        };
        return false;
    }

    /// Whether discovery was ever reported announced.
    pub fn announced(self: *Recorder) bool {
        for (self.reports[0..self.count]) |r| switch (r) {
            .discovery => |d| if (d == .announced) return true,
            else => {},
        };
        return false;
    }

    /// A device as a report of the devices heard first gave it; null when none did. (The
    /// last report of an attempt that ended is of none: its devices are let go.)
    pub fn device(self: *Recorder, uid: Uid) ?core.discovery.Peer {
        for (self.reports[0..self.count]) |r| switch (r) {
            .devices => |table| for (table) |slot| if (slot) |peer| if (peer.uid == uid) return peer,
            else => {},
        };
        return null;
    }
};

/// A controller's side of one connection.
pub const controller_msize: u32 = 64 * 1024;
const capacity: ninep.server.Capacity = .{ .fids = 32, .pending = 3 };
pub const Conn = Server.Connection(Host, capacity, controller_msize);

/// A controller's 9P server as far as pairing goes: it shows a code, keeps the key an
/// accepted one gives and lets the client attach. Nothing is asked of a controller past that.
pub const Host = struct {
    pub const Node = void;

    io: Io,
    uid: Uid,
    /// The code shown and the keys kept: zlktr-core's table.
    pairs: ninep.pairs.Pairs(4) = .{},

    pub fn attach(_: *Host, _: []const u8, _: server.Peer, _: server.Token) server.Answer(server.Attached(Node)) {
        return .{ .done = .{ .node = {}, .qid = ninep.tree.qid(.root) } };
    }

    pub fn walk(_: *Host, _: Node, _: Node, _: []const []const u8, _: *[p.max_walk_names]p.Qid, _: server.Token) server.Answer(server.Walked(Node)) {
        return .{ .refused = .no_such_file };
    }

    pub fn stat(_: *Host, _: Node, _: []u8, _: server.Token) server.Answer(p.Stat) {
        return .{ .refused = .no_such_file };
    }

    pub fn open(_: *Host, _: Node, _: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        return .{ .refused = .no_such_file };
    }

    pub fn create(_: *Host, _: Node, _: []const u8, _: u32, _: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        return .{ .refused = .read_only };
    }

    pub fn read(_: *Host, _: Node, _: u64, _: []u8, _: server.Token) server.Answer(u32) {
        return .{ .refused = .no_such_file };
    }

    pub fn write(_: *Host, _: Node, _: u64, _: []const u8, _: server.Token) server.Answer(u32) {
        return .{ .refused = .read_only };
    }

    pub fn remove(_: *Host, _: Node, _: server.Token) server.Answer(void) {
        return .{ .refused = .read_only };
    }

    pub fn wstat(_: *Host, _: Node, _: p.Stat, _: server.Token) server.Answer(void) {
        return .{ .refused = .read_only };
    }

    pub fn clunk(_: *Host, _: Node) void {}

    pub fn forget(_: *Host, _: server.Token) void {}

    pub fn pairing(self: *Host, client: Uid) server.Pairing {
        var random: [48]u8 = undefined;
        self.io.random(&random);
        return self.pairs.forServer(self.uid, client, .from(@intCast(@max(Io.Clock.awake.now(self.io).nanoseconds, 0))), random);
    }

    pub fn judged(self: *Host, j: server.Judged) bool {
        return self.pairs.judged(j);
    }
};

const server = ninep.server;

/// One connection accepted and served to its end.
pub fn serveOne(io: Io, listener: *Io.net.Server, host: *Host) !void {
    const conn = try std.testing.allocator.create(Conn);
    defer std.testing.allocator.destroy(conn);
    const stream = try listener.accept(io);
    defer stream.close(io);
    conn.init(io, stream, host, null);
    conn.run(.none);
}

/// A 16-bit stereo WAV at `rate` of `frames` frames, a sawtooth left and half its negative
/// right; with a title, an ID3 chunk after the audio holding it, a tempo and a cover.
pub fn wavOf(list: *std.ArrayList(u8), rate: u32, frames: u32, title: ?[]const u8) !void {
    const a = std.testing.allocator;
    var word: [4]u8 = undefined;
    try list.appendSlice(a, "RIFF\x00\x00\x00\x00WAVEfmt \x10\x00\x00\x00\x01\x00\x02\x00");
    std.mem.writeInt(u32, &word, rate, .little);
    try list.appendSlice(a, &word);
    std.mem.writeInt(u32, &word, rate * 4, .little);
    try list.appendSlice(a, &word);
    try list.appendSlice(a, "\x04\x00\x10\x00data");
    std.mem.writeInt(u32, &word, frames * 4, .little);
    try list.appendSlice(a, &word);
    for (0..frames) |i| {
        const left: i16 = @intCast(@as(i32, @intCast(i * 257 % 60_000)) - 30_000);
        std.mem.writeInt(i16, word[0..2], left, .little);
        std.mem.writeInt(i16, word[2..4], -@divTrunc(left, 2), .little);
        try list.appendSlice(a, &word);
    }
    const named = title orelse return;
    // an ID3v2.3 tag of three frames, each a name, a length, two flag bytes and a body
    const before = "TBPM\x00\x00\x00\x04\x00\x00\x00126" ++ "TIT2\x00\x00\x00";
    const after = "APIC\x00\x00\x00\x17\x00\x00\x00image/jpeg\x00\x03\x00\xff\xd8cover\xff\xd9";
    // a length of one byte in either of its two forms
    const tag_frames: u7 = @intCast(before.len + 4 + named.len + after.len);
    try list.appendSlice(a, "id3 ");
    std.mem.writeInt(u32, &word, @as(u32, 10) + tag_frames, .little);
    try list.appendSlice(a, &word);
    try list.appendSlice(a, "ID3\x03\x00\x00\x00\x00\x00");
    try list.append(a, tag_frames);
    try list.appendSlice(a, before);
    try list.appendSlice(a, &.{ @as(u8, @intCast(named.len)) + 1, 0, 0, 0 });
    try list.appendSlice(a, named);
    try list.appendSlice(a, after);
    if (tag_frames & 1 == 1) try list.append(a, 0);
}
