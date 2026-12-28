//! This computer serving a folder of audio to controllers over 9P, read-only
//! (docs/spec/net.md).
//!
//!     /device                         core's Device record: uid, kind, name, program
//!     /lib/                           one library, while a folder is shared
//!     /lib/<library>/audio/<path>     the folder's files and folders, read-only
//!
//! Every connection is a task of its own (`Server.zig`) over zlktr-core's server link, with
//! its own fids and nodes. Nothing that touches the disk is done while a request is being
//! answered: a walk's stats, a stat, an open and a file's read are each a task, and the
//! request is answered when its task finishes, in whatever order they finish. A file served
//! as it is is read at the offset asked, through the handle its open made, and nothing of
//! it is held in memory; a file a deck plays is served converted, from memory
//! (`Converted.zig`). A folder is read a piece at a time: its handle and its place are held while
//! it is open, never its entries. Dot names and links are not served.
//!
//! A code is shown only when asked for (`Shared.showCode`), never by a `Tauth`. Sealed from
//! `Tattach` on by zlktr-core's link. What happens is reported (`Report.zig`).
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Server = @import("Server.zig");
const Report = @import("Report.zig");
const Log = @import("Log.zig");
const Converted = @import("Converted.zig");
const Outward = @import("Outward.zig");

const ninep = core.ninep;
const p = ninep.protocol;
const cpace = ninep.pairing;
const server = ninep.server;
const Place = ninep.tree.Place;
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
/// The longest path below the folder that is served: what this system opens in one call
/// (its longest path, less the byte that ends it), and never more than the one cap every
/// device holds (`core.constants.files`). A name whose path would pass it is neither listed
/// nor walked, so nothing is listed that cannot be opened.
pub const path_max = @min(core.constants.files.path_bytes, std.fs.max_path_bytes - 1);
/// Once a folder's read has an entry and has taken this long it answers with what it has. A
/// deck gives an answer 10 s; one file whose header is slow to come may still pass this, and so
/// may names that are not served, before the first entry.
pub const folder_turn_ns = std.time.ns_per_s;
/// Connections served at once; one more is closed as it is accepted.
pub const connections_most = 8;
/// The `device` record's room: its fixed fields, a name of 32 bytes and the program.
const device_most = 128;

