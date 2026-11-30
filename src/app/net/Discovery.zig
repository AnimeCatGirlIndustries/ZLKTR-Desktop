//! Discovery on one interface: zlktr-core's machine (`core.discovery`) for the records,
//! the answers, the announcements and the browse, the same machine the deck runs; and
//! here, what is the desktop's: the socket and its join, the interface and its address,
//! the check of a datagram's interface, the delay before an answer, the retry after a
//! failed attempt, and the log. A multicast failure must not discard the 9P listener,
//! identity, retained keys or an active stream. IPv4 only for now: the deck announces and
//! listens over IPv4 alone today (zlktr-core docs/spec/discovery.md).
const std = @import("std");
const Io = std.Io;
const Log = @import("Log.zig");
const core = @import("zlktr_core");
const mdns = core.mdns;

/// The deck's own shape (zlktr-xz config.net): eight devices kept, a question a minute.
pub const Machine = core.discovery.Discovery(.{ .peers = 8, .browse_every_s = 60 });
pub const Announced = core.discovery.Announced;
pub const Peer = core.discovery.Peer;

pub const Options = struct {
    interface: Io.net.Interface.Name,
    preferred_address: ?[4]u8 = null,
    current: *const fn (Io, Io.net.Interface.Name, ?[4]u8) anyerror!?Interface,
    /// Each attempt owns the returned socket. On failure the factory must close
    /// any partially configured socket before returning.
    open: *const fn (Io, Interface) anyerror!Io.net.Socket,
    receive: *const fn (Io, Io.net.Socket, []u8, Io.Timeout) anyerror!Datagram,
};

pub const Interface = struct {
    name: Io.net.Interface.Name,
    index: u32,
    address: [4]u8,
    /// Available on Linux; detects a down/up cycle between interface polls.
    link_generation: ?u64 = null,

    pub fn eql(a: Interface, b: Interface) bool {
        return a.index == b.index and a.link_generation == b.link_generation and std.mem.eql(u8, &a.address, &b.address) and
            std.mem.eql(u8, a.name.toSlice(), b.name.toSlice());
    }
};

/// Payload borrows the receive buffer. Missing metadata is explicit.
pub const Datagram = struct {
    data: []const u8,
    source: Io.net.IpAddress,
    destination: ?[4]u8 = null,
    interface_index: ?u32 = null,
    ttl: ?u8 = null,
    truncated: bool = false,
    control_truncated: bool = false,

    pub fn onInterface(self: Datagram, selected: Interface) bool {
        if (self.truncated or self.control_truncated) return false;
        if ((self.interface_index orelse return false) != selected.index) return false;
        const to = self.destination orelse return false;
        return std.mem.eql(u8, &to, &mdns.group) or std.mem.eql(u8, &to, &selected.address);
    }
};

pub const group: Io.net.IpAddress = .{ .ip4 = .{ .bytes = mdns.group, .port = mdns.port } };

const poll_ns = std.time.ns_per_s;
/// An answer waits at least this long after the question that asked for it (RFC 6762, 6:
/// 20 to 120 ms when shared records are answered), and answers go at most one a second.
const answer_hold_ns = 50 * std.time.ns_per_ms;
const answer_gap_ns = std.time.ns_per_s;
const Stage = enum { selecting, opening, announcing, checking_interface, receiving, replying };

const Retry = struct {
    seconds: u8 = 1,

    fn failed(self: *Retry, healthy_ns: i96) u8 {
        // A short successful announcement must not reset a flapping service.
        if (healthy_ns >= 60 * std.time.ns_per_s) self.seconds = 1;
        const delay = self.seconds;
        self.seconds = @min(30, delay * 2);
        return delay;
    }
};

