//! Discovery has its own socket lifetime and retry loop. A multicast failure
//! must not discard the 9P listener, identity, retained keys or active stream.
const std = @import("std");
const Io = std.Io;
const Advertisement = @import("Advertisement.zig");
const Log = @import("Log.zig");
const mdns = @import("zlktr_core").mdns;

pub const Options = struct {
    address: [4]u8,
    /// Each attempt owns the returned socket. On failure the factory must close
    /// any partially configured socket before returning.
    open: *const fn (Io, [4]u8) anyerror!Io.net.Socket,
};

const Stage = enum { opening, announcing, receiving, replying };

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

    fn open(self: Sockets, io: Io) !Io.net.Socket {
        return self.options.open(io, self.options.address);
    }
    fn close(_: Sockets, io: Io, socket: Io.net.Socket) void {
        socket.close(io);
    }
    fn send(_: Sockets, io: Io, socket: Io.net.Socket, advertisement: *const Advertisement, goodbye: bool) !void {
        try advertisement.send(io, socket, goodbye);
    }
    fn receive(_: Sockets, io: Io, socket: Io.net.Socket, bytes: []u8) !?[]const u8 {
        const message = try socket.receive(io, bytes);
        if (message.flags.trunc) return null;
        return message.data;
    }
    fn sleep(_: Sockets, io: Io, ns: i96) Io.Cancelable!void {
        try io.sleep(.fromNanoseconds(ns), .awake);
    }
    fn now(_: Sockets, io: Io) i96 {
        return Io.Clock.awake.now(io).nanoseconds;
    }
};

pub fn run(io: Io, advertisement: *const Advertisement, options: Options, log: *Log) !void {
    return supervise(io, advertisement, Sockets{ .options = options }, log);
}

fn supervise(io: Io, advertisement: *const Advertisement, network: anytype, log: *Log) !void {
    var retry: Retry = .{};
    var query: Advertisement.Query = undefined;
    while (true) {
        var stage: Stage = .opening;
        var announced: ?i96 = null;
        attempt(io, advertisement, &query, network, log, &stage, &announced) catch |err| {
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

fn attempt(io: Io, advertisement: *const Advertisement, query: *Advertisement.Query, network: anytype, log: *Log, stage: *Stage, announced: *?i96) !void {
    const socket = try network.open(io);
    defer network.close(io, socket);
    stage.* = .announcing;
    try network.send(io, socket, advertisement, false);
    announced.* = network.now(io);
    // Goodbye runs before close on failure or cancellation, and only after a
    // successful announcement. Sending it is best effort, never a retry loop.
    defer network.send(io, socket, advertisement, true) catch {};
    try log.print("zlktr serve: discovery announced _zlktr._tcp on the selected interface\n", .{});
    try network.sleep(io, std.time.ns_per_s);
    try network.send(io, socket, advertisement, false);
    var next_reply = network.now(io) + std.time.ns_per_s;
    var bytes: [mdns.datagram_most]u8 = undefined;
    while (true) {
        stage.* = .receiving;
        const message = (try network.receive(io, socket, &bytes)) orelse continue;
        if (!advertisement.asked(query, message)) continue;
        stage.* = .replying;
        const delay = @max(50 * std.time.ns_per_ms, next_reply - network.now(io));
        try network.sleep(io, delay);
        try network.send(io, socket, advertisement, false);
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

        fn open(self: *@This(), _: Io) !usize {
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
        fn receive(_: *@This(), _: Io, socket: usize, _: []u8) !?[]const u8 {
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
    try std.testing.expectError(error.Canceled, supervise(io, &advertisement, &fake, &log));
    try std.testing.expectEqual(@as(usize, 4), fake.opens);
    try std.testing.expectEqual(@as(usize, 3), fake.closes);
    try std.testing.expectEqual(@as(usize, 2), fake.goodbyes);
    try std.testing.expect(!fake.live);
    for ([_][]const u8{ "opening: JoinFailed", "announcing: HostUnreachable", "receiving: NetworkDown", "retry in 4s" }) |line| {
        try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), line) != null);
    }
}
