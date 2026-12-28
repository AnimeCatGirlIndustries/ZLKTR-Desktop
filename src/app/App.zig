//! The application's owner: the one task that changes the application's state
//! (docs/spec/app.md). A shell posts commands; the tasks the owner started tell it what
//! happened; it changes its state, publishes the sections that moved, says what happened
//! as events, and wakes the shell. Nothing else writes that state.
//!
//! Placed once, by `init`, and not moved: it holds its mailbox, its published state and
//! what every served connection shares.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Command = @import("Command.zig").Command;
const State = @import("State.zig");
const Host = @import("Host.zig");
const Store = @import("Store.zig");
const Files = @import("Files.zig");
const Scan = @import("Scan.zig");
const roots = @import("roots.zig");
const value = @import("value.zig");
const Serve = @import("net/Serve.zig");
const Discovery = @import("net/Discovery.zig");
const Outward = @import("net/Outward.zig");
const Report = @import("net/Report.zig");
const Log = @import("net/Log.zig");

const App = @This();
const Uid = core.ids.Uid;

pub const Options = struct {
    /// Listen on loopback alone; on every interface otherwise.
    loopback: bool = false,
    /// Where each 9P message's type and size is written while tracing is on.
    trace: ?*Log = null,
    /// How many seconds pass between two looks for each root's folder; a test's own.
    look_s: u8 = 5,
};

const Line = core.text.Text(State.Event.text_most);

/// What reaches the owner, one at a time.
const Message = union(enum) {
    command: Command,
    report: Report.Report,
    /// A pairing with another device stood: its key is kept.
    paired: struct { uid: Uid, address: Io.net.IpAddress },
    /// The pairing with another device is over, however it went.
    pairing_over,
    /// A line a task asks to have said.
    say: Line,
    /// What came of a folder a person asked to add: open, with its real path, or why it is not.
    adding: union(enum) { open: struct { path: State.Path, dir: Io.Dir }, refused: Line },
    /// What a look for a root's folder found.
    looked: struct {
        uid: Uid,
        found: union(enum) {
            /// Nothing new: the one served, still there, or a look the system had no means for.
            same,
            /// The folder, open; not the one served, if one is.
            there: Io.Dir,
            away: anyerror,
        },
    },
    /// A scan is over.
    scanned: struct { uid: Uid, number: u32, said: Scan.Said },
    /// A second passed.
    tick,
};

/// A device the owner knows of: heard by discovery, or paired with by its address.
const Known = struct {
    uid: Uid,
    kind: core.discovery.Kind = .other,
    name: State.Name = .{},
    address: ?[4]u8 = null,
    port: u16 = 0,
    heard: bool = false,
};

/// What the owner is at that may take as long as something outside takes: said when a stop
/// has waited for it long enough.
const Doing = enum(u8) {
    working,
    listening,
    keeping_settings,
    ending_tasks,
    withdrawing,
    closing_connections,
    closing_folders,

    fn words(self: Doing) []const u8 {
        return switch (self) {
            .working => "a command under way",
            .listening => "listening on the port",
            .keeping_settings => "writing the settings",
            .ending_tasks => "ending what was asked of other devices and of folders",
            .withdrawing => "withdrawing the announcement",
            .closing_connections => "closing the connections that read the folders",
            .closing_folders => "closing the folders",
        };
    }
};

/// The longest a shell waits for the application to stop.
pub const stop_most: Io.Duration = .fromSeconds(5);

io: Io,
gpa: std.mem.Allocator,
host: Host,
options: Options,
doing: std.atomic.Value(Doing) = .init(.working),
/// The owner's task has ended; and the task that waits for that.
ended: Io.Event = .unset,
ending: Io.Future(void) = .{ .any_future = null, .result = {} },
/// What a shell reads.
state: State = .{},

mailbox: Io.Queue(Message),
mailbox_buffer: [256]Message = undefined,
/// The owner is waiting for tasks to end: what they would tell is dropped, and the owner
/// makes that state again itself when they have ended.
gathering: std.atomic.Value(bool) = .init(false),

kept: Store.Kept,
/// Why nothing is kept in this run, in words, as published: the settings that are there were
/// not read, or have a wrong line, and a save would lose what they say. Empty while what is
/// set is kept.
unkept: State.Unkept = .{},
shared: Serve.Shared,
files: Files,
listener: ?Io.net.Server = null,
/// The accept loop and its connections; discovery; everything else the owner started.
serving: Io.Group = .init,
announcing: Io.Group = .init,
tasks: Io.Group = .init,

