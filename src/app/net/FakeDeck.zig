//! `zlktr fake-deck`: a stand-in for a controller's 9P server, on the host. It serves the
//! tree the emulated deck serves in the first run (xzii 9P Streaming's `--remote`): `/device`
//! as plain text and an empty `/lib/`, with a pairing code issued at start and printed.
//! The deck's terms: msize 64 KiB, 32 fids, 3 pending slots. One connection at a time.
//!
//! It drives zlktr-core's server machine (`ninep/server.zig`, core plan step 16), which is
//! on core's `ninep-machine` branch until it merges. Built against a core without it, the
//! command says so. Later rungs (docs/streaming/plan.md, rung 4) add held writes and stalls.
//! Unsealed: development only.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Transport = @import("Transport.zig");

const ninep = core.ninep;
const p = ninep.protocol;
const cpace = ninep.pairing;
const Uid = core.ids.Uid;
const MonoNs = core.units.MonoNs;

/// Whether this build's zlktr-core carries the server machine.
pub const available = @hasDecl(ninep, "server");

pub const msize: u32 = 64 * 1024;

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
    device_text: []const u8,
    shown: ?cpace.Shown,
    /// Where a code issued at a `Tauth` is announced.
    log: ?*Io.Writer = null,
    sessions: [4]?struct { client: Uid, key: cpace.Key } = @splat(null),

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
        const content: []const u8 = switch (node) {
            .device_open => self.device_text,
            .root_open => directory(self, &scratch, &.{ .device, .lib }) orelse return .{ .refused = .out_of_memory },
            .lib_open => "",
            else => return .{ .refused = .not_open },
        };
        if (offset >= content.len) return .{ .done = 0 };
        const at: usize = @intCast(offset);
        const n = @min(into.len, content.len - at);
        @memcpy(into[0..n], content[at..][0..n]);
        return .{ .done = @intCast(n) };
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
        // As the emulated deck does for development: a Tauth that finds no live code gets a
        // new one, announced in the log, since an accepted code is spent.
        const now_ns = self.now();
        const live = if (self.shown) |s| s.tries_left > 0 and now_ns.value() < s.expires.value() else false;
        if (!live) {
            var bits: [8]u8 = undefined;
            self.io.random(&bits);
            self.shown = cpace.Shown.issue(std.mem.readInt(u64, &bits, .little), now_ns);
            if (self.log) |log| {
                log.print("fake-deck: pairing code {s}\n", .{&self.shown.?.code}) catch {};
                log.flush() catch {};
            }
        }
        var session: ?cpace.Key = null;
        for (self.sessions) |s| if (s) |known| {
            if (known.client == client) session = known.key;
        };
        return .{
            .server = self.uid,
            .shown = if (self.shown) |*s| s else null,
            .session = session,
            .now = now_ns,
            .random = random,
        };
    }

    pub fn keepSession(self: *Host, client: Uid, key: *const cpace.Key) void {
        for (&self.sessions) |*s| {
            if (s.* == null or s.*.?.client == client) {
                s.* = .{ .client = client, .key = key.* };
                return;
            }
        }
        self.sessions[0] = .{ .client = client, .key = key.* };
    }
};

const Token = if (available) ninep.server.Token else void;
const Peer = if (available) ninep.server.Peer else void;
fn Answer(comptime T: type) type {
    return if (available) ninep.server.Answer(T) else void;
}
const Attached = if (available) ninep.server.Attached(Tree) else void;
const Walked = if (available) ninep.server.Walked(Tree) else void;
const Opened = if (available) ninep.server.Opened(Tree) else void;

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
        .length = if (dir) 0 else self.device_text.len,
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
        const s = statOf(self, child, &text) orelse return null;
        const size = p.stat_fixed_bytes - 2 + s.name.len;
        if (at + 2 + size > out.len) return null;
        var w = out[at..];
        std.mem.writeInt(u16, w[0..2], @intCast(size), .little);
        std.mem.writeInt(u16, w[2..4], s.type, .little);
        std.mem.writeInt(u32, w[4..8], s.dev, .little);
        w[8] = s.qid.type;
        std.mem.writeInt(u32, w[9..13], s.qid.version, .little);
        std.mem.writeInt(u64, w[13..21], s.qid.path, .little);
        std.mem.writeInt(u32, w[21..25], s.mode, .little);
        std.mem.writeInt(u32, w[25..29], s.atime, .little);
        std.mem.writeInt(u32, w[29..33], s.mtime, .little);
        std.mem.writeInt(u64, w[33..41], s.length, .little);
        std.mem.writeInt(u16, w[41..43], @intCast(s.name.len), .little);
        @memcpy(w[43..][0..s.name.len], s.name);
        // uid, gid, muid: empty
        @memset(w[43 + s.name.len ..][0..6], 0);
        at += 2 + size;
    }
    return out[0..at];
}