const Sockets = struct {
    options: Options,

    fn current(self: Sockets, io: Io, preferred: ?[4]u8) !?Interface {
        return self.options.current(io, self.options.interface, preferred);
    }
    fn open(self: Sockets, io: Io, selected: Interface) !Io.net.Socket {
        return self.options.open(io, selected);
    }
    fn close(_: Sockets, io: Io, socket: Io.net.Socket) void {
        socket.close(io);
    }
    fn send(_: Sockets, io: Io, socket: Io.net.Socket, bytes: []const u8) !void {
        try socket.send(io, &group, bytes);
    }
    fn receive(self: Sockets, io: Io, socket: Io.net.Socket, bytes: []u8, deadline: i96) !?Datagram {
        return self.options.receive(io, socket, bytes, .{ .deadline = .{ .clock = .awake, .raw = .{ .nanoseconds = deadline } } }) catch |err| {
            if (err == error.Timeout) return null;
            return err;
        };
    }
    fn sleep(_: Sockets, io: Io, ns: i96) Io.Cancelable!void {
        try io.sleep(.fromNanoseconds(ns), .awake);
    }
    fn now(_: Sockets, io: Io) i96 {
        return Io.Clock.awake.now(io).nanoseconds;
    }
};

/// Announces `announced` on the selected interface and logs the devices heard, until
/// cancelled. Only a cancellation or a log that cannot be written ends it.
pub fn run(io: Io, announced: Announced, options: Options, log: *Log) !void {
    // The machine holds its decode storage; it lives in this task's frame for its life.
    var machine = try Machine.init(announced);
    return supervise(io, &machine, options.preferred_address, Sockets{ .options = options }, log);
}

fn supervise(io: Io, machine: *Machine, initial_address: ?[4]u8, network: anytype, log: *Log) !void {
    var retry: Retry = .{};
    var preferred = initial_address;
    while (true) {
        var stage: Stage = .selecting;
        var announced: ?i96 = null;
        attempt(io, machine, &preferred, network, log, &stage, &announced) catch |err| {
            // Writer failures can wrap a consumed I/O cancellation. Never
            // swallow them and then wait indefinitely for a second cancellation.
            if (err == error.Canceled or err == error.WriteFailed) return err;
            const healthy_ns = if (announced) |at| network.now(io) - at else 0;
            const seconds = retry.failed(healthy_ns);
            try log.print("zlktr serve: discovery unavailable ({s}: {s}); retry in {d}s; 9P remains available\n", .{ @tagName(stage), @errorName(err), seconds });
            try network.sleep(io, @as(i96, seconds) * std.time.ns_per_s);
        };
    }
}

fn checkInterface(io: Io, network: anytype, selected: Interface) !void {
    const current = (try network.current(io, selected.address)) orelse return error.InterfaceUnavailable;
    if (!current.eql(selected)) return error.InterfaceChanged;
}

/// The machine's clock is unsigned nanoseconds; the awake clock is never negative here.
fn machineNs(t: i96) u64 {
    return @intCast(@max(t, 0));
}

