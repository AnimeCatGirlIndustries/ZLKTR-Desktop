//! `zlktr serve`: the desktop serving a folder of audio to a controller over 9P, read-only.
//! The proof of concept for "streaming on the device from the desktop app": the deck reads
//! a track at offsets, as its lane plays (docs/streaming/poc.md).
//!
//!     /device                         text: uid, kind, name, program, tree version
//!     /lib/                           one library
//!     /lib/<uid>/audio/<path>         the folder's files and folders, read-only
//!
//! A file is read whole into memory at `Topen`, so subsequent `Tread`s use RAM. This
//! is not bounded read-ahead, and no latency bound is established here. Dot names and
//! symlinks observed by a walk are omitted; filesystem mutation still needs the separate
//! readiness audit. A pairing code is issued at an unknown peer's `Tauth` and printed as
//! `pairing code NNNNNN`. One connection at a time. Unsealed: development only.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Transport = @import("Transport.zig");
const Client = @import("Client.zig");
const Advertisement = @import("Advertisement.zig");
const dirent = @import("dirent.zig");

const ninep = core.ninep;
const p = ninep.protocol;
const cpace = ninep.pairing;
const Uid = core.ids.Uid;
const MonoNs = core.units.MonoNs;

pub const available = @hasDecl(ninep, "server");

/// The most offered; a deck asks 64 KiB and that is what is agreed.
pub const msize: u32 = core.constants.ninep.msize_asked;
/// Nodes one connection may hold: walked or opened files, each a slot.
const slots = 64;
const path_max = 1024;
/// The largest file served; a file is held whole while open.
const file_max: usize = 512 * 1024 * 1024;

pub const Options = struct {
    root: []const u8,
    port: u16 = 5640,
    /// Listen on every interface, not only loopback.
    listen_any: bool = false,
    trace: bool = false,
    /// Stop after this many connections; null serves until stopped. For tests.
    connections: ?u32 = null,
    /// The random bits every code is made from; null draws them. For tests.
    code_random: ?u64 = null,
    name: []const u8 = "zlktr desktop",
    /// Pair as this server's identity, retaining the key for the peer's connection back.
    pair: ?PairOptions = null,
    /// A host-owned multicast socket, already joined on the advertised interface.
    advertise: ?Advertisement.Options = null,
};

pub const PairOptions = struct {
    address: Io.net.IpAddress,
    code: []const u8,
};

const Kind = enum(u8) { root, device, lib, library, audio };

const Slot = struct {
    used: bool = false,
    kind: Kind = .root,
    /// Below the audio root, for `.audio`; empty at the root.
    path_len: u16 = 0,
    path: [path_max]u8 = undefined,
    dir: bool = true,
    /// Set at `Topen`: a file's bytes, or a directory's entries.
    data: ?[]u8 = null,

    fn rel(self: *const Slot) []const u8 {
        return self.path[0..self.path_len];
    }
};

