//! This computer serving folders of audio to controllers over 9P, and taking
//! the plays they report (docs/spec/net.md). No file served is written.
//!
//!     /device                         core's Device record: uid, kind, name, program
//!     /ctl                            core's commands, written: a play (`Plays.zig`)
//!     /lib/<library>/audio/           this computer's one library: a folder a root served
//!     /lib/<library>/audio/<root>/<path>  the root's files and folders
//!
//! Roots come and go while connections are served (`Shared.add`, `Shared.remove`). Whoever
//! uses one holds it: what is open of a root removed is read on until it is closed, and
//! nothing more of it is walked to or opened.
//!
//! Every connection is a task of its own (`Server.zig`) over zlktr-core's server link, with
//! its own fids and nodes. Nothing that touches the disk is done while a request is being
//! answered: a walk's stats, a stat, an open, a file's read and a play are each a task, and
//! the request is answered when its task finishes, in whatever order they finish. A file served
//! as it is is read at the offset asked, through the handle its open made, and nothing of
//! it is held in memory; a file a deck plays is served converted, from memory
//! (`Converted.zig`). A folder is read a piece at a time: its handle and its place are held while
//! it is open, never its entries. Dot names and links are not served.
//!
//! A client opens by a key this computer holds, from pairing with it (`Outward.pair`): no code
//! is shown here. Sealed from `Tattach` on by zlktr-core's link. What happens is reported
//! (`Report.zig`).
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Server = @import("Server.zig");
const Plays = @import("Plays.zig");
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
pub const capacity: server.Capacity = .{ .fids = 32, .pending = 8 };
/// A connection's tasks at once: one a request, and as many again for requests given up, each
/// of which keeps its task until the disk lets it go. Past that the next is refused `busy`.
const jobs_most = 2 * @as(usize, capacity.pending);
/// Nodes one connection may hold: walked or opened files.
const slots = 64;
/// The longest path below a root that is served: what this system opens in one call (its
/// longest path, less the byte that ends it), and with all that is before it in the tree never
/// more than the one cap every device holds (`core.constants.files`). A name whose path would pass
/// it is neither listed nor walked, so nothing is listed that cannot be opened.
pub const path_max = @min(core.constants.files.path_bytes, std.fs.max_path_bytes - 1);
/// Once a folder's read has an entry and has taken this long it answers with what it has. A
/// deck gives an answer 10 s; one file whose header is slow to come may still pass this, and so
/// may names that are not served, before the first entry.
pub const folder_turn_ns = std.time.ns_per_s;
/// Connections served at once; one more is closed as it is accepted.
pub const connections_most = 8;
/// The `device` record's room: its fixed fields, a name of 32 bytes and the program.
const device_most = 128;

/// The most folders served at once.
pub const roots_most = 16;

/// A root's name: its folder's under `audio/`.
pub const RootName = core.text.Text(core.files.op.name_bytes);

/// A folder served, by everyone that holds it: the table while it is served, each node in it
/// and each task at work there.
pub const Root = struct {
    uid: Uid,
    name: RootName,
    dir: Io.Dir,
    /// Under the lock every connection shares.
    held: u32 = 1,
    /// No longer served: nothing more of it is walked to or opened.
    gone: std.atomic.Value(bool) = .init(false),

    fn pathMost(self: *const Root) usize {
        return belowMost(self.name.len, path_max);
    }

    /// Whether a name is served in a folder of the root's: it is no hidden one, 9P's text can
    /// carry it, and its path, which has `above` bytes before the name, is not too long.
    pub fn takes(self: *const Root, above: usize, name: []const u8) bool {
        return core.files.op.isName(name) and !core.listing.hidden(name) and ninep.codec.textOk(name) and above + name.len <= self.pathMost();
    }

    /// The most a path below a root of a name so long may be, where the system opens `system`
    /// bytes: a client holds the whole of `lib/<library>/audio/<root>/<path>` within the cap.
    fn belowMost(name: usize, system: usize) usize {
        const before = ninep.tree.names.lib.len + 1 + Uid.text_bytes + 1 + ninep.tree.names.audio.len + 1;
        return @min(system, core.constants.files.path_bytes - before - name - 1);
    }

    /// Its own entry under `audio/`: its name alone, never asked of the disk, so a volume that
    /// does not answer holds up no listing of the others.
    fn stat(self: *const Root) p.Stat {
        return core.listing.stat(.{ .name = self.name.slice(), .directory = true, .bytes = 0, .version = 0 }, qidPath(self, ""));
    }
};