fn attempt(io: Io, machine: *Machine, preferred: *?[4]u8, network: anytype, log: *Log, stage: *Stage, announced: *?i96) !void {
    const selected = (try network.current(io, preferred.*)) orelse return error.InterfaceUnavailable;
    preferred.* = selected.address;
    stage.* = .opening;
    const socket = try network.open(io, selected);
    defer network.close(io, socket);
    machine.addressesAre(.{ .v4 = selected.address }, machineNs(network.now(io)));
    // The devices heard belong to this link: let go when the attempt ends, after the goodbye.
    defer {
        machine.addressesAre(.{}, machineNs(network.now(io)));
        if (machine.changed()) publish(machine, log);
    }
    var out: [mdns.datagram_most]u8 = undefined;
    // Goodbye runs before close on failure or cancellation, and only after a
    // successful announcement. Sending it is best effort, never a retry loop.
    var said = false;
    defer if (said) {
        if (machine.announcement(&out, true)) |bytes| network.send(io, socket, bytes) catch {} else |_| {}
    };
    var bytes: [mdns.datagram_most]u8 = undefined;
    var next_check = network.now(io) + poll_ns;
    var answer_pending = false;
    var answer_ready: i96 = 0;
    var next_answer: i96 = 0;
    while (true) {
        var now = network.now(io);
        if (now >= next_check) {
            stage.* = .checking_interface;
            try checkInterface(io, network, selected);
            next_check = now + poll_ns;
        }
        // Everything due now, in the machine's order; an answer waits for its hold.
        while (machine.due()) |due| {
            now = network.now(io);
            if (@as(i96, due.at_ns) > now) break;
            switch (due.what) {
                .expiry => {
                    machine.expire(machineNs(now));
                    continue;
                },
                .answer => {
                    if (now < answer_ready) break;
                    // the interface may have moved while the answer was held
                    stage.* = .checking_interface;
                    try checkInterface(io, network, selected);
                    stage.* = .replying;
                },
                .announcement, .question => stage.* = .announcing,
            }
            const datagram = machine.send(machineNs(now), &out) orelse break;
            try network.send(io, socket, datagram);
            if (due.what == .answer) {
                answer_pending = false;
                next_answer = now + answer_gap_ns;
            }
            if (!said) {
                said = true;
                announced.* = now;
                try log.print("zlktr serve: discovery announced _zlktr._tcp on the selected interface\n", .{});
            }
        }
        if (machine.changed()) publish(machine, log);
        var deadline = next_check;
        if (machine.due()) |due| {
            var at: i96 = due.at_ns;
            if (due.what == .answer) at = @max(at, answer_ready);
            deadline = @min(deadline, at);
        }
        stage.* = .receiving;
        const message = (try network.receive(io, socket, &bytes, deadline)) orelse continue;
        if (!message.onInterface(selected)) continue;
        now = network.now(io);
        machine.heard(message.data, machineNs(now));
        if (!answer_pending) if (machine.due()) |due| if (due.what == .answer) {
            answer_pending = true;
            answer_ready = @max(now + answer_hold_ns, next_answer);
        };
    }
}

/// The devices heard, as the log shows them, so a deck's address need not be looked up.
fn publish(machine: *const Machine, log: *Log) void {
    var count: usize = 0;
    for (machine.table()) |slot| if (slot) |p| {
        count += 1;
        var where: [24]u8 = undefined;
        const address = if (p.address4) |a| std.fmt.bufPrint(&where, "{d}.{d}.{d}.{d}:{d}", .{ a[0], a[1], a[2], a[3], p.port }) catch "?" else "(IPv6 only)";
        log.print("zlktr serve: heard {s} \"{s}\" {x:0>16} at {s}\n", .{ @tagName(p.kind), p.nameText(), p.uid.value(), address }) catch {};
    };
    if (count == 0) log.print("zlktr serve: no devices heard\n", .{}) catch {};
}

test "discovery retry grows to 30 seconds and only resets after sustained health" {
    var retry: Retry = .{};
    for ([_]u8{ 1, 2, 4, 8, 16, 30, 30, 30 }) |delay| {
        try std.testing.expectEqual(delay, retry.failed(std.time.ns_per_s));
    }
    try std.testing.expectEqual(@as(u8, 1), retry.failed(60 * std.time.ns_per_s));
    try std.testing.expectEqual(@as(u8, 2), retry.failed(0));
}

