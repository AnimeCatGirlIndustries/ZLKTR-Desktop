//! `zlktr serve`: the desktop serving a folder of audio to controllers over 9P, read-only.
//!
//!     /device                         text: uid, kind, name, program, tree version
//!     /lib/                           one library
//!     /lib/<uid>/audio/<path>         the folder's files and folders, read-only
//!
//! Every connection is a task of its own (`Server.zig`) over zlktr-core's server link, with
//! its own fids and nodes. Nothing that touches the disk is done while a request is being
//! answered: a walk's stats, a stat, an open and a file's read are each a task, and the
//! request is answered when its task finishes, in whatever order they finish. A file is
//! read at the offset asked, through the handle its open made; nothing of it is held in
//! memory. A folder's entries are held while it is open. Dot names and links are not
//! served.
//!
//! A pairing code is issued at an unknown peer's `Tauth` and printed as
//! `pairing code NNNNNN`. Sealed from `Tattach` on by zlktr-core's link.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Server = @import("Server.zig");
const Remote = @import("Remote.zig");
const Discovery = @import("Discovery.zig");
const Log = @import("Log.zig");

const ninep = core.ninep;
const p = ninep.protocol;
const cpace = ninep.pairing;
const server = ninep.server;
const Uid = core.ids.Uid;
const MonoNs = core.units.MonoNs;

/// The most offered. A deck asks 64 KiB; more bought nothing when it was read on the unit
/// (zlktr-core's docs/ninep-plan.md, Readings).
pub const msize: u32 = 128 * 1024;
/// A connection's fids, and the requests answered later at once: more than a deck keeps
/// outstanding, so none of its is refused for room.
const capacity: server.Capacity = .{ .fids = 32, .pending = 8 };
/// Nodes one connection may hold: walked or opened files.
const slots = 64;
const path_max = 1024;
/// Connections served at once; one more is closed as it is accepted.
pub const connections_most = 8;
/// The `device` record's room: its fixed fields, a name of 32 bytes and the program.
const device_most = 128;

pub const Options = struct {
    root: []const u8,
    /// 0 for any free port: `ready` says which.
    port: u16 = 5640,
    /// Listen on every interface, not only loopback.
    listen_any: bool = false,
    trace: bool = false,
    /// Stop after this many connections, each served to its end; null serves until
    /// stopped. For tests.
    connections: ?u32 = null,
    /// The random bits every code is made from; null draws them. For tests.
    code_random: ?u64 = null,
    name: []const u8 = "zlktr desktop",
    /// Pair as this server's identity, retaining the key for the peer's connection back.
    pair: ?PairOptions = null,
    /// Discovery owns and retries its sockets without restarting this server.
    advertise: ?Discovery.Options = null,
    /// Called for each connection accepted: the platform's socket options (keep-alive, so
    /// a peer that vanished is let go).
    accepted: ?*const fn (Io.net.Stream) void = null,
    /// Set once the server listens, with the port it has.
    ready: ?*Ready = null,
};

pub const Ready = struct {
    event: Io.Event = .unset,
    port: u16 = 0,
};

pub const PairOptions = struct {
    address: Io.net.IpAddress,
    code: []const u8,
};

