//! A directory's bytes in 9P: each entry a stat as 9P lays it out, length first.
//! zlktr-core has no encoder for a directory read's stats yet; this is the desktop's until
//! it does.
const std = @import("std");
const core = @import("zlktr_core");
const p = core.ninep.protocol;

/// The bytes `stat` takes as a directory entry.
pub fn size(stat: p.Stat) usize {
    return p.stat_fixed_bytes + stat.name.len + stat.uid.len + stat.gid.len + stat.muid.len;
}

/// Writes `stat` at the start of `out`; the bytes written, or null when it does not fit.
pub fn encode(out: []u8, stat: p.Stat) ?usize {
    const total = size(stat);
    if (total > out.len) return null;
    var at: usize = 0;
    const put = struct {
        fn int(buf: []u8, pos: *usize, comptime T: type, v: T) void {
            std.mem.writeInt(T, buf[pos.*..][0..@sizeOf(T)], v, .little);
            pos.* += @sizeOf(T);
        }
        fn text(buf: []u8, pos: *usize, t: []const u8) void {
            int(buf, pos, u16, @intCast(t.len));
            @memcpy(buf[pos.*..][0..t.len], t);
            pos.* += t.len;
        }
    };
    put.int(out, &at, u16, @intCast(total - 2));
    put.int(out, &at, u16, stat.type);
    put.int(out, &at, u32, stat.dev);
    put.int(out, &at, u8, stat.qid.type);
    put.int(out, &at, u32, stat.qid.version);
    put.int(out, &at, u64, stat.qid.path);
    put.int(out, &at, u32, stat.mode);
    put.int(out, &at, u32, stat.atime);
    put.int(out, &at, u32, stat.mtime);
    put.int(out, &at, u64, stat.length);
    put.text(out, &at, stat.name);
    put.text(out, &at, stat.uid);
    put.text(out, &at, stat.gid);
    put.text(out, &at, stat.muid);
    std.debug.assert(at == total);
    return total;
}

/// The longest run of whole entries in `listing` from `offset` that fits in `room`.
/// `offset` is where an earlier read ended, as 9P requires of a directory read.
pub fn wholeEntries(listing: []const u8, offset: usize, room: usize) []const u8 {
    if (offset >= listing.len) return listing[listing.len..];
    var end = offset;
    while (end + 2 <= listing.len) {
        const n = 2 + @as(usize, std.mem.readInt(u16, listing[end..][0..2], .little));
        if (end + n > listing.len or end + n - offset > room) break;
        end += n;
    }
    return listing[offset..end];
}

test "an entry encodes to what the client's reader takes apart" {
    const Client = @import("Client.zig");
    var buf: [128]u8 = undefined;
    const stat: p.Stat = .{ .type = 0, .dev = 0, .qid = .{ .type = p.qid_type.file, .version = 3, .path = 9 }, .mode = 0o444, .atime = 0, .mtime = 0, .length = 1234, .name = "a.wav", .uid = "", .gid = "", .muid = "" };
    const n = encode(&buf, stat).?;
    const m = encode(buf[n..], stat).?;
    var at: usize = 0;
    const e = (try Client.nextEntry(buf[0 .. n + m], &at)).?;
    try std.testing.expectEqualStrings("a.wav", e.name);
    try std.testing.expectEqual(@as(u64, 1234), e.length);
    try std.testing.expectEqual(n, wholeEntries(buf[0 .. n + m], 0, n + m - 1).len);
    try std.testing.expectEqual(n + m, wholeEntries(buf[0 .. n + m], 0, 4096).len);
}
