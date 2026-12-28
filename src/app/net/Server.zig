//! One accepted connection of a 9P server: zlktr-core's server link over a TCP stream, the
//! same for this computer's server and the tests' controller. The connection's task receives; a host that answers
//! a request later does its work in tasks of its own and calls `complete`; whoever makes a
//! reply ready sends it. One lock a connection holds the link: nothing a connection waits
//! for (its socket, a host's disk) is waited for by another connection.
//!
//! A host is called with the lock held, from `step` inside `run` and inside `complete`. It
//! must not wait there: what takes time is a task that takes the lock again to answer.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Wire = @import("Wire.zig");
const Log = @import("Log.zig");

const ninep = core.ninep;

pub fn Connection(comptime Host: type, comptime capacity: ninep.server.Capacity, comptime msize: u32) type {
    return struct {
        const Self = @This();
        pub const Link = ninep.link.Server(Host, capacity, msize);

        io: Io,
        stream: Io.net.Stream,
        host: *Host,
        /// Each message's type is said here, when given.
        trace: ?*Log,
        mutex: Io.Mutex,
        /// A reply was sent or a request completed: there may be room to receive again.
        freed: Io.Condition,
        /// The connection is over: nothing more is sent or taken.
        over: bool,
        link: Link,

        /// In place: the value holds the link's buffers and is made where it stays.
        pub fn init(self: *Self, io: Io, stream: Io.net.Stream, host: *Host, trace: ?*Log) void {
            self.io = io;
            self.stream = stream;
            self.host = host;
            self.trace = trace;
            self.mutex = .init;
            self.freed = .init;
            self.over = false;
            self.link.init();
        }

        /// The connection's task: bytes received and handed to the link until the socket
        /// ends, the far end sends what is no 9P, or the task is canceled. On return every
        /// fid is clunked and every request the host held forgotten; the host's own tasks
        /// may still be finishing, and the stream is the caller's to close after them.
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
                self.mutex.unlock(self.io);
                if (stop) break;
                const n = Wire.read(self.io, self.stream, space, .none) catch break;
                self.mutex.lockUncancelable(self.io);
                self.link.arrived(n);
                self.advance();
                self.mutex.unlock(self.io);
            }
            self.mutex.lockUncancelable(self.io);
            self.over = true;
            self.link.closed(self.host);
            self.mutex.unlock(self.io);
        }

        pub fn lock(self: *Self) void {
            self.mutex.lockUncancelable(self.io);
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
            while (!self.over) {
                const seen = if (self.trace != null) self.link.peek() else null;
                switch (self.link.step(self.host)) {
                    .answered => {
                        if (seen) |message| self.say("<-", message);
                        continue;
                    },
                    .drop => return self.end(),
                    .idle => {},
                }
                const bytes = self.link.pending() orelse break;
                if (self.trace != null) self.say("->", bytes);
                Wire.writeAll(self.io, self.stream, bytes, .none) catch return self.end();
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

        fn say(self: *Self, arrow: []const u8, bytes: []const u8) void {
            const t = if (bytes.len > 4) ninep.protocol.Type.fromNumber(bytes[4]) else null;
            self.trace.?.print("9P {s} {s} ({d} bytes)\n", .{ arrow, if (t) |k| @tagName(k) else "?", bytes.len }) catch {};
        }
    };
}