test "discovery retries open, send and receive failures, then withdraws before closing on cancellation" {
    const Fake = struct {
        opens: usize = 0,
        closes: usize = 0,
        goodbyes: usize = 0,
        live: bool = false,
        ns: i96 = 0,

        fn current(_: *@This(), _: Io, _: ?[4]u8) !?Interface {
            return test_interface;
        }
        fn open(self: *@This(), _: Io, _: Interface) !usize {
            try std.testing.expect(!self.live);
            self.opens += 1;
            if (self.opens == 1) return error.JoinFailed;
            self.live = true;
            return self.opens;
        }
        fn close(self: *@This(), _: Io, _: usize) void {
            std.debug.assert(self.live);
            self.live = false;
            self.closes += 1;
        }
        fn send(self: *@This(), _: Io, socket: usize, bytes: []const u8) !void {
            try std.testing.expect(self.live);
            if (socket == 2) return error.HostUnreachable;
            if ((try sent(bytes)).what == .goodbye) self.goodbyes += 1;
        }
        fn receive(_: *@This(), _: Io, socket: usize, _: []u8, _: i96) !?Datagram {
            if (socket == 3) return error.NetworkDown;
            return error.Canceled;
        }
        fn sleep(self: *@This(), _: Io, ns: i96) !void {
            self.ns += ns;
        }
        fn now(self: *@This(), _: Io) i96 {
            return self.ns;
        }
    };
    const io = std.testing.io;
    var machine = try Machine.init(test_announced);
    var bytes: [1024]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    var log: Log = .{ .io = io, .writer = &writer };
    var fake: Fake = .{};
    try std.testing.expectError(error.Canceled, supervise(io, &machine, null, &fake, &log));
    try std.testing.expectEqual(@as(usize, 4), fake.opens);
    try std.testing.expectEqual(@as(usize, 3), fake.closes);
    try std.testing.expectEqual(@as(usize, 2), fake.goodbyes);
    try std.testing.expect(!fake.live);
    for ([_][]const u8{ "opening: JoinFailed", "announcing: HostUnreachable", "receiving: NetworkDown", "retry in 4s" }) |line| {
        try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), line) != null);
    }
}

const test_interface: Interface = .{ .name = .fromSliceUnchecked("test0"), .index = 7, .address = .{ 192, 0, 2, 20 } };
const test_announced: Announced = .{ .uid = .from(0x42), .kind = .desktop, .name = "Studio", .host_prefix = "desktop", .port = 5640 };

/// What a datagram the loop sent was, for the tests' fakes.
const Sent = struct {
    what: enum { question, records, goodbye },
    /// The A record's address, the SRV's port and the TXT's uid, for records.
    a: ?[4]u8 = null,
    port: ?u16 = null,
    uid: ?[]const u8 = null,
};

fn sent(bytes: []const u8) !Sent {
    const Decoded = mdns.Message(.{ .questions = 8, .records = 16 });
    const S = struct {
        var m: Decoded = undefined;
    };
    try S.m.decodeInto(bytes);
    if (!S.m.isResponse()) return .{ .what = .question };
    var result: Sent = .{ .what = .goodbye };
    for (S.m.recordSlice()) |*r| {
        if (r.ttl != 0) result.what = .records;
        switch (r.type) {
            .a => result.a = r.data.a,
            .srv => result.port = r.data.srv.port,
            .txt => result.uid = r.data.txt.get("uid"),
            else => {},
        }
    }
    return result;
}

test "discovery rejects unknown or foreign receive scope and truncated metadata" {
    const t = std.testing;
    var packet: Datagram = .{ .data = "query", .source = .{ .ip4 = .{ .bytes = .{ 192, 0, 2, 30 }, .port = mdns.port } } };
    try t.expect(!packet.onInterface(test_interface));
    packet.destination = mdns.group;
    packet.interface_index = test_interface.index;
    try t.expect(packet.onInterface(test_interface));
    packet.interface_index = 99;
    try t.expect(!packet.onInterface(test_interface));
    packet.interface_index = test_interface.index;
    packet.control_truncated = true;
    try t.expect(!packet.onInterface(test_interface));
    packet.control_truncated = false;
    packet.truncated = true;
    try t.expect(!packet.onInterface(test_interface));
    packet.truncated = false;
    packet.destination = .{ 192, 0, 2, 99 };
    try t.expect(!packet.onInterface(test_interface));
    packet.destination = test_interface.address;
    try t.expect(packet.onInterface(test_interface));
}