/// What every connection shares: the roots, this device, and pairing's state under a lock.
/// Placed once by whoever serves, and not moved while `run` is running.
pub const Shared = struct {
    io: Io,
    gpa: std.mem.Allocator,
    uid: Uid,
    sink: Report.Sink,
    /// This computer's one library, by its name in the tree: its uid's text.
    library_text: [Uid.text_bytes]u8,
    /// The roots served, under `mutex`. A root's place in it is its own while it is served.
    roots: [roots_most]?*Root = @splat(null),
    /// The roots' audio as a deck's page form: which files are served converted, and the
    /// converted tracks held.
    converted: Converted,
    /// Each accepted connection's socket options: the platform's.
    accepted: ?*const fn (Io.net.Stream) void = null,
    /// Where each message's type, size and times are said, for a connection accepted while
    /// `tracing`.
    trace: ?*Log = null,
    /// How long an opening is waited for, of a device called and of one that calls:
    /// `Outward.open_ms`; a test's own.
    open_ms: u32 = Outward.open_ms,
    /// `folder_turn_ns`; a test's own.
    folder_turn: u64 = folder_turn_ns,
    tracing: std.atomic.Value(bool) = .init(false),
    mutex: Io.Mutex = .init,
    /// The name the `device` record gives, under `mutex`: the one discovery announces.
    name_bytes: [core.discovery.name_most]u8 = undefined,
    name_len: u8 = 0,
    /// The keys kept, under `mutex`: zlktr-core's table. No code is ever shown here.
    pairs: ninep.pairs.Pairs(4) = .{},
    /// The plays kept, set before anything is served; none where this run keeps nothing, and
    /// then there is no `ctl`.
    plays: ?Plays = null,
    /// Connections being served.
    live: u32 = 0,

    pub fn init(io: Io, gpa: std.mem.Allocator, uid: Uid, library: Uid, sink: Report.Sink) Shared {
        return .{ .io = io, .gpa = gpa, .uid = uid, .sink = sink, .library_text = library.text(), .converted = .{ .io = io, .gpa = gpa } };
    }

    /// After every connection is over: every root let go, and what was held converted.
    pub fn deinit(self: *Shared) void {
        for (self.roots) |slot| if (slot) |root| {
            self.release(self.remove(root.uid).?);
        };
        self.converted.clear();
        if (self.plays) |*plays| plays.deinit();
    }

    /// A folder served from now on as `audio/<name>`, a name no other root has. `dir` is its
    /// root's from here; not when this fails.
    pub fn add(self: *Shared, uid: Uid, name: RootName, dir: Io.Dir) error{ OutOfMemory, Full }!void {
        const root = try self.gpa.create(Root);
        root.* = .{ .uid = uid, .name = name, .dir = dir };
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        for (&self.roots) |*slot| if (slot.* == null) {
            slot.* = root;
            return;
        };
        self.gpa.destroy(root);
        return error.Full;
    }

    /// A root served no longer, handed to the caller to `release`: that closes its folder when
    /// nobody else holds it, which a volume may make slow. Null when it is not served.
    pub fn remove(self: *Shared, uid: Uid) ?*Root {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        for (&self.roots) |*slot| if (slot.*) |root| if (root.uid == uid) {
            slot.* = null;
            root.gone.store(true, .release);
            return root;
        };
        return null;
    }

    /// The root of a uid, held; null when it is not served.
    pub fn hold(self: *Shared, uid: Uid) ?*Root {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        for (self.roots) |slot| if (slot) |root| if (root.uid == uid) return held(root);
        return null;
    }

    fn named(self: *Shared, name: []const u8) ?*Root {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        for (self.roots) |slot| if (slot) |root| if (std.mem.eql(u8, root.name.slice(), name)) return held(root);
        return null;
    }

    /// The first root served at `from` in the table or after it, held, with where the next is
    /// looked for left in `from`.
    fn next(self: *Shared, from: *usize) ?*Root {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        while (from.* < self.roots.len) {
            defer from.* += 1;
            if (self.roots[from.*]) |root| return held(root);
        }
        return null;
    }

    fn holdAgain(self: *Shared, root: ?*Root) ?*Root {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return held(root orelse return null);
    }

    /// With the lock held.
    fn held(root: *Root) *Root {
        root.held += 1;
        return root;
    }

    /// Held no longer by the caller. By the last, its folder is closed and what was converted
    /// of it goes.
    pub fn release(self: *Shared, root: *Root) void {
        // a disk that came back is served under the same uid: what is converted of it stays
        const again = again: {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            root.held -= 1;
            if (root.held != 0) return;
            for (self.roots) |slot| if (slot) |served| if (served.uid == root.uid) break :again true;
            break :again false;
        };
        if (!again) self.converted.forget(root.uid);
        root.dir.close(self.io);
        self.gpa.destroy(root);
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

    /// What a client's opening needs: the key kept for it.
    fn pairing(self: *Shared, client: Uid) server.Pairing {
        var random: [48]u8 = undefined;
        self.io.random(&random);
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.pairs.forServer(self.uid, client, self.now(), random);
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
    entries: union(enum) {
        disk: Io.Dir.Iterator,
        /// `audio/` itself: where in the table of roots the next is looked for.
        roots: usize,
    },
    /// Where the next read begins: 0, which begins the folder again, or the last one's end.
    at: u64 = 0,
    /// A read's task has it.
    reading: bool = false,
    left_len: u16 = 0,
    left: [p.stat_fixed_bytes + path_max]u8 = undefined,

    fn close(self: *Folder, shared: *Shared) void {
        switch (self.entries) {
            .disk => |*entries| entries.reader.dir.close(shared.io),
            .roots => {},
        }
        shared.gpa.destroy(self);
    }
};

/// A node a fid holds: where it is in the tree, and what its open made.
const Slot = struct {
    used: bool = false,
    place: Place = .root,
    dir: bool = true,
    /// For `audio`, the root it is in, held; none for `audio/` itself.
    root: ?*Root = null,
    /// Below the root; empty for the root's own folder.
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
        /// The root each name leads to, held.
        roots: [p.max_walk_names]?*Root = @splat(null),
        /// Each name's path's length, the path in the job's piece at `i * path_max`; 0 for
        /// a name the disk is not asked of, a root's among them, whose qid is known.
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
            /// `qid` once it is open.
            open: struct { file: ?Io.File = null, track: ?*Converted.Track = null, folder: ?*Folder = null, qid: ?p.Qid = null, refused: core.Refusal = .read_failed },
            read: struct { offset: u64, into: []u8, n: ?u32 = null, refused: core.Refusal = .read_failed },
            /// A line written to `ctl`, `bytes` long, a view of the job's piece; the answer.
            play: struct { played: core.ctl.Played, bytes: u32, refused: ?core.Refusal = null },
        } = undefined,
        /// Nobody waits for its read: under the converted files' lock while the job's task runs.
        given_up: bool = false,
    };

    /// A job's piece of the scratch: a read's bytes before they are the reply's, a
    /// walk's paths, or a command's line.
    pub const piece_bytes = @max(msize, p.max_walk_names * path_max);
    pub const scratch_bytes = jobs_most * piece_bytes;

    shared: *Shared,
    conn: *Conn,
    workers: Io.Group,
    table: [slots]Slot,
    jobs: [jobs_most]Job,
    /// The device at the far end, from its attach on.
    client: Uid,
    scratch: []u8,

    /// In place. `scratch` is `scratch_bytes` long.
    pub fn init(self: *Host, shared: *Shared, conn: *Conn, scratch: []u8) void {
        self.shared = shared;
        self.conn = conn;
        self.workers = .init;
        self.client = undefined; // nothing is asked before an attach
        for (&self.table) |*s| {
            s.used = false;
            s.root = null;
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

    /// A node for a place, which holds the place's root for itself.
    fn take(self: *Host, from: *const Slot) ?Node {
        for (&self.table, 0..) |*s, i| {
            if (!s.used) {
                s.* = .{ .used = true, .place = from.place, .dir = from.dir, .root = self.shared.holdAgain(from.root), .path_len = from.path_len };
                @memcpy(s.path[0..from.path_len], from.rel());
                return @intCast(i);
            }
        }
        return null;
    }

    fn release(self: *Host, s: *Slot) void {
        if (s.file) |f| f.close(self.shared.io);
        if (s.track) |t| self.shared.converted.close(t);
        if (s.folder) |f| f.close(self.shared);
        if (s.root) |root| self.shared.release(root);
        s.* = .{};
    }

    // ---- what is answered at once: the tree's own names

    /// Every place, always: with no root served `audio/` is empty.
    fn tree(self: *const Host) ninep.tree.Tree {
        return .{ .lib = true, .library = self.shared.library_text, .ctl = self.shared.plays != null };
    }

    /// The `device` record's length now. It takes the lock, so it is asked only where it is
    /// said: `device`'s own stat, and the root's listing.
    fn deviceBytes(self: *Host) u32 {
        var record: [device_most]u8 = undefined;
        return @intCast(self.shared.device(&record).len);
    }

    /// One name walked from `at`, in place, by its text alone: why not, when it names
    /// nothing the tree could hold. Whether a name under a root is there is the disk's to say.
    /// `at` holds its root before and after.
    fn step(self: *Host, at: *Slot, name: []const u8, root: Place) ?core.Refusal {
        if (!at.dir) return .not_a_directory;
        if (at.root) |in| {
            if (std.mem.eql(u8, name, "..")) {
                if (at.path_len == 0) {
                    at.root = null;
                    self.shared.release(in);
                } else at.path_len = @intCast(std.mem.lastIndexOfScalar(u8, at.rel(), '/') orelse 0);
                return null;
            }
            if (in.gone.load(.acquire)) return .no_such_file;
        }
        switch (self.tree().step(at.place, name, root)) {
            .place => |place| {
                at.place = place;
                at.dir = isDirectory(place);
            },
            .below => {
                const in = at.root orelse {
                    at.root = self.shared.named(name) orelse return .no_such_file;
                    return null;
                };
                const sep: usize = if (at.path_len == 0) 0 else 1;
                if (at.path_len + sep + name.len > in.pathMost()) return .no_such_file;
                if (sep == 1) at.path[at.path_len] = '/';
                @memcpy(at.path[at.path_len + sep ..][0..name.len], name);
                at.path_len += @intCast(sep + name.len);
            },
            .no_such_file => return .no_such_file,
            .not_a_directory => return .not_a_directory,
        }
        return null;
    }

    fn isDirectory(place: Place) bool {
        return ninep.tree.qid(place).type & p.qid_type.dir != 0;
    }

    // ---- the host's functions, called with the connection's lock held

    pub fn attach(self: *Host, aname: []const u8, peer: server.Peer, _: server.Token) server.Answer(server.Attached(Node)) {
        const library = aname.len != 0;
        if (library and !std.mem.eql(u8, aname, &self.shared.library_text)) return .{ .refused = .no_such_library };
        self.client = peer.client;
        self.shared.sink.tell(.{ .attached = peer.client });
        if (library) return .{ .done = .{ .node = library_root, .qid = ninep.tree.qid(.library) } };
        return .{ .done = .{ .node = tree_root, .qid = ninep.tree.qid(.root) } };
    }

    pub fn walk(self: *Host, root: Node, from: Node, names: []const []const u8, qids: *[p.max_walk_names]p.Qid, token: server.Token) server.Answer(server.Walked(Node)) {
        const root_place = self.slot(root).place;
        const begin = self.slot(from);
        // the names' text first: where each leads, and which the disk must be asked about
        const index = self.freeJob() orelse return .{ .refused = .busy };
        var at: Slot = .{ .used = true, .place = begin.place, .dir = begin.dir, .root = self.shared.holdAgain(begin.root), .path_len = begin.path_len };
        @memcpy(at.path[0..begin.path_len], begin.rel());
        defer if (at.root) |in| self.shared.release(in);
        const paths = self.piece(index);
        var plan: Walk = .{ .asked = @intCast(names.len), .names = 0, .lens = @splat(0), .qids = undefined, .out = qids, .final_place = at.place };
        var asks_disk = false;
        for (names, 0..) |name, i| {
            if (self.step(&at, name, root_place)) |why| {
                if (asks_disk) break; // the names before it are the disk's to confirm
                defer self.letWalkGo(&plan);
                if (i == 0) return .{ .refused = why };
                @memcpy(qids[0..i], plan.qids[0..i]);
                return .{ .done = .{ .count = @intCast(i), .node = from } };
            }
            plan.roots[i] = self.shared.holdAgain(at.root);
            if (at.path_len != 0) {
                asks_disk = true;
                plan.lens[i] = at.path_len;
                @memcpy(paths[i * path_max ..][0..at.path_len], at.rel());
            } else {
                plan.qids[i] = if (at.root) |in| in.stat().qid else ninep.tree.qid(at.place);
            }
            plan.names = @intCast(i + 1);
            plan.final_place = at.place;
        }
        if (!asks_disk) {
            defer self.letWalkGo(&plan);
            @memcpy(qids[0..names.len], plan.qids[0..names.len]);
            const n = self.take(&at) orelse return .{ .refused = .out_of_memory };
            return .{ .done = .{ .count = @intCast(names.len), .node = n } };
        }
        if (self.start(index, token, null, .{ .walk = plan })) return .pending;
        self.letWalkGo(&plan);
        return .{ .refused = .busy };
    }

    fn letWalkGo(self: *Host, w: *Walk) void {
        for (&w.roots) |*to| if (to.*) |root| {
            to.* = null;
            self.shared.release(root);
        };
    }

    /// Whether a node is in a root that is no longer served.
    fn isGone(s: *const Slot) bool {
        return if (s.root) |root| root.gone.load(.acquire) else false;
    }

    pub fn stat(self: *Host, node: Node, text: []u8, token: server.Token) server.Answer(p.Stat) {
        const s = self.slot(node);
        if (isGone(s)) return .{ .refused = .no_such_file };
        if (s.root) |root| if (s.path_len == 0) {
            var found = root.stat();
            if (text.len < found.name.len) return .{ .refused = .read_failed };
            @memcpy(text[0..found.name.len], found.name);
            found.name = text[0..found.name.len];
            return .{ .done = found };
        };
        if (s.root == null) return .{ .done = self.tree().stat(s.place, if (s.place == .device) self.deviceBytes() else 0, text) orelse return .{ .refused = .read_failed } };
        const index = self.freeJob() orelse return .{ .refused = .busy };
        return if (self.start(index, token, node, .{ .stat = .{ .text = text } })) .pending else .{ .refused = .busy };
    }

    pub fn open(self: *Host, node: Node, mode: u8, token: server.Token) server.Answer(server.Opened(Node)) {
        const s = self.slot(node);
        // `ctl` to write and the rest to read, and nothing else: no truncation, no removal at
        // its close
        if (!(if (s.place == .ctl) ninep.tree.opensToWrite(mode) else ninep.tree.opensToRead(mode))) return .{ .refused = .read_only };
        if (isGone(s)) return .{ .refused = .no_such_file };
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
            .ctl => unreachable, // opened to write alone, and core reads no such fid
        }
    }

    /// A command written to `ctl`, which alone is opened to write: a play, answered once it is
    /// kept. Where in the file it is written says nothing.
    pub fn write(self: *Host, node: Node, _: u64, text: []const u8, token: server.Token) server.Answer(u32) {
        const index = self.freeJob() orelse return .{ .refused = .busy };
        const line = self.piece(index)[0..text.len];
        @memcpy(line, text);
        const played = core.ctl.parsePlayed(line) catch return .{ .refused = .malformed };
        return if (self.start(index, token, node, .{ .play = .{ .played = played, .bytes = @intCast(text.len) } })) .pending else .{ .refused = .busy };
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
            if (j.state == .running and j.token.slot == token.slot and j.token.generation == token.generation) {
                j.state = .cancelled;
                if (j.what == .read and self.table[j.slot.?].track != null) self.shared.converted.giveUp(&j.given_up);
            }
        }
    }

    pub fn pairing(self: *Host, client: Uid) server.Pairing {
        return self.shared.pairing(client);
    }

    /// A response by a code: none is shown here, so none is right.
    pub fn judged(_: *Host, _: server.Judged) bool {
        return false;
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
                    if (track.read(r.offset, scratch[0..want], &job.given_up)) |n| @intCast(n) else null
                else if (s.file.?.readPositionalAll(io, scratch[0..want], r.offset)) |n| @intCast(n) else |_| null;
            },
            .play => |*play| play.refused = self.takePlay(play.played),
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
                defer self.letWalkGo(w);
                @memcpy(w.out[0..w.count], w.qids[0..w.count]);
                if (w.count != w.asked) return .{ .walked = .{ .count = w.count, .node = 0 } };
                const last: usize = w.asked - 1;
                var at: Slot = .{
                    .used = true,
                    .place = w.final_place,
                    .dir = if (w.lens[last] != 0) w.final_dir else isDirectory(w.final_place),
                    .root = w.roots[last],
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
                return .{ .stat = statFrom(found, st.text[0..name.len], qidPath(s.root.?, s.rel()), st.length) };
            },
            .open => |*o| {
                const s = &self.table[job.slot.?];
                const qid = o.qid orelse {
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
                return .{ .opened = .{ .node = job.slot.?, .qid = qid, .iounit = 0 } };
            },
            .read => |r| {
                const n = r.n orelse return .{ .refused = r.refused };
                @memcpy(r.into[0..n], scratch[0..n]);
                return .{ .read = n };
            },
            .play => |play| return if (play.refused) |why| .{ .refused = why } else .{ .written = play.bytes },
        }
    }

    /// What a job made that nobody takes: its request was given up, or its node clunked.
    fn discard(self: *Host, job: *Job) void {
        switch (job.what) {
            .open => |*o| {
                if (o.file) |f| f.close(self.shared.io);
                if (o.track) |t| self.shared.converted.close(t);
                if (o.folder) |f| f.close(self.shared);
                o.file = null;
                o.track = null;
                o.folder = null;
            },
            .walk => |*w| self.letWalkGo(w),
            .stat, .read, .play => {},
        }
    }

    /// A file or a folder under a root, never through a link; null for anything else.
    fn statNoFollow(self: *Host, root: *const Root, rel: []const u8) ?Io.File.Stat {
        return self.lookNoFollow(root, rel) catch null;
    }

    /// The same, null only where there is none, or none this program may see, which asking again
    /// does not change: an error is the disk's, which could not say now.
    fn lookNoFollow(self: *Host, root: *const Root, rel: []const u8) !?Io.File.Stat {
        const st = root.dir.statFile(self.shared.io, rel, .{ .follow_symlinks = false }) catch |e| return switch (e) {
            error.FileNotFound, error.NotDir, error.NameTooLong, error.BadPathName, error.AccessDenied, error.PermissionDenied => null,
            else => e,
        };
        if (st.kind != .file and st.kind != .directory) return null;
        return st;
    }

    /// A play the far end reports: kept, or why not.
    fn takePlay(self: *Host, played: core.ctl.Played) ?core.Refusal {
        const shared = self.shared;
        var root: ?*Root = null;
        defer if (root) |held| shared.release(held);
        const file: anyerror!?Plays.File = switch (played.what) {
            .track => null,
            .file => |file| file: {
                const name = std.mem.sliceTo(file.path, '/');
                root = shared.named(name) orelse break :file null;
                const rel = file.path[@min(name.len + 1, file.path.len)..];
                break :file .{ .root = root.?.uid, .path = rel, .version = (self.versionAt(root.?, rel) catch |e| break :file e) orelse break :file null };
            },
        };
        var said: ?Plays.Said = null;
        const refused = shared.plays.?.take(played, self.client, Uid.parse(&shared.library_text).?, file, &said);
        if (said) |what| shared.sink.tell(.{ .plays = what });
        return refused;
    }

    /// The version now of a file served below a root, every folder above it looked at as a walk
    /// does; null where there is none.
    fn versionAt(self: *Host, root: *const Root, rel: []const u8) !?u32 {
        var from: usize = 0;
        while (std.mem.indexOfScalarPos(u8, rel, from, '/')) |at| : (from = at + 1) {
            _ = try self.lookNoFollow(root, rel[0..at]) orelse return null;
        }
        const st = try self.lookNoFollow(root, rel) orelse return null;
        return if (st.kind == .file) Converted.versionOf(st) else null;
    }

    /// The facts now of a file or a folder below a root: through its handle when it is open.
    fn facts(self: *Host, s: *const Slot) ?Io.File.Stat {
        const io = self.shared.io;
        if (s.file) |f| return f.stat(io) catch null;
        if (s.track) |t| return t.stat();
        return self.statNoFollow(s.root.?, s.rel());
    }

    /// A file's size as it is served: a converted file's, which a stat gives before a
    /// sample is made; null for a folder or a file served as it is, whose size is its own.
    fn length(self: *Host, s: *const Slot, found: Io.File.Stat) error{OutOfMemory}!?u64 {
        if (found.kind != .file) return null;
        if (s.track) |t| return t.size();
        if (s.file != null) return null;
        const planned = try self.shared.converted.plan(placeOf(s.root.?, s.rel()), found, null) orelse return null;
        return planned.size();
    }

    fn placeOf(root: *const Root, rel: []const u8) Converted.Place {
        return .{ .root = root.uid, .dir = root.dir, .rel = rel };
    }

    /// Each name the plan left to the disk, in order: its qid, until one is not there or a
    /// name follows a file.
    fn walkDisk(self: *Host, w: *Walk, paths: []const u8) void {
        for (0..w.names) |i| {
            if (w.lens[i] != 0) {
                const rel = paths[i * path_max ..][0..w.lens[i]];
                const root = w.roots[i].?;
                const st = self.statNoFollow(root, rel) orelse return;
                w.qids[i] = statFrom(st, "", qidPath(root, rel), null).qid;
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
            o.qid = if (s.root) |root|
                if (s.path_len == 0) root.stat().qid else if (self.facts(s)) |found| statFrom(found, "", qidPath(root, s.rel()), null).qid else null
            else
                ninep.tree.qid(.audio);
            return;
        }
        const root = s.root.?;
        const before = self.statNoFollow(root, s.rel()) orelse {
            o.refused = .no_such_file;
            return;
        };
        if (before.kind != .file) return;
        const file = root.dir.openFile(io, s.rel(), .{}) catch return;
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
        const converted = &self.shared.converted;
        const planned = converted.plan(placeOf(root, s.rel()), after, file) catch {
            file.close(io);
            o.refused = .out_of_memory;
            return;
        };
        if (planned) |plan| {
            o.track = converted.open(placeOf(root, s.rel()), after, plan, file) orelse {
                o.refused = .out_of_memory;
                return;
            };
        } else o.file = file;
        o.qid = statFrom(after, "", qidPath(root, s.rel()), null).qid;
    }

    fn openFolder(self: *Host, s: *const Slot) !*Folder {
        const f = try self.shared.gpa.create(Folder);
        errdefer self.shared.gpa.destroy(f);
        f.* = .{ .entries = if (s.root) |root| .{
            .disk = (try root.dir.openDir(self.shared.io, if (s.path_len == 0) "." else s.rel(), .{ .iterate = true, .follow_symlinks = false })).iterate(),
        } else .{ .roots = 0 } };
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
            switch (f.entries) {
                .disk => |*entries| entries.reader.reset(),
                .roots => |*next| next.* = 0,
            }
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
    fn nextName(self: *Host, s: *const Slot, f: *Folder) !Named {
        const io = self.shared.io;
        const entries = switch (f.entries) {
            .disk => |*entries| entries,
            .roots => |*next| {
                const root = self.shared.next(next) orelse return .end;
                defer self.shared.release(root);
                return keepEntry(f, root.stat());
            },
        };
        const root = s.root.?;
        const dir = entries.reader.dir;
        const entry = try entries.next(io) orelse return .end;
        if (!root.takes(if (s.path_len == 0) 0 else s.path_len + 1, entry.name)) return .passed_over;
        const st = dir.statFile(io, entry.name, .{ .follow_symlinks = false }) catch |e| switch (e) {
            error.Canceled => return error.Canceled,
            else => return .passed_over,
        };
        if (st.kind != .file and st.kind != .directory) return .passed_over;
        var path: [path_max]u8 = undefined;
        const rel = if (s.path_len == 0) entry.name else std.fmt.bufPrint(&path, "{s}/{s}", .{ s.rel(), entry.name }) catch unreachable;
        // a file's size is the served one's: read from the file once, then kept
        const served: ?u64 = if (st.kind != .file) null else if (try self.shared.converted.plan(placeOf(root, rel), st, null)) |plan| plan.size() else null;
        return keepEntry(f, statFrom(st, entry.name, qidPath(root, rel), served));
    }

    /// An entry made as a directory's read gives it.
    fn keepEntry(f: *Folder, entry: p.Stat) Named {
        const wrote = ninep.codec.encodeStat(&f.left, entry) catch return .passed_over;
        f.left_len = @intCast(wrote.len);
        return .made;
    }

    const Named = enum { made, passed_over, end };
};

/// A path's own number among qids: the same for a name however it is reached, and another in
/// another root.
fn qidPath(root: *const Root, rel: []const u8) u64 {
    return std.hash.XxHash64.hash(root.uid.value(), rel) | (1 << 63);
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
        self.conn.run(.{ .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(shared.now().value() + @as(u64, shared.open_ms) * std.time.ns_per_ms) } });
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

/// A host over two roots, for what is answered without the disk or a connection: no
/// connection is there, and nothing is asked of the folders.
fn hostAlone(host: *Host, shared: *Shared) !void {
    shared.* = .init(testing.io, testing.allocator, .from(0xD0), .from(0x11B), undefined);
    errdefer shared.deinit();
    shared.setName("a desktop");
    for ([_][]const u8{ "One", "Two" }, 1..) |name, uid| try shared.add(.from(uid), RootName.of(name).?, try Io.Dir.cwd().openDir(testing.io, ".", .{}));
    host.init(shared, undefined, &.{});
}

test "a name walked goes down, or up by one and no further than where the client attached; from a file nowhere" {
    var shared: Shared = undefined;
    var host: Host = undefined;
    try hostAlone(&host, &shared);
    defer shared.deinit();
    const Was = struct { place: Place, dir: bool = true, root: ?u64 = null, rel: []const u8 = "" };
    for ([_]struct { from: Was, name: []const u8, root: Place = .root, to: ?Was = null, why: ?core.Refusal = null }{
        .{ .from = .{ .place = .root }, .name = "device", .to = .{ .place = .device, .dir = false } },
        .{ .from = .{ .place = .root }, .name = "lib", .to = .{ .place = .lib } },
        .{ .from = .{ .place = .audio }, .name = "Two", .to = .{ .place = .audio, .root = 2 } },
        .{ .from = .{ .place = .audio }, .name = "two", .why = .no_such_file },
        .{ .from = .{ .place = .audio, .root = 1 }, .name = "a", .to = .{ .place = .audio, .root = 1, .rel = "a" } },
        .{ .from = .{ .place = .audio, .root = 1, .rel = "a" }, .name = "b", .to = .{ .place = .audio, .root = 1, .rel = "a/b" } },
        .{ .from = .{ .place = .audio, .root = 1, .rel = "a/b" }, .name = "..", .to = .{ .place = .audio, .root = 1, .rel = "a" } },
        .{ .from = .{ .place = .audio, .root = 1, .rel = "a" }, .name = "..", .to = .{ .place = .audio, .root = 1 } },
        .{ .from = .{ .place = .audio, .root = 1 }, .name = "..", .to = .{ .place = .audio } },
        .{ .from = .{ .place = .audio }, .name = "..", .to = .{ .place = .library } },
        .{ .from = .{ .place = .library }, .name = "..", .to = .{ .place = .lib } },
        .{ .from = .{ .place = .audio }, .name = "..", .root = .library, .to = .{ .place = .library } },
        .{ .from = .{ .place = .library }, .name = "..", .root = .library, .to = .{ .place = .library } },
        .{ .from = .{ .place = .audio, .root = 1, .rel = "a" }, .name = ".hidden", .why = .no_such_file },
        .{ .from = .{ .place = .root }, .name = "gone", .why = .no_such_file },
        .{ .from = .{ .place = .device, .dir = false }, .name = "..", .why = .not_a_directory },
        .{ .from = .{ .place = .audio, .dir = false, .root = 1, .rel = "a.wav" }, .name = "..", .why = .not_a_directory },
        .{ .from = .{ .place = .audio, .dir = false, .root = 1, .rel = "a.wav" }, .name = "x", .why = .not_a_directory },
    }) |case| {
        errdefer std.debug.print("from {t} '{s}': '{s}'\n", .{ case.from.place, case.from.rel, case.name });
        var at: Slot = .{ .place = case.from.place, .dir = case.from.dir, .root = if (case.from.root) |uid| shared.hold(.from(uid)) else null, .path_len = @intCast(case.from.rel.len) };
        defer if (at.root) |root| shared.release(root);
        @memcpy(at.path[0..case.from.rel.len], case.from.rel);
        try testing.expectEqual(case.why, host.step(&at, case.name, case.root));
        const to = case.to orelse continue;
        try testing.expectEqual(to.place, at.place);
        try testing.expectEqual(to.dir, at.dir);
        try testing.expectEqual(to.root, if (at.root) |root| root.uid.value() else null);
        try testing.expectEqualStrings(to.rel, at.rel());
    }
}

test "a path below a root is walked to its longest and no further" {
    var shared: Shared = undefined;
    var host: Host = undefined;
    try hostAlone(&host, &shared);
    defer shared.deinit();
    var at: Slot = .{ .place = .audio, .root = shared.hold(.from(1)), .path_len = 0 };
    defer shared.release(at.root.?);
    const most = at.root.?.pathMost();
    at.path_len = @intCast(most - 2);
    @memset(at.path[0..at.path_len], 'a');
    try testing.expectEqual(@as(?core.Refusal, .no_such_file), host.step(&at, "bb", .root));
    try testing.expectEqual(@as(?core.Refusal, null), host.step(&at, "b", .root));
    try testing.expectEqual(most, at.rel().len);
    // where the system opens longer ones, a client's whole path is what ends it: a deck takes no
    // path past the cap
    const cap = core.constants.files.path_bytes;
    const audio = "lib/" ++ &@as([Uid.text_bytes]u8, @splat('0')) ++ "/audio/";
    try testing.expectEqual(cap, audio.len + "Music/".len + Root.belowMost("Music".len, cap - 1));
    try testing.expectEqual(cap, audio.len + core.files.op.name_bytes + 1 + Root.belowMost(core.files.op.name_bytes, cap - 1));
    try testing.expectEqual(1023, Root.belowMost("Music".len, 1023));
}

test "the tree's own: a walk of several names, an open to read alone, device's length as it reads, and a listing read out of step refused" {
    var shared: Shared = undefined;
    var host: Host = undefined;
    try hostAlone(&host, &shared);
    defer shared.deinit();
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
