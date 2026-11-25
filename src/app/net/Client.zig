//! A 9P2000 client of one device: version, pairing through `Tauth`, attach, then walk,
//! open, read and clunk. One request at a time, which is all the proof of concept needs.
//! The jobs' client, with several requests outstanding (design.md, "A connection's
//! life"), will drive zlktr-core's client machine once it exists, the mirror of
//! `ninep/server.zig`.
//!
//! The codec and pairing are zlktr-core's; this file only drives them.
const std = @import("std");
const core = @import("zlktr_core");
const Transport = @import("Transport.zig");

const ninep = core.ninep;
const p = ninep.protocol;
const cpace = ninep.pairing;
const Uid = core.ids.Uid;

const Client = @This();

transport: *Transport,
/// Buffers of at least `constants.ninep.msize_asked` bytes each, the caller's.
tx: []u8,
rx: []u8,
msize: u32,
/// The msize asked for at `Tversion`: core's, unless the caller asks less (a deck asks
/// 64 KiB, and the CLI can too, to read as a deck does).
ask: u32 = core.constants.ninep.msize_asked,
next_tag: u16 = 0,
next_fid: u32 = 1,
refusal_bytes: [64]u8 = undefined,
refusal_len: usize = 0,

pub const Error = Transport.Error || error{
    /// The device answered with an `Rerror`; `refusal()` gives its word.
    Refused,
    /// A reply of the wrong type or tag.
    Unexpected,
    /// The device does not speak 9P2000, or offered a msize below core's least.
    UnsupportedVersion,
    /// The device's confirmation does not check: it never saw the code.
    NotConfirmed,
    /// A path with more names than one walk carries.
    TooManyNames,
    /// A resumed connection reached a different device.
    WrongPeer,
};

pub fn init(transport: *Transport, tx: []u8, rx: []u8) Client {
    std.debug.assert(tx.len >= core.constants.ninep.msize_asked and rx.len >= core.constants.ninep.msize_asked);
    return .{ .transport = transport, .tx = tx, .rx = rx, .msize = core.constants.ninep.msize_asked };
}

/// The last refusal's word, valid until the next request.
pub fn refusal(self: *const Client) []const u8 {
    return self.refusal_bytes[0..self.refusal_len];
}

/// The uid as `Tauth` and `Tattach` carry it: 16 hexadecimal digits.
pub fn uname(uid: Uid) [16]u8 {
    var text: [16]u8 = undefined;
    _ = std.fmt.bufPrint(&text, "{x:0>16}", .{uid.value()}) catch unreachable;
    return text;
}

fn send(self: *Client, tag: u16, message: p.Message) Error!p.Message {
    const bytes = ninep.encode(self.tx, self.msize, tag, message) catch return error.Unexpected;
    try self.transport.writeMessage(bytes);
    const in = try self.transport.readMessage(self.rx, self.msize);
    const decoded = ninep.decode(in, self.msize) catch return error.Malformed;
    if (decoded.tag != tag) return error.Unexpected;
    switch (decoded.message) {
        .rerror => |e| {
            self.refusal_len = @min(e.ename.len, self.refusal_bytes.len);
            @memcpy(self.refusal_bytes[0..self.refusal_len], e.ename[0..self.refusal_len]);
            return error.Refused;
        },
        else => {},
    }
    // every reply's type is its request's plus one
    const asked: u8 = @backingInt(std.meta.activeTag(message));
    if (@backingInt(std.meta.activeTag(decoded.message)) != asked + 1) return error.Unexpected;
    return decoded.message;
}

fn rpc(self: *Client, message: p.Message) Error!p.Message {
    const tag = self.next_tag;
    self.next_tag +%= 1;
    if (self.next_tag == p.no_tag) self.next_tag = 0;
    return self.send(tag, message);
}

fn fid(self: *Client) u32 {
    const f = self.next_fid;
    self.next_fid += 1;
    return f;
}