/// What every connection shares: the folder, this device, and pairing's state under a lock.
pub const Shared = struct {
    io: Io,
    gpa: std.mem.Allocator,
    root: Io.Dir,
    uid: Uid,
    library_text: [16]u8,
    /// The name the `device` record gives: the one discovery announces.
    name: []const u8,
    out: *Io.Writer,
    log: *Log,
    code_random: ?u64,
    mutex: Io.Mutex = .init,
    /// The code shown and the keys kept, under `mutex`: zlktr-core's table.
    pairs: ninep.pairs.Pairs(4) = .{},
    /// Connections being served.
    live: u32 = 0,

    /// The tree's `device` file: core's `Device` record, made when asked so that it says
    /// the connections this server would take now (docs/spec/tree.md, `device`). The tree
    /// versions nothing yet and takes no rows, as the deck's says.
    fn device(self: *Shared, buffer: []u8) []const u8 {
        self.mutex.lockUncancelable(self.io);
        const free: u8 = @intCast(connections_most -| self.live);
        self.mutex.unlock(self.io);
        const d: core.model.device.Device = .{
            .uid = self.uid,
            .kind = .desktop,
            .name = self.name,
            .program = "zlktr serve",
            .tree_version = 0,
            .schema_version = 0,
            .batch_rows = 0,
            .changes_rows = 0,
            .write_ahead_ms = 0,
            .connections_free = free,
        };
        return d.encode(buffer) catch unreachable; // `device_most` holds a name of 32 bytes and the program
    }

    fn now(self: *Shared) MonoNs {
        const ns = Io.Clock.awake.now(self.io).nanoseconds;
        return .from(@intCast(@max(ns, 0)));
    }

    /// What pairing needs for one client: a code issued, and printed, when none is live
    /// and no key is held for the client.
    fn pairing(self: *Shared, client: Uid) server.Pairing {
        var random: [48]u8 = undefined;
        self.io.random(&random);
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const t = self.now();
        self.pairs.settle(t);
        if (!self.pairs.showing() and self.pairs.keyFor(client) == null) {
            var bits: [8]u8 = undefined;
            self.io.random(&bits);
            self.pairs.pair(self.code_random orelse std.mem.readInt(u64, &bits, .little), t);
            const code = self.pairs.code().?;
            self.out.print("pairing code {s}\n", .{&code}) catch {};
            self.out.flush() catch {};
        }
        return self.pairs.forServer(self.uid, client, t, random);
    }

    /// What a connection's response by the code came to, applied to the code itself under
    /// the lock every connection shares: a try taken, or the code spent and its key kept.
    /// False when an acceptance does not stand, the code having changed since the offer.
    fn judged(self: *Shared, j: server.Judged) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.pairs.judged(j);
    }

    /// A key this server was given when it paired outward, as a client: kept for the peer
    /// to resume into this server with.
    pub fn keepSession(self: *Shared, peer: Uid, key: *const cpace.Key) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.pairs.keep(peer, key);
    }
};

const Kind = enum(u8) { root, device, lib, library, audio };

/// A node a fid holds: where it is in the tree, and what its open made.
const Slot = struct {
    used: bool = false,
    kind: Kind = .root,
    dir: bool = true,
    /// Below the folder, for `.audio`; empty for the folder itself.
    path_len: u16 = 0,
    path: [path_max]u8 = undefined,
    /// An opened file's handle.
    file: ?Io.File = null,
    /// An opened folder's entries, as a read gives them.
    listing: ?[]u8 = null,
    /// Tasks at work on it; let go when they are done, if it was clunked meanwhile.
    busy: u8 = 0,
    doomed: bool = false,

    fn rel(self: *const Slot) []const u8 {
        return self.path[0..self.path_len];
    }
};