pub const Options = struct {
    port: u16 = 5640,
    /// Print each request and reply's type.
    trace: bool = false,
    /// Stop after this many connections; null serves until stopped. For tests.
    connections: ?u32 = null,
    /// The random bits the code is made from; null draws them. For tests.
    code_random: ?u64 = null,
};

/// Serves until the process is stopped, one connection at a time.
pub fn serve(io: Io, gpa: std.mem.Allocator, options: Options, log: *Io.Writer) !void {
    if (!available) return error.NoServerMachine;
    const Machine = ninep.server.Server(Host, .{ .fids = 32, .pending = 3 });

    var uid_bits: [8]u8 = undefined;
    io.random(&uid_bits);
    const uid: Uid = .from(std.mem.readInt(u64, &uid_bits, .little));
    var code_bits: [8]u8 = undefined;
    io.random(&code_bits);
    const code_random = options.code_random orelse std.mem.readInt(u64, &code_bits, .little);

    var device_buffer: [256]u8 = undefined;
    const device_text = try std.fmt.bufPrint(&device_buffer, "uid {x:0>16}\nkind controller\nname fake-deck\nprogram zlktr fake-deck\ntree 0\n", .{uid.value()});

    var host: Host = .{ .io = io, .uid = uid, .device_text = device_text, .shown = null, .log = log };
    host.shown = cpace.Shown.issue(code_random, host.now());

    const in = try gpa.alloc(u8, msize);
    defer gpa.free(in);
    const out = try gpa.alloc(u8, msize);
    defer gpa.free(out);

    const address: Io.net.IpAddress = .{ .ip4 = .loopback(options.port) };
    var listener = try address.listen(io, .{ .reuse_address = true });
    defer listener.deinit(io);

    try log.print("fake-deck: listening on 127.0.0.1:{d}, uid {x:0>16}\n", .{ options.port, uid.value() });
    try log.print("fake-deck: pairing code {s} (one minute, three tries; a new one at a Tauth when none is live)\n", .{&host.shown.?.code});
    try log.print("fake-deck: UNSEALED, development only\n", .{});
    try log.flush();

    var served: u32 = 0;
    while (options.connections == null or served < options.connections.?) : (served += 1) {
        const stream = try listener.accept(io);
        var transport: Transport = undefined;
        transport.init(io, stream);
        defer transport.close();
        var machine: Machine = .init(msize);
        try log.print("fake-deck: connection\n", .{});
        try log.flush();
        while (true) {
            const message = transport.readMessage(in, msize) catch break;
            if (options.trace) try traceLine(log, "<-", message);
            switch (machine.answer(&host, message, out)) {
                .reply => |bytes| {
                    if (options.trace) try traceLine(log, "->", bytes);
                    transport.writeMessage(bytes) catch break;
                },
                .pending => {}, // this host answers everything at once
                .drop => break,
            }
        }
        machine.reset(&host);
        try log.print("fake-deck: connection closed\n", .{});
        try log.flush();
    }
}

fn traceLine(log: *Io.Writer, arrow: []const u8, bytes: []const u8) !void {
    const t = if (bytes.len > 4) p.Type.fromNumber(bytes[4]) else null;
    try log.print("fake-deck: {s} {s} ({d} bytes)\n", .{ arrow, if (t) |k| @tagName(k) else "?", bytes.len });
    try log.flush();
}
