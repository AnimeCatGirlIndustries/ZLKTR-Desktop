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

const Tree = enum(u8) {
    root,
    device,
    lib,
    /// An opened `device`: its own value, so that each open could hold a snapshot.
    device_open,
    root_open,
    lib_open,
    /// Not listed in the root: a directory whose every child named `d...` is itself, for
    /// paths of any length, and whose every child named `t...` holds the `device` file's
    /// bytes. Its entries are one directory of the longest name there is.
    deep,
    track,
    deep_open,
    track_open,

    fn isFile(self: Tree) bool {
        return self.walked() == .device or self.walked() == .track;
    }

    fn walked(self: Tree) Tree {
        return switch (self) {
            .device_open => .device,
            .root_open => .root,
            .lib_open => .lib,
            .deep_open => .deep,
            .track_open => .track,
            else => self,
        };
    }

    fn qid(self: Tree) p.Qid {
        const n = self.walked();
        return .{ .type = if (n.isFile()) p.qid_type.file else p.qid_type.dir, .version = 0, .path = @backingInt(n) };
    }
};

pub const Host = struct {
    pub const Node = Tree;

    io: Io,
    uid: Uid,
    /// The `device` file: core's `Device` record, as a deck's.
    device_record: []const u8,
    /// Every connection shares this host: pairing's state is held under its lock.
    mutex: Io.Mutex = .init,
    /// The code shown and the keys kept, under `mutex`: zlktr-core's table.
    pairs: ninep.pairs.Pairs(4) = .{},

    fn now(self: *Host) MonoNs {
        const ns = Io.Clock.awake.now(self.io).nanoseconds;
        return .from(@intCast(@max(ns, 0)));
    }

    pub fn attach(_: *Host, aname: []const u8, _: Peer, _: Token) Answer(Attached) {
        if (aname.len != 0) return .{ .refused = .no_such_library };
        return .{ .done = .{ .node = .root, .qid = Tree.root.qid() } };
    }

    pub fn walk(_: *Host, root: Tree, from: Tree, names: []const []const u8, qids: *[p.max_walk_names]p.Qid, _: Token) Answer(Walked) {
        var at = from.walked();
        for (names, 0..) |name, i| {
            const next: ?Tree = if (std.mem.eql(u8, name, ".."))
                (if (at == root.walked()) at else .root)
            else if (at == .root and std.mem.eql(u8, name, "device"))
                .device
            else if (at == .root and std.mem.eql(u8, name, "lib"))
                .lib
            else if (at == .root and std.mem.eql(u8, name, "deep"))
                .deep
            else if (at == .deep and name[0] == 'd')
                .deep
            else if (at == .deep and name[0] == 't')
                .track
            else
                null;
            const n = next orelse {
                if (i == 0) return .{ .refused = if (at.isFile()) .not_a_directory else .no_such_file };
                return .{ .done = .{ .count = @intCast(i), .node = at } };
            };
            at = n;
            qids[i] = at.qid();
        }
        return .{ .done = .{ .count = @intCast(names.len), .node = at } };
    }

    pub fn stat(self: *Host, node: Tree, text: []u8, _: Token) Answer(p.Stat) {
        return .{ .done = statOf(self, node.walked(), text) orelse return .{ .refused = .out_of_memory } };
    }

    pub fn open(_: *Host, node: Tree, mode: u8, _: Token) Answer(Opened) {
        if (mode & 3 != p.open_mode.read) return .{ .refused = .read_only };
        const opened: Tree = switch (node.walked()) {
            .device => .device_open,
            .root => .root_open,
            .lib => .lib_open,
            .deep => .deep_open,
            .track => .track_open,
            else => unreachable,
        };
        return .{ .done = .{ .node = opened, .qid = opened.qid(), .iounit = 0 } };
    }

    pub fn create(_: *Host, _: Tree, _: []const u8, _: u32, _: u8, _: Token) Answer(Opened) {
        return .{ .refused = .read_only };
    }

    pub fn read(self: *Host, node: Tree, offset: u64, into: []u8, _: Token) Answer(u32) {
        var scratch: [1024]u8 = undefined;
        const run: []const u8 = switch (node) {
            .device_open, .track_open => text: {
                if (offset >= self.device_record.len) return .{ .done = 0 };
                const at: usize = @intCast(offset);
                break :text self.device_record[at..][0..@min(into.len, self.device_record.len - at)];
            },
            // a directory's entries are given whole or not at all
            .root_open => ninep.codec.wholeStats(directory(self, &scratch, &.{ .device, .lib }) orelse return .{ .refused = .out_of_memory }, offset, into.len),
            .lib_open => "",
            .deep_open => ninep.codec.wholeStats(directory(self, &scratch, &.{.deep}) orelse return .{ .refused = .out_of_memory }, offset, into.len),
            else => return .{ .refused = .not_open },
        };
        @memcpy(into[0..run.len], run);
        return .{ .done = @intCast(run.len) };
    }

    pub fn write(_: *Host, _: Tree, _: u64, _: []const u8, _: Token) Answer(u32) {
        return .{ .refused = .read_only };
    }

    pub fn remove(_: *Host, _: Tree, _: Token) Answer(void) {
        return .{ .refused = .read_only };
    }

    /// The tree refuses Twstat: a file is committed by `ctl commit` only.
    pub fn wstat(_: *Host, _: Tree, _: p.Stat, _: Token) Answer(void) {
        return .{ .refused = .read_only };
    }

    pub fn clunk(_: *Host, _: Tree) void {}

    pub fn forget(_: *Host, _: Token) void {}

    /// As a deck's: a code is shown only when a person asked (`pairs.pair`), never by a
    /// `Tauth`.
    pub fn pairing(self: *Host, client: Uid) ninep.server.Pairing {
        var random: [48]u8 = undefined;
        self.io.random(&random);
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const now_ns = self.now();
        self.pairs.settle(now_ns);
        return self.pairs.forServer(self.uid, client, now_ns, random);
    }

    /// What a connection's response by the code came to, applied to the code itself under
    /// the lock every connection shares.
    pub fn judged(self: *Host, j: ninep.server.Judged) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.pairs.judged(j);
    }
};

