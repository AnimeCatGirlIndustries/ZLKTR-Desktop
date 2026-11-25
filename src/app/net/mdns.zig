//! Multicast DNS messages (RFC 6762) as DNS-SD uses them (RFC 6763): the few records a
//! device announces and looks for (`A`, `PTR`, `SRV`, `TXT`), decoded from a datagram and
//! written into one. Pure: the standard library only, no I/O, every capacity a compile-time
//! parameter; its vectors are data made by another implementation
//! (`testdata/mdns.txt`, tools/mdns_vectors.py). Written to zlktr-core's rules so that it
//! moves there unchanged the day a second program needs it (core's session, 2026-11-24).
//!
//! A name is held as its labels in the wire's form, uncompressed: a length byte and the
//! label, to a zero byte. Names compare without regard to ASCII case, as DNS has it.
const std = @import("std");

/// The longest name, in the wire's form.
pub const name_most = 255;
/// The longest label.
pub const label_most = 63;

/// The longest datagram, RFC 6762's (17).
pub const datagram_most = 9000;

/// The mDNS group and port.
pub const group: [4]u8 = .{ 224, 0, 0, 251 };
pub const port = 5353;

pub const Type = enum(u16) {
    a = 1,
    ptr = 12,
    txt = 16,
    srv = 33,
    any = 255,
    _,
};

/// The Internet class, and the bit above it: in a question, a unicast reply is asked; in a
/// record, the record replaces what a cache holds under its name and type.
pub const class_in: u16 = 1;
pub const top_bit: u16 = 0x8000;

/// The flags of a response: a reply, authoritative.
pub const response_flags: u16 = 0x8400;

pub const Error = error{
    /// Bytes that are not a DNS message, or a name or a record cut short or too long.
    Malformed,
    /// More questions or records than the capacity holds.
    TooMany,
    /// A name that loops, or points forward.
    BadPointer,
};

pub const Name = struct {
    bytes: [name_most]u8 = undefined,
    len: u8 = 0,

    /// A name from its labels; `error.Malformed` for an empty label, one too long, or a
    /// name too long.
    pub fn of(labels: []const []const u8) Error!Name {
        var n: Name = .{};
        for (labels) |label| {
            if (label.len == 0 or label.len > label_most) return error.Malformed;
            if (@as(usize, n.len) + 1 + label.len + 1 > name_most) return error.Malformed;
            n.bytes[n.len] = @intCast(label.len);
            @memcpy(n.bytes[n.len + 1 ..][0..label.len], label);
            n.len += @intCast(1 + label.len);
        }
        n.bytes[n.len] = 0;
        n.len += 1;
        return n;
    }

    pub fn wire(self: *const Name) []const u8 {
        return self.bytes[0..self.len];
    }

    /// Whether two names are the same, without regard to ASCII case.
    pub fn eql(a: *const Name, b: *const Name) bool {
        return std.ascii.eqlIgnoreCase(a.wire(), b.wire());
    }

    /// The first label.
    pub fn first(self: *const Name) []const u8 {
        if (self.len < 2) return "";
        return self.bytes[1..][0..self.bytes[0]];
    }

    /// The name less its first label: a service instance's service.
    pub fn parent(self: *const Name) Name {
        var n: Name = .{};
        if (self.len < 2) return self.*;
        const skip = 1 + @as(usize, self.bytes[0]);
        n.len = @intCast(self.len - skip);
        @memcpy(n.bytes[0..n.len], self.bytes[skip..self.len]);
        return n;
    }
};

pub const Question = struct {
    name: Name,
    type: Type,
    /// A unicast reply is asked (the QU bit).
    unicast: bool = false,
};

pub const Srv = struct { priority: u16 = 0, weight: u16 = 0, port: u16, target: Name };

pub const Data = union(enum) {
    a: [4]u8,
    ptr: Name,
    srv: Srv,
    /// A TXT record's strings as they are on the wire, each a length byte and its bytes;
    /// `txt_most` of them at most.
    txt: Txt,
    /// A type this codec does not read: passed over.
    other,
};

/// The longest TXT data kept.
pub const txt_most = 255;