known: [State.devices_most]?Known = @splat(null),
/// The networks this computer is on, as the platform last gave them.
networks: [State.networks_most]State.Network = undefined,
networks_len: usize = 0,
/// How each kept root stands, in the kept roots' order.
standing: [State.roots_most]struct {
    is: State.Root.Standing = .opening,
    /// A task is looking for its folder.
    looking: bool = false,
    /// The number of the scan of it under way.
    scan: ?u32 = null,
} = @splat(.{}),
/// Folders being opened to be added: at most as many as there can be roots, however long the
/// disks they are on take.
adding: u8 = 0,
/// Seconds since the roots were last looked for.
since_look: u8 = 0,
discovery: @FieldType(State.This, "discovery") = .off,
address: [4]u8 = @splat(0),
pairing_outward: bool = false,
/// The code's end last said, by its time: each end is said once.
code_ended_at: u64 = 0,
/// The first of the files a shell asked to see; none until one asks.
rows_from: ?u32 = null,
events_said: u32 = 0,
/// Something was published or said since the shell was last woken.
moved: bool = false,
/// No section has been published yet: the first publication is of every one, so that a
/// shell's first read finds each.
unpublished: bool = true,
published: struct {
    this: State.This = .{},
    share: State.Share = .{},
    roots: [State.roots_most]State.Root = undefined,
    roots_len: usize = 0,
    /// The window as published, of the files at that change of them, from that row on.
    files: State.Files = .{},
    files_change: u32 = 0,
    files_from: ?u32 = null,
    devices: [State.devices_most]State.Device = undefined,
    devices_len: usize = 0,
    networks: [State.networks_most]State.Network = undefined,
    networks_len: usize = 0,
    pairing: State.Pairing = .{},
} = .{},

/// In place. Reads what was kept between runs, and draws this computer's uid and its library's at the first.
/// Settings that are there and cannot be read are left as they are: this run has a uid of
/// its own and the defaults, and keeps nothing. Those with a wrong line are used but for that
/// line, and left as they are too.
pub fn init(self: *App, io: Io, gpa: std.mem.Allocator, host: Host, options: Options) void {
    self.* = .{
        .io = io,
        .gpa = gpa,
        .host = host,
        .options = options,
        .mailbox = undefined,
        .kept = .{},
        .shared = undefined,
        .files = .init(io, gpa),
    };
    self.mailbox = .init(&self.mailbox_buffer);
    if (Store.load(io, host.data)) |loaded| {
        self.kept = loaded.kept;
        if (loaded.wrong) |wrong| self.keepsNothing("line {d} of " ++ Store.file_name ++ " {s}. The other lines are used, and nothing is kept until a start finds no line wrong", .{ wrong.line, wrong.why.words() });
    } else |e| if (e == error.NoUid)
        self.keepsNothing(Store.file_name ++ " has no uid line, or a wrong one: this run is another device, and keeps nothing. Write uid = and this computer's 16 digits in it, or delete it to begin as a new device", .{})
    else
        self.keepsNothing(Store.file_name ++ " was not read: {s}. It is left as it is: until a start reads it this computer is another device, and nothing is kept", .{@errorName(e)});
    const fresh = self.kept.uid == null;
    if (fresh) self.kept.uid = self.drawn();
    const no_library = self.kept.library == null;
    if (no_library) self.kept.library = self.drawn();
    self.shared = .init(io, gpa, self.kept.uid.?, self.kept.library.?, .{ .context = self, .call = told });
    self.shared.accepted = host.network.accepted;
    self.shared.trace = options.trace;
    self.shared.setName(self.kept.name.slice());
    self.shared.converted.setLimit(@as(u64, self.kept.converted_mib) * 1024 * 1024);
    // the one folder an earlier version shared is a root from now on
    const shared = self.kept.share;
    self.kept.share = null;
    if (shared) |path| {
        if (self.nestedWith(path)) |root| self.saysNested(root, path) else if (!self.kept.add(self.drawn(), path)) self.say("cannot add: there is no room for one more folder, {s}", .{path.slice()});
    }
    if ((fresh or no_library or shared != null) and self.unkept.len == 0) self.keep();
    self.networks_len = host.network.networks(io, &self.networks);
    self.publish();
}

/// A command from a shell, copied. False when the mailbox is full or the application is
/// stopping: the command was not taken, and the shell says so. Never waits.
pub fn post(self: *App, command: Command) bool {
    const n = self.mailbox.putUncancelable(self.io, &.{.{ .command = command }}, 0) catch return false;
    return n == 1;
}

/// The owner's task, until cancelled. What it started is stopped and waited for before
/// it returns.
///
/// It is cancelled only while it waits for a message. A cancellation is given once: met
/// inside a command it would end what the command was doing, a save among it, be said as
/// that thing's failure, and never reach the wait that ends this task.
pub fn run(self: *App) Io.Cancelable!void {
    const io = self.io;
    const before = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(before);
    defer self.stop();
    self.listen();
    self.lookForRoots();
    self.serve();
    // Nobody has yet said where discovery runs: with one network to be found on, it is
    // that one, and it is kept as the choice. With several, a person chooses. Settings not
    // read, or a wrong line, may hold a choice, off among them, so nothing is chosen over them.
    if (self.unkept.len == 0 and !self.kept.interface_chosen and self.networks_len == 1) {
        self.kept.interface = self.networks[0].name;
        self.kept.interface_chosen = true;
        self.keep();
        self.say("announcing on {s}: the one network this computer is on", .{self.networks[0].name.slice()});
    }
    if (self.kept.interface) |interface| self.announce(interface.slice());
    self.tasks.concurrent(io, clock, .{self}) catch self.say("no task for the clock: a code's seconds will not count down", .{});
    self.publish();
    while (true) {
        _ = io.swapCancelProtection(.unblocked);
        const got = self.mailbox.getOne(io);
        _ = io.swapCancelProtection(.blocked);
        const message = got catch |e| switch (e) {
            error.Canceled => return error.Canceled,
            error.Closed => return,
        };
        self.take(message);
        self.publish();
    }
}

