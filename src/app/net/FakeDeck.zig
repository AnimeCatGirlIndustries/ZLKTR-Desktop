//! `zlktr fake-deck`: a stand-in for a controller's 9P server, on the host. It serves the
//! tree the emulated deck serves in the first run: `/device` as core's `Device` record and an empty
//! `/lib/`, with a pairing code issued at start and printed. The deck's terms: msize
//! 64 KiB, 32 fids. Each connection is a task of its own (`Server.zig`) over zlktr-core's
//! server link; every answer is the tree's, at once. Sealed from `Tattach` on, as every link is.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Server = @import("Server.zig");
const Log = @import("Log.zig");

const ninep = core.ninep;
const p = ninep.protocol;
const cpace = ninep.pairing;
const Uid = core.ids.Uid;
const MonoNs = core.units.MonoNs;

pub const msize: u32 = 64 * 1024;
const capacity: ninep.server.Capacity = .{ .fids = 32, .pending = 3 };
pub const Conn = Server.Connection(Host, capacity, msize);

const Tree = enum(u8) {
    root,
    device,
    lib,
    /// An opened `device`: its own value, so that each open could hold a snapshot.
    device_open,
    root_open,
    lib_open,

    fn walked(self: Tree) Tree {
        return switch (self) {
            .device_open => .device,
            .root_open => .root,
            .lib_open => .lib,
            else => self,
        };
    }

    fn qid(self: Tree) p.Qid {
        const n = self.walked();
        return .{ .type = if (n == .device) p.qid_type.file else p.qid_type.dir, .version = 0, .path = @backingInt(n) };
    }
};