/// `Tversion`: 9P2000, asking for core's msize; the answer is kept.
pub fn version(self: *Client) Error!void {
    const reply = try self.send(p.no_tag, .{ .tversion = .{ .msize = self.ask, .version = core.constants.ninep.version } });
    const v = reply.rversion;
    if (!std.mem.eql(u8, v.version, core.constants.ninep.version)) return error.UnsupportedVersion;
    self.msize = ninep.header.negotiate(v.msize, self.ask) orelse return error.UnsupportedVersion;
}

pub const Paired = struct { afid: u32, session: cpace.Key };

/// A pairing begun: `Tauth` answered and the challenge read. A device may issue its code
/// only now (the emulated deck does, for development), so the code is asked for between
/// `beginPair` and `finishPair`.
pub const Begun = struct { afid: u32, challenge: cpace.Challenge };

pub fn beginPair(self: *Client, client: Uid) Error!Begun {
    const afid = self.fid();
    const name = uname(client);
    _ = try self.rpc(.{ .tauth = .{ .afid = afid, .uname = &name, .aname = "" } });
    // a pairing that fails ends its afid, so the device holds no half-done exchange
    errdefer self.clunk(afid) catch {};
    const challenge_bytes = (try self.rpc(.{ .tread = .{ .fid = afid, .offset = 0, .count = cpace.challenge_bytes } })).rread.data;
    if (challenge_bytes.len != cpace.challenge_bytes) return error.Malformed;
    const challenge = cpace.Challenge.decode(challenge_bytes[0..cpace.challenge_bytes]) catch return error.Malformed;
    return .{ .afid = afid, .challenge = challenge };
}

/// The response under the typed code, then the device's confirmation read and checked.
/// The afid is then ready for `attach`; on any failure it is clunked.
pub fn finishPair(self: *Client, begun: Begun, client: Uid, typed: []const u8, random: cpace.Random) (Error || cpace.PairError)!Paired {
    errdefer self.clunk(begun.afid) catch {};
    const ours = try cpace.pair(typed, begun.challenge, client, random);
    var response: [cpace.response_bytes]u8 = undefined;
    ours.response.encode(&response);
    _ = try self.rpc(.{ .twrite = .{ .fid = begun.afid, .offset = 0, .data = &response } });

    const confirmation_bytes = (try self.rpc(.{ .tread = .{ .fid = begun.afid, .offset = 0, .count = cpace.confirmation_bytes } })).rread.data;
    if (confirmation_bytes.len != cpace.confirmation_bytes) return error.Malformed;
    const confirmation = cpace.Confirmation.decode(confirmation_bytes[0..cpace.confirmation_bytes]) catch return error.Malformed;
    const session = ours.pending.confirm(confirmation) orelse return error.NotConfirmed;
    return .{ .afid = begun.afid, .session = session };
}

/// Pairs by a code already known: `beginPair` then `finishPair`.
pub fn pair(self: *Client, client: Uid, typed: []const u8, random: cpace.Random) (Error || cpace.PairError)!Paired {
    return self.finishPair(try self.beginPair(client), client, typed, random);
}

/// Reconnect with a retained key, checking both the peer identity and its confirmation.
pub fn @"resume"(self: *Client, client: Uid, peer: Uid, key: *const cpace.Key) Error!u32 {
    const begun = try self.beginPair(client);
    errdefer self.clunk(begun.afid) catch {};
    if (begun.challenge.server != peer) return error.WrongPeer;
    const ours = cpace.@"resume"(key, begun.challenge);
    var response: [cpace.response_bytes]u8 = undefined;
    ours.response.encode(&response);
    _ = try self.rpc(.{ .twrite = .{ .fid = begun.afid, .offset = 0, .data = &response } });
    const bytes = (try self.rpc(.{ .tread = .{ .fid = begun.afid, .offset = 0, .count = cpace.confirmation_bytes } })).rread.data;
    if (bytes.len != cpace.confirmation_bytes) return error.Malformed;
    const confirmation = cpace.Confirmation.decode(bytes[0..cpace.confirmation_bytes]) catch return error.Malformed;
    _ = ours.pending.confirm(confirmation) orelse return error.NotConfirmed;
    return begun.afid;
}