/// Tells the owner, whose task is `owner`, to stop, and waits for it up to `most`. Null
/// when it has stopped. Otherwise the words for what it still waits for, a volume that does
/// not answer for one: no task can be taken out of a system call that does not return. The
/// application, its `io` and its files' directory are then still in use, so the caller
/// leaves all of them as they are and ends the process.
pub fn end(self: *App, owner: *Io.Future(Io.Cancelable!void), most: Io.Duration) ?[]const u8 {
    const io = self.io;
    self.ending = io.concurrent(cancelOwner, .{ self, owner }) catch {
        // no task to wait beside: the wait has no bound
        owner.cancel(io) catch {};
        return null;
    };
    self.ended.waitTimeout(io, .{ .duration = .{ .raw = most, .clock = .awake } }) catch |e| switch (e) {
        error.Timeout => return self.doing.load(.acquire).words(),
        error.Canceled => io.recancel(),
    };
    self.ending.await(io);
    return null;
}

fn cancelOwner(self: *App, owner: *Io.Future(Io.Cancelable!void)) void {
    owner.cancel(self.io) catch {};
    self.ended.set(self.io);
}

/// The owner is at `what` until the value given back is put back.
fn at(self: *App, what: Doing) Doing {
    return self.doing.swap(what, .acq_rel);
}

fn stop(self: *App) void {
    const io = self.io;
    // nothing more is taken, and what was taken before is carried out
    self.mailbox.close(io);
    while (self.mailbox.getOneUncancelable(io)) |message| self.take(message) else |_| {}
    self.gathering.store(true, .release);
    _ = self.at(.ending_tasks);
    self.tasks.cancel(io);
    _ = self.at(.withdrawing);
    self.announcing.cancel(io);
    _ = self.at(.closing_connections);
    self.serving.cancel(io);
    _ = self.at(.closing_folders);
    if (self.listener) |*listener| listener.deinit(io);
    self.listener = null;
    self.shared.deinit();
    self.files.deinit();
}

// ---- what reaches the owner

fn told(context: *anyopaque, report: Report.Report) void {
    const self: *App = @ptrCast(@alignCast(context));
    self.send(.{ .report = report });
}

/// From any task: a message for the owner. Waits for room in the mailbox, a millisecond at
/// a time, unless the owner is itself waiting for tasks to end; then the message is
/// dropped, so a task the owner waits for never waits for the owner.
fn send(self: *App, message: Message) void {
    while (true) {
        const n = self.mailbox.putUncancelable(self.io, &.{message}, 0) catch return;
        if (n == 1 or self.gathering.load(.acquire)) return;
        self.io.sleep(.fromMilliseconds(1), .awake) catch {
            // cancelled while waiting: the message is dropped and the cancellation kept
            // for the task's own next wait
            self.io.recancel();
            return;
        };
    }
}

/// From a task of `tasks`, which the owner waits for only once it has cancelled it: a message
/// that holds an open folder, so it is never dropped with nobody told. False when it was not
/// taken: the folder is the caller's still.
fn hand(self: *App, message: Message) bool {
    while (true) {
        const n = self.mailbox.putUncancelable(self.io, &.{message}, 0) catch return false;
        if (n == 1) return true;
        self.io.sleep(.fromMilliseconds(1), .awake) catch {
            self.io.recancel();
            return false;
        };
    }
}

fn sendLine(self: *App, comptime format: []const u8, args: anytype) void {
    var line: Line = .{};
    line.len = @intCast(State.words(&line.bytes, format, args).len);
    self.send(.{ .say = line });
}

fn take(self: *App, message: Message) void {
    switch (message) {
        .command => |command| self.obey(command),
        .report => |report| self.heard(report),
        .paired => |p| {
            self.remember(p.uid, p.address);
            self.say("paired with {s}: its key is kept for its connection back", .{&p.uid.text()});
        },
        .pairing_over => self.pairing_outward = false,
        .say => |line| self.say("{s}", .{line.slice()}),
        .adding => |a| {
            self.adding -= 1;
            switch (a) {
                .open => |open| self.addRoot(open.path, open.dir),
                .refused => |line| self.say("{s}", .{line.slice()}),
            }
        },
        .looked => |l| self.rootLooked(l.uid, l.found),
        .scanned => |s| self.scanOver(s.uid, s.number, &s.said),
        // each second: the networks are looked at again; the code's seconds are counted
        // at every publication
        .tick => {
            self.networks_len = self.host.network.networks(self.io, &self.networks);
            self.since_look +|= 1;
            if (self.since_look >= self.options.look_s) self.lookForRoots();
        },
    }
}

// ---- commands

