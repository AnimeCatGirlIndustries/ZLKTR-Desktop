//! A device reached as a client: zlktr-core's client link over one TCP stream, driven by
//! the task that calls it. The opening is the link's; this file moves the stream's bytes. The
//! program opens a session to pair and asks nothing more, so the requests are the tests' own
//! (`testing.Client`).
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Wire = @import("Wire.zig");

const ninep = core.ninep;
const opening = ninep.opening;
const Uid = core.ids.Uid;

const Remote = @This();

pub const Link = ninep.link.Client(.{ .files = 16, .requests = 8 }, Wire.msize);

io: Io,
gpa: std.mem.Allocator,
stream: Io.net.Stream,
/// Placed once: a read's reply is copied from where the link holds it.
link: *Link,
/// Why the session is over, once it is.
ended: ?ninep.link.Ended = null,
/// The deadline of every byte sent or received. Past it the call gives `Late`, and the
/// connection is good for nothing but `deinit`.
limit: Io.Timeout = .none,

pub const Error = Wire.Error || error{
    /// The session is over: `ended` says why.
    Ended,
};

/// Takes a connected stream, which `deinit` closes.
pub fn init(io: Io, gpa: std.mem.Allocator, stream: Io.net.Stream) error{OutOfMemory}!Remote {
    const link = try gpa.create(Link);
    link.init();
    return .{ .io = io, .gpa = gpa, .stream = stream, .link = link };
}

pub fn deinit(self: *Remote) void {
    self.stream.close(self.io);
    self.gpa.destroy(self.link);
}

/// Opens the session with `theirs`, the device that must answer: the version, pairing by a
/// code or a resume by a key, and the attach to the device's own tree.
pub fn open(self: *Remote, ours: Uid, theirs: Uid, proof: opening.Proof, random: [32]u8) Error!opening.Session {
    self.link.begin(ours, theirs, "", proof, random, Wire.msize);
    while (true) switch (try self.step()) {
        .opened => |session| return session,
        .ended => |why| return self.over(why),
        .none, .done => {},
    };
}

/// Everything due is sent; then what the link has to say, or, with nothing said, some
/// bytes are received first.
pub fn step(self: *Remote) Wire.Error!Link.Event {
    while (self.link.pending()) |bytes| {
        Wire.writeAll(self.io, self.stream, bytes, self.limit) catch |e| {
            if (e != error.Closed) return e;
            self.link.closed();
            break;
        };
        self.link.sent(bytes.len);
    }
    const event = self.link.next();
    if (event != .none) return event;
    // a message was taken and another is due: sent before anything is waited for
    if (self.link.pending() != null) return .none;
    const n = Wire.read(self.io, self.stream, self.link.space(), self.limit) catch |e| {
        if (e != error.Closed) return e;
        self.link.closed();
        return .none;
    };
    self.link.arrived(n);
    return .none;
}

/// The session is over: why is kept.
pub fn over(self: *Remote, why: ninep.link.Ended) error{Ended} {
    self.ended = why;
    return error.Ended;
}
