//! Discovery has its own socket lifetime and retry loop. A multicast failure
//! must not discard the 9P listener, identity, retained keys or active stream.
const std = @import("std");
const Io = std.Io;
const Advertisement = @import("Advertisement.zig");
const Log = @import("Log.zig");
const mdns = @import("zlktr_core").mdns;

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

/// Payload borrows the receive buffer. Missing metadata is explicit; the future
/// responder also needs source/port and TTL for its unicast and source rules.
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

const poll_ns = std.time.ns_per_s;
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
    fn send(_: Sockets, io: Io, socket: Io.net.Socket, advertisement: *const Advertisement, goodbye: bool) !void {
        try advertisement.send(io, socket, goodbye);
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

pub fn run(io: Io, advertisement: *const Advertisement, options: Options, log: *Log) !void {
    return supervise(io, advertisement, options.preferred_address, Sockets{ .options = options }, log);
}

fn supervise(io: Io, advertisement: *const Advertisement, initial_address: ?[4]u8, network: anytype, log: *Log) !void {
    var retry: Retry = .{};
    var query: Advertisement.Query = undefined;
    var preferred = initial_address;
    while (true) {
        var stage: Stage = .selecting;
        var announced: ?i96 = null;
        attempt(io, advertisement, &query, &preferred, network, log, &stage, &announced) catch |err| {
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

fn attempt(io: Io, prototype: *const Advertisement, query: *Advertisement.Query, preferred: *?[4]u8, network: anytype, log: *Log, stage: *Stage, announced: *?i96) !void {
    const selected = (try network.current(io, preferred.*)) orelse return error.InterfaceUnavailable;
    preferred.* = selected.address;
    var advertisement = prototype.*;
    advertisement.address = selected.address;
    stage.* = .opening;
    const socket = try network.open(io, selected);
    defer network.close(io, socket);
    stage.* = .announcing;
    try network.send(io, socket, &advertisement, false);
    announced.* = network.now(io);
    // Goodbye runs before close on failure or cancellation, and only after a
    // successful announcement. Sending it is best effort, never a retry loop.
    defer network.send(io, socket, &advertisement, true) catch {};
    try log.print("zlktr serve: discovery announced _zlktr._tcp on the selected interface\n", .{});
    try network.sleep(io, std.time.ns_per_s);
    stage.* = .checking_interface;
    try checkInterface(io, network, selected);
    stage.* = .announcing;
    try network.send(io, socket, &advertisement, false);
    var next_reply = network.now(io) + std.time.ns_per_s;
    var next_check = network.now(io) + poll_ns;
    var bytes: [mdns.datagram_most]u8 = undefined;
    while (true) {
        if (network.now(io) >= next_check) {
            stage.* = .checking_interface;
            try checkInterface(io, network, selected);
            next_check = network.now(io) + poll_ns;
        }
        stage.* = .receiving;
        const message = (try network.receive(io, socket, &bytes, next_check)) orelse continue;
        if (!message.onInterface(selected) or !advertisement.asked(query, message.data)) continue;
        stage.* = .replying;
        const delay = @max(50 * std.time.ns_per_ms, next_reply - network.now(io));
        try network.sleep(io, delay);
        stage.* = .checking_interface;
        try checkInterface(io, network, selected);
        next_check = network.now(io) + poll_ns;
        stage.* = .replying;
        try network.send(io, socket, &advertisement, false);
        next_reply = network.now(io) + std.time.ns_per_s;
    }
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
        fn send(self: *@This(), _: Io, socket: usize, _: *const Advertisement, goodbye: bool) !void {
            try std.testing.expect(self.live);
            if (socket == 2) return error.HostUnreachable;
            if (goodbye) self.goodbyes += 1;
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
    const advertisement = try Advertisement.init(.from(0x42), 5640, .{ 192, 0, 2, 20 }, "Studio");
    var bytes: [1024]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    var log: Log = .{ .io = io, .writer = &writer };
    var fake: Fake = .{};
    try std.testing.expectError(error.Canceled, supervise(io, &advertisement, null, &fake, &log));
    try std.testing.expectEqual(@as(usize, 4), fake.opens);
    try std.testing.expectEqual(@as(usize, 3), fake.closes);
    try std.testing.expectEqual(@as(usize, 2), fake.goodbyes);
    try std.testing.expect(!fake.live);
    for ([_][]const u8{ "opening: JoinFailed", "announcing: HostUnreachable", "receiving: NetworkDown", "retry in 4s" }) |line| {
        try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), line) != null);
    }
}

const test_interface: Interface = .{ .name = .fromSliceUnchecked("test0"), .index = 7, .address = .{ 192, 0, 2, 20 } };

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
        fn send(self: *@This(), _: Io, socket: usize, advertisement: *const Advertisement, goodbye: bool) !void {
            const t = std.testing;
            try t.expect(self.live);
            var bytes: [512]u8 = undefined;
            const m = try mdns.Message(.{ .questions = 0, .records = 4 }).decode(try advertisement.packet(&bytes, goodbye));
            try t.expectEqualStrings("0000000000000042", m.recordSlice()[2].data.txt.get("uid").?);
            try t.expectEqual(@as(u16, 5640), m.recordSlice()[1].data.srv.port);
            try t.expectEqual(self.selected[socket].address, m.recordSlice()[3].data.a);
            for (m.recordSlice()) |record| try t.expectEqual(goodbye, record.ttl == 0);
            if (goodbye) {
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
    const advertisement = try Advertisement.init(.from(0x42), 5640, test_interface.address, "Studio");
    var bytes: [2048]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    var log: Log = .{ .io = io, .writer = &writer };
    var fake: Fake = .{};
    try std.testing.expectError(error.Canceled, supervise(io, &advertisement, test_interface.address, &fake, &log));
    try std.testing.expectEqual(@as(usize, 3), fake.opens);
    try std.testing.expectEqual(fake.opens, fake.closes);
    try std.testing.expectEqual([3]u8{ 2, 2, 2 }, fake.announcements);
    try std.testing.expect(!fake.live);
    try std.testing.expectEqual(@as(u32, 8), fake.selected[2].index);
    for ([_][]const u8{ "checking_interface: InterfaceChanged", "checking_interface: InterfaceUnavailable", "selecting: InterfaceUnavailable" }) |line| {
        try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), line) != null);
    }
}
