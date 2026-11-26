//! A device reached as a client: zlktr-core's client link over one TCP stream, driven by
//! the task that calls it. The opening, the requests and their results are the link's; this
//! file moves the stream's bytes and waits for what the caller asked.
//!
//! Several requests may be outstanding: `submit` them on `link` and take `next` until each
//! is done. `request` is the one-at-a-time form the command line uses.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Wire = @import("Wire.zig");

const ninep = core.ninep;
const client = ninep.client;
const opening = ninep.opening;
const Uid = core.ids.Uid;

const Remote = @This();

/// The most asked for, and the size of the link's buffers: what any device may agree to.
pub const msize: u32 = core.constants.ninep.msize_asked;
pub const Link = ninep.link.Client(.{ .files = 16, .requests = 8 }, msize);

io: Io,
gpa: std.mem.Allocator,
stream: Io.net.Stream,
/// Placed once: a read's reply is copied from where the link holds it.
link: *Link,
/// Why the session is over, once it is.
ended: ?ninep.link.Ended = null,
/// The last refusal: the device's word, or null for one this build does not know.
refused: ?core.Refusal = null,

pub const Error = Wire.Error || error{
    /// The device refused the request: `refused` says how.
    Refused,
    /// The session is over: `ended` says why.
    Ended,
    /// No room for another request or file.
    Full,
    OutOfMemory,
};

/// Takes a connected stream, which `deinit` closes.
pub fn init(io: Io, gpa: std.mem.Allocator, stream: Io.net.Stream) error{OutOfMemory}!Remote {
    const link = try gpa.create(Link);
    link.phase = .idle;
    link.unsaid = false;
    link.due = 0;
    link.sent_bytes = 0;
    link.in.from = 0;
    link.in.have = 0;
    return .{ .io = io, .gpa = gpa, .stream = stream, .link = link };
}

pub fn deinit(self: *Remote) void {
    self.stream.close(self.io);
    self.gpa.destroy(self.link);
}

/// Called once the device has taken the `Tauth`, before its challenge is answered: a device
/// may show its code only then, and the text a proof's code points to may be written here.
/// False gives the opening up (`NoCode`).
pub const Challenged = struct {
    context: *anyopaque,
    call: *const fn (context: *anyopaque) bool,
};

/// The session's opening: the version, pairing by a code or a resume by a key, the attach.
/// `asked` is the message size asked for, at most `msize`.
pub fn open(self: *Remote, ours: Uid, aname: []const u8, proof: opening.Proof, random: [32]u8, asked: u32, challenged: ?Challenged) (Error || error{NoCode})!opening.Session {
    self.link.begin(ours, aname, proof, random, asked);
    var told = false;
    while (true) {
        if (!told and self.link.challenged()) {
            told = true;
            if (challenged) |hook| if (!hook.call(hook.context)) return error.NoCode;
        }
        switch (try self.step()) {
            .opened => |session| return session,
            .ended => |why| return self.over(why),
            .none, .done => {},
        }
    }
}

/// One request, and its result waited for.
pub fn request(self: *Remote, asked: client.Request) Error!client.Done {
    const token = switch (self.link.submit(asked)) {
        .token => |t| t,
        .full => return error.Full,
        .refused => |why| {
            self.refused = why;
            return error.Refused;
        },
        .ended => return error.Ended,
    };
    while (true) switch (try self.next()) {
        .done => |d| if (d.token.slot == token.slot and d.token.generation == token.generation) {
            if (d.done == .refused) {
                self.refused = d.done.refused;
                return error.Refused;
            }
            return d.done;
        },
        .opened, .none => {},
        .ended => unreachable, // `next` gives it as an error
    };
}

/// What happened next on the session: a request's result. Bytes are sent and received
/// until something has.
pub fn next(self: *Remote) Error!Link.Event {
    while (true) switch (try self.step()) {
        .none => {},
        .ended => |why| return self.over(why),
        .opened => |o| return .{ .opened = o },
        .done => |d| return .{ .done = d },
    };
}

/// Everything due is sent; then what the link has to say, or, with nothing said, some
/// bytes are received first.
fn step(self: *Remote) Wire.Error!Link.Event {
    while (self.link.pending()) |bytes| {
        Wire.writeAll(self.io, self.stream, bytes) catch |e| {
            if (e == error.Canceled) return e;
            self.link.closed();
            break;
        };
        self.link.sent(bytes.len);
    }
    const event = self.link.next();
    if (event != .none) return event;
    // a message was taken and another is due: sent before anything is waited for
    if (self.link.pending() != null) return .none;
    const n = Wire.read(self.io, self.stream, self.link.space()) catch |e| {
        if (e == error.Canceled) return e;
        self.link.closed();
        return .none;
    };
    self.link.arrived(n);
    return .none;
}

fn over(self: *Remote, why: ninep.link.Ended) error{Ended} {
    self.ended = why;
    return error.Ended;
}

pub fn openPath(self: *Remote, path: []const u8) Error!client.Opened {
    return (try self.request(.{ .open = .{ .path = path, .access = .read } })).opened;
}

pub fn close(self: *Remote, file: client.File) Error!void {
    _ = try self.request(.{ .close = file });
}

/// A file's bytes, or a directory's entries, whole: read from its start until a read gives
/// nothing. The caller frees them.
pub fn readAll(self: *Remote, file: client.File, gpa: std.mem.Allocator) Error![]u8 {
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    const piece = 64 * 1024;
    while (true) {
        try bytes.ensureUnusedCapacity(gpa, piece);
        const into = bytes.unusedCapacitySlice()[0..piece];
        const n = (try self.request(.{ .read = .{ .file = file, .offset = bytes.items.len, .into = into } })).read;
        if (n == 0) break;
        bytes.items.len += n;
    }
    return bytes.toOwnedSlice(gpa);
}

/// The bytes at a path, whole, its file closed again.
pub fn readPath(self: *Remote, path: []const u8, gpa: std.mem.Allocator) Error![]u8 {
    const opened = try self.openPath(path);
    const bytes = self.readAll(opened.file, gpa) catch |e| {
        self.close(opened.file) catch {};
        return e;
    };
    errdefer gpa.free(bytes);
    try self.close(opened.file);
    return bytes;
}

/// One entry of a directory's bytes.
pub const Entry = struct { name: []const u8, dir: bool, length: u64 };

/// The next entry of `bytes` from `at`, which is moved past it; null at the end.
pub fn nextEntry(bytes: []const u8, at: *usize) error{Malformed}!?Entry {
    if (at.* == bytes.len) return null;
    const decoded = ninep.codec.decodeStat(bytes[at.*..]) catch return error.Malformed;
    at.* += decoded.len;
    return .{ .name = decoded.stat.name, .dir = decoded.stat.qid.type & ninep.protocol.qid_type.dir != 0, .length = decoded.stat.length };
}

/// A uid as `Tauth` and `Tattach` carry it: 16 hexadecimal digits.
pub fn uname(uid: Uid) [16]u8 {
    var text: [16]u8 = undefined;
    _ = std.fmt.bufPrint(&text, "{x:0>16}", .{uid.value()}) catch unreachable;
    return text;
}
