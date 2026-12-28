//! What the tests of the network need and the program does not: a sink that keeps every
//! report, a stand-in for a controller's 9P server, and a file read whole or closed over a
//! `Remote`. Imported by tests alone.
//!
//! The controller serves what a deck serves: `/device` as core's `Device` record and an
//! empty `/lib/`, on a deck's terms (64 KiB, 32 fids), over zlktr-core's server link, each
//! answer the tree's, at once. Sealed from `Tattach` on, as every link is.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Remote = @import("Remote.zig");
const Server = @import("Server.zig");
const Report = @import("Report.zig");
const Discovery = @import("Discovery.zig");

const ninep = core.ninep;
const p = ninep.protocol;
const Uid = core.ids.Uid;
const MonoNs = core.units.MonoNs;

/// A file of `remote`'s closed, and the answer waited for.
pub fn close(remote: *Remote, file: ninep.client.File) Remote.Error!void {
    _ = try remote.request(.{ .close = file });
}

/// The bytes at a path on `remote`, whole, its file closed again. The caller frees them with
/// the test's allocator.
pub fn readPath(remote: *Remote, path: []const u8) Remote.Error![]u8 {
    const gpa = std.testing.allocator;
    const opened = try remote.openPath(path);
    const bytes = remote.readAll(opened.file, gpa) catch |e| {
        close(remote, opened.file) catch {};
        return e;
    };
    errdefer gpa.free(bytes);
    try close(remote, opened.file);
    return bytes;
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
    pub fn device(self: *Recorder, uid: Uid) ?Discovery.Peer {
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

/// Where a fid is: a place every tree has, or one of the stand-in's own, which its root
/// does not list.
const Spot = union(enum) {
    place: Place,
    /// A directory whose every child named `d...` is itself, for paths of any length, and
    /// whose every child named `t...` is `track`. Its entries are one directory of the
    /// longest name there is.
    deep,
    /// A file that holds the `device` file's bytes.
    track,

    /// The stand-in's own have the top bit set, as a file's under `audio/`: no place's.
    fn qid(self: Spot) p.Qid {
        return switch (self) {
            .place => |place| ninep.tree.qid(place),
            .deep => .{ .type = p.qid_type.dir, .version = 0, .path = 1 << 63 | 1 },
            .track => .{ .type = p.qid_type.file, .version = 0, .path = 1 << 63 | 2 },
        };
    }

    fn isFile(self: Spot) bool {
        return self.qid().type == p.qid_type.file;
    }
};

/// `lib/` with nothing shared in it.
const tree: ninep.tree.Tree = .{ .lib = true };

pub const Host = struct {
    pub const Node = Spot;

    io: Io,
    uid: Uid,
    /// The `device` file: core's `Device` record, as a deck's.
    device_record: []const u8,
    /// Every connection shares this host: pairing's state is held under its lock.
    mutex: Io.Mutex = .init,
    /// The code shown and the keys kept, under `mutex`: zlktr-core's table.
    pairs: ninep.pairs.Pairs(4) = .{},
    /// Every open is held and never answered.
    holds: bool = false,
    /// What each open and each read takes.
    slow: Io.Duration = .fromMilliseconds(0),

    fn now(self: *Host) MonoNs {
        const ns = Io.Clock.awake.now(self.io).nanoseconds;
        return .from(@intCast(@max(ns, 0)));
    }

    pub fn attach(_: *Host, aname: []const u8, _: Peer, _: Token) Answer(Attached) {
        if (aname.len != 0) return .{ .refused = .no_such_library };
        return .{ .done = .{ .node = .{ .place = .root }, .qid = ninep.tree.qid(.root) } };
    }

    /// One name walked: where it leads, or why not.
    fn step(root: Place, at: Spot, name: []const u8) union(enum) { to: Spot, refused: core.Refusal } {
        switch (at) {
            .place => |place| {
                if (place == .root and std.mem.eql(u8, name, "deep")) return .{ .to = .deep };
                return switch (tree.step(place, name, root)) {
                    .place => |to| .{ .to = .{ .place = to } },
                    .below, .no_such_file => .{ .refused = .no_such_file },
                    .not_a_directory => .{ .refused = .not_a_directory },
                };
            },
            .deep => {
                if (std.mem.eql(u8, name, "..")) return .{ .to = .{ .place = .root } };
                return switch (name[0]) {
                    'd' => .{ .to = .deep },
                    't' => .{ .to = .track },
                    else => .{ .refused = .no_such_file },
                };
            },
            .track => return .{ .refused = .not_a_directory },
        }
    }

    pub fn walk(_: *Host, root: Spot, from: Spot, names: []const []const u8, qids: *[p.max_walk_names]p.Qid, _: Token) Answer(Walked) {
        var at = from;
        for (names, 0..) |name, i| {
            // an attach gives a place alone
            switch (step(root.place, at, name)) {
                .to => |to| at = to,
                .refused => |why| {
                    if (i == 0) return .{ .refused = why };
                    return .{ .done = .{ .count = @intCast(i), .node = at } };
                },
            }
            qids[i] = at.qid();
        }
        return .{ .done = .{ .count = @intCast(names.len), .node = at } };
    }

    pub fn stat(self: *Host, node: Spot, text: []u8, _: Token) Answer(p.Stat) {
        return .{ .done = self.statOf(node, text) orelse return .{ .refused = .out_of_memory } };
    }

    fn statOf(self: *Host, node: Spot, text: []u8) ?p.Stat {
        const device_bytes: u32 = @intCast(self.device_record.len);
        const name: []const u8 = switch (node) {
            .place => |place| return tree.stat(place, device_bytes, text),
            .deep => &deep_name,
            .track => "track",
        };
        if (text.len < name.len) return null;
        @memcpy(text[0..name.len], name);
        return core.listing.stat(.{ .name = text[0..name.len], .directory = !node.isFile(), .bytes = device_bytes, .version = 0 }, node.qid().path);
    }

    pub fn open(self: *Host, node: Spot, mode: u8, _: Token) Answer(Opened) {
        if (self.holds) return .pending;
        self.io.sleep(self.slow, .awake) catch {};
        if (!ninep.tree.opensToRead(mode)) return .{ .refused = .read_only };
        return .{ .done = .{ .node = node, .qid = node.qid(), .iounit = 0 } };
    }

    pub fn create(_: *Host, _: Spot, _: []const u8, _: u32, _: u8, _: Token) Answer(Opened) {
        return .{ .refused = .read_only };
    }

    pub fn read(self: *Host, node: Spot, offset: u64, into: []u8, _: Token) Answer(u32) {
        self.io.sleep(self.slow, .awake) catch {};
        if (node.isFile()) {
            if (offset >= self.device_record.len) return .{ .done = 0 };
            const at: usize = @intCast(offset);
            const n = @min(into.len, self.device_record.len - at);
            @memcpy(into[0..n], self.device_record[at..][0..n]);
            return .{ .done = @intCast(n) };
        }
        if (node == .place) {
            const n = tree.read(node.place, @intCast(self.device_record.len), offset, into) catch return .{ .refused = .malformed };
            return .{ .done = @intCast(n) };
        }
        var text: [deep_name.len]u8 = undefined;
        var bytes: [core.listing.entryBytes(deep_name.len)]u8 = undefined;
        const listing = ninep.codec.encodeStat(&bytes, self.statOf(.deep, &text).?) catch unreachable; // `bytes` holds its name's entry
        const run = ninep.codec.wholeStats(listing, offset, into.len) catch return .{ .refused = .malformed };
        @memcpy(into[0..run.len], run);
        return .{ .done = @intCast(run.len) };
    }

    pub fn write(_: *Host, _: Spot, _: u64, _: []const u8, _: Token) Answer(u32) {
        return .{ .refused = .read_only };
    }

    pub fn remove(_: *Host, _: Spot, _: Token) Answer(void) {
        return .{ .refused = .read_only };
    }

    /// The tree refuses Twstat: a file is committed by `ctl commit` only.
    pub fn wstat(_: *Host, _: Spot, _: p.Stat, _: Token) Answer(void) {
        return .{ .refused = .read_only };
    }

    pub fn clunk(_: *Host, _: Spot) void {}

    pub fn forget(_: *Host, _: Token) void {}

    /// As a deck's: a code is shown only when a person asked (`pairs.pair`), never by a
    /// `Tauth`.
    pub fn pairing(self: *Host, client: Uid) ninep.server.Pairing {
        var random: [48]u8 = undefined;
        self.io.random(&random);
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.pairs.forServer(self.uid, client, self.now(), random);
    }

    /// What a connection's response by the code came to, applied to the code itself under
    /// the lock every connection shares.
    pub fn judged(self: *Host, j: ninep.server.Judged) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.pairs.judged(j);
    }
};

const Place = ninep.tree.Place;
const Token = ninep.server.Token;
const Peer = ninep.server.Peer;
const Answer = ninep.server.Answer;
const Attached = ninep.server.Attached(Spot);
const Walked = ninep.server.Walked(Spot);
const Opened = ninep.server.Opened(Spot);

const deep_name: [core.constants.files.name_bytes]u8 = @splat('d');

/// What the stand-in says of itself: a deck's kind.
pub fn device(uid: Uid) core.model.device.Device {
    return .{
        .uid = uid,
        .kind = .xdj_xz,
        .name = "controller",
        .program = "test",
        .tree_version = 0,
        .schema_version = 0,
        .batch_rows = 0,
        .changes_rows = 0,
        .write_ahead_ms = 0,
        .connections_free = 1,
    };
}

/// One connection accepted and served to its end.
pub fn serveOne(io: Io, listener: *Io.net.Server, host: *Host) !void {
    const conn = try std.testing.allocator.create(Conn);
    defer std.testing.allocator.destroy(conn);
    const stream = try listener.accept(io);
    defer stream.close(io);
    conn.init(io, stream, host, null);
    conn.run();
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
