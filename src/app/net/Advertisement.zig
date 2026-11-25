//! Desktop DNS-SD records. All four records travel together for the XZ's bounded
//! discovery decoder. Socket lifetime and retries are in Discovery.zig.
const std = @import("std");
const core = @import("zlktr_core");
const mdns = core.mdns;
const Io = std.Io;
const Advertisement = @This();

/// Caller-owned decode storage, reused across packets and socket retries.
pub const Query = mdns.Message(.{ .questions = 16, .records = 32 });

pub const group: Io.net.IpAddress = .{ .ip4 = .{ .bytes = mdns.group, .port = mdns.port } };
const service_labels = [_][]const u8{ "_zlktr", "_tcp", "local" };
const host_ttl = 120;
const service_ttl = 4500;

service: mdns.Name,
instance: mdns.Name,
host: mdns.Name,
txt: mdns.Txt,
address: [4]u8,
port: u16,

pub fn init(uid: core.ids.Uid, port: u16, address: [4]u8, name: []const u8) !Advertisement {
    if (!validName(name) or port == 0) return error.BadAdvertisement;
    var instance_buffer: [63]u8 = undefined;
    const instance = try std.fmt.bufPrint(&instance_buffer, "{s}-{x:0>16}", .{ name, uid.value() });
    var host_buffer: [24]u8 = undefined;
    const host = try std.fmt.bufPrint(&host_buffer, "desktop-{x:0>16}", .{uid.value()});
    var uid_buffer: [20]u8 = undefined;
    const uid_text = try std.fmt.bufPrint(&uid_buffer, "uid={x:0>16}", .{uid.value()});
    var name_buffer: [37]u8 = undefined;
    const name_text = try std.fmt.bufPrint(&name_buffer, "name={s}", .{name});
    return .{
        .service = try .of(&service_labels),
        .instance = try .of(&.{ instance, service_labels[0], service_labels[1], service_labels[2] }),
        .host = try .of(&.{ host, "local" }),
        .txt = try .of(&.{ uid_text, "kind=desktop", name_text }),
        .address = address,
        .port = port,
    };
}

pub fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > 32 or !std.unicode.utf8ValidateSlice(name)) return false;
    for (name) |c| if (c < 0x20 or c == 0x7f) return false;
    return true;
}

pub fn packet(self: *const Advertisement, out: []u8, goodbye: bool) ![]const u8 {
    var w: mdns.Writer(16) = try .init(out, 0, mdns.response_flags);
    try w.record(&.{ .name = self.service, .type = .ptr, .ttl = if (goodbye) 0 else service_ttl, .data = .{ .ptr = self.instance } });
    try w.record(&.{ .name = self.instance, .type = .srv, .flush = true, .ttl = if (goodbye) 0 else host_ttl, .data = .{ .srv = .{ .port = self.port, .target = self.host } } });
    try w.record(&.{ .name = self.instance, .type = .txt, .flush = true, .ttl = if (goodbye) 0 else service_ttl, .data = .{ .txt = self.txt } });
    try w.record(&.{ .name = self.host, .type = .a, .flush = true, .ttl = if (goodbye) 0 else host_ttl, .data = .{ .a = self.address } });
    return w.finish();
}

pub fn asked(self: *const Advertisement, m: *Query, bytes: []const u8) bool {
    m.decodeInto(bytes) catch return false;
    if (m.isResponse()) return false;
    for (m.questionSlice()) |q| {
        if (!q.isInternet()) continue;
        if ((q.name.eql(&self.service) and (q.type == .ptr or q.type == .any)) or
            (q.name.eql(&self.instance) and (q.type == .srv or q.type == .txt or q.type == .any)) or
            (q.name.eql(&self.host) and (q.type == .a or q.type == .any))) return true;
    }
    return false;
}

pub fn send(self: *const Advertisement, io: Io, socket: Io.net.Socket, goodbye: bool) !void {
    var bytes: [512]u8 = undefined;
    try socket.send(io, &group, try self.packet(&bytes, goodbye));
}

test "desktop advertisement includes a matching PTR, SRV, TXT and A; goodbye expires all four" {
    const t = std.testing;
    const a = try init(.from(0x42), 5640, .{ 192, 0, 2, 20 }, "Studio");
    var bytes: [512]u8 = undefined;
    const m = try mdns.Message(.{ .questions = 1, .records = 4 }).decode(try a.packet(&bytes, false));
    const records = m.recordSlice();
    try t.expectEqual(@as(usize, 4), records.len);
    try t.expect(records[0].data.ptr.eql(&records[1].name));
    try t.expect(records[1].data.srv.target.eql(&records[3].name));
    try t.expectEqual(@as(u16, 5640), records[1].data.srv.port);
    try t.expectEqualStrings("0000000000000042", records[2].data.txt.get("uid").?);
    try t.expectEqualStrings("desktop", records[2].data.txt.get("kind").?);
    try t.expectEqualStrings("Studio", records[2].data.txt.get("name").?);
    try t.expectEqual([4]u8{ 192, 0, 2, 20 }, records[3].data.a);
    const bye = try mdns.Message(.{ .questions = 1, .records = 4 }).decode(try a.packet(&bytes, true));
    for (bye.recordSlice()) |r| try t.expectEqual(@as(u32, 0), r.ttl);
}

test "discovery answers its PTR query and ignores unrelated and malformed packets" {
    const t = std.testing;
    const a = try init(.from(0x42), 5640, .{ 192, 0, 2, 20 }, "Studio");
    var bytes: [512]u8 = undefined;
    var query: Query = undefined;
    var w: mdns.Writer(8) = try .init(&bytes, 0, 0);
    try w.question(.{ .name = a.service, .type = .ptr });
    try t.expect(a.asked(&query, w.finish()));
    w = try .init(&bytes, 0, 0);
    try w.question(.{ .name = a.service, .type = .ptr, .class = mdns.class_any });
    try t.expect(a.asked(&query, w.finish()));
    w = try .init(&bytes, 0, 0);
    try w.question(.{ .name = a.service, .type = .ptr, .class = 3 });
    try t.expect(!a.asked(&query, w.finish()));
    w = try .init(&bytes, 0, 0);
    try w.question(.{ .name = try .of(&.{ "_other", "_tcp", "local" }), .type = .ptr });
    try t.expect(!a.asked(&query, w.finish()));
    try t.expect(!a.asked(&query, "broken"));
    try t.expect(!a.asked(&query, try a.packet(&bytes, false)));
    // Unsupported opcodes and response codes must not trigger a reply.
    w = try .init(&bytes, 0, 0);
    try w.question(.{ .name = a.service, .type = .ptr });
    const packet_bytes = w.finish();
    bytes[2] = 0x08;
    try t.expect(!a.asked(&query, packet_bytes));
    bytes[2] = 0;
    bytes[3] = 1;
    try t.expect(!a.asked(&query, packet_bytes));
    try t.expectError(error.BadAdvertisement, init(.from(1), 5640, .{ 192, 0, 2, 1 }, "bad\nname"));
}