/// What every connection shares: the folder, this device, and pairing's state under a lock.
/// Placed once by whoever serves, and not moved while `run` is running.
pub const Shared = struct {
    io: Io,
    gpa: std.mem.Allocator,
    uid: Uid,
    sink: Report.Sink,
    /// The folder served, and its library's name in the tree; none while nothing is
    /// shared. Changed by `share` only, while `run` is not running.
    root: ?Io.Dir = null,
    library_text: [Uid.text_bytes]u8 = @splat('0'),
    /// The folder's audio as a deck's page form, while a folder is shared: which files
    /// are served converted, and the converted tracks held. Changed by `share` only.
    converted: ?Converted = null,
    /// The most bytes of converted tracks held, for the folder shared next and, through
    /// `setConvertedLimit`, the one shared now.
    converted_limit: u64 = Converted.limit_default,
    /// Each accepted connection's socket options: the platform's.
    accepted: ?*const fn (Io.net.Stream) void = null,
    /// Where each message's type is said for a connection accepted while `tracing`.
    trace: ?*Log = null,
    /// How long this computer waits for a device it calls; a test's own.
    outward: Outward.Limits = .{},
    /// `folder_turn_ns`; a test's own.
    folder_turn: u64 = folder_turn_ns,
    tracing: std.atomic.Value(bool) = .init(false),
    mutex: Io.Mutex = .init,
    /// The name the `device` record gives, under `mutex`: the one discovery announces.
    name_bytes: [core.discovery.name_most]u8 = undefined,
    name_len: u8 = 0,
    /// The code shown and the keys kept, under `mutex`: zlktr-core's table.
    pairs: ninep.pairs.Pairs(4) = .{},
    /// Connections being served.
    live: u32 = 0,

    /// The folder to serve from the next `run` on, or none. `real` is its real path: the
    /// library's name is made from it, so a deck pointed at a folder keeps the same path
    /// across restarts. What was held converted of the folder before is let go.
    pub fn share(self: *Shared, root: ?Io.Dir, real: []const u8) void {
        if (self.converted) |*held| held.clear();
        self.converted = if (root != null) .{ .io = self.io, .gpa = self.gpa, .limit = self.converted_limit } else null;
        self.root = root;
        const library: Uid = .from(std.hash.XxHash64.hash(0, real));
        self.library_text = library.text();
    }

    /// The most bytes of converted tracks held, from now on.
    pub fn setConvertedLimit(self: *Shared, bytes: u64) void {
        self.converted_limit = bytes;
        if (self.converted) |*held| held.setLimit(bytes);
    }

    /// `name` is one `core.discovery.nameOk` takes.
    pub fn setName(self: *Shared, name: []const u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        @memcpy(self.name_bytes[0..name.len], name);
        self.name_len = @intCast(name.len);
    }

    /// The tree's `device` file: core's `Device` record, made when asked so that it says
    /// the connections this server would take now (docs/spec/tree.md, `device`). The tree
    /// versions nothing yet and takes no rows, as the deck's says.
    fn device(self: *Shared, buffer: []u8) []const u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const d: core.model.device.Device = .{
            .uid = self.uid,
            .kind = .desktop,
            .name = self.name_bytes[0..self.name_len],
            .program = "zlktr",
            .tree_version = 0,
            .schema_version = 0,
            .batch_rows = 0,
            .changes_rows = 0,
            .write_ahead_ms = 0,
            .connections_free = @intCast(connections_most -| self.live),
        };
        return d.encode(buffer) catch unreachable; // `device_most` holds a name of 32 bytes and the program
    }

    pub fn now(self: *Shared) MonoNs {
        const ns = Io.Clock.awake.now(self.io).nanoseconds;
        return .from(@intCast(@max(ns, 0)));
    }

    /// What pairing needs for one client: the code shown, if a person asked for one, and
    /// the key kept for the client.
    fn pairing(self: *Shared, client: Uid) server.Pairing {
        var random: [48]u8 = undefined;
        self.io.random(&random);
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.pairs.forServer(self.uid, client, self.now(), random);
    }

    /// What a connection's response by the code came to, applied to the code itself under
    /// the lock every connection shares: a try taken, or the code spent and its key kept.
    /// False when an acceptance does not stand, the code having changed since the offer.
    fn judged(self: *Shared, j: server.Judged) bool {
        self.mutex.lockUncancelable(self.io);
        const stands = self.pairs.judged(j);
        self.mutex.unlock(self.io);
        self.sink.tell(.pairing);
        return stands;
    }

    /// A person asked for a code: a new one from `random`, replacing any shown.
    pub fn showCode(self: *Shared, random: u64) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.pairs.pair(random, self.now());
    }

    /// A person withdrew the code shown, if one is.
    pub fn cancelCode(self: *Shared) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.pairs.cancel(self.now());
    }

    /// What a screen draws of pairing now, with the code's minute and tries settled, and
    /// the clock its `until` is on.
    pub fn pairingView(self: *Shared) struct { view: ninep.pairs.View, now: MonoNs } {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const t = self.now();
        self.pairs.settle(t);
        return .{ .view = self.pairs.view, .now = t };
    }

    /// Connections being served now.
    pub fn connections(self: *Shared) u32 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.live;
    }

    /// A copy of the key kept for a device, if one is.
    pub fn keyFor(self: *Shared, peer: Uid) ?cpace.Key {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.pairs.keyFor(peer);
    }

    /// A key this server was given when it paired outward, as a client: kept for the peer
    /// to resume into this server with.
    pub fn keepSession(self: *Shared, peer: Uid, key: *const cpace.Key) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.pairs.keep(peer, key);
    }
};

/// An opened folder: how far it is read. A read takes its entries on from where the last
/// ended, as 9P reads a directory, so none is held but one the last read had no room for.
/// Its handle's place is one, so one read at a time has it.
const Folder = struct {
    entries: Io.Dir.Iterator,
    /// Where the next read begins: 0, which begins the folder again, or the last one's end.
    at: u64 = 0,
    /// A read's task has it.
    reading: bool = false,
    left_len: u16 = 0,
    left: [p.stat_fixed_bytes + path_max]u8 = undefined,

    fn close(self: *Folder, shared: *Shared) void {
        self.entries.reader.dir.close(shared.io);
        shared.gpa.destroy(self);
    }
};

