//! One accepted connection of a 9P server: zlktr-core's server link over a TCP stream, the
//! same for this computer's server and the tests' controller. The connection's task receives; a
//! host that answers a request later does its work in tasks of its own and calls `complete`;
//! whoever makes a reply ready sends it. One lock a connection holds the link: nothing a
//! connection waits for (its socket, a host's disk) is waited for by another connection.
//!
//! A host is called with the lock held, from `step` inside `run` and inside `complete`. It
//! must not wait there: what takes time is a task that takes the lock again to answer.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Wire = @import("Wire.zig");
const Log = @import("Log.zig");

const ninep = core.ninep;

pub fn Connection(comptime Host: type, comptime capacity: ninep.server.Capacity) type {
    return struct {
        const Self = @This();
        pub const Link = ninep.link.Server(Host, capacity, Wire.msize);

        io: Io,
        stream: Io.net.Stream,
        host: *Host,
        /// Each message's type, size and times are said here, when given.
        trace: ?*Log,
        /// For the trace: which of its connections this is; when the last bytes received came,
        /// and how long they were waited for; for the reply being made, when its answer asked for
        /// the lock and when it had it, both the step's beginning for one answered at once.
        number: u32,
        arrived_us: i64,
        waited_us: i64,
        asked_us: i64,
        held_us: i64,
        /// How long the far end has to prove the key it holds: until it has, its connection holds
        /// a place that a device with a key may want.
        opening: Io.Timeout,
        mutex: Io.Mutex,
        /// A reply was sent or a request completed: there may be room to receive again.
        freed: Io.Condition,
        /// The connection is over: nothing more is sent or taken.
        over: bool,
        link: Link,

        /// In place: the value holds the link's buffers and is made where it stays.
        pub fn init(self: *Self, io: Io, stream: Io.net.Stream, host: *Host, opening: Io.Timeout, trace: ?*Log) void {
            self.io = io;
            self.stream = stream;
            self.host = host;
            self.trace = trace;
            self.number = if (trace) |log| log.traced.fetchAdd(1, .monotonic) + 1 else 0;
            self.arrived_us = 0;
            self.waited_us = 0;
            self.asked_us = 0;
            self.held_us = 0;
            self.opening = opening;
            self.mutex = .init;
            self.freed = .init;
            self.over = false;
            self.link.init();
        }

        /// The connection's task: bytes received and handed to the link until the socket
        /// ends, the far end sends what is no 9P or is late with its opening, or the task is
        /// canceled. On return every fid is clunked and every request the host held forgotten;
        /// the host's own tasks may still be finishing, and the stream is the caller's to close
        /// after them.
        pub fn run(self: *Self) void {
            while (true) {
                self.mutex.lockUncancelable(self.io);
                var space = self.link.space();
                // every buffer is held: nothing is received until one is free
                while (space.len == 0 and !self.over) {
                    self.freed.waitUncancelable(self.io, &self.mutex);
                    space = self.link.space();
                }
                const stop = self.over;
                const by = self.limit();
                self.mutex.unlock(self.io);
                if (stop) break;
                const asked_us = self.now();
                const n = Wire.read(self.io, self.stream, space, by) catch break;
                // before the lock, which a reply being sent holds
                const arrived_us = self.now();
                self.mutex.lockUncancelable(self.io);
                self.arrived_us = arrived_us;
                self.waited_us = arrived_us - asked_us;
                self.link.arrived(n);
                self.advance();
                self.mutex.unlock(self.io);
            }
            self.mutex.lockUncancelable(self.io);
            self.over = true;
            self.link.closed(self.host);
            self.mutex.unlock(self.io);
        }

        /// How long the socket is waited for, with the lock held: no longer limited once the far
        /// end has proved its key, whose confirmation is the first reply sent so.
        fn limit(self: *const Self) Io.Timeout {
            return if (self.link.sealed == null) self.opening else .none;
        }

        pub fn lock(self: *Self) void {
            const asked_us = self.now();
            self.mutex.lockUncancelable(self.io);
            self.asked_us = asked_us;
            self.held_us = self.now();
        }

        pub fn unlock(self: *Self) void {
            self.mutex.unlock(self.io);
        }

        /// A host's later answer, with the lock held. Its reply is sent, and what waited
        /// for the request's buffers is answered.
        pub fn complete(self: *Self, token: ninep.server.Token, done: Link.Done) void {
            if (self.over) return;
            self.link.complete(self.host, token, done);
            self.advance();
        }

        /// With the lock held: every message that can be answered is, and every reply
        /// ready is sent.
        fn advance(self: *Self) void {
            // the reply that confirms the opening goes in the clear, though the link is sealed
            // once it is made
            var clear = false;
            while (!self.over) {
                const seen = if (self.trace != null) self.link.peek() else null;
                const sealed = self.link.sealed != null;
                const taken_us = if (seen != null) self.now() else 0;
                switch (self.link.step(self.host)) {
                    .answered => {
                        clear = !sealed;
                        self.asked_us = taken_us;
                        self.held_us = taken_us;
                        if (seen) |message| self.say("{d} us <- {s}, {d} bytes, waited for {d} us, taken up after {d} us", .{ self.arrived_us, typeOf(message), message.len, self.waited_us, taken_us - self.arrived_us });
                        continue;
                    },
                    .drop => return self.end(),
                    .idle => {},
                }
                const bytes = self.link.pending() orelse break;
                // a sealed reply's type is not to be seen
                const reply = if (sealed and !clear) "sealed" else typeOf(bytes);
                const began_us = self.now();
                Wire.writeAll(self.io, self.stream, bytes, self.limit()) catch |e| {
                    self.say("{d} us -> {s}, {d} bytes, not taken after {d} us: {s}", .{ began_us, reply, bytes.len, self.now() - began_us, @errorName(e) });
                    return self.end();
                };
                self.say("{d} us -> {s}, {d} bytes, held up for {d} us, made in {d} us, in the socket after {d} us", .{ began_us, reply, bytes.len, self.held_us - self.asked_us, began_us - self.held_us, self.now() - began_us });
                self.link.sent(bytes.len);
            }
            self.freed.signal(self.io);
        }

        /// The connection is over: the receive in flight is ended, and its task sees it.
        fn end(self: *Self) void {
            self.over = true;
            self.stream.shutdown(self.io, .both) catch {};
            self.freed.signal(self.io);
        }

        /// A line of the trace. What cancels the connection's task is for its next wait.
        fn say(self: *Self, comptime format: []const u8, args: anytype) void {
            const log = self.trace orelse return;
            const before = self.io.swapCancelProtection(.blocked);
            defer _ = self.io.swapCancelProtection(before);
            log.print("9P #{d} " ++ format ++ "\n", .{self.number} ++ args) catch {};
        }

        /// The trace's clock; 0 with no trace.
        fn now(self: *const Self) i64 {
            return if (self.trace == null) 0 else Io.Clock.awake.now(self.io).toMicroseconds();
        }

        fn typeOf(message: []const u8) []const u8 {
            const t = if (message.len > 4) ninep.protocol.Type.fromNumber(message[4]) else null;
            return if (t) |k| @tagName(k) else "?";
        }
    };
}
