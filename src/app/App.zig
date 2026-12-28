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
    opening_folder,
    keeping_settings,
    ending_tasks,
    withdrawing,
    closing_connections,
    closing_folder,

    fn words(self: Doing) []const u8 {
        return switch (self) {
            .working => "a command under way",
            .listening => "listening on the port",
            .opening_folder => "opening the shared folder",
            .keeping_settings => "writing the settings",
            .ending_tasks => "ending what was asked of other devices",
            .withdrawing => "withdrawing the announcement",
            .closing_connections => "closing the connections that read the shared folder",
            .closing_folder => "closing the shared folder",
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
listener: ?Io.net.Server = null,
/// The accept loop and its connections; discovery; everything else the owner started.
serving: Io.Group = .init,
announcing: Io.Group = .init,
tasks: Io.Group = .init,

known: [State.devices_most]?Known = @splat(null),
/// The networks this computer is on, as the platform last gave them.
networks: [State.networks_most]State.Network = undefined,
networks_len: usize = 0,
/// The folder shared, as published: its real path.
folder: State.Path = .{},
discovery: @FieldType(State.This, "discovery") = .off,
address: [4]u8 = @splat(0),
pairing_outward: bool = false,
/// The code's end last said, by its time: each end is said once.
code_ended_at: u64 = 0,
events_said: u32 = 0,
/// Something was published or said since the shell was last woken.
moved: bool = false,
/// No section has been published yet: the first publication is of every one, so that a
/// shell's first read finds each.
unpublished: bool = true,
published: struct {
    this: State.This = .{},
    share: State.Share = .{},
    devices: [State.devices_most]State.Device = undefined,
    devices_len: usize = 0,
    networks: [State.networks_most]State.Network = undefined,
    networks_len: usize = 0,
    pairing: State.Pairing = .{},
} = .{},

/// In place. Reads what was kept between runs, and draws this computer's uid at the first.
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
    };
    self.mailbox = .init(&self.mailbox_buffer);
    if (Store.load(io, host.data)) |loaded| {
        self.kept = loaded.kept;
        if (loaded.wrong) |wrong| self.keepsNothing("line {d} of " ++ Store.file_name ++ " {s}. The other lines are used, and nothing is kept until a start finds no line wrong", .{ wrong.line, wrong.why.words() });
    } else |e| if (e == error.NoUid)
        self.keepsNothing(Store.file_name ++ " has no uid line, or a wrong one. Give it this computer's: uid = and its 16 digits. Or delete the file, to begin as a new device. Until then nothing is kept", .{})
    else
        self.keepsNothing(Store.file_name ++ " was not read: {s}. It is left as it is: until a start reads it this computer is another device, and nothing is kept", .{@errorName(e)});
    const fresh = self.kept.uid == null;
    if (fresh) {
        var bits: [8]u8 = undefined;
        io.random(&bits);
        self.kept.uid = .from(std.mem.readInt(u64, &bits, .little));
    }
    self.shared = .{
        .io = io,
        .gpa = gpa,
        .uid = self.kept.uid.?,
        .sink = .{ .context = self, .call = told },
        .accepted = host.network.accepted,
        .trace = options.trace,
    };
    self.shared.setName(self.kept.name.slice());
    self.shared.setConvertedLimit(@as(u64, self.kept.converted_mib) * 1024 * 1024);
    if (fresh and self.unkept.len == 0) self.keep();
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
    if (self.kept.share) |folder| {
        if (self.open(folder.slice())) |opened| self.shareIs(opened);
    }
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
    _ = self.at(.closing_folder);
    if (self.listener) |*listener| listener.deinit(io);
    self.listener = null;
    if (self.shared.root) |root| root.close(io);
    // and what was held converted of it is let go
    self.shared.share(null, "");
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
        // each second: the networks are looked at again; the code's seconds are counted
        // at every publication
        .tick => self.networks_len = self.host.network.networks(self.io, &self.networks),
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
        .share => |folder| {
            const opened: ?Opened = if (folder) |f| (self.open(f.slice()) orelse return) else null;
            // kept before anything of the folder before it is waited for
            self.kept.share = folder;
            self.keep();
            // every connection is closed: the folder changes under none
            self.quietServing();
            {
                const before = self.at(.closing_folder);
                defer _ = self.at(before);
                if (self.shared.root) |old| old.close(io);
                // and every conversion of its files is ended
                self.shared.share(null, "");
            }
            if (opened) |o| self.shareIs(o) else {
                self.folder = .{};
                self.say("sharing nothing", .{});
            }
            self.serve();
        },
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

const Opened = struct { root: Io.Dir, real: State.Path };

/// A folder to share, opened; said and null when it cannot be.
fn open(self: *App, path: []const u8) ?Opened {
    const io = self.io;
    const before = self.at(.opening_folder);
    defer _ = self.at(before);
    var root = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |e| {
        self.say("cannot share: {s}, {s}", .{ @errorName(e), path });
        return null;
    };
    var real_buffer: [State.Path.max]u8 = undefined;
    const real_len = root.realPath(io, &real_buffer) catch |e| {
        root.close(io);
        self.say("cannot share: {s}, {s}", .{ @errorName(e), path });
        return null;
    };
    return .{ .root = root, .real = State.Path.of(real_buffer[0..real_len]).? };
}

fn shareIs(self: *App, opened: Opened) void {
    self.shared.share(opened.root, opened.real.slice());
    self.folder = opened.real;
    self.say("sharing as lib/{s}/audio: {s}", .{ &self.shared.library_text, opened.real.slice() });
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
        .folder = self.folder,
        .library = if (self.shared.root != null) self.shared.library_text else @splat('0'),
        .connections = @intCast(self.shared.connections()),
    };
    if (self.unpublished or !std.meta.eql(share, self.published.share)) {
        self.state.share.publish(&share);
        self.published.share = share;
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