pub const Host = struct {
    pub const Node = u16;

    io: Io,
    gpa: std.mem.Allocator,
    root: Io.Dir,
    uid: Uid,
    library: Uid,
    library_text: [16]u8,
    device_text: []const u8,
    out: *Io.Writer,
    code_random: ?u64,
    shown: ?cpace.Shown = null,
    sessions: [4]?struct { client: Uid, key: cpace.Key } = @splat(null),
    table: [slots]Slot = @splat(.{}),

    fn now(self: *Host) MonoNs {
        const ns = Io.Clock.awake.now(self.io).nanoseconds;
        return .from(@intCast(@max(ns, 0)));
    }

    fn take(self: *Host, from: Slot) ?Node {
        for (&self.table, 0..) |*s, i| {
            if (!s.used) {
                s.* = from;
                s.used = true;
                s.data = null;
                return @intCast(i);
            }
        }
        return null;
    }

    fn qidOf(self: *Host, s: *const Slot) p.Qid {
        return switch (s.kind) {
            .root, .lib, .library => .{ .type = p.qid_type.dir, .version = 0, .path = @backingInt(s.kind) + 1 },
            .device => .{ .type = p.qid_type.file, .version = 0, .path = 2 },
            .audio => blk: {
                const st = self.statAudio(s.rel()) orelse break :blk .{ .type = p.qid_type.file, .version = 0, .path = 0 };
                break :blk qidOfStat(st, s.rel());
            },
        };
    }

    /// The file or folder below the audio root, never through a link.
    fn statAudio(self: *Host, rel: []const u8) ?Io.File.Stat {
        if (rel.len == 0) return self.root.stat(self.io) catch |e| {
            if (e == error.Canceled) self.io.recancel();
            return null;
        };
        const st = self.root.statFile(self.io, rel, .{ .follow_symlinks = false }) catch |e| {
            if (e == error.Canceled) self.io.recancel();
            return null;
        };
        if (st.kind != .file and st.kind != .directory) return null;
        return st;
    }

    pub fn attach(self: *Host, aname: []const u8, _: Peer, _: Token) Answer(Attached) {
        if (aname.len != 0 and !std.mem.eql(u8, aname, &self.library_text)) return .{ .refused = .no_such_library };
        const slot: Slot = if (aname.len == 0) .{ .kind = .root } else .{ .kind = .library };
        const n = self.take(slot) orelse return .{ .refused = .out_of_memory };
        return .{ .done = .{ .node = n, .qid = self.qidOf(&self.table[n]) } };
    }

    pub fn walk(self: *Host, root: Node, from: Node, names: []const []const u8, qids: *[p.max_walk_names]p.Qid, _: Token) Answer(Walked) {
        const root_kind = self.table[root].kind;
        var at = self.table[from];
        at.data = null;
        for (names, 0..) |name, i| {
            if (!self.step(&at, name, root_kind)) {
                if (i == 0) return .{ .refused = if (!at.dir) .not_a_directory else .no_such_file };
                return .{ .done = .{ .count = @intCast(i), .node = from } };
            }
            qids[i] = self.qidOf(&at);
        }
        const n = self.take(at) orelse return .{ .refused = .out_of_memory };
        return .{ .done = .{ .count = @intCast(names.len), .node = n } };
    }

    /// One name walked from `at`, in place; false when it names nothing served.
    fn step(self: *Host, at: *Slot, name: []const u8, root_kind: Kind) bool {
        if (!at.dir) return false;
        if (std.mem.eql(u8, name, "..")) {
            if (at.kind == root_kind and at.path_len == 0) return true;
            switch (at.kind) {
                .root, .device => {},
                .lib => at.kind = .root,
                .library => at.kind = .lib,
                .audio => if (at.path_len == 0) {
                    at.kind = .library;
                } else {
                    at.path_len = @intCast(std.mem.lastIndexOfScalar(u8, at.rel(), '/') orelse 0);
                },
            }
            at.dir = true;
            return true;
        }
        if (name.len == 0 or name[0] == '.' or std.mem.indexOfScalar(u8, name, '/') != null) return false;
        switch (at.kind) {
            .root => if (std.mem.eql(u8, name, "device")) {
                at.* = .{ .kind = .device, .dir = false };
            } else if (std.mem.eql(u8, name, "lib")) {
                at.* = .{ .kind = .lib };
            } else return false,
            .lib => if (std.mem.eql(u8, name, &self.library_text)) {
                at.* = .{ .kind = .library };
            } else return false,
            .library => if (std.mem.eql(u8, name, "audio")) {
                at.* = .{ .kind = .audio };
            } else return false,
            .audio => {
                const sep: usize = if (at.path_len == 0) 0 else 1;
                if (at.path_len + sep + name.len > path_max) return false;
                var next = at.*;
                if (sep == 1) next.path[next.path_len] = '/';
                @memcpy(next.path[next.path_len + sep ..][0..name.len], name);
                next.path_len += @intCast(sep + name.len);
                const st = self.statAudio(next.rel()) orelse return false;
                next.dir = st.kind == .directory;
                at.* = next;
            },
            .device => return false,
        }
        return true;
    }

    pub fn stat(self: *Host, node: Node, text: []u8, _: Token) Answer(p.Stat) {
        const s = &self.table[node];
        return .{ .done = self.statOf(s, text) orelse return .{ .refused = .read_failed } };
    }

    fn nameOf(self: *Host, s: *const Slot) []const u8 {
        return switch (s.kind) {
            .root => "/",
            .device => "device",
            .lib => "lib",
            .library => &self.library_text,
            .audio => if (s.path_len == 0) "audio" else std.fs.path.basenamePosix(s.rel()),
        };
    }

    fn statOf(self: *Host, s: *const Slot, text: []u8) ?p.Stat {
        const name = self.nameOf(s);
        if (text.len < name.len) return null;
        @memcpy(text[0..name.len], name);
        var length: u64 = 0;
        var mtime: u32 = 0;
        if (s.kind == .device) length = self.device_text.len;
        if (s.kind == .audio) {
            const st = self.statAudio(s.rel()) orelse return null;
            if (!s.dir) length = st.size;
            mtime = secondsOf(st);
        }
        return .{
            .type = 0,
            .dev = 0,
            .qid = self.qidOf(s),
            .mode = if (s.dir) p.dm.dir | 0o555 else 0o444,
            .atime = mtime,
            .mtime = mtime,
            .length = length,
            .name = text[0..name.len],
            .uid = "",
            .gid = "",
            .muid = "",
        };
    }

    pub fn open(self: *Host, node: Node, mode: u8, _: Token) Answer(Opened) {
        if (mode & 3 != p.open_mode.read and mode & 3 != p.open_mode.exec) return .{ .refused = .read_only };
        const s = &self.table[node];
        if (s.data == null) s.data = self.load(s) catch |e| {
            if (e == error.Canceled) self.io.recancel();
            return .{ .refused = switch (e) {
                error.OutOfMemory => .out_of_memory,
                error.TooLong => .too_long,
                else => .read_failed,
            } };
        };
        return .{ .done = .{ .node = node, .qid = self.qidOf(s), .iounit = 0 } };
    }

    fn load(self: *Host, s: *const Slot) ![]u8 {
        if (s.kind == .device) return self.gpa.dupe(u8, self.device_text);
        if (s.kind == .audio and !s.dir) {
            return self.root.readFileAlloc(self.io, s.rel(), self.gpa, .limited(file_max)) catch |e| switch (e) {
                error.StreamTooLong => error.TooLong,
                error.OutOfMemory => error.OutOfMemory,
                error.Canceled => error.Canceled,
                else => error.ReadFailed,
            };
        }
        return self.listing(s);
    }

    /// A directory's entries, whole.
    fn listing(self: *Host, s: *const Slot) ![]u8 {
        var bytes: std.ArrayList(u8) = .empty;
        errdefer bytes.deinit(self.gpa);
        var children: [3]Slot = undefined;
        var fixed: []const Slot = &.{};
        switch (s.kind) {
            .root => {
                children[0] = .{ .kind = .device, .dir = false };
                children[1] = .{ .kind = .lib };
                fixed = children[0..2];
            },
            .lib => {
                children[0] = .{ .kind = .library };
                fixed = children[0..1];
            },
            .library => {
                children[0] = .{ .kind = .audio };
                fixed = children[0..1];
            },
            .audio => {
                var dir = if (s.path_len == 0)
                    try self.root.openDir(self.io, ".", .{ .iterate = true, .follow_symlinks = false })
                else
                    try self.root.openDir(self.io, s.rel(), .{ .iterate = true, .follow_symlinks = false });
                defer dir.close(self.io);
                var it = dir.iterate();
                while (try it.next(self.io)) |entry| {
                    if (entry.name.len == 0 or entry.name[0] == '.') continue;
                    if (entry.kind != .file and entry.kind != .directory) continue;
                    var child = s.*;
                    if (!self.step(&child, entry.name, .root)) continue;
                    try self.appendEntry(&bytes, &child);
                }
            },
            .device => unreachable,
        }
        for (fixed) |*c| try self.appendEntry(&bytes, c);
        return bytes.toOwnedSlice(self.gpa);
    }

    fn appendEntry(self: *Host, bytes: *std.ArrayList(u8), child: *const Slot) !void {
        var text: [256]u8 = undefined;
        const st = self.statOf(child, &text) orelse return;
        const room = try bytes.addManyAsSlice(self.gpa, dirent.size(st));
        _ = dirent.encode(room, st).?;
    }

    pub fn create(_: *Host, _: Node, _: []const u8, _: u32, _: u8, _: Token) Answer(Opened) {
        return .{ .refused = .read_only };
    }

    pub fn read(self: *Host, node: Node, offset: u64, into: []u8, _: Token) Answer(u32) {
        const s = &self.table[node];
        const data = s.data orelse return .{ .refused = .not_open };
        if (offset >= data.len) return .{ .done = 0 };
        const at: usize = @intCast(offset);
        if (s.dir) {
            const run = dirent.wholeEntries(data, at, into.len);
            @memcpy(into[0..run.len], run);
            return .{ .done = @intCast(run.len) };
        }
        const n = @min(into.len, data.len - at);
        @memcpy(into[0..n], data[at..][0..n]);
        return .{ .done = @intCast(n) };
    }

    pub fn write(_: *Host, _: Node, _: u64, _: []const u8, _: Token) Answer(u32) {
        return .{ .refused = .read_only };
    }

    pub fn remove(_: *Host, _: Node, _: Token) Answer(void) {
        return .{ .refused = .read_only };
    }

    /// The tree refuses Twstat: a file is committed by `ctl commit` only.
    pub fn wstat(_: *Host, _: Node, _: p.Stat, _: Token) Answer(void) {
        return .{ .refused = .read_only };
    }

    pub fn clunk(self: *Host, node: Node) void {
        const s = &self.table[node];
        if (s.data) |d| self.gpa.free(d);
        s.* = .{};
    }

    pub fn forget(_: *Host, _: Token) void {}

    pub fn pairing(self: *Host, client: Uid) ninep.server.Pairing {
        var random: [48]u8 = undefined;
        self.io.random(&random);
        const t = self.now();
        var session: ?cpace.Key = null;
        for (self.sessions) |s| if (s) |known| {
            if (known.client == client) session = known.key;
        };
        const live = if (self.shown) |s| s.tries_left > 0 and t.value() < s.expires.value() else false;
        if (!live and session == null) {
            var bits: [8]u8 = undefined;
            self.io.random(&bits);
            self.shown = cpace.Shown.issue(self.code_random orelse std.mem.readInt(u64, &bits, .little), t);
            self.out.print("pairing code {s}\n", .{&self.shown.?.code}) catch {};
            self.out.flush() catch {};
        }
        return .{
            .server = self.uid,
            .shown = if (self.shown) |*s| s else null,
            .session = session,
            .now = t,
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

/// Pair with a controller under the running server's UID. Both sides then retain
/// the same key, so the controller can resume into this server without another code.
pub fn pairPeer(host: *Host, options: PairOptions) !void {
    var transport: Transport = undefined;
    transport.init(host.io, try options.address.connect(host.io, .{ .mode = .stream }));
    defer transport.close();
    const tx = try host.gpa.alloc(u8, msize);
    defer host.gpa.free(tx);
    const rx = try host.gpa.alloc(u8, msize);
    defer host.gpa.free(rx);
    var client: Client = .init(&transport, tx, rx);
    try client.version();
    const begun = try client.beginPair(host.uid);
    var random: cpace.Random = undefined;
    host.io.random(&random);
    const paired = try client.finishPair(begun, host.uid, options.code, random);
    const root = try client.attach(host.uid, paired.afid, "");
    host.keepSession(begun.challenge.server, &paired.session);
    try client.clunk(root);
    try client.clunk(paired.afid);
}

const Token = if (available) ninep.server.Token else void;
const Peer = if (available) ninep.server.Peer else void;
fn Answer(comptime T: type) type {
    return if (available) ninep.server.Answer(T) else void;
}
const Attached = if (available) ninep.server.Attached(Host.Node) else void;
const Walked = if (available) ninep.server.Walked(Host.Node) else void;
const Opened = if (available) ninep.server.Opened(Host.Node) else void;

fn secondsOf(st: Io.File.Stat) u32 {
    const s = @divFloor(st.mtime.nanoseconds, std.time.ns_per_s);
    return @intCast(std.math.clamp(s, 0, std.math.maxInt(u32)));
}

fn qidOfStat(st: Io.File.Stat, rel: []const u8) p.Qid {
    return .{
        .type = if (st.kind == .directory) p.qid_type.dir else p.qid_type.file,
        // a change of the file's time is a new version, as a row compares it
        .version = secondsOf(st),
        .path = std.hash.XxHash64.hash(0, rel) | (1 << 63),
    };
}

/// Serves until the process is stopped, one connection at a time.
pub fn serve(io: Io, gpa: std.mem.Allocator, options: Options, out: *Io.Writer, log: *Io.Writer) !void {
    if (!available) return error.NoServerMachine;
    if (!Advertisement.validName(options.name)) return error.BadName;
    if (options.advertise != null and !options.listen_any) return error.AdvertisementNeedsNetwork;

    var root = Io.Dir.cwd().openDir(io, options.root, .{ .iterate = true }) catch return error.NoRoot;
    defer root.close(io);
    var real_buffer: [4096]u8 = undefined;
    const real_len = root.realPath(io, &real_buffer) catch return error.NoRoot;
    const real = real_buffer[0..real_len];

    var uid_bits: [8]u8 = undefined;
    io.random(&uid_bits);
    const uid: Uid = .from(std.mem.readInt(u64, &uid_bits, .little));
    // stable for a folder, so a deck pointed at it keeps the same path across restarts
    const library: Uid = .from(std.hash.XxHash64.hash(0, real));
    var library_text: [16]u8 = undefined;
    _ = std.fmt.bufPrint(&library_text, "{x:0>16}", .{library.value()}) catch unreachable;

    var device_buffer: [256]u8 = undefined;
    const device_text = try std.fmt.bufPrint(&device_buffer, "uid {x:0>16}\nkind desktop\nname {s}\nprogram zlktr serve\ntree 0\n", .{ uid.value(), options.name });

    var host: Host = .{
        .io = io,
        .gpa = gpa,
        .root = root,
        .uid = uid,
        .library = library,
        .library_text = library_text,
        .device_text = device_text,
        .out = out,
        .code_random = options.code_random,
    };

    const in = try gpa.alloc(u8, msize);
    defer gpa.free(in);
    const reply = try gpa.alloc(u8, msize);
    defer gpa.free(reply);

    const address: Io.net.IpAddress = if (options.listen_any) .{ .ip4 = .unspecified(options.port) } else .{ .ip4 = .loopback(options.port) };
    var listener = try address.listen(io, .{ .reuse_address = true });
    defer listener.deinit(io);

    if (options.pair) |peer| {
        try pairPeer(&host, peer);
        try log.writeAll("zlktr serve: controller paired; its return connection can resume without another code\n");
        try log.flush();
    }

    try out.print("listening {s}:{d}\nlibrary {s}\nroot {s}\n", .{ if (options.listen_any) "0.0.0.0" else "127.0.0.1", options.port, &library_text, real });
    try out.flush();
    try log.print("zlktr serve: UNSEALED, development only; a pairing code is issued at a Tauth that finds none live\n", .{});
    try log.flush();

    if (options.advertise) |a| {
        const advertisement = try Advertisement.init(uid, listener.socket.address.getPort(), a.address, options.name);
        const Result = union(enum) { discovery: anyerror!void, connections: anyerror!void };
        var results: [2]Result = undefined;
        var tasks: Io.Select(Result) = .init(io, &results);
        defer tasks.cancelDiscard();
        try log.writeAll("zlktr serve: announcing _zlktr._tcp on the selected interface\n");
        try log.flush();
        try tasks.concurrent(.discovery, Advertisement.run, .{ &advertisement, io, a.socket });
        try tasks.concurrent(.connections, serveConnections, .{ io, &host, &listener, options, in, reply, log });
        switch (try tasks.await()) {
            .discovery => |result| try result,
            .connections => |result| try result,
        }
    } else try serveConnections(io, &host, &listener, options, in, reply, log);
}

fn serveConnections(io: Io, host: *Host, listener: *Io.net.Server, options: Options, in: []u8, reply: []u8, log: *Io.Writer) anyerror!void {
    const Machine = ninep.server.Server(Host, .{ .fids = 32, .pending = 3 });

    var served: u32 = 0;
    while (options.connections == null or served < options.connections.?) : (served += 1) {
        const stream = try listener.accept(io);
        var transport: Transport = undefined;
        transport.init(io, stream);
        defer transport.close();
        var machine: Machine = .init(msize);
        defer {
            machine.reset(host);
            // Host resources are connection-local; reclaim even slots no longer
            // named by a fid (the recovered readiness probes cover that case).
            for (host.table, 0..) |s, i| if (s.used) host.clunk(@intCast(i));
        }
        try log.print("zlktr serve: connection\n", .{});
        try log.flush();
        while (true) {
            const message = transport.readMessage(in, msize) catch |e| {
                if (e == error.Canceled) return e;
                break;
            };
            if (options.trace) try traceLine(log, "<-", message);
            switch (machine.answer(host, message, reply)) {
                .reply => |bytes| {
                    if (options.trace) try traceLine(log, "->", bytes);
                    transport.writeMessage(bytes) catch |e| {
                        if (e == error.Canceled) return e;
                        break;
                    };
                },
                .pending => {}, // every answer is at once: files are read whole at open
                .drop => break,
            }
        }
        try log.print("zlktr serve: connection closed\n", .{});
        try log.flush();
    }
}

fn traceLine(log: *Io.Writer, arrow: []const u8, bytes: []const u8) !void {
    const t = if (bytes.len > 4) p.Type.fromNumber(bytes[4]) else null;
    try log.print("zlktr serve: {s} {s} ({d} bytes)\n", .{ arrow, if (t) |k| @tagName(k) else "?", bytes.len });
    try log.flush();
}