fn obey(self: *App, command: Command) void {
    const io = self.io;
    switch (command) {
        .name => |name| {
            // discovery holds the name it announces: it is ended before the name changes
            self.quiet(&self.announcing);
            self.kept.name = name;
            self.shared.setName(name.slice());
            self.keep();
            self.say("name is \"{s}\"", .{name.slice()});
            if (self.kept.interface) |interface| self.announce(interface.slice());
        },
        .add => |path| {
            if (self.adding == State.roots_most) return self.say("cannot add: {d} folders asked for before are not open yet, {s}", .{ self.adding, path.slice() });
            self.tasks.concurrent(io, openToAdd, .{ self, path }) catch return self.say("cannot add: no task could be started, {s}", .{path.slice()});
            self.adding += 1;
        },
        .remove => |uid| {
            const i = self.rootAt(uid) orelse return self.say("remove refused: there is no such folder here", .{});
            const root = self.kept.roots[i];
            self.kept.remove(i);
            std.mem.copyForwards(@TypeOf(self.standing[0]), self.standing[i .. self.standing.len - 1], self.standing[i + 1 ..]);
            self.standing[self.standing.len - 1] = .{};
            self.keep();
            self.unserve(uid);
            self.files.forget(uid);
            self.say("removed {s}: {s}", .{ root.name.slice(), root.path.slice() });
        },
        .scan, .rescan => for (0..self.kept.roots_len) |i| self.scan(i, command == .rescan),
        // each says so when it has ended
        .stop_scan => for (self.kept.list()) |*root| self.files.halt(root.uid),
        .sort => |order| self.files.sort(order.column, order.down),
        .rows => |first| self.rows_from = first,
        .port => |port| {
            // kept before anything of the old one is waited for
            self.kept.port = port;
            self.keep();
            self.quiet(&self.announcing);
            self.quietServing();
            if (self.listener) |*listener| listener.deinit(io);
            self.listener = null;
            self.listen();
            self.serve();
            if (self.kept.interface) |interface| self.announce(interface.slice());
        },
        .announce => |interface| {
            self.kept.interface = interface;
            self.kept.interface_chosen = true;
            self.keep();
            self.announce(if (interface) |i| i.slice() else null);
        },
        .pair => |p| {
            if (self.pairing_outward) return self.say("pair refused: a pairing is under way", .{});
            const address = self.where(p.device) orelse return self.say("pair refused: no address is known for that device", .{});
            self.tasks.concurrent(io, pair, .{ self, address, p.code }) catch return self.say("pair refused: no task could be started", .{});
            self.pairing_outward = true;
        },
        .show_code => {
            var bits: [8]u8 = undefined;
            io.random(&bits);
            self.shared.showCode(std.mem.readInt(u64, &bits, .little));
            const shown = self.shared.pairingView().view;
            if (shown.text()) |text| self.say("code {s} shown: a minute, {d} tries", .{ &text, shown.tries });
        },
        .hide_code => self.shared.cancelCode(),
        .list => |read| {
            const device = self.who(read.device) orelse return self.say("list refused: that device is not known: pair with it first", .{});
            self.tasks.concurrent(io, list, .{ self, device.uid, device.address, read.path }) catch self.say("list refused: no task could be started", .{});
        },
        .fetch => |read| {
            const device = self.who(read.device) orelse return self.say("fetch refused: that device is not known: pair with it first", .{});
            self.tasks.concurrent(io, fetch, .{ self, device.uid, device.address, read.path }) catch self.say("fetch refused: no task could be started", .{});
        },
        .trace => |on| {
            self.shared.tracing.store(on, .release);
            self.say("trace {s}: connections accepted from now on", .{if (on) "on" else "off"});
        },
    }
}

// ---- the folders a person added

fn rootAt(self: *const App, uid: Uid) ?usize {
    for (self.kept.list(), 0..) |*root, i| if (root.uid == uid) return i;
    return null;
}

/// A uid that nothing kept here has.
fn drawn(self: *App) Uid {
    while (true) {
        var bits: [8]u8 = undefined;
        self.io.random(&bits);
        const uid: Uid = .from(std.mem.readInt(u64, &bits, .little));
        if (uid != self.kept.uid and uid != self.kept.library and self.rootAt(uid) == null) return uid;
    }
}

/// A folder to add, opened by a task: a disk may take as long as it likes to answer.
fn openToAdd(self: *App, path: State.Path) Io.Cancelable!void {
    const io = self.io;
    var dir = Io.Dir.cwd().openDir(io, path.slice(), .{ .iterate = true }) catch |e| {
        if (e == error.Canceled) return error.Canceled;
        return self.notAdded(e, &path);
    };
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const real = if (dir.realPath(io, &buffer)) |len| value.folder(buffer[0..len]) else |e| e;
    const message: Message = .{ .adding = .{ .open = .{ .path = real catch |e| {
        dir.close(io);
        if (e == error.Canceled) return error.Canceled;
        return self.notAdded(e, &path);
    }, .dir = dir } } };
    if (!self.hand(message)) dir.close(io);
}

fn notAdded(self: *App, why: anyerror, path: *const State.Path) void {
    var line: Line = .{};
    line.len = @intCast(State.words(&line.bytes, "cannot add: {s}, {s}", .{ @errorName(why), path.slice() }).len);
    _ = self.hand(.{ .adding = .{ .refused = line } });
}

/// A folder the owner has no use for, closed by a task: a volume may take its time over it.
fn letGo(self: *App, dir: Io.Dir) void {
    self.tasks.concurrent(self.io, closeFolder, .{ self.io, dir }) catch dir.close(self.io);
}

fn closeFolder(io: Io, dir: Io.Dir) void {
    dir.close(io);
}

fn nestedWith(self: *const App, path: State.Path) ?*const Store.Root {
    for (self.kept.list()) |*root| if (roots.nested(root.path.slice(), path.slice())) return root;
    return null;
}

fn saysNested(self: *App, root: *const Store.Root, path: State.Path) void {
    self.say("cannot add: it is {s}, or one of the two is in the other: {s}", .{ root.name.slice(), path.slice() });
}