pub const Txt = struct {
    bytes: [txt_most]u8 = undefined,
    len: u8 = 0,

    /// From `key=value` strings.
    pub fn of(pairs: []const []const u8) Error!Txt {
        var t: Txt = .{};
        for (pairs) |pair| {
            if (pair.len > 255 or @as(usize, t.len) + 1 + pair.len > txt_most) return error.Malformed;
            t.bytes[t.len] = @intCast(pair.len);
            @memcpy(t.bytes[t.len + 1 ..][0..pair.len], pair);
            t.len += @intCast(1 + pair.len);
        }
        return t;
    }

    pub fn wire(self: *const Txt) []const u8 {
        return self.bytes[0..self.len];
    }

    /// The value of `key` (`key=value`), or null; a key with no `=` gives an empty value.
    pub fn get(self: *const Txt, key: []const u8) ?[]const u8 {
        var at: usize = 0;
        while (at < self.len) {
            const n = self.bytes[at];
            if (at + 1 + n > self.len) return null;
            const s = self.bytes[at + 1 ..][0..n];
            at += 1 + n;
            const eq = std.mem.indexOfScalar(u8, s, '=') orelse s.len;
            if (std.ascii.eqlIgnoreCase(s[0..eq], key)) return if (eq < s.len) s[eq + 1 ..] else "";
        }
        return null;
    }
};

pub const Record = struct {
    name: Name,
    type: Type,
    /// The record replaces what a cache holds (the cache-flush bit).
    flush: bool = false,
    ttl: u32,
    data: Data,
};

/// A decoded message: its questions, and every record of its three sections, in order.
pub fn Message(comptime capacity: struct { questions: u8, records: u8 }) type {
    return struct {
        const Self = @This();

        id: u16 = 0,
        flags: u16 = 0,
        questions: [capacity.questions]Question = undefined,
        question_count: u8 = 0,
        records: [capacity.records]Record = undefined,
        record_count: u8 = 0,

        pub fn isResponse(self: *const Self) bool {
            return self.flags & 0x8000 != 0;
        }

        pub fn questionSlice(self: *const Self) []const Question {
            return self.questions[0..self.question_count];
        }

        pub fn recordSlice(self: *const Self) []const Record {
            return self.records[0..self.record_count];
        }

        /// The message in `bytes`. A record of a type not read is kept as `other`.
        pub fn decode(bytes: []const u8) Error!Self {
            var m: Self = .{};
            if (bytes.len < 12) return error.Malformed;
            m.id = std.mem.readInt(u16, bytes[0..2], .big);
            m.flags = std.mem.readInt(u16, bytes[2..4], .big);
            const qd = std.mem.readInt(u16, bytes[4..6], .big);
            const rr = @as(usize, std.mem.readInt(u16, bytes[6..8], .big)) + std.mem.readInt(u16, bytes[8..10], .big) + std.mem.readInt(u16, bytes[10..12], .big);
            if (qd > capacity.questions or rr > capacity.records) return error.TooMany;
            var at: usize = 12;
            for (0..qd) |_| {
                const name = try readName(bytes, &at);
                if (at + 4 > bytes.len) return error.Malformed;
                const t = std.mem.readInt(u16, bytes[at..][0..2], .big);
                const c = std.mem.readInt(u16, bytes[at + 2 ..][0..2], .big);
                at += 4;
                m.questions[m.question_count] = .{ .name = name, .type = @fromBackingInt(@intCast(t)), .unicast = c & top_bit != 0 };
                m.question_count += 1;
            }
            for (0..rr) |_| {
                const name = try readName(bytes, &at);
                if (at + 10 > bytes.len) return error.Malformed;
                const t: Type = @fromBackingInt(@intCast(std.mem.readInt(u16, bytes[at..][0..2], .big)));
                const c = std.mem.readInt(u16, bytes[at + 2 ..][0..2], .big);
                const ttl = std.mem.readInt(u32, bytes[at + 4 ..][0..4], .big);
                const length = std.mem.readInt(u16, bytes[at + 8 ..][0..2], .big);
                at += 10;
                if (at + length > bytes.len) return error.Malformed;
                const end = at + length;
                const data: Data = switch (t) {
                    .a => a: {
                        if (length != 4) return error.Malformed;
                        break :a .{ .a = bytes[at..][0..4].* };
                    },
                    .ptr => ptr: {
                        var p = at;
                        const target = try readName(bytes, &p);
                        if (p != end) return error.Malformed;
                        break :ptr .{ .ptr = target };
                    },
                    .srv => srv: {
                        if (length < 7) return error.Malformed;
                        var p = at + 6;
                        const target = try readName(bytes, &p);
                        if (p != end) return error.Malformed;
                        break :srv .{ .srv = .{
                            .priority = std.mem.readInt(u16, bytes[at..][0..2], .big),
                            .weight = std.mem.readInt(u16, bytes[at + 2 ..][0..2], .big),
                            .port = std.mem.readInt(u16, bytes[at + 4 ..][0..2], .big),
                            .target = target,
                        } };
                    },
                    .txt => txt: {
                        if (length > txt_most) return error.Malformed;
                        var t2: Txt = .{ .len = @intCast(length) };
                        @memcpy(t2.bytes[0..length], bytes[at..end]);
                        break :txt .{ .txt = t2 };
                    },
                    else => .other,
                };
                at = end;
                m.records[m.record_count] = .{ .name = name, .type = t, .flush = c & top_bit != 0, .ttl = ttl, .data = data };
                m.record_count += 1;
            }
            return m;
        }
    };
}