/// `Tattach` with a paired afid; `aname` empty for the device's tree. The root's fid.
pub fn attach(self: *Client, client: Uid, afid: u32, aname: []const u8) Error!u32 {
    const root = self.fid();
    const name = uname(client);
    _ = try self.rpc(.{ .tattach = .{ .fid = root, .afid = afid, .uname = &name, .aname = aname } });
    return root;
}

/// A new fid for `path` (names separated by `/`) walked from `from`.
pub fn walk(self: *Client, from: u32, path: []const u8) Error!u32 {
    var names: [p.max_walk_names][]const u8 = undefined;
    var count: usize = 0;
    var it = std.mem.tokenizeScalar(u8, path, '/');
    while (it.next()) |name| {
        if (count == names.len) return error.TooManyNames;
        names[count] = name;
        count += 1;
    }
    const newfid = self.fid();
    const twalk = p.Twalk.init(from, newfid, names[0..count]) catch return error.TooManyNames;
    const walked = (try self.rpc(.{ .twalk = twalk })).rwalk;
    if (walked.slice().len != count) {
        // a short walk leaves newfid unused: report the name it stopped at
        const text = std.fmt.bufPrint(&self.refusal_bytes, "no such name: {s}", .{names[walked.slice().len]}) catch self.refusal_bytes[0..0];
        self.refusal_len = text.len;
        return error.Refused;
    }
    return newfid;
}

pub fn open(self: *Client, f: u32, mode: u8) Error!p.Opened {
    return (try self.rpc(.{ .topen = .{ .fid = f, .mode = mode } })).ropen;
}

pub fn clunk(self: *Client, f: u32) Error!void {
    _ = try self.rpc(.{ .tclunk = .{ .fid = f } });
}

/// A file's or a directory's bytes, whole, read from offset 0 until a read returns none.
pub fn readAll(self: *Client, f: u32, gpa: std.mem.Allocator) (Error || error{OutOfMemory})![]u8 {
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    const count = ninep.header.maxRead(self.msize);
    while (true) {
        const data = (try self.rpc(.{ .tread = .{ .fid = f, .offset = bytes.items.len, .count = count } })).rread.data;
        if (data.len == 0) break;
        try bytes.appendSlice(gpa, data);
    }
    return bytes.toOwnedSlice(gpa);
}

/// One entry of a directory's bytes: a stat as 9P lays it out.
pub const Entry = struct { name: []const u8, dir: bool, length: u64 };

/// The next entry of `bytes` from `at`, which is moved past it; null at the end.
/// A directory read's stats have no decoder of their own in zlktr-core yet.
pub fn nextEntry(bytes: []const u8, at: *usize) error{Malformed}!?Entry {
    if (at.* == bytes.len) return null;
    if (bytes.len - at.* < 2) return error.Malformed;
    const size = std.mem.readInt(u16, bytes[at.*..][0..2], .little);
    const end = at.* + 2 + size;
    if (end > bytes.len or size < p.stat_fixed_bytes - 2) return error.Malformed;
    const s = bytes[at.* + 2 .. end];
    // type[2] dev[4] qid[13] mode[4] atime[4] mtime[4] length[8] name[s]
    const qid_type = s[6];
    const length = std.mem.readInt(u64, s[31..39], .little);
    const name_len = std.mem.readInt(u16, s[39..41], .little);
    if (41 + name_len > s.len) return error.Malformed;
    at.* = end;
    return .{ .name = s[41..][0..name_len], .dir = qid_type & p.qid_type.dir != 0, .length = length };
}