fn addRoot(self: *App, path: State.Path, dir: Io.Dir) void {
    if (self.nestedWith(path)) |root| {
        self.letGo(dir);
        return self.saysNested(root, path);
    }
    const uid = self.drawn();
    if (!self.kept.add(uid, path)) {
        self.letGo(dir);
        return self.say("cannot add: there is no room for one more folder, {s}", .{path.slice()});
    }
    self.keep();
    self.serveRoot(self.kept.roots_len - 1, dir);
}

/// A look for each root's folder that none is under way for, each by a task of its own: one
/// disk that does not answer holds up no other.
fn lookForRoots(self: *App) void {
    self.since_look = 0;
    for (self.kept.list(), self.standing[0..self.kept.roots_len]) |*root, *standing| {
        if (standing.looking) continue;
        // with no task to be had the next look is as good
        self.tasks.concurrent(self.io, look, .{ self, root.uid, root.path }) catch continue;
        standing.looking = true;
    }
}

/// Whether a root's folder is there, by its path: a disk that went and came back has the same
/// folder, and a handle that is dead.
fn look(self: *App, uid: Uid, path: State.Path) Io.Cancelable!void {
    const io = self.io;
    const dir = Io.Dir.cwd().openDir(io, path.slice(), .{ .iterate = true }) catch |e| {
        _ = self.hand(.{
            .looked = .{
                .uid = uid,
                .found = switch (e) {
                    error.Canceled => return error.Canceled,
                    // these say nothing of the folder: how it stands is left until a look can tell
                    error.ProcessFdQuotaExceeded, error.SystemFdQuotaExceeded, error.SystemResources => .same,
                    else => .{ .away = e },
                },
            },
        });
        return;
    };
    if (self.shared.hold(uid)) |root| {
        defer self.shared.release(root);
        if (isSame(io, root.dir, dir)) {
            dir.close(io);
            _ = self.hand(.{ .looked = .{ .uid = uid, .found = .same } });
            return;
        }
    }
    if (!self.hand(.{ .looked = .{ .uid = uid, .found = .{ .there = dir } } })) dir.close(io);
}

fn isSame(io: Io, served: Io.Dir, found: Io.Dir) bool {
    const a = served.stat(io) catch return false;
    const b = found.stat(io) catch return false;
    return a.inode == b.inode;
}

fn rootLooked(self: *App, uid: Uid, found: @FieldType(@FieldType(Message, "looked"), "found")) void {
    const i = self.rootAt(uid) orelse return switch (found) {
        // removed meanwhile
        .there => |dir| self.letGo(dir),
        .same, .away => {},
    };
    const root = &self.kept.roots[i];
    self.standing[i].looking = false;
    switch (found) {
        .same => {},
        .there => |dir| {
            self.unserve(uid);
            self.serveRoot(i, dir);
        },
        .away => |why| {
            if (self.standing[i].is == .away) return;
            self.standing[i].is = .away;
            self.unserve(uid);
            self.say("{s} is not there ({s}), and is looked for until it is: {s}", .{ root.name.slice(), @errorName(why), root.path.slice() });
        },
    }
}

fn serveRoot(self: *App, i: usize, dir: Io.Dir) void {
    const root = &self.kept.roots[i];
    self.shared.add(root.uid, root.name, dir) catch |e| {
        self.letGo(dir);
        self.standing[i].is = .away;
        return self.say("cannot serve {s}: {s}", .{ root.name.slice(), @errorName(e) });
    };
    self.standing[i].is = .served;
    self.say("serving {s} as lib/{s}/audio/{s}", .{ root.path.slice(), &self.shared.library_text, root.name.slice() });
    self.scan(i, false);
}

/// A scan of a root, in place of any of it under way. A root that is not there has one when it
/// is served again.
fn scan(self: *App, i: usize, again: bool) void {
    const root = &self.kept.roots[i];
    const served = self.shared.hold(root.uid) orelse return;
    const number = self.files.begin(root.uid, root.name);
    self.tasks.concurrent(self.io, scanTask, .{ self, served, root.path, number, again }) catch {
        self.shared.release(served);
        self.files.halt(root.uid);
        self.standing[i].scan = null;
        return self.say("cannot scan {s}: no task could be started", .{root.name.slice()});
    };
    self.standing[i].scan = number;
}

fn scanTask(self: *App, root: *Serve.Root, path: State.Path, number: u32, again: bool) void {
    const uid = root.uid;
    const said = Scan.run(self.io, self.gpa, &self.files, root, path.slice(), number, again);
    self.shared.release(root);
    _ = self.hand(.{ .scanned = .{ .uid = uid, .number = number, .said = said } });
}

fn scanOver(self: *App, uid: Uid, number: u32, said: *const Scan.Said) void {
    // its root removed, or another begun in its place
    const i = self.rootAt(uid) orelse return;
    if (self.standing[i].scan != number) return;
    self.standing[i].scan = null;
    const name = self.kept.roots[i].name.slice();
    self.say("{s} {s}: {d} audio files met, {d} read", .{ switch (said.end) {
        .whole => "scanned",
        .stopped => "scan stopped,",
        .out_of_memory => "scan ended for want of memory,",
    }, name, said.met, said.read });
    if (said.unread != 0) self.say("{d} could not be read in {s}, the first {s}", .{ said.unread, name, said.first_unread.slice() });
    if (said.left_out != 0) self.say("{d} left out in {s}: a name no controller can be given, or more than {d} files", .{ said.left_out, name, Files.files_most });
}