/// A name at `at.*`, following its compression pointers, each to an earlier place; `at.*`
/// is left past the name where it lies.
fn readName(bytes: []const u8, at: *usize) Error!Name {
    var n: Name = .{};
    var p = at.*;
    var jumped = false;
    // a pointer only ever goes back, so a name ends within the message's length of jumps
    var limit: usize = bytes.len;
    while (true) {
        if (p >= bytes.len) return error.Malformed;
        const b = bytes[p];
        if (b & 0xC0 == 0xC0) {
            if (p + 1 >= bytes.len) return error.Malformed;
            const to = (@as(usize, b & 0x3F) << 8) | bytes[p + 1];
            if (to >= p) return error.BadPointer;
            if (!jumped) at.* = p + 2;
            jumped = true;
            p = to;
            if (limit == 0) return error.BadPointer;
            limit -= 1;
            continue;
        }
        if (b & 0xC0 != 0) return error.Malformed;
        if (b == 0) {
            if (@as(usize, n.len) + 1 > name_most) return error.Malformed;
            n.bytes[n.len] = 0;
            n.len += 1;
            if (!jumped) at.* = p + 1;
            return n;
        }
        if (p + 1 + b > bytes.len or @as(usize, n.len) + 1 + b + 1 > name_most) return error.Malformed;
        @memcpy(n.bytes[n.len..][0 .. 1 + b], bytes[p..][0 .. 1 + b]);
        n.len += 1 + b;
        p += 1 + b;
    }
}

