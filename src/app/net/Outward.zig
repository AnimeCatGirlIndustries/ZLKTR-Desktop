//! This computer as another device's client, for the three things it asks of one: to pair
//! by the code the device shows, to list a directory of its tree, and to read a file of it
//! whole. Each is one connection, made and closed; each is called from a task, never from
//! the owner. A failure is said in a person's words, which outlive the call.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Remote = @import("Remote.zig");
const Serve = @import("Serve.zig");

const ninep = core.ninep;
const Uid = core.ids.Uid;
const Reach = ninep.reach.Reach;

/// How long a device is waited for. Both are choices, not readings.
pub const Limits = struct {
    /// The connect and the session's opening together. The deck gives a desktop the same;
    /// over Wi-Fi the unit's two runs took under 75 ms for both.
    open_ms: u32 = 5_000,
    /// The most a device may leave a request with no byte moved either way: what a deck
    /// gives an answer of this computer's. A long file that keeps coming never meets it.
    quiet_ms: u32 = 10_000,
};

pub const Error = error{
    Canceled,
    /// `why` says what.
    Failed,
};

/// Pair with the device at `address` under this server's uid, by the code it shows. Both
/// then hold one key, kept in the server's own table, so the device resumes into this
/// server with no code. The device's uid.
pub fn pair(shared: *Serve.Shared, address: Io.net.IpAddress, code: []const u8, why: *[]const u8) Error!Uid {
    var reached = try reach(shared, null, address, .{ .code = code }, why);
    defer reached.remote.deinit();
    shared.keepSession(reached.session.server, &reached.session.key);
    return reached.session.server;
}

/// A directory of a paired device's tree: `entry` is called with each of its entries,
/// whose name is valid for the call. How many there were.
pub fn list(shared: *Serve.Shared, peer: Uid, address: Io.net.IpAddress, path: []const u8, context: anytype, why: *[]const u8) Error!usize {
    var remote = try resumed(shared, peer, address, why);
    defer remote.deinit();
    const opened = remote.openPath(path) catch |e| return failed(e, &remote, why);
    if (!opened.directory) {
        why.* = "that is a file: fetch reads it";
        return error.Failed;
    }
    const bytes = remote.readAll(opened.file, shared.gpa) catch |e| return failed(e, &remote, why);
    defer shared.gpa.free(bytes);
    var at: usize = 0;
    var count: usize = 0;
    while (core.listing.next(bytes, &at) catch {
        why.* = "the device sent a directory that is none";
        return error.Failed;
    }) |entry| : (count += 1) context.entry(entry);
    return count;
}

pub const Fetched = struct {
    bytes: u64,
    /// Core's content hash of them: XxHash64, seed 0, over the whole file in order.
    hash: u64,
};

/// A file of a paired device's tree read whole, front to back, and hashed as it comes.
/// Nothing of it is kept.
pub fn fetch(shared: *Serve.Shared, peer: Uid, address: Io.net.IpAddress, path: []const u8, why: *[]const u8) Error!Fetched {
    var remote = try resumed(shared, peer, address, why);
    defer remote.deinit();
    const opened = remote.openPath(path) catch |e| return failed(e, &remote, why);
    if (opened.directory) {
        why.* = "that is a directory: list reads it";
        return error.Failed;
    }
    const piece = shared.gpa.alloc(u8, 64 * 1024) catch {
        why.* = "out of memory";
        return error.Failed;
    };
    defer shared.gpa.free(piece);
    var hash = std.hash.XxHash64.init(0);
    var at: u64 = 0;
    while (true) {
        const done = remote.request(.{ .read = .{ .file = opened.file, .offset = at, .into = piece } }) catch |e| return failed(e, &remote, why);
        if (done.read == 0) break;
        hash.update(piece[0..done.read]);
        at += done.read;
    }
    if (at != opened.bytes) {
        why.* = "the file ended short of the length its open gave";
        return error.Failed;
    }
    return .{ .bytes = at, .hash = hash.final() };
}

/// A session with a device a key is held for, opened by that key.
fn resumed(shared: *Serve.Shared, peer: Uid, address: Io.net.IpAddress, why: *[]const u8) Error!Remote {
    const key = shared.keyFor(peer) orelse {
        why.* = "no key is held for that device: pair with it first";
        return error.Failed;
    };
    const reached = try reach(shared, peer, address, .{ .session = &key }, why);
    return reached.remote;
}

const Reached = struct { remote: Remote, session: ninep.opening.Session };