/// A root served no longer, if it is. Its folder is closed by a task, for a disk that is gone
/// may take its time over that.
fn unserve(self: *App, uid: Uid) void {
    const root = self.shared.remove(uid) orelse return;
    self.tasks.concurrent(self.io, Serve.Shared.release, .{ &self.shared, root }) catch self.shared.release(root);
}

fn listen(self: *App) void {
    const before = self.at(.listening);
    defer _ = self.at(before);
    const port = self.kept.port;
    const address: Io.net.IpAddress = if (self.options.loopback) .{ .ip4 = .loopback(port) } else .{ .ip4 = .unspecified(port) };
    // never with `std.Io`'s `reuse_address`: it lets a second server share the port
    const listener = if (self.host.network.listen) |platform| platform(address) else address.listen(self.io, .{});
    self.listener = listener catch |e| {
        self.say("cannot listen on port {d}: {s}", .{ port, @errorName(e) });
        return;
    };
    self.say("listening on port {d}, {s}", .{ self.listener.?.socket.address.getPort(), if (self.options.loopback) "on this computer only" else "on every network this computer is on" });
}

fn serve(self: *App) void {
    const listener = if (self.listener) |*l| l else return;
    self.serving.concurrent(self.io, Serve.run, .{ &self.shared, listener }) catch self.say("not serving: no task could be started", .{});
}

/// Discovery on `interface`, in place of any running; none stops it.
fn announce(self: *App, interface: ?[]const u8) void {
    const io = self.io;
    self.quiet(&self.announcing);
    const name = interface orelse return;
    const listener = self.listener orelse return self.say("not announced: nothing is listening", .{});
    const options = self.host.network.advertisement(io, name) catch |e| return self.say("cannot announce on {s}: {s}", .{ name, @errorName(e) });
    const announced: Discovery.Announced = .{
        .uid = self.shared.uid,
        .kind = .desktop,
        .name = self.kept.name.slice(),
        .host_prefix = "desktop",
        .port = listener.socket.address.getPort(),
    };
    self.announcing.concurrent(io, Discovery.run, .{ io, announced, options, self.shared.sink }) catch self.say("not announced: no task could be started", .{});
}

/// A group's tasks cancelled and waited for. What they would tell meanwhile is dropped.
fn quiet(self: *App, group: *Io.Group) void {
    const before = if (group == &self.announcing) self.at(.withdrawing) else self.doing.load(.monotonic);
    defer _ = self.at(before);
    self.gathering.store(true, .release);
    group.cancel(self.io);
    self.gathering.store(false, .release);
    if (group == &self.announcing) {
        // nothing is heard with no discovery running
        self.discovery = .off;
        self.address = @splat(0);
        for (&self.known) |*slot| if (slot.*) |*k| {
            k.heard = false;
        };
        self.forgetUnreachable();
    }
}

fn quietServing(self: *App) void {
    const before = self.at(.closing_connections);
    defer _ = self.at(before);
    const were = self.shared.connections();
    self.quiet(&self.serving);
    if (were != 0) self.say("{d} connections closed", .{were});
}

/// The settings that are there are not to be saved over in this run: why, said and published.
fn keepsNothing(self: *App, comptime format: []const u8, args: anytype) void {
    self.unkept.len = @intCast(State.words(&self.unkept.bytes, format, args).len);
    self.say("settings: {s}", .{self.unkept.slice()});
}

fn keep(self: *App) void {
    if (self.unkept.len != 0) return self.say("settings not kept: {s}", .{self.unkept.slice()});
    const before = self.at(.keeping_settings);
    defer _ = self.at(before);
    Store.save(self.io, self.host.data, &self.kept) catch |e| self.say("settings not kept: {s}", .{@errorName(e)});
}

// ---- tasks the owner starts for another device

fn pair(self: *App, address: Io.net.IpAddress, code: [State.Pairing.digits]u8) Io.Cancelable!void {
    var why: []const u8 = "";
    if (Outward.pair(&self.shared, address, &code, &why)) |uid| {
        self.send(.{ .paired = .{ .uid = uid, .address = address } });
    } else |e| switch (e) {
        error.Canceled => return error.Canceled,
        error.Failed => self.sendLine("pairing failed: {s}", .{why}),
    }
    self.send(.pairing_over);
}

fn list(self: *App, peer: Uid, address: Io.net.IpAddress, path: State.TreePath) Io.Cancelable!void {
    var why: []const u8 = "";
    const Entries = struct {
        app: *App,
        pub fn entry(entries: @This(), e: core.listing.Entry) void {
            if (e.directory) entries.app.sendLine("  dir\t{s}", .{e.name}) else entries.app.sendLine("  {d}\t{s}", .{ e.bytes, e.name });
        }
    };
    if (Outward.list(&self.shared, peer, address, path.slice(), Entries{ .app = self }, &why)) |count| {
        self.sendLine("listed {s}: {d} entries, /{s}", .{ &peer.text(), count, path.slice() });
    } else |e| switch (e) {
        error.Canceled => return error.Canceled,
        error.Failed => self.sendLine("list failed: {s}", .{why}),
    }
}