/// A message written into a buffer: the header, then questions and records in order, names
/// compressed against what is already written. `remembered` is how many name suffixes are
/// kept to point back to.
pub fn Writer(comptime remembered: u8) type {
    return struct {
        const Self = @This();
        const Seen = struct { at: u16, len: u8 };

        buffer: []u8,
        at: usize = 12,
        questions: u16 = 0,
        answers: u16 = 0,
        seen: [remembered]Seen = undefined,
        seen_count: u8 = 0,

        pub fn init(buffer: []u8, id: u16, flags: u16) Error!Self {
            if (buffer.len < 12) return error.TooMany;
            @memset(buffer[0..12], 0);
            std.mem.writeInt(u16, buffer[0..2], id, .big);
            std.mem.writeInt(u16, buffer[2..4], flags, .big);
            return .{ .buffer = buffer };
        }

        fn room(self: *const Self, n: usize) Error!void {
            if (self.at + n > self.buffer.len) return error.TooMany;
        }

        fn int(self: *Self, comptime T: type, v: T) Error!void {
            try self.room(@sizeOf(T));
            std.mem.writeInt(T, self.buffer[self.at..][0..@sizeOf(T)], v, .big);
            self.at += @sizeOf(T);
        }

        /// The suffix of `name` from `from` as it was written at `seen`, if one was.
        fn find(self: *const Self, suffix: []const u8) ?u16 {
            for (self.seen[0..self.seen_count]) |s| {
                if (s.len != suffix.len) continue;
                var written: Name = .{};
                var p: usize = s.at;
                written = readName(self.buffer[0..self.at], &p) catch continue;
                if (std.ascii.eqlIgnoreCase(written.wire(), suffix)) return s.at;
            }
            return null;
        }

        fn name(self: *Self, n: *const Name) Error!void {
            var i: usize = 0;
            while (i < n.len - 1) {
                const suffix = n.bytes[i..n.len];
                if (self.find(suffix)) |to| return self.int(u16, 0xC000 | to);
                if (self.at < 0x4000 and self.seen_count < remembered) {
                    self.seen[self.seen_count] = .{ .at = @intCast(self.at), .len = @intCast(suffix.len) };
                    self.seen_count += 1;
                }
                const label = 1 + @as(usize, n.bytes[i]);
                try self.room(label);
                @memcpy(self.buffer[self.at..][0..label], n.bytes[i..][0..label]);
                self.at += label;
                i += label;
            }
            try self.room(1);
            self.buffer[self.at] = 0;
            self.at += 1;
        }

        pub fn question(self: *Self, q: Question) Error!void {
            std.debug.assert(self.answers == 0);
            try self.name(&q.name);
            try self.int(u16, @backingInt(q.type));
            try self.int(u16, class_in | if (q.unicast) top_bit else 0);
            self.questions += 1;
        }

        pub fn record(self: *Self, r: *const Record) Error!void {
            try self.name(&r.name);
            try self.int(u16, @backingInt(r.type));
            try self.int(u16, class_in | if (r.flush) top_bit else 0);
            try self.int(u32, r.ttl);
            const length_at = self.at;
            try self.int(u16, 0);
            switch (r.data) {
                .a => |a| {
                    try self.room(4);
                    @memcpy(self.buffer[self.at..][0..4], &a);
                    self.at += 4;
                },
                .ptr => |*p| try self.name(p),
                .srv => |*s| {
                    try self.int(u16, s.priority);
                    try self.int(u16, s.weight);
                    try self.int(u16, s.port);
                    try self.name(&s.target);
                },
                .txt => |*t| {
                    try self.room(t.len);
                    @memcpy(self.buffer[self.at..][0..t.len], t.wire());
                    self.at += t.len;
                },
                .other => return error.Malformed,
            }
            std.mem.writeInt(u16, self.buffer[length_at..][0..2], @intCast(self.at - length_at - 2), .big);
            self.answers += 1;
        }

        /// The message's bytes, its counts written.
        pub fn finish(self: *Self) []const u8 {
            std.mem.writeInt(u16, self.buffer[4..6], self.questions, .big);
            std.mem.writeInt(u16, self.buffer[6..8], self.answers, .big);
            return self.buffer[0..self.at];
        }
    };
}

const testing = std.testing;

/// A vector's bytes by its name, from `testdata/mdns.txt`.
fn vector(comptime wanted: []const u8, out: []u8) []const u8 {
    var lines = std.mem.tokenizeScalar(u8, @embedFile("testdata/mdns.txt"), '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        const space = std.mem.indexOfScalar(u8, line, ' ').?;
        if (!std.mem.eql(u8, line[0..space], wanted)) continue;
        return std.fmt.hexToBytes(out, line[space + 1 ..]) catch unreachable;
    }
    unreachable;
}

const Small = Message(.{ .questions = 4, .records = 8 });
const service = [_][]const u8{ "_zlktr", "_tcp", "local" };

test "a query for every zlktr service, as another implementation writes it: one question, a PTR of _zlktr._tcp.local; ours writes the same bytes" {
    var buf: [512]u8 = undefined;
    const bytes = vector("query-ptr", &buf);
    const m = try Small.decode(bytes);
    try testing.expect(!m.isResponse());
    try testing.expectEqual(@as(usize, 1), m.questionSlice().len);
    const q = m.questionSlice()[0];
    try testing.expectEqual(Type.ptr, q.type);
    try testing.expect(q.name.eql(&try .of(&service)));

    var out: [512]u8 = undefined;
    var w: Writer(8) = try .init(&out, 0, 0);
    try w.question(.{ .name = try .of(&service), .type = .ptr });
    try testing.expectEqualSlices(u8, bytes, w.finish());
}