/// One connection's tree: its nodes, and the tasks that answer for the disk.
pub const Host = struct {
    pub const Node = u16;
    pub const Conn = Server.Connection(Host, capacity, msize);

    /// The two places an attach gives. They are no entry of the table, so a fid that
    /// outlives the attach's own still names its root.
    const tree_root: Node = 0xFFFF;
    const library_root: Node = 0xFFFE;
    const tree_slot: Slot = .{ .used = true, .kind = .root };
    const library_slot: Slot = .{ .used = true, .kind = .library };

    /// A walk whose names the disk must confirm.
    const Walk = struct {
        /// The names asked, and those whose text led somewhere.
        asked: u8,
        names: u8,
        /// Each name's path's length, the path in the job's piece at `i * path_max`; 0 for
        /// a name of the tree's own, whose qid is known.
        lens: [p.max_walk_names]u16,
        qids: [p.max_walk_names]p.Qid,
        /// Where the machine wants them.
        out: *[p.max_walk_names]p.Qid,
        final_kind: Kind,
        /// Names walked, and whether the last the disk was asked about is a folder: the
        /// task's answer.
        count: u8 = 0,
        final_dir: bool = true,
    };

    const Job = struct {
        state: enum { free, running, cancelled } = .free,
        token: server.Token = undefined,
        /// The node it works on; none for a walk.
        slot: ?Node = null,
        what: union(enum) {
            walk: Walk,
            stat: struct { text: []u8, facts: ?Io.File.Stat = null },
            open: struct { file: ?Io.File = null, listing: ?[]u8 = null, facts: ?Io.File.Stat = null, refused: core.Refusal = .read_failed },
            read: struct { offset: u64, into: []u8, n: ?u32 = null },
        } = undefined,
    };

    /// A job's piece of the scratch: a read's bytes before they are the reply's, or a
    /// walk's paths.
    pub const piece_bytes = @max(msize, p.max_walk_names * path_max);
    pub const scratch_bytes = @as(usize, capacity.pending) * piece_bytes;

    shared: *Shared,
    conn: *Conn,
    workers: Io.Group,
    table: [slots]Slot,
    jobs: [capacity.pending]Job,
    scratch: []u8,

    /// In place. `scratch` is `scratch_bytes` long.
    pub fn init(self: *Host, shared: *Shared, conn: *Conn, scratch: []u8) void {
        self.shared = shared;
        self.conn = conn;
        self.workers = .init;
        for (&self.table) |*s| {
            s.used = false;
            s.file = null;
            s.listing = null;
            s.busy = 0;
            s.doomed = false;
        }
        for (&self.jobs) |*j| j.state = .free;
        self.scratch = scratch;
    }

    /// After the connection is over: its tasks ended and waited for, every node let go.
    pub fn deinit(self: *Host) void {
        self.workers.cancel(self.shared.io);
        for (&self.table) |*s| if (s.used) self.release(s);
    }

    fn piece(self: *Host, job: usize) []u8 {
        return self.scratch[job * piece_bytes ..][0..piece_bytes];
    }

    fn slot(self: *Host, node: Node) *const Slot {
        return switch (node) {
            tree_root => &tree_slot,
            library_root => &library_slot,
            else => &self.table[node],
        };
    }

    fn take(self: *Host, from: *const Slot) ?Node {
        for (&self.table, 0..) |*s, i| {
            if (!s.used) {
                s.* = .{ .used = true, .kind = from.kind, .dir = from.dir, .path_len = from.path_len };
                @memcpy(s.path[0..from.path_len], from.rel());
                return @intCast(i);
            }
        }
        return null;
    }

    fn release(self: *Host, s: *Slot) void {
        if (s.file) |f| f.close(self.shared.io);
        if (s.listing) |l| self.shared.gpa.free(l);
        s.* = .{};
    }

    // ---- what is answered at once: the tree's own names

    /// The qid of a name of the tree's own; the folder itself is one, whatever its time.
    fn fixedQid(kind: Kind) p.Qid {
        return .{ .type = if (kind == .device) p.qid_type.file else p.qid_type.dir, .version = 0, .path = @as(u64, @backingInt(kind)) + 1 };
    }

    fn fixedName(self: *Host, kind: Kind) []const u8 {
        return switch (kind) {
            .root => "/",
            .device => "device",
            .lib => "lib",
            .library => &self.shared.library_text,
            .audio => "audio",
        };
    }

    fn fixedStat(self: *Host, kind: Kind, text: []u8) ?p.Stat {
        const name = self.fixedName(kind);
        if (text.len < name.len) return null;
        @memcpy(text[0..name.len], name);
        const dir = kind != .device;
        return .{
            .type = 0,
            .dev = 0,
            .qid = fixedQid(kind),
            .mode = if (dir) p.dm.dir | 0o555 else 0o444,
            .atime = 0,
            .mtime = 0,
            .length = if (dir) 0 else blk: {
                var record: [device_most]u8 = undefined;
                break :blk self.shared.device(&record).len;
            },
            .name = text[0..name.len],
            .uid = "",
            .gid = "",
            .muid = "",
        };
    }

    /// The entries of a directory of the tree's own.
    fn fixedListing(self: *Host, kind: Kind, buffer: []u8) []const u8 {
        const children: []const Kind = switch (kind) {
            .root => &.{ .device, .lib },
            .lib => &.{.library},
            .library => &.{.audio},
            .device, .audio => &.{},
        };
        var at: usize = 0;
        for (children) |child| {
            var text: [16]u8 = undefined;
            const st = self.fixedStat(child, &text) orelse continue;
            at += (ninep.codec.encodeStat(buffer[at..], st) catch break).len;
        }
        return buffer[0..at];
    }

    /// One name walked from `at`, in place, by its text alone: false when it names nothing
    /// the tree could hold. Whether a name under the folder is there is the disk's to say.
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
        if (name.len == 0 or name[0] == '.' or std.mem.indexOfScalar(u8, name, '/') != null or std.mem.indexOfScalar(u8, name, 0) != null) return false;
        switch (at.kind) {
            .root => if (std.mem.eql(u8, name, "device")) {
                at.kind = .device;
                at.dir = false;
            } else if (std.mem.eql(u8, name, "lib")) {
                at.kind = .lib;
            } else return false,
            .lib => if (std.mem.eql(u8, name, &self.shared.library_text)) {
                at.kind = .library;
            } else return false,
            .library => if (std.mem.eql(u8, name, "audio")) {
                at.kind = .audio;
                at.path_len = 0;
            } else return false,
            .audio => {
                const sep: usize = if (at.path_len == 0) 0 else 1;
                if (at.path_len + sep + name.len > path_max) return false;
                if (sep == 1) at.path[at.path_len] = '/';
                @memcpy(at.path[at.path_len + sep ..][0..name.len], name);
                at.path_len += @intCast(sep + name.len);
            },
            .device => return false,
        }
        return true;
    }

    // ---- the host's functions, called with the connection's lock held

    pub fn attach(self: *Host, aname: []const u8, _: server.Peer, _: server.Token) server.Answer(server.Attached(Node)) {
        if (aname.len == 0) return .{ .done = .{ .node = tree_root, .qid = fixedQid(.root) } };
        if (!std.mem.eql(u8, aname, &self.shared.library_text)) return .{ .refused = .no_such_library };
        return .{ .done = .{ .node = library_root, .qid = fixedQid(.library) } };
    }

    pub fn walk(self: *Host, root: Node, from: Node, names: []const []const u8, qids: *[p.max_walk_names]p.Qid, token: server.Token) server.Answer(server.Walked(Node)) {
        const root_kind = self.slot(root).kind;
        const begin = self.slot(from);
        var at: Slot = .{ .used = true, .kind = begin.kind, .dir = begin.dir, .path_len = begin.path_len };
        @memcpy(at.path[0..begin.path_len], begin.rel());

        // the names' text first: where each leads, and which the disk must be asked about
        const index = self.freeJob() orelse return .{ .refused = .busy };
        const paths = self.piece(index);
        var plan: Walk = .{ .asked = @intCast(names.len), .names = 0, .lens = @splat(0), .qids = undefined, .out = qids, .final_kind = at.kind };
        var asks_disk = false;
        for (names, 0..) |name, i| {
            if (!self.step(&at, name, root_kind)) {
                if (asks_disk) break; // the names before it are the disk's to confirm
                if (i == 0) return .{ .refused = if (!at.dir) .not_a_directory else .no_such_file };
                @memcpy(qids[0..i], plan.qids[0..i]);
                return .{ .done = .{ .count = @intCast(i), .node = from } };
            }
            if (at.kind == .audio and at.path_len != 0) {
                asks_disk = true;
                plan.lens[i] = at.path_len;
                @memcpy(paths[i * path_max ..][0..at.path_len], at.rel());
            } else {
                plan.qids[i] = fixedQid(at.kind);
            }
            plan.names = @intCast(i + 1);
            plan.final_kind = at.kind;
        }
        if (!asks_disk) {
            @memcpy(qids[0..names.len], plan.qids[0..names.len]);
            const n = self.take(&at) orelse return .{ .refused = .out_of_memory };
            return .{ .done = .{ .count = @intCast(names.len), .node = n } };
        }
        return if (self.start(index, token, null, .{ .walk = plan })) .pending else .{ .refused = .busy };
    }

    pub fn stat(self: *Host, node: Node, text: []u8, token: server.Token) server.Answer(p.Stat) {
        const s = self.slot(node);
        if (s.kind != .audio or s.path_len == 0) return .{ .done = self.fixedStat(s.kind, text) orelse return .{ .refused = .read_failed } };
        const index = self.freeJob() orelse return .{ .refused = .busy };
        return if (self.start(index, token, node, .{ .stat = .{ .text = text } })) .pending else .{ .refused = .busy };
    }

    pub fn open(self: *Host, node: Node, mode: u8, token: server.Token) server.Answer(server.Opened(Node)) {
        // to read, and nothing else: no truncation, no removal at its close
        if (mode != p.open_mode.read and mode != p.open_mode.exec) return .{ .refused = .read_only };
        const s = self.slot(node);
        if (s.kind != .audio) return .{ .done = .{ .node = node, .qid = fixedQid(s.kind), .iounit = 0 } };
        const index = self.freeJob() orelse return .{ .refused = .busy };
        return if (self.start(index, token, node, .{ .open = .{} })) .pending else .{ .refused = .busy };
    }

    pub fn create(_: *Host, _: Node, _: []const u8, _: u32, _: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        return .{ .refused = .read_only };
    }

    pub fn read(self: *Host, node: Node, offset: u64, into: []u8, token: server.Token) server.Answer(u32) {
        const s = self.slot(node);
        var fixed: [512]u8 = undefined;
        const listing: []const u8 = switch (s.kind) {
            .device => {
                var record: [device_most]u8 = undefined;
                const text = self.shared.device(&record);
                if (offset >= text.len) return .{ .done = 0 };
                const at: usize = @intCast(offset);
                const n = @min(into.len, text.len - at);
                @memcpy(into[0..n], text[at..][0..n]);
                return .{ .done = @intCast(n) };
            },
            .root, .lib, .library => self.fixedListing(s.kind, &fixed),
            .audio => if (s.dir) s.listing orelse return .{ .refused = .not_open } else {
                if (s.file == null) return .{ .refused = .not_open };
                const index = self.freeJob() orelse return .{ .refused = .busy };
                return if (self.start(index, token, node, .{ .read = .{ .offset = offset, .into = into } })) .pending else .{ .refused = .busy };
            },
        };
        const run = ninep.codec.wholeStats(listing, offset, into.len);
        @memcpy(into[0..run.len], run);
        return .{ .done = @intCast(run.len) };
    }

    pub fn write(_: *Host, _: Node, _: u64, _: []const u8, _: server.Token) server.Answer(u32) {
        return .{ .refused = .read_only };
    }

    pub fn remove(_: *Host, _: Node, _: server.Token) server.Answer(void) {
        return .{ .refused = .read_only };
    }

    /// The tree refuses Twstat: a file is committed by `ctl commit` only.
    pub fn wstat(_: *Host, _: Node, _: p.Stat, _: server.Token) server.Answer(void) {
        return .{ .refused = .read_only };
    }

    pub fn clunk(self: *Host, node: Node) void {
        if (node == tree_root or node == library_root) return;
        const s = &self.table[node];
        if (!s.used) return;
        // a task still reads through its handle: let go when it is done
        if (s.busy != 0) {
            s.doomed = true;
        } else self.release(s);
    }

    pub fn forget(self: *Host, token: server.Token) void {
        for (&self.jobs) |*j| {
            if (j.state == .running and j.token.slot == token.slot and j.token.generation == token.generation) j.state = .cancelled;
        }
    }

    pub fn pairing(self: *Host, client: Uid) server.Pairing {
        return self.shared.pairing(client);
    }

    pub fn judged(self: *Host, j: server.Judged) bool {
        return self.shared.judged(j);
    }

    // ---- the tasks

    fn freeJob(self: *Host) ?usize {
        for (&self.jobs, 0..) |*j, i| if (j.state == .free) return i;
        return null;
    }

    /// A task begun for a request, which is answered when it finishes. False when no task
    /// can be had: the request is refused.
    fn start(self: *Host, index: usize, token: server.Token, node: ?Node, what: @FieldType(Job, "what")) bool {
        const job = &self.jobs[index];
        job.* = .{ .state = .running, .token = token, .slot = node, .what = what };
        if (node) |n| self.table[n].busy += 1;
        self.workers.concurrent(self.shared.io, work, .{ self, index }) catch {
            if (node) |n| self.table[n].busy -= 1;
            job.state = .free;
            return false;
        };
        return true;
    }

    /// A job's task: the disk asked with nothing locked, then the request answered with the
    /// connection's lock held. What it reads meanwhile is its own: the job, its piece of
    /// the scratch, and its node's path and handle, which stay while the node is busy.
    fn work(self: *Host, index: usize) void {
        const io = self.shared.io;
        const job = &self.jobs[index];
        const scratch = self.piece(index);
        switch (job.what) {
            .walk => |*w| self.walkDisk(w, scratch),
            .stat => |*st| st.facts = self.facts(&self.table[job.slot.?]),
            .open => |*o| self.openDisk(&self.table[job.slot.?], o),
            .read => |*r| {
                const want = @min(r.into.len, scratch.len);
                r.n = if (self.table[job.slot.?].file.?.readPositionalAll(io, scratch[0..want], r.offset)) |n| @intCast(n) else |_| null;
            },
        }

        self.conn.lock();
        defer self.conn.unlock();
        const live = job.state == .running;
        const held: ?*Slot = if (job.slot) |n| &self.table[n] else null;
        if (held) |s| s.busy -= 1;
        const gone = if (held) |s| s.doomed else false;
        const done: ?Conn.Link.Done = if (live and !gone) self.answer(job, scratch) else none: {
            self.discard(job);
            break :none null;
        };
        const token = job.token;
        job.state = .free;
        if (held) |s| if (s.doomed and s.busy == 0) self.release(s);
        if (done) |d| self.conn.complete(token, d);
    }

    /// What a finished job answers, and what it leaves on its node.
    fn answer(self: *Host, job: *Job, scratch: []u8) Conn.Link.Done {
        switch (job.what) {
            .walk => |*w| {
                @memcpy(w.out[0..w.count], w.qids[0..w.count]);
                if (w.count != w.asked) return .{ .walked = .{ .count = w.count, .node = 0 } };
                const last: usize = w.asked - 1;
                var at: Slot = .{
                    .used = true,
                    .kind = w.final_kind,
                    .dir = if (w.lens[last] != 0) w.final_dir else w.final_kind != .device,
                    .path_len = w.lens[last],
                };
                @memcpy(at.path[0..at.path_len], scratch[last * path_max ..][0..at.path_len]);
                const n = self.take(&at) orelse return .{ .refused = .out_of_memory };
                return .{ .walked = .{ .count = w.count, .node = n } };
            },
            .stat => |st| {
                const s = &self.table[job.slot.?];
                const found = st.facts orelse return .{ .refused = .read_failed };
                const name = std.fs.path.basenamePosix(s.rel());
                if (st.text.len < name.len) return .{ .refused = .read_failed };
                @memcpy(st.text[0..name.len], name);
                return .{ .stat = statFrom(found, st.text[0..name.len], qidPath(s.rel())) };
            },
            .open => |*o| {
                const s = &self.table[job.slot.?];
                const found = o.facts orelse {
                    self.discard(job);
                    return .{ .refused = o.refused };
                };
                s.file = o.file;
                s.listing = o.listing;
                const qid = if (s.path_len == 0) fixedQid(.audio) else statFrom(found, "", qidPath(s.rel())).qid;
                return .{ .opened = .{ .node = job.slot.?, .qid = qid, .iounit = 0 } };
            },
            .read => |r| {
                const n = r.n orelse return .{ .refused = .read_failed };
                @memcpy(r.into[0..n], scratch[0..n]);
                return .{ .read = n };
            },
        }
    }

    /// What a job made that nobody takes: its request was given up, or its node clunked.
    fn discard(self: *Host, job: *Job) void {
        switch (job.what) {
            .open => |*o| {
                if (o.file) |f| f.close(self.shared.io);
                if (o.listing) |l| self.shared.gpa.free(l);
                o.file = null;
                o.listing = null;
            },
            .walk, .stat, .read => {},
        }
    }

    /// A file or a folder under the root, never through a link; null for anything else.
    fn statNoFollow(self: *Host, rel: []const u8) ?Io.File.Stat {
        const st = self.shared.root.statFile(self.shared.io, rel, .{ .follow_symlinks = false }) catch return null;
        if (st.kind != .file and st.kind != .directory) return null;
        return st;
    }

    /// A node's facts now: through its handle when it is open.
    fn facts(self: *Host, s: *const Slot) ?Io.File.Stat {
        const io = self.shared.io;
        if (s.file) |f| return f.stat(io) catch null;
        if (s.path_len == 0) return self.shared.root.stat(io) catch null;
        return self.statNoFollow(s.rel());
    }

    /// Each name the plan left to the disk, in order: its qid, until one is not there or a
    /// name follows a file.
    fn walkDisk(self: *Host, w: *Walk, paths: []const u8) void {
        for (0..w.names) |i| {
            if (w.lens[i] != 0) {
                const rel = paths[i * path_max ..][0..w.lens[i]];
                const st = self.statNoFollow(rel) orelse return;
                w.qids[i] = statFrom(st, "", qidPath(rel)).qid;
                w.final_dir = st.kind == .directory;
                w.count = @intCast(i + 1);
                if (st.kind != .directory and i + 1 < w.names) return;
            } else w.count = @intCast(i + 1);
        }
    }

    /// A file opened to read, or a folder's entries made. A file is the one its path named
    /// without following a link, checked again on the handle.
    fn openDisk(self: *Host, s: *const Slot, o: anytype) void {
        const io = self.shared.io;
        if (s.dir) {
            o.listing = self.list(s) catch |e| {
                if (e == error.OutOfMemory) o.refused = .out_of_memory;
                return;
            };
            o.facts = self.facts(s);
            return;
        }
        const before = self.statNoFollow(s.rel()) orelse {
            o.refused = .no_such_file;
            return;
        };
        if (before.kind != .file) return;
        const file = self.shared.root.openFile(io, s.rel(), .{}) catch return;
        const after = file.stat(io) catch {
            file.close(io);
            return;
        };
        if (after.kind != .file or after.inode != before.inode) {
            file.close(io);
            return;
        }
        o.file = file;
        o.facts = after;
    }

    /// A folder's entries, as a directory's read gives them: one stat an entry.
    fn list(self: *Host, s: *const Slot) ![]u8 {
        const io = self.shared.io;
        const gpa = self.shared.gpa;
        var dir = try self.shared.root.openDir(io, if (s.path_len == 0) "." else s.rel(), .{ .iterate = true, .follow_symlinks = false });
        defer dir.close(io);
        var bytes: std.ArrayList(u8) = .empty;
        errdefer bytes.deinit(gpa);
        var it = dir.iterate();
        while (try it.next(io)) |entry| {
            if (entry.name.len == 0 or entry.name[0] == '.') continue;
            if (s.path_len + 1 + entry.name.len > path_max) continue;
            const st = dir.statFile(io, entry.name, .{ .follow_symlinks = false }) catch continue;
            if (st.kind != .file and st.kind != .directory) continue;
            var hash = std.hash.XxHash64.init(0);
            if (s.path_len != 0) {
                hash.update(s.rel());
                hash.update("/");
            }
            hash.update(entry.name);
            try bytes.ensureUnusedCapacity(gpa, p.stat_fixed_bytes + entry.name.len);
            // a name 9P's text cannot carry is not listed
            const wrote = ninep.codec.encodeStat(bytes.unusedCapacitySlice(), statFrom(st, entry.name, hash.final() | (1 << 63))) catch continue;
            bytes.items.len += wrote.len;
        }
        return bytes.toOwnedSlice(gpa);
    }
};