fn fetch(self: *App, peer: Uid, address: Io.net.IpAddress, path: State.TreePath) Io.Cancelable!void {
    var why: []const u8 = "";
    if (Outward.fetch(&self.shared, peer, address, path.slice(), &why)) |fetched| {
        self.sendLine("fetched {s}: {d} bytes, hash {x:0>16}, /{s}", .{ &peer.text(), fetched.bytes, fetched.hash, path.slice() });
    } else |e| switch (e) {
        error.Canceled => return error.Canceled,
        error.Failed => self.sendLine("fetch failed: {s}", .{why}),
    }
}

fn clock(self: *App) Io.Cancelable!void {
    while (true) {
        try self.io.sleep(.fromSeconds(1), .awake);
        // a second that finds the mailbox full is not missed: the next says the same
        _ = self.mailbox.putUncancelable(self.io, &.{.tick}, 0) catch return;
    }
}

// ---- what the tasks tell

fn heard(self: *App, report: Report.Report) void {
    switch (report) {
        .connection => |c| switch (c) {
            .accepted => self.say("connection accepted", .{}),
            .closed => self.say("connection closed", .{}),
            .turned_away => self.say("a connection was turned away: {d} are being served", .{Serve.connections_most}),
        },
        .attached => |a| self.say("attached, sealed: {s} by {s}", .{ &a.client.text(), switch (a.proved) {
            .code => "the code shown",
            .session => "its key",
        } }),
        // the code's view is read at every publication
        .pairing => {},
        .discovery => |d| switch (d) {
            .announced => |on| {
                self.discovery = .announced;
                self.address = on.address;
                self.say("announced on {s} at {d}.{d}.{d}.{d}", .{ on.name.toSlice(), on.address[0], on.address[1], on.address[2], on.address[3] });
            },
            .retrying => |r| {
                self.discovery = .retrying;
                self.say("discovery unavailable ({s}: {s}); again in {d} s; serving is untouched", .{ @tagName(r.stage), @errorName(r.why), r.seconds });
            },
        },
        .devices => |table| self.devicesAre(&table),
    }
}

/// The devices heard now, whole: each new one said, each gone one said.
fn devicesAre(self: *App, table: *const Report.Devices) void {
    for (&self.known) |*slot| if (slot.*) |*k| {
        const still = for (table) |entry| {
            if (entry) |peer| if (peer.uid == k.uid) break true;
        } else false;
        if (k.heard and !still) self.say("{s} is no longer heard", .{&k.uid.text()});
        k.heard = still;
    };
    for (table) |entry| if (entry) |peer| {
        const slot = self.slotFor(peer.uid) orelse continue;
        const was_heard = if (slot.*) |k| k.heard and k.address != null else false;
        slot.* = .{
            .uid = peer.uid,
            .kind = peer.kind,
            .name = State.Name.of(peer.nameText()).?,
            .address = peer.address4,
            .port = peer.port,
            .heard = true,
        };
        if (!was_heard) {
            if (peer.address4) |a| {
                self.say("heard {s} \"{s}\" {s} at {d}.{d}.{d}.{d}:{d}", .{ @tagName(peer.kind), peer.nameText(), &peer.uid.text(), a[0], a[1], a[2], a[3], peer.port });
            } else self.say("heard {s} \"{s}\" {s}, with no IPv4 address", .{ @tagName(peer.kind), peer.nameText(), &peer.uid.text() });
        }
    };
    self.forgetUnreachable();
}

/// A device's place among those known, or a free one; null when every place is held by
/// another.
fn slotFor(self: *App, uid: Uid) ?*?Known {
    for (&self.known) |*slot| if (slot.*) |k| if (k.uid == uid) return slot;
    for (&self.known) |*slot| if (slot.* == null) return slot;
    return null;
}

/// A device neither heard nor paired is let go.
fn forgetUnreachable(self: *App) void {
    for (&self.known) |*slot| if (slot.*) |k| {
        if (!k.heard and self.shared.keyFor(k.uid) == null) slot.* = null;
    };
}

/// A device paired with by its address is known by it from then on.
fn remember(self: *App, uid: Uid, address: Io.net.IpAddress) void {
    const slot = self.slotFor(uid) orelse return;
    var known: Known = slot.* orelse .{ .uid = uid };
    switch (address) {
        .ip4 => |ip4| {
            known.address = ip4.bytes;
            known.port = ip4.port;
        },
        .ip6 => {},
    }
    slot.* = known;
}

/// Where a device named in a command is reached.
fn where(self: *App, device: Command.Device) ?Io.net.IpAddress {
    switch (device) {
        .address => |address| return address,
        .uid => |uid| {
            for (self.known) |slot| if (slot) |k| if (k.uid == uid) {
                const a = k.address orelse return null;
                return .{ .ip4 = .{ .bytes = a, .port = k.port } };
            };
            return null;
        },
    }
}

/// A device named in a command, as one known: its uid and where it is reached.
fn who(self: *App, device: Command.Device) ?struct { uid: Uid, address: Io.net.IpAddress } {
    for (self.known) |slot| if (slot) |k| {
        const a = k.address orelse continue;
        const matches = switch (device) {
            .uid => |uid| uid == k.uid,
            .address => |address| switch (address) {
                .ip4 => |ip4| std.mem.eql(u8, &ip4.bytes, &a) and ip4.port == k.port,
                .ip6 => false,
            },
        };
        if (matches) return .{ .uid = k.uid, .address = .{ .ip4 = .{ .bytes = a, .port = k.port } } };
    };
    return null;
}