test "address changes cancel pending replies; idle link loss and rejoin rebuild only discovery" {
    const Fake = struct {
        phase: u8 = 0,
        ns: i96 = 0,
        opens: usize = 0,
        closes: usize = 0,
        live: bool = false,
        withdrew: bool = false,
        announcements: [3]u8 = @splat(0),
        selected: [3]Interface = undefined,

        fn current(self: *@This(), _: Io, _: ?[4]u8) !?Interface {
            if (self.phase == 2) return null;
            var selected = test_interface;
            if (self.phase > 0) selected.address[3] = 21;
            if (self.phase == 3) selected.index = 8;
            return selected;
        }
        fn open(self: *@This(), _: Io, selected: Interface) !usize {
            try std.testing.expect(!self.live);
            try std.testing.expect(self.opens < self.selected.len);
            self.selected[self.opens] = selected;
            self.opens += 1;
            self.live = true;
            self.withdrew = false;
            return self.opens - 1;
        }
        fn close(self: *@This(), _: Io, _: usize) void {
            std.debug.assert(self.live and self.withdrew);
            self.live = false;
            self.closes += 1;
        }
        fn send(self: *@This(), _: Io, socket: usize, bytes: []const u8) !void {
            const t = std.testing;
            try t.expect(self.live);
            const what = try sent(bytes);
            if (what.what == .question) return;
            try t.expectEqualStrings("0000000000000042", what.uid.?);
            try t.expectEqual(@as(u16, 5640), what.port.?);
            try t.expectEqual(self.selected[socket].address, what.a.?);
            if (what.what == .goodbye) {
                self.withdrew = true;
                if (self.phase == 2) return error.NetworkDown;
            } else self.announcements[socket] += 1;
        }
        fn receive(self: *@This(), _: Io, socket: usize, bytes: []u8, deadline: i96) !?Datagram {
            self.ns = deadline;
            if (socket == 0) {
                // The endpoint changes while a reply to this query is delayed.
                self.phase = 1;
                var w: mdns.Writer(4) = try .init(bytes, 0, 0);
                try w.question(.{ .name = try .of(&.{ "_zlktr", "_tcp", "local" }), .type = .ptr });
                return .{ .data = w.finish(), .source = .{ .ip4 = .loopback(mdns.port) }, .destination = mdns.group, .interface_index = self.selected[socket].index };
            }
            if (socket == 1) {
                self.phase = 2;
                return null; // idle receive timeout still checks interface loss
            }
            return error.Canceled;
        }
        fn sleep(self: *@This(), _: Io, ns: i96) !void {
            self.ns += ns;
            if (self.phase == 2 and ns >= 4 * std.time.ns_per_s) self.phase = 3;
        }
        fn now(self: *@This(), _: Io) i96 {
            return self.ns;
        }
    };
    const io = std.testing.io;
    var machine = try Machine.init(test_announced);
    var bytes: [2048]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    var log: Log = .{ .io = io, .writer = &writer };
    var fake: Fake = .{};
    try std.testing.expectError(error.Canceled, supervise(io, &machine, test_interface.address, &fake, &log));
    try std.testing.expectEqual(@as(usize, 3), fake.opens);
    try std.testing.expectEqual(fake.opens, fake.closes);
    // One announcement a socket: each attempt ends before the machine's second, a second
    // later. On socket 0 the answer held for the question was never sent: the address moved.
    try std.testing.expectEqual([3]u8{ 1, 1, 1 }, fake.announcements);
    try std.testing.expect(!fake.live);
    try std.testing.expectEqual(@as(u32, 8), fake.selected[2].index);
    for ([_][]const u8{ "checking_interface: InterfaceChanged", "checking_interface: InterfaceUnavailable", "selecting: InterfaceUnavailable" }) |line| {
        try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), line) != null);
    }
}