/// A path's own number among qids: the same for a name however it is reached.
fn qidPath(rel: []const u8) u64 {
    return std.hash.XxHash64.hash(0, rel) | (1 << 63);
}

fn secondsOf(st: Io.File.Stat) u32 {
    const s = @divFloor(st.mtime.nanoseconds, std.time.ns_per_s);
    return @intCast(std.math.clamp(s, 0, std.math.maxInt(u32)));
}

/// A file's or a folder's stat as 9P carries it. A change of its time is a new version,
/// as a row compares it.
fn statFrom(st: Io.File.Stat, name: []const u8, qid_path: u64) p.Stat {
    const dir = st.kind == .directory;
    const seconds = secondsOf(st);
    return .{
        .type = 0,
        .dev = 0,
        .qid = .{ .type = if (dir) p.qid_type.dir else p.qid_type.file, .version = seconds, .path = qid_path },
        .mode = if (dir) p.dm.dir | 0o555 else 0o444,
        .atime = seconds,
        .mtime = seconds,
        .length = if (dir) 0 else st.size,
        .name = name,
        .uid = "",
        .gid = "",
        .muid = "",
    };
}

/// Pair with a controller under the running server's uid: the controller shows the code.
/// Both then hold one key, so the controller resumes into this server with no code.
pub fn pairPeer(shared: *Shared, options: PairOptions) !void {
    var remote = try Remote.init(shared.io, shared.gpa, try options.address.connect(shared.io, .{ .mode = .stream }));
    defer remote.deinit();
    var random: [32]u8 = undefined;
    shared.io.random(&random);
    const session = try remote.open(shared.uid, "", .{ .code = options.code }, random, Remote.msize, null);
    shared.keepSession(session.server, &session.key);
}