// ---- what a shell reads

/// One thing that happened, in words a shell shows as they are. A ring the shell has not
/// emptied loses the event: its number is then missing from what the shell reads.
fn say(self: *App, comptime format: []const u8, args: anytype) void {
    self.events_said += 1;
    var event: State.Event = .{ .number = self.events_said };
    event.len = @intCast(State.words(&event.text, format, args).len);
    _ = self.state.events.push(&event);
    self.moved = true;
}

/// Each section made from the owner's state and published if it differs from what was
/// last published; the shell woken if anything moved or was said.
fn publish(self: *App) void {
    const this: State.This = .{
        .uid = self.shared.uid.value(),
        .name = self.kept.name,
        .port = if (self.listener) |l| l.socket.address.getPort() else 0,
        .interface = self.kept.interface orelse .{},
        .address = self.address,
        .discovery = self.discovery,
        .unkept = self.unkept,
    };
    if (self.unpublished or !std.meta.eql(this, self.published.this)) {
        self.state.this.publish(&this);
        self.published.this = this;
        self.moved = true;
    }

    const share: State.Share = .{
        .library = self.shared.library_text,
        .connections = @intCast(self.shared.connections()),
    };
    if (self.unpublished or !std.meta.eql(share, self.published.share)) {
        self.state.share.publish(&share);
        self.published.share = share;
        self.moved = true;
    }

    var served: [State.roots_most]State.Root = undefined;
    for (self.kept.list(), self.standing[0..self.kept.roots_len], served[0..self.kept.roots_len]) |*root, standing, *into| {
        into.* = .{ .uid = root.uid.value(), .name = root.name, .folder = root.path, .standing = standing.is, .files = self.files.countOf(root.uid), .scanning = standing.scan != null };
    }
    const now = served[0..self.kept.roots_len];
    const same_roots = now.len == self.published.roots_len and for (now, self.published.roots[0..now.len]) |a, b| {
        if (!std.meta.eql(a, b)) break false;
    } else true;
    if (self.unpublished or !same_roots) {
        _ = self.state.roots.publish(now);
        @memcpy(self.published.roots[0..now.len], now);
        self.published.roots_len = now.len;
        self.moved = true;
    }

    const change = self.files.changed();
    if (self.unpublished or change != self.published.files_change or self.rows_from != self.published.files_from) {
        self.files.window(self.rows_from, &self.published.files);
        self.state.files.publish(&self.published.files);
        self.published.files_change = change;
        self.published.files_from = self.rows_from;
        self.moved = true;
    }

    var devices: [State.devices_most]State.Device = undefined;
    var count: usize = 0;
    for (self.known) |slot| if (slot) |k| {
        devices[count] = .{
            .uid = k.uid.value(),
            .kind = k.kind,
            .name = k.name,
            .address = k.address orelse @splat(0),
            .port = if (k.address != null) k.port else 0,
            .heard = k.heard,
            .paired = self.shared.keyFor(k.uid) != null,
        };
        count += 1;
    };
    const same = count == self.published.devices_len and for (devices[0..count], self.published.devices[0..count]) |a, b| {
        if (!std.meta.eql(a, b)) break false;
    } else true;
    if (self.unpublished or !same) {
        _ = self.state.devices.publish(devices[0..count]);
        @memcpy(self.published.devices[0..count], devices[0..count]);
        self.published.devices_len = count;
        self.moved = true;
    }

    const networks = self.networks[0..self.networks_len];
    const same_networks = networks.len == self.published.networks_len and for (networks, self.published.networks[0..networks.len]) |a, b| {
        if (!std.meta.eql(a, b)) break false;
    } else true;
    if (self.unpublished or !same_networks) {
        _ = self.state.networks.publish(networks);
        @memcpy(self.published.networks[0..networks.len], networks);
        self.published.networks_len = networks.len;
        self.moved = true;
    }

    const seen = self.shared.pairingView();
    var pairing: State.Pairing = .{ .outward = self.pairing_outward };
    if (seen.view.text()) |text| {
        pairing.code = text;
        pairing.tries_left = seen.view.tries;
        const left = seen.view.until.value() -| seen.now.value();
        pairing.seconds_left = @intCast(@min(255, (left + std.time.ns_per_s - 1) / std.time.ns_per_s));
    }
    if (seen.view.ended) |why| if (seen.view.ended_at.value() != self.code_ended_at) {
        self.code_ended_at = seen.view.ended_at.value();
        switch (why) {
            .paired => if (seen.view.paired) |uid| self.say("code spent: {s} paired by it", .{&uid.text()}) else self.say("code spent: a device paired by it", .{}),
            .expired => self.say("code lapsed: its minute ran out", .{}),
            .refused => self.say("code ended: its tries were spent", .{}),
            .cancelled => self.say("code withdrawn", .{}),
        }
    };
    if (self.unpublished or !std.meta.eql(pairing, self.published.pairing)) {
        self.state.pairing.publish(&pairing);
        self.published.pairing = pairing;
        self.moved = true;
    }

    self.unpublished = false;
    if (self.moved) {
        self.moved = false;
        self.host.wake(self.host.context);
    }
}

test {
    _ = @import("test.zig");
}