const Token = ninep.server.Token;
const Peer = ninep.server.Peer;
const Answer = ninep.server.Answer;
const Attached = ninep.server.Attached(Tree);
const Walked = ninep.server.Walked(Tree);
const Opened = ninep.server.Opened(Tree);

const deep_name: [core.constants.files.name_bytes]u8 = @splat('d');

fn nameOf(node: Tree) []const u8 {
    return switch (node) {
        .root => "/",
        .device => "device",
        .lib => "lib",
        .deep => &deep_name,
        .track => "track",
        else => unreachable,
    };
}

fn statOf(self: *Host, node: Tree, text: []u8) ?p.Stat {
    const name = nameOf(node);
    if (text.len < name.len) return null;
    @memcpy(text[0..name.len], name);
    const dir = !node.isFile();
    return .{
        .type = 0,
        .dev = 0,
        .qid = node.qid(),
        .mode = if (dir) p.dm.dir | 0o555 else 0o444,
        .atime = 0,
        .mtime = 0,
        .length = if (dir) 0 else self.device_record.len,
        .name = text[0..name.len],
        .uid = "",
        .gid = "",
        .muid = "",
    };
}

/// A directory's bytes: each child's stat as 9P lays it out.
fn directory(self: *Host, out: []u8, children: []const Tree) ?[]const u8 {
    var at: usize = 0;
    for (children) |child| {
        var text: [core.constants.files.name_bytes]u8 = undefined;
        const st = statOf(self, child, &text) orelse return null;
        at += (ninep.codec.encodeStat(out[at..], st) catch return null).len;
    }
    return out[0..at];
}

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