/// One connection being served: its link, its tree, and the memory of both.
const Served = struct {
    shared: *Shared,
    conn: Host.Conn,
    host: Host,
    scratch: []u8,

    fn create(shared: *Shared, stream: Io.net.Stream, trace: bool) !*Served {
        const self = try shared.gpa.create(Served);
        errdefer shared.gpa.destroy(self);
        self.scratch = try shared.gpa.alloc(u8, Host.scratch_bytes);
        self.shared = shared;
        self.conn.init(shared.io, stream, &self.host, if (trace) shared.log else null);
        self.host.init(shared, &self.conn, self.scratch);
        return self;
    }

    /// The connection's task, to its end.
    fn run(self: *Served) void {
        const shared = self.shared;
        shared.log.print("zlktr serve: connection\n", .{}) catch {};
        self.conn.run();
        self.host.deinit();
        self.conn.stream.close(shared.io);
        shared.gpa.free(self.scratch);
        shared.gpa.destroy(self);
        shared.mutex.lockUncancelable(shared.io);
        shared.live -= 1;
        shared.mutex.unlock(shared.io);
        shared.log.print("zlktr serve: connection closed\n", .{}) catch {};
    }
};

/// Serves until the process is stopped.
pub fn serve(io: Io, gpa: std.mem.Allocator, options: Options, out: *Io.Writer, log_writer: *Io.Writer) !void {
    if (!core.discovery.nameOk(options.name)) return error.BadName;
    if (options.advertise != null and !options.listen_any) return error.AdvertisementNeedsNetwork;
    var shared_log: Log = .{ .io = io, .writer = log_writer };
    const log = &shared_log;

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

    var shared: Shared = .{
        .io = io,
        .gpa = gpa,
        .root = root,
        .uid = uid,
        .library_text = library_text,
        .name = options.name,
        .out = out,
        .log = log,
        .code_random = options.code_random,
    };

    const address: Io.net.IpAddress = if (options.listen_any) .{ .ip4 = .unspecified(options.port) } else .{ .ip4 = .loopback(options.port) };
    var listener = try address.listen(io, .{ .reuse_address = true });
    defer listener.deinit(io);
    const port = listener.socket.address.getPort();

    if (options.pair) |peer| {
        try pairPeer(&shared, peer);
        try log.print("zlktr serve: controller paired; its return connection can resume without another code\n", .{});
    }

    try out.print("listening {s}:{d}\nlibrary {s}\nroot {s}\n", .{ if (options.listen_any) "0.0.0.0" else "127.0.0.1", port, &library_text, real });
    try out.flush();
    try log.print("zlktr serve: sealed from Tattach on; a pairing code is issued at a Tauth that finds none live\n", .{});
    if (options.ready) |ready| {
        ready.port = port;
        ready.event.set(io);
    }

    if (options.advertise) |a| {
        const Result = union(enum) { discovery: anyerror!void, connections: anyerror!void };
        var results: [2]Result = undefined;
        var tasks: Io.Select(Result) = .init(io, &results);
        defer tasks.cancelDiscard();
        const announced: Discovery.Announced = .{ .uid = uid, .kind = .desktop, .name = options.name, .host_prefix = "desktop", .port = port };
        try tasks.concurrent(.discovery, Discovery.run, .{ io, announced, a, log });
        try tasks.concurrent(.connections, serveConnections, .{ &shared, &listener, options });
        switch (try tasks.await()) {
            .discovery => |result| try result,
            .connections => |result| try result,
        }
    } else try serveConnections(&shared, &listener, options);
}

/// Accepts connections and gives each a task of its own, until the listener ends or the
/// connections asked for have each been served to their end.
fn serveConnections(shared: *Shared, listener: *Io.net.Server, options: Options) anyerror!void {
    const io = shared.io;
    var group: Io.Group = .init;
    defer group.cancel(io);
    var served: u32 = 0;
    while (options.connections == null or served < options.connections.?) : (served += 1) {
        const stream = try listener.accept(io);
        if (options.accepted) |tune| tune(stream);
        shared.mutex.lockUncancelable(io);
        const room = shared.live < connections_most;
        if (room) shared.live += 1;
        shared.mutex.unlock(io);
        if (!room) {
            shared.log.print("zlktr serve: a connection is closed: {d} are being served\n", .{connections_most}) catch {};
            stream.close(io);
            continue;
        }
        const one = Served.create(shared, stream, options.trace) catch null;
        if (one) |made| {
            if (group.concurrent(io, Served.run, .{made})) |_| continue else |_| {
                shared.gpa.free(made.scratch);
                shared.gpa.destroy(made);
            }
        }
        shared.mutex.lockUncancelable(io);
        shared.live -= 1;
        shared.mutex.unlock(io);
        stream.close(io);
    }
    try group.await(io);
}