test "a desktop's answer, compressed as another implementation writes it: its instance, port, target, TXT's uid, kind and name, and its address" {
    var buf: [512]u8 = undefined;
    const m = try Small.decode(vector("desktop-answer", &buf));
    try testing.expect(m.isResponse());
    const r = m.recordSlice();
    try testing.expectEqual(@as(usize, 4), r.len);
    try testing.expect(r[0].name.eql(&try .of(&service)) and !r[0].flush);
    const instance = r[0].data.ptr;
    try testing.expectEqualStrings("Studio", instance.first());
    try testing.expectEqual(@as(u32, 4500), r[0].ttl);
    try testing.expect(r[1].name.eql(&instance) and r[1].flush);
    try testing.expectEqual(@as(u16, 5640), r[1].data.srv.port);
    try testing.expect(r[1].data.srv.target.eql(&try .of(&.{ "studio-mac", "local" })));
    try testing.expectEqualStrings("fedcba9876543210", r[2].data.txt.get("uid").?);
    try testing.expectEqualStrings("desktop", r[2].data.txt.get("kind").?);
    try testing.expectEqualStrings("Studio", r[2].data.txt.get("name").?);
    try testing.expectEqual(@as(?[]const u8, null), r[2].data.txt.get("port"));
    try testing.expect(r[3].name.eql(&r[1].data.srv.target));
    try testing.expectEqual([4]u8{ 192, 0, 2, 20 }, r[3].data.a);
}

test "the deck's announcement, written by our writer, is the bytes another implementation writes for it: the same records, the same compression" {
    var buf: [512]u8 = undefined;
    const want = vector("deck-announce", &buf);
    const instance: Name = try .of(&.{ "DECK-0123456789abcdef", "_zlktr", "_tcp", "local" });
    const host: Name = try .of(&.{ "deck-0123456789abcdef", "local" });
    var out: [512]u8 = undefined;
    var w: Writer(16) = try .init(&out, 0, response_flags);
    try w.record(&.{ .name = try .of(&service), .type = .ptr, .ttl = 4500, .data = .{ .ptr = instance } });
    try w.record(&.{ .name = instance, .type = .srv, .flush = true, .ttl = 120, .data = .{ .srv = .{ .port = 564, .target = host } } });
    try w.record(&.{ .name = instance, .type = .txt, .flush = true, .ttl = 4500, .data = .{ .txt = try .of(&.{ "uid=0123456789abcdef", "kind=deck", "name=DECK" }) } });
    try w.record(&.{ .name = host, .type = .a, .flush = true, .ttl = 120, .data = .{ .a = .{ 192, 0, 2, 30 } } });
    try testing.expectEqualSlices(u8, want, w.finish());
}

test "a message cut short, a name pointing at itself, a pointer forward: each refused" {
    var buf: [512]u8 = undefined;
    try testing.expectError(error.Malformed, Small.decode(vector("malformed-cut", &buf)));
    try testing.expectError(error.BadPointer, Small.decode(vector("malformed-loop", &buf)));
    try testing.expectError(error.BadPointer, Small.decode(vector("malformed-forward", &buf)));
    // more records than the capacity holds
    try testing.expectError(error.TooMany, Message(.{ .questions = 1, .records = 2 }).decode(vector("desktop-answer", &buf)));
}

test "a name's labels: an empty one, or one longer than 63, is refused; the first label and the parent" {
    try testing.expectError(error.Malformed, Name.of(&.{ "a", "", "b" }));
    const long: [64]u8 = @splat('x');
    try testing.expectError(error.Malformed, Name.of(&.{&long}));
    const n: Name = try .of(&.{ "Studio", "_zlktr", "_tcp", "local" });
    try testing.expectEqualStrings("Studio", n.first());
    try testing.expect(n.parent().eql(&try .of(&service)));
    try testing.expect(n.eql(&try .of(&.{ "studio", "_ZLKTR", "_tcp", "LOCAL" })));
}