test "the desktop's announcement holds its PTR, SRV, TXT and A as the deck reads them; its goodbye expires all four" {
    const t = std.testing;
    var machine = try Machine.init(test_announced);
    machine.addressesAre(.{ .v4 = test_interface.address }, 0);
    var out: [mdns.datagram_most]u8 = undefined;
    const said = try sent(try machine.announcement(&out, false));
    try t.expect(said.what == .records);
    try t.expectEqual(test_interface.address, said.a.?);
    try t.expectEqual(@as(u16, 5640), said.port.?);
    try t.expectEqualStrings("0000000000000042", said.uid.?);
    // the deck's own decoder, core's machine, keeps the desktop from these records
    var deck = try Machine.init(.{ .uid = .from(0x77), .kind = .deck, .name = "XZ", .host_prefix = "deck", .port = 564 });
    deck.addressesAre(.{ .v4 = .{ 192, 0, 2, 30 } }, 0);
    deck.heard(try machine.announcement(&out, false), 0);
    const kept = deck.peer(.from(0x42)).?;
    try t.expectEqual(core.discovery.Kind.desktop, kept.kind);
    try t.expectEqualStrings("Studio", kept.nameText());
    try t.expectEqual(@as(u16, 5640), kept.port);
    try t.expectEqual(test_interface.address, kept.address4.?);
    try t.expect((try sent(try machine.announcement(&out, true))).what == .goodbye);
    try t.expectError(error.BadName, Machine.init(.{ .uid = .from(1), .kind = .desktop, .name = "bad\nname", .host_prefix = "desktop", .port = 5640 }));
}

test "a deck's question is answered after the hold, and a deck's announcement is heard and logged" {
    const Fake = struct {
        ns: i96 = 0,
        receives: usize = 0,
        answers: usize = 0,
        answered_at: i96 = 0,
        heard_at: i96 = 0,
        deck: *Machine,

        fn current(_: *@This(), _: Io, _: ?[4]u8) !?Interface {
            return test_interface;
        }
        fn open(_: *@This(), _: Io, _: Interface) !usize {
            return 0;
        }
        fn close(_: *@This(), _: Io, _: usize) void {}
        fn send(self: *@This(), _: Io, _: usize, bytes: []const u8) !void {
            // the join's announcement goes before any receive, its second a second after
            // it; records between those are the answer
            if ((try sent(bytes)).what == .records and self.receives > 0 and self.ns < std.time.ns_per_s) {
                self.answers += 1;
                self.answered_at = self.ns;
            }
        }
        fn receive(self: *@This(), _: Io, _: usize, bytes: []u8, deadline: i96) !?Datagram {
            self.receives += 1;
            const datagram: Datagram = .{ .data = undefined, .source = .{ .ip4 = .{ .bytes = .{ 192, 0, 2, 30 }, .port = mdns.port } }, .destination = mdns.group, .interface_index = test_interface.index };
            switch (self.receives) {
                1 => {
                    // a deck asks for the service, 10 ms in
                    self.ns += 10 * std.time.ns_per_ms;
                    self.heard_at = self.ns;
                    var w: mdns.Writer(4) = try .init(bytes, 0, 0);
                    try w.question(.{ .name = try .of(&.{ "_zlktr", "_tcp", "local" }), .type = .ptr });
                    var d = datagram;
                    d.data = w.finish();
                    return d;
                },
                2, 3 => {
                    // then announces itself
                    var d = datagram;
                    d.data = try self.deck.announcement(bytes, false);
                    return d;
                },
                else => {
                    self.ns = @max(self.ns, deadline);
                    if (self.ns > 3 * std.time.ns_per_s) return error.Canceled;
                    return null;
                },
            }
        }
        fn sleep(self: *@This(), _: Io, ns: i96) !void {
            self.ns += ns;
        }
        fn now(self: *@This(), _: Io) i96 {
            return self.ns;
        }
    };
    const t = std.testing;
    const io = t.io;
    var deck = try Machine.init(.{ .uid = .from(0x77), .kind = .deck, .name = "XZ", .host_prefix = "deck", .port = 564 });
    deck.addressesAre(.{ .v4 = .{ 192, 0, 2, 30 } }, 0);
    var machine = try Machine.init(test_announced);
    var bytes: [2048]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    var log: Log = .{ .io = io, .writer = &writer };
    var fake: Fake = .{ .deck = &deck };
    try t.expectError(error.Canceled, supervise(io, &machine, null, &fake, &log));
    try t.expectEqual(@as(usize, 1), fake.answers);
    try t.expect(fake.answered_at - fake.heard_at >= answer_hold_ns);
    try t.expect(std.mem.indexOf(u8, writer.buffered(), "heard deck \"XZ\" 0000000000000077 at 192.0.2.30:564") != null);
}
