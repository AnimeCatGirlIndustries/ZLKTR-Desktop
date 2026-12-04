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

pub const Error = error{
    Canceled,
    /// `why` says what.
    Failed,
};

/// Pair with the device at `address` under this server's uid, by the code it shows. Both
/// then hold one key, kept in the server's own table, so the device resumes into this
/// server with no code. The device's uid.
pub fn pair(shared: *Serve.Shared, address: Io.net.IpAddress, code: []const u8, why: *[]const u8) Error!Uid {
    var remote = try connect(shared, address, why);
    defer remote.deinit();
    const session = try open(shared, &remote, .{ .code = code }, why);
    shared.keepSession(session.server, &session.key);
    return session.server;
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

fn connect(shared: *Serve.Shared, address: Io.net.IpAddress, why: *[]const u8) Error!Remote {
    const stream = address.connect(shared.io, .{ .mode = .stream }) catch |e| {
        if (e == error.Canceled) return error.Canceled;
        why.* = switch (e) {
            error.ConnectionRefused => "connection refused: is the device serving on that port?",
            else => @errorName(e),
        };
        return error.Failed;
    };
    return Remote.init(shared.io, shared.gpa, stream) catch {
        stream.close(shared.io);
        why.* = "out of memory";
        return error.Failed;
    };
}

/// A session with a device a key is held for, opened by that key.
fn resumed(shared: *Serve.Shared, peer: Uid, address: Io.net.IpAddress, why: *[]const u8) Error!Remote {
    const key = shared.keyFor(peer) orelse {
        why.* = "no key is held for that device: pair with it first";
        return error.Failed;
    };
    var remote = try connect(shared, address, why);
    errdefer remote.deinit();
    const session = try open(shared, &remote, .{ .session = &key }, why);
    if (session.server != peer) {
        why.* = "another device answered at that address";
        return error.Failed;
    }
    return remote;
}

fn open(shared: *Serve.Shared, remote: *Remote, proof: ninep.opening.Proof, why: *[]const u8) Error!ninep.opening.Session {
    // drawn fresh each time: a resume makes a fresh exchange, and all zeros fail it
    var random: ninep.pairing.Random = undefined;
    shared.io.random(&random);
    return remote.open(shared.uid, "", proof, random, Remote.msize, null) catch |e| return failed(e, remote, why);
}

fn failed(e: anyerror, remote: *const Remote, why: *[]const u8) Error {
    if (e == error.Canceled) return error.Canceled;
    why.* = switch (e) {
        error.Refused => if (remote.refused) |word| word.word() else "refused, in a word this build does not know",
        error.Ended => if (remote.ended) |end| ended(end) else "the session ended",
        error.Closed => "the device closed the connection",
        else => @errorName(e),
    };
    return error.Failed;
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