/// A session open with the device at `address`, which must be `peer` when one is named: the
/// connect and the opening together within `Limits.open_ms`, by core's `ninep.reach`. From
/// then on the device is given `Limits.quiet_ms` to move a byte.
fn reach(shared: *Serve.Shared, peer: ?Uid, address: Io.net.IpAddress, proof: ninep.opening.Proof, why: *[]const u8) Error!Reached {
    const io = shared.io;
    var held: Reach = .{};
    held.begin(peer, shared.now(), .{ .open_ns = @as(u64, shared.outward.open_ms) * std.time.ns_per_ms, .again_ns = 0 });
    const by: Io.Timeout = .{ .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(held.by.value()) } };
    // what the connect or the link said, when that is why it is over
    var said: []const u8 = "";

    const stream = connect(shared, &held, address, by, &said) orelse return over(shared, &held, said, why);
    var remote = Remote.init(io, shared.gpa, stream) catch {
        stream.close(io);
        held.ended();
        return over(shared, &held, "out of memory", why);
    };
    remote.limit = by;
    // drawn fresh each time: a resume makes a fresh exchange, and all zeros fail it
    var random: ninep.pairing.Random = undefined;
    io.random(&random);
    const session = remote.open(shared.uid, "", proof, random, Remote.msize) catch |e| {
        switch (e) {
            error.Canceled => _ = held.stop(),
            error.Late => lapsed(shared, &held),
            else => said = words(e, &remote),
        }
        remote.deinit();
        held.ended();
        return over(shared, &held, said, why);
    };
    if (held.opened(session.server) != .present) {
        remote.deinit();
        held.ended();
        return over(shared, &held, said, why);
    }
    remote.limit = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(shared.outward.quiet_ms) } };
    return .{ .remote = remote, .session = session };
}

/// The connect, given up at `by`. Null when it is over: `held` has why, and `said` what the
/// system said. The system's own limit is far longer, and `std.Io`'s is not built in Zig
/// 0.17.1: the connect is a task, waited for by an event and then canceled. (`Io.Select`
/// over the connect and a sleep loses this task's own cancelation there: about one in
/// twenty-six was never seen, and the timed read after it ran to its limit.)
fn connect(shared: *Serve.Shared, held: *Reach, address: Io.net.IpAddress, by: Io.Timeout, said: *[]const u8) ?Io.net.Stream {
    const io = shared.io;
    var attempt: Attempt = .{ .address = address };
    var connecting = io.concurrent(Attempt.run, .{ &attempt, io }) catch {
        said.* = "no task could be started";
        _ = held.connected(false);
        return null;
    };
    attempt.done.waitTimeout(io, by) catch |e| switch (e) {
        error.Timeout => lapsed(shared, held),
        error.Canceled => _ = held.stop(),
    };
    connecting.cancel(io);
    // it may have succeeded as it was canceled
    const stream = attempt.result catch |e| {
        said.* = switch (e) {
            error.ConnectionRefused => "connection refused: is the device serving on that port?",
            else => @errorName(e),
        };
        _ = held.connected(false);
        return null;
    };
    if (held.connected(true) == .open) return stream;
    stream.close(io);
    return null;
}

const Attempt = struct {
    address: Io.net.IpAddress,
    done: Io.Event = .unset,
    result: Io.net.IpAddress.ConnectError!Io.net.Stream = error.Canceled,

    fn run(self: *Attempt, io: Io) void {
        self.result = self.address.connect(io, .{ .mode = .stream });
        self.done.set(io);
    }
};

/// A wait for `held`'s deadline ended. The system's waits are in whole milliseconds and may
/// end within one of it.
fn lapsed(shared: *Serve.Shared, held: *Reach) void {
    _ = held.due(.from(@max(shared.now().value(), held.by.value())));
}

/// A connection that was never `present` is closed: why, in a person's words. `said` is what
/// was heard of it, for an end that core's value knows no more of. The limit it names is the
/// program's, `Limits`' default: only a test gives another.
fn over(shared: *Serve.Shared, held: *Reach, said: []const u8, why: *[]const u8) Error {
    why.* = switch (held.closed(shared.now())) {
        .stopped => return error.Canceled,
        .late => std.fmt.comptimePrint("the device did not open a session within {d} s", .{(Limits{}).open_ms / 1000}),
        .another => "another device answered at that address",
        .no_answer, .ended => said,
    };
    return error.Failed;
}

fn failed(e: Remote.Error, remote: *const Remote, why: *[]const u8) Error {
    if (e == error.Canceled) return error.Canceled;
    why.* = words(e, remote);
    return error.Failed;
}

fn words(e: Remote.Error, remote: *const Remote) []const u8 {
    return switch (e) {
        error.Refused => if (remote.refused) |word| word.word() else "refused, in a word this build does not know",
        error.Ended => if (remote.ended) |end| ended(end) else "the session ended",
        error.Closed => sessionEnded(.closed),
        error.Late => sessionEnded(.late),
        error.Unwaited => "this computer could not wait for the connection",
        else => @errorName(e),
    };
}

/// Why a session is over, in a person's words.
fn ended(why: ninep.link.Ended) []const u8 {
    return switch (why) {
        .opening => |opening| switch (opening) {
            .refused => |word| if (word) |w| w.word() else "refused, in a word this build does not know",
            .version => "the device does not speak 9P2000 at a message size this build takes",
            .no_code_shown => "the device is showing no pairing code: ask it for one",
            .not_a_code => "a pairing code is six digits",
            .bad_random => "this computer's random source gave nothing",
            .impostor => "the device did not confirm the code: it may not be the device that showed it",
            .ended => |end| sessionEnded(end),
        },
        .session => |end| sessionEnded(end),
    };
}

fn sessionEnded(end: ninep.client.End) []const u8 {
    return switch (end) {
        .closed => "the device closed the connection",
        .malformed => "the device sent what is no 9P",
        .unknown_tag => "the device answered a request that was not asked",
        .late => "the device stopped answering",
        .short_buffer => "a buffer of this program's is too short",
    };
}