pub const Host = struct {
    pub const Node = Tree;

    io: Io,
    uid: Uid,
    /// The `device` file: core's `Device` record, as a deck's.
    device_record: []const u8,
    /// Where a code issued at a `Tauth` is announced.
    log: ?*Log = null,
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
            else
                null;
            const n = next orelse {
                if (i == 0) return .{ .refused = if (at == .device) .not_a_directory else .no_such_file };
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
            else => unreachable,
        };
        return .{ .done = .{ .node = opened, .qid = opened.qid(), .iounit = 0 } };
    }

    pub fn create(_: *Host, _: Tree, _: []const u8, _: u32, _: u8, _: Token) Answer(Opened) {
        return .{ .refused = .read_only };
    }

    pub fn read(self: *Host, node: Tree, offset: u64, into: []u8, _: Token) Answer(u32) {
        var scratch: [512]u8 = undefined;
        const run: []const u8 = switch (node) {
            .device_open => text: {
                if (offset >= self.device_record.len) return .{ .done = 0 };
                const at: usize = @intCast(offset);
                break :text self.device_record[at..][0..@min(into.len, self.device_record.len - at)];
            },
            // a directory's entries are given whole or not at all
            .root_open => ninep.codec.wholeStats(directory(self, &scratch, &.{ .device, .lib }) orelse return .{ .refused = .out_of_memory }, offset, into.len),
            .lib_open => "",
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

    pub fn pairing(self: *Host, client: Uid) ninep.server.Pairing {
        var random: [48]u8 = undefined;
        self.io.random(&random);
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        // As the emulated deck does for development: a Tauth that finds no live code gets a
        // new one, announced in the log, since an accepted code is spent.
        const now_ns = self.now();
        self.pairs.settle(now_ns);
        if (!self.pairs.showing()) {
            var bits: [8]u8 = undefined;
            self.io.random(&bits);
            self.pairs.pair(std.mem.readInt(u64, &bits, .little), now_ns);
            const code = self.pairs.code().?;
            if (self.log) |log| log.print("fake-deck: pairing code {s}\n", .{&code}) catch {};
        }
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

fn nameOf(node: Tree) []const u8 {
    return switch (node) {
        .root => "/",
        .device => "device",
        .lib => "lib",
        else => unreachable,
    };
}

fn statOf(self: *Host, node: Tree, text: []u8) ?p.Stat {
    const name = nameOf(node);
    if (text.len < name.len) return null;
    @memcpy(text[0..name.len], name);
    const dir = node != .device;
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
        var text: [16]u8 = undefined;
        const st = statOf(self, child, &text) orelse return null;
        at += (ninep.codec.encodeStat(out[at..], st) catch return null).len;
    }
    return out[0..at];
}

pub const Options = struct {
    /// 0 for any free port: `ready` says which.
    port: u16 = 5640,
    /// Print each request and reply's type.
    trace: bool = false,
    /// Stop after this many connections, each served to its end; null serves until
    /// stopped. For tests.
    connections: ?u32 = null,
    /// The random bits the code is made from; null draws them. For tests.
    code_random: ?u64 = null,
    /// Set once it listens, with the port it has.
    ready: ?*Ready = null,
};

pub const Ready = struct {
    event: Io.Event = .unset,
    port: u16 = 0,
};

/// One connection being served.
const Served = struct {
    gpa: std.mem.Allocator,
    log: *Log,
    conn: Conn,

    fn run(self: *Served) void {
        self.log.print("fake-deck: connection\n", .{}) catch {};
        self.conn.run();
        self.conn.stream.close(self.conn.io);
        self.log.print("fake-deck: connection closed\n", .{}) catch {};
        self.gpa.destroy(self);
    }
};

/// Serves until the process is stopped.
pub fn serve(io: Io, gpa: std.mem.Allocator, options: Options, log_writer: *Io.Writer) !void {
    var shared_log: Log = .{ .io = io, .writer = log_writer };
    const log = &shared_log;

    var uid_bits: [8]u8 = undefined;
    io.random(&uid_bits);
    const uid: Uid = .from(std.mem.readInt(u64, &uid_bits, .little));
    var code_bits: [8]u8 = undefined;
    io.random(&code_bits);
    const code_random = options.code_random orelse std.mem.readInt(u64, &code_bits, .little);

    var device_buffer: [128]u8 = undefined;
    const device_record = try fakeDevice(uid).encode(&device_buffer);

    var host: Host = .{ .io = io, .uid = uid, .device_record = device_record, .log = log };
    host.pairs.pair(code_random, host.now());
    const first_code = host.pairs.code().?;

    const address: Io.net.IpAddress = .{ .ip4 = .loopback(options.port) };
    var listener = try address.listen(io, .{ .reuse_address = true });
    defer listener.deinit(io);
    const port = listener.socket.address.getPort();

    try log.print("fake-deck: listening on 127.0.0.1:{d}, uid {x:0>16}\n", .{ port, uid.value() });
    try log.print("fake-deck: pairing code {s} (one minute, three tries; a new one at a Tauth when none is live)\n", .{&first_code});
    try log.print("fake-deck: sealed from Tattach on\n", .{});
    if (options.ready) |ready| {
        ready.port = port;
        ready.event.set(io);
    }

    var group: Io.Group = .init;
    defer group.cancel(io);
    var served: u32 = 0;
    while (options.connections == null or served < options.connections.?) : (served += 1) {
        const stream = try listener.accept(io);
        const one = gpa.create(Served) catch {
            stream.close(io);
            continue;
        };
        one.gpa = gpa;
        one.log = log;
        one.conn.init(io, stream, &host, if (options.trace) log else null);
        group.concurrent(io, Served.run, .{one}) catch {
            stream.close(io);
            gpa.destroy(one);
        };
    }
    try group.await(io);
}

/// What the stand-in says of itself: a deck's kind, as the emulated deck's tree gives it.
pub fn fakeDevice(uid: Uid) core.model.device.Device {
    return .{
        .uid = uid,
        .kind = .xdj_xz,
        .name = "fake-deck",
        .program = "zlktr fake-deck",
        .tree_version = 0,
        .schema_version = 0,
        .batch_rows = 0,
        .changes_rows = 0,
        .write_ahead_ms = 0,
        .connections_free = 1,
    };
}