/// A node a fid holds: where it is in the tree, and what its open made.
const Slot = struct {
    used: bool = false,
    place: Place = .root,
    dir: bool = true,
    /// Below the folder, for `audio`; empty for the folder itself.
    path_len: u16 = 0,
    path: [path_max]u8 = undefined,
    /// An opened file's handle, of a file served as it is.
    file: ?Io.File = null,
    /// An opened file's converted track, of a file served in a deck's page form.
    track: ?*Converted.Track = null,
    folder: ?*Folder = null,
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
    const tree_slot: Slot = .{ .used = true, .place = .root };
    const library_slot: Slot = .{ .used = true, .place = .library };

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
        final_place: Place,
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
            /// `length` is a converted file's size, which is not the source's.
            stat: struct { text: []u8, facts: ?Io.File.Stat = null, length: ?u64 = null },
            open: struct { file: ?Io.File = null, track: ?*Converted.Track = null, folder: ?*Folder = null, facts: ?Io.File.Stat = null, refused: core.Refusal = .read_failed },
            read: struct { offset: u64, into: []u8, n: ?u32 = null, refused: core.Refusal = .read_failed },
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
            s.track = null;
            s.folder = null;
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
                s.* = .{ .used = true, .place = from.place, .dir = from.dir, .path_len = from.path_len };
                @memcpy(s.path[0..from.path_len], from.rel());
                return @intCast(i);
            }
        }
        return null;
    }

    fn release(self: *Host, s: *Slot) void {
        if (s.file) |f| f.close(self.shared.io);
        if (s.track) |t| self.shared.converted.?.close(t);
        if (s.folder) |f| f.close(self.shared);
        s.* = .{};
    }

    // ---- what is answered at once: the tree's own names

    /// The places served now: `lib/` always, a library in it while a folder is shared.
    fn tree(self: *const Host) ninep.tree.Tree {
        return .{ .lib = true, .library = if (self.shared.root != null) self.shared.library_text else null };
    }

    /// The `device` record's length now. It takes the lock, so it is asked only where it is
    /// said: `device`'s own stat, and the root's listing.
    fn deviceBytes(self: *Host) u32 {
        var record: [device_most]u8 = undefined;
        return @intCast(self.shared.device(&record).len);
    }

    /// One name walked from `at`, in place, by its text alone: why not, when it names
    /// nothing the tree could hold. Whether a name under the folder is there is the disk's
    /// to say.
    fn step(self: *Host, at: *Slot, name: []const u8, root: Place) ?core.Refusal {
        if (!at.dir) return .not_a_directory;
        if (at.path_len != 0 and std.mem.eql(u8, name, "..")) {
            at.path_len = @intCast(std.mem.lastIndexOfScalar(u8, at.rel(), '/') orelse 0);
            return null;
        }
        switch (self.tree().step(at.place, name, root)) {
            .place => |place| {
                at.place = place;
                at.dir = place != .device;
            },
            .below => {
                const sep: usize = if (at.path_len == 0) 0 else 1;
                if (at.path_len + sep + name.len > path_max) return .no_such_file;
                if (sep == 1) at.path[at.path_len] = '/';
                @memcpy(at.path[at.path_len + sep ..][0..name.len], name);
                at.path_len += @intCast(sep + name.len);
            },
            .no_such_file => return .no_such_file,
            .not_a_directory => return .not_a_directory,
        }
        return null;
    }

    // ---- the host's functions, called with the connection's lock held

    pub fn attach(self: *Host, aname: []const u8, peer: server.Peer, _: server.Token) server.Answer(server.Attached(Node)) {
        const library = aname.len != 0;
        if (library and (self.shared.root == null or !std.mem.eql(u8, aname, &self.shared.library_text))) return .{ .refused = .no_such_library };
        self.shared.sink.tell(.{ .attached = .{ .client = peer.client, .proved = peer.proved } });
        if (library) return .{ .done = .{ .node = library_root, .qid = ninep.tree.qid(.library) } };
        return .{ .done = .{ .node = tree_root, .qid = ninep.tree.qid(.root) } };
    }

    pub fn walk(self: *Host, root: Node, from: Node, names: []const []const u8, qids: *[p.max_walk_names]p.Qid, token: server.Token) server.Answer(server.Walked(Node)) {
        const root_place = self.slot(root).place;
        const begin = self.slot(from);
        var at: Slot = .{ .used = true, .place = begin.place, .dir = begin.dir, .path_len = begin.path_len };
        @memcpy(at.path[0..begin.path_len], begin.rel());

        // the names' text first: where each leads, and which the disk must be asked about
        const index = self.freeJob() orelse return .{ .refused = .busy };
        const paths = self.piece(index);
        var plan: Walk = .{ .asked = @intCast(names.len), .names = 0, .lens = @splat(0), .qids = undefined, .out = qids, .final_place = at.place };
        var asks_disk = false;
        for (names, 0..) |name, i| {
            if (self.step(&at, name, root_place)) |why| {
                if (asks_disk) break; // the names before it are the disk's to confirm
                if (i == 0) return .{ .refused = why };
                @memcpy(qids[0..i], plan.qids[0..i]);
                return .{ .done = .{ .count = @intCast(i), .node = from } };
            }
            if (at.place == .audio and at.path_len != 0) {
                asks_disk = true;
                plan.lens[i] = at.path_len;
                @memcpy(paths[i * path_max ..][0..at.path_len], at.rel());
            } else {
                plan.qids[i] = ninep.tree.qid(at.place);
            }
            plan.names = @intCast(i + 1);
            plan.final_place = at.place;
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
        if (s.place != .audio or s.path_len == 0) return .{ .done = self.tree().stat(s.place, if (s.place == .device) self.deviceBytes() else 0, text) orelse return .{ .refused = .read_failed } };
        const index = self.freeJob() orelse return .{ .refused = .busy };
        return if (self.start(index, token, node, .{ .stat = .{ .text = text } })) .pending else .{ .refused = .busy };
    }

    pub fn open(self: *Host, node: Node, mode: u8, token: server.Token) server.Answer(server.Opened(Node)) {
        // to read, and nothing else: no truncation, no removal at its close
        if (!ninep.tree.opensToRead(mode)) return .{ .refused = .read_only };
        const s = self.slot(node);
        if (s.place != .audio) return .{ .done = .{ .node = node, .qid = ninep.tree.qid(s.place), .iounit = 0 } };
        const index = self.freeJob() orelse return .{ .refused = .busy };
        return if (self.start(index, token, node, .{ .open = .{} })) .pending else .{ .refused = .busy };
    }

    pub fn create(_: *Host, _: Node, _: []const u8, _: u32, _: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        return .{ .refused = .read_only };
    }

    pub fn read(self: *Host, node: Node, offset: u64, into: []u8, token: server.Token) server.Answer(u32) {
        const s = self.slot(node);
        switch (s.place) {
            .device => {
                var record: [device_most]u8 = undefined;
                const text = self.shared.device(&record);
                if (offset >= text.len) return .{ .done = 0 };
                const at: usize = @intCast(offset);
                const n = @min(into.len, text.len - at);
                @memcpy(into[0..n], text[at..][0..n]);
                return .{ .done = @intCast(n) };
            },
            .root, .lib, .library => {
                const n = self.tree().read(s.place, if (s.place == .root) self.deviceBytes() else 0, offset, into) catch return .{ .refused = .malformed };
                return .{ .done = @intCast(n) };
            },
            .audio => {
                if (s.file == null and s.track == null and s.folder == null) return .{ .refused = .not_open };
                if (s.folder) |f| {
                    if (f.reading) return .{ .refused = .busy };
                    if (offset != 0 and offset != f.at) return .{ .refused = .malformed };
                }
                const index = self.freeJob() orelse return .{ .refused = .busy };
                if (!self.start(index, token, node, .{ .read = .{ .offset = offset, .into = into } })) return .{ .refused = .busy };
                if (s.folder) |f| f.reading = true;
                return .pending;
            },
        }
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
            .stat => |*st| {
                const s = &self.table[job.slot.?];
                st.facts = self.facts(s);
                // no memory to read a file's converted size: the stat is refused
                // (`read_failed`), never answered with the source's
                if (st.facts) |found| st.length = self.length(s, found) catch {
                    st.facts = null;
                    return self.finish(job, scratch);
                };
            },
            .open => |*o| self.openDisk(&self.table[job.slot.?], o),
            .read => |*r| {
                const want = @min(r.into.len, scratch.len);
                const s = &self.table[job.slot.?];
                r.n = if (s.folder) |f|
                    self.readFolder(s, f, r.offset, scratch[0..want]) catch |e| failed: {
                        switch (e) {
                            error.OutOfMemory => r.refused = .out_of_memory,
                            error.NoRoom => r.refused = .malformed,
                            else => {},
                        }
                        break :failed null;
                    }
                else if (s.track) |track|
                    if (track.read(r.offset, scratch[0..want])) |n| @intCast(n) else null
                else if (s.file.?.readPositionalAll(io, scratch[0..want], r.offset)) |n| @intCast(n) else |_| null;
            },
        }
        self.finish(job, scratch);
    }

    /// A job's work is done: its request answered, with the connection's lock held.
    fn finish(self: *Host, job: *Job, scratch: []u8) void {
        self.conn.lock();
        defer self.conn.unlock();
        const live = job.state == .running;
        const held: ?*Slot = if (job.slot) |n| &self.table[n] else null;
        if (held) |s| {
            s.busy -= 1;
            if (job.what == .read) if (s.folder) |f| {
                f.reading = false;
            };
        }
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
                    .place = w.final_place,
                    .dir = if (w.lens[last] != 0) w.final_dir else w.final_place != .device,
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
                return .{ .stat = statFrom(found, st.text[0..name.len], qidPath(s.rel()), st.length) };
            },
            .open => |*o| {
                const s = &self.table[job.slot.?];
                const found = o.facts orelse {
                    self.discard(job);
                    return .{ .refused = o.refused };
                };
                // a second open of a fid, asked before the first was answered: what the
                // first made stays the fid's, and this one's is let go
                if (s.file != null or s.track != null or s.folder != null) {
                    self.discard(job);
                    return .{ .refused = .busy };
                }
                s.file = o.file;
                s.track = o.track;
                s.folder = o.folder;
                const qid = if (s.path_len == 0) ninep.tree.qid(.audio) else statFrom(found, "", qidPath(s.rel()), null).qid;
                return .{ .opened = .{ .node = job.slot.?, .qid = qid, .iounit = 0 } };
            },
            .read => |r| {
                const n = r.n orelse return .{ .refused = r.refused };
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
                if (o.track) |t| self.shared.converted.?.close(t);
                if (o.folder) |f| f.close(self.shared);
                o.file = null;
                o.track = null;
                o.folder = null;
            },
            .walk, .stat, .read => {},
        }
    }

    /// A file or a folder under the root, never through a link; null for anything else.
    fn statNoFollow(self: *Host, rel: []const u8) ?Io.File.Stat {
        const st = self.shared.root.?.statFile(self.shared.io, rel, .{ .follow_symlinks = false }) catch return null;
        if (st.kind != .file and st.kind != .directory) return null;
        return st;
    }

    /// A node's facts now: through its handle when it is open.
    fn facts(self: *Host, s: *const Slot) ?Io.File.Stat {
        const io = self.shared.io;
        if (s.file) |f| return f.stat(io) catch null;
        if (s.track) |t| return t.stat();
        if (s.path_len == 0) return self.shared.root.?.stat(io) catch null;
        return self.statNoFollow(s.rel());
    }

    /// A file's size as it is served: a converted file's, which a stat gives before a
    /// sample is made; null for a folder or a file served as it is, whose size is its own.
    fn length(self: *Host, s: *const Slot, found: Io.File.Stat) error{OutOfMemory}!?u64 {
        if (found.kind != .file) return null;
        if (s.track) |t| return t.size();
        if (s.file != null) return null;
        const planned = try self.shared.converted.?.plan(self.shared.root.?, s.rel(), found, null) orelse return null;
        return planned.size();
    }

    /// Each name the plan left to the disk, in order: its qid, until one is not there or a
    /// name follows a file.
    fn walkDisk(self: *Host, w: *Walk, paths: []const u8) void {
        for (0..w.names) |i| {
            if (w.lens[i] != 0) {
                const rel = paths[i * path_max ..][0..w.lens[i]];
                const st = self.statNoFollow(rel) orelse return;
                w.qids[i] = statFrom(st, "", qidPath(rel), null).qid;
                w.final_dir = st.kind == .directory;
                w.count = @intCast(i + 1);
                if (st.kind != .directory and i + 1 < w.names) return;
            } else w.count = @intCast(i + 1);
        }
    }

    /// A file or a folder opened to read. A file is the one its path named
    /// without following a link, checked again on the handle.
    fn openDisk(self: *Host, s: *const Slot, o: anytype) void {
        const io = self.shared.io;
        if (s.dir) {
            o.folder = self.openFolder(s) catch |e| {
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
        const file = self.shared.root.?.openFile(io, s.rel(), .{}) catch return;
        const after = file.stat(io) catch {
            file.close(io);
            return;
        };
        if (after.kind != .file or after.inode != before.inode) {
            file.close(io);
            return;
        }
        // a file a deck plays is served in its page form, converted from here on; any
        // other as it is
        const converted = &self.shared.converted.?;
        const planned = converted.plan(self.shared.root.?, s.rel(), after, file) catch {
            file.close(io);
            o.refused = .out_of_memory;
            return;
        };
        if (planned) |plan| {
            o.track = converted.open(s.rel(), after, plan, file) orelse {
                o.refused = .out_of_memory;
                return;
            };
        } else o.file = file;
        o.facts = after;
    }

    fn openFolder(self: *Host, s: *const Slot) !*Folder {
        const f = try self.shared.gpa.create(Folder);
        errdefer self.shared.gpa.destroy(f);
        const dir = try self.shared.root.?.openDir(self.shared.io, if (s.path_len == 0) "." else s.rel(), .{ .iterate = true, .follow_symlinks = false });
        f.* = .{ .entries = dir.iterate() };
        return f;
    }

    /// The folder's next entries that fit `into`, whole: none is its end. `error.NoRoom`
    /// where not one fits. After a failure the folder is read from 0 again: the entries
    /// taken are gone with their answer.
    fn readFolder(self: *Host, s: *const Slot, f: *Folder, offset: u64, into: []u8) !u32 {
        const io = self.shared.io;
        const began = Io.Clock.awake.now(io).nanoseconds;
        f.at = 0;
        if (offset == 0) {
            f.entries.reader.reset();
            f.left_len = 0;
        }
        var n: u32 = 0;
        // the time is looked at after every name, one that is not served too
        while (n == 0 or Io.Clock.awake.now(io).nanoseconds - began < self.shared.folder_turn) {
            if (f.left_len == 0) switch (try self.nextName(s, f)) {
                .made => {},
                .passed_over => continue,
                .end => break,
            };
            if (f.left_len > into.len - n) {
                if (n == 0) return error.NoRoom;
                break;
            }
            @memcpy(into[n..][0..f.left_len], f.left[0..f.left_len]);
            n += f.left_len;
            f.left_len = 0;
        }
        f.at = offset + n;
        return n;
    }

    /// The folder's next name: its entry made in `f.left` as a directory's read gives it, or
    /// passed over where it is not served. One stat a name.
    fn nextName(self: *Host, s: *const Slot, f: *Folder) !enum { made, passed_over, end } {
        const io = self.shared.io;
        const dir = f.entries.reader.dir;
        const entry = try f.entries.next(io) orelse return .end;
        if (entry.name.len == 0 or core.listing.hidden(entry.name)) return .passed_over;
        const above: usize = if (s.path_len == 0) 0 else s.path_len + 1;
        if (above + entry.name.len > path_max) return .passed_over;
        const st = dir.statFile(io, entry.name, .{ .follow_symlinks = false }) catch |e| switch (e) {
            error.Canceled => return error.Canceled,
            else => return .passed_over,
        };
        if (st.kind != .file and st.kind != .directory) return .passed_over;
        var path: [path_max]u8 = undefined;
        const rel = if (s.path_len == 0) entry.name else std.fmt.bufPrint(&path, "{s}/{s}", .{ s.rel(), entry.name }) catch unreachable;
        // a file's size is the served one's: read from the file once, then kept
        const served: ?u64 = if (st.kind != .file) null else if (try self.shared.converted.?.plan(self.shared.root.?, rel, st, null)) |plan| plan.size() else null;
        // a name 9P's text cannot carry is not listed
        const wrote = ninep.codec.encodeStat(&f.left, statFrom(st, entry.name, qidPath(rel), served)) catch return .passed_over;
        f.left_len = @intCast(wrote.len);
        return .made;
    }
};

/// A path's own number among qids: the same for a name however it is reached.
fn qidPath(rel: []const u8) u64 {
    return std.hash.XxHash64.hash(0, rel) | (1 << 63);
}

/// A file's or a folder's stat as 9P carries it. A change of its time is a new version,
/// as a row compares it. `length` is a converted file's size; null for the file's own.
fn statFrom(st: Io.File.Stat, name: []const u8, qid_path: u64, length: ?u64) p.Stat {
    return core.listing.stat(.{
        .name = name,
        .directory = st.kind == .directory,
        .bytes = length orelse st.size,
        .version = Converted.versionOf(st),
    }, qid_path);
}

/// One connection being served: its link, its tree, and the memory of both.
const Served = struct {
    shared: *Shared,
    conn: Host.Conn,
    host: Host,
    scratch: []u8,

    fn create(shared: *Shared, stream: Io.net.Stream) !*Served {
        const self = try shared.gpa.create(Served);
        errdefer shared.gpa.destroy(self);
        self.scratch = try shared.gpa.alloc(u8, Host.scratch_bytes);
        self.shared = shared;
        self.conn.init(shared.io, stream, &self.host, if (shared.tracing.load(.monotonic)) shared.trace else null);
        self.host.init(shared, &self.conn, self.scratch);
        return self;
    }

    /// The connection's task, to its end.
    fn run(self: *Served) void {
        const shared = self.shared;
        shared.sink.tell(.{ .connection = .accepted });
        self.conn.run();
        self.host.deinit();
        self.conn.stream.close(shared.io);
        shared.gpa.free(self.scratch);
        shared.gpa.destroy(self);
        shared.mutex.lockUncancelable(shared.io);
        shared.live -= 1;
        shared.mutex.unlock(shared.io);
        shared.sink.tell(.{ .connection = .closed });
    }
};

/// Accepts connections on `listener` and gives each a task of its own, until cancelled;
/// every connection is then closed and waited for.
pub fn run(shared: *Shared, listener: *Io.net.Server) Io.Cancelable!void {
    const io = shared.io;
    var group: Io.Group = .init;
    defer group.cancel(io);
    while (true) {
        const stream = listener.accept(io) catch |e| {
            if (e == error.Canceled) return error.Canceled;
            // a connection that failed as it was taken: the listener is still good
            try io.sleep(.fromMilliseconds(100), .awake);
            continue;
        };
        if (shared.accepted) |tune| tune(stream);
        shared.mutex.lockUncancelable(io);
        const room = shared.live < connections_most;
        if (room) shared.live += 1;
        shared.mutex.unlock(io);
        if (!room) {
            shared.sink.tell(.{ .connection = .turned_away });
            stream.close(io);
            continue;
        }
        const one = Served.create(shared, stream) catch null;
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
}

const testing = std.testing;

/// A host over a folder said to be shared, for what is answered without the disk or a
/// connection: neither is there.
fn hostAlone(host: *Host, shared: *Shared) void {
    shared.* = .{ .io = testing.io, .gpa = testing.allocator, .uid = .from(0xD0), .sink = undefined };
    shared.setName("a desktop");
    shared.share(.{ .handle = undefined }, "/a folder");
    host.init(shared, undefined, &.{});
}

test "a name walked goes down, or up by one and no further than where the client attached; from a file nowhere" {
    var shared: Shared = undefined;
    var host: Host = undefined;
    hostAlone(&host, &shared);
    const Was = struct { place: Place, dir: bool = true, rel: []const u8 = "" };
    for ([_]struct { from: Was, name: []const u8, root: Place = .root, to: ?Was = null, why: ?core.Refusal = null }{
        .{ .from = .{ .place = .root }, .name = "device", .to = .{ .place = .device, .dir = false } },
        .{ .from = .{ .place = .root }, .name = "lib", .to = .{ .place = .lib } },
        .{ .from = .{ .place = .audio }, .name = "a", .to = .{ .place = .audio, .rel = "a" } },
        .{ .from = .{ .place = .audio, .rel = "a" }, .name = "b", .to = .{ .place = .audio, .rel = "a/b" } },
        .{ .from = .{ .place = .audio, .rel = "a/b" }, .name = "..", .to = .{ .place = .audio, .rel = "a" } },
        .{ .from = .{ .place = .audio, .rel = "a" }, .name = "..", .to = .{ .place = .audio } },
        .{ .from = .{ .place = .audio }, .name = "..", .to = .{ .place = .library } },
        .{ .from = .{ .place = .library }, .name = "..", .to = .{ .place = .lib } },
        .{ .from = .{ .place = .audio }, .name = "..", .root = .library, .to = .{ .place = .library } },
        .{ .from = .{ .place = .library }, .name = "..", .root = .library, .to = .{ .place = .library } },
        .{ .from = .{ .place = .audio, .rel = "a" }, .name = ".hidden", .why = .no_such_file },
        .{ .from = .{ .place = .root }, .name = "gone", .why = .no_such_file },
        .{ .from = .{ .place = .device, .dir = false }, .name = "..", .why = .not_a_directory },
        .{ .from = .{ .place = .audio, .dir = false, .rel = "a.wav" }, .name = "..", .why = .not_a_directory },
        .{ .from = .{ .place = .audio, .dir = false, .rel = "a.wav" }, .name = "x", .why = .not_a_directory },
    }) |case| {
        errdefer std.debug.print("from {t} '{s}': '{s}'\n", .{ case.from.place, case.from.rel, case.name });
        var at: Slot = .{ .place = case.from.place, .dir = case.from.dir, .path_len = @intCast(case.from.rel.len) };
        @memcpy(at.path[0..case.from.rel.len], case.from.rel);
        try testing.expectEqual(case.why, host.step(&at, case.name, case.root));
        const to = case.to orelse continue;
        try testing.expectEqual(to.place, at.place);
        try testing.expectEqual(to.dir, at.dir);
        try testing.expectEqualStrings(to.rel, at.rel());
    }
}

test "a path below the folder is walked to its longest and no further" {
    var shared: Shared = undefined;
    var host: Host = undefined;
    hostAlone(&host, &shared);
    var at: Slot = .{ .place = .audio, .path_len = path_max - 2 };
    @memset(at.path[0..at.path_len], 'a');
    try testing.expectEqual(@as(?core.Refusal, .no_such_file), host.step(&at, "bb", .root));
    try testing.expectEqual(@as(?core.Refusal, null), host.step(&at, "b", .root));
    try testing.expectEqual(path_max, at.rel().len);
}

test "the tree's own: a walk of several names, an open to read alone, device's length as it reads, and a listing read out of step refused" {
    var shared: Shared = undefined;
    var host: Host = undefined;
    hostAlone(&host, &shared);
    // a walk takes its job's piece, though nothing is written to it here
    host.scratch = try testing.allocator.alloc(u8, Host.scratch_bytes);
    defer testing.allocator.free(host.scratch);
    var qids: [p.max_walk_names]p.Qid = undefined;
    const device = host.walk(Host.tree_root, Host.tree_root, &.{ "lib", "..", "device" }, &qids, undefined).done;
    try testing.expectEqual(3, device.count);
    for ([_]Place{ .lib, .root, .device }, qids[0..3]) |place, qid| try testing.expectEqual(ninep.tree.qid(place), qid);
    // a walk that goes past a file ends short of it
    try testing.expectEqual(1, host.walk(Host.tree_root, Host.tree_root, &.{ "device", ".." }, &qids, undefined).done.count);
    try testing.expectEqual(core.Refusal.not_a_directory, host.walk(Host.tree_root, device.node, &.{".."}, &qids, undefined).refused);

    // a client attached to a library stays in it
    try testing.expectEqual(2, host.walk(Host.library_root, Host.library_root, &.{ "..", ".." }, &qids, undefined).done.count);
    for (qids[0..2]) |qid| try testing.expectEqual(ninep.tree.qid(.library), qid);

    for ([_]u8{ p.open_mode.read, p.open_mode.exec }) |mode|
        try testing.expectEqual(ninep.tree.qid(.device), host.open(device.node, mode, undefined).done.qid);
    for ([_]u8{ p.open_mode.write, p.open_mode.rdwr, p.open_mode.trunc, p.open_mode.rclose }) |mode|
        try testing.expectEqual(core.Refusal.read_only, host.open(device.node, mode, undefined).refused);

    var into: [512]u8 = undefined;
    var text: [64]u8 = undefined;
    const bytes = host.read(device.node, 0, &into, undefined).done;
    try testing.expect(bytes != 0);
    try testing.expectEqual(@as(u64, bytes), host.stat(device.node, &text, undefined).done.length);
    const end = host.read(Host.tree_root, 0, &into, undefined).done;
    var at: usize = 0;
    const first = (try core.listing.next(into[0..end], &at)).?;
    try testing.expectEqualStrings("device", first.name);
    try testing.expectEqual(@as(u64, bytes), first.bytes);

    try testing.expectEqual(0, host.read(Host.tree_root, end, &into, undefined).done);
    for ([_]u64{ 1, at + 1, end - 1, end + 1 }) |offset|
        try testing.expectEqual(core.Refusal.malformed, host.read(Host.tree_root, offset, &into, undefined).refused);
}
