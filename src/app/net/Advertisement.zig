//! Desktop DNS-SD records. All four records travel together for the XZ's bounded
//! discovery decoder. The host supplies an IPv4 multicast socket and interface.
const std = @import("std");
const core = @import("zlktr_core");
const mdns = @import("mdns.zig");
const Io = std.Io;
const Advertisement = @This();

pub const Options = struct {
    socket: Io.net.Socket,
    address: [4]u8,
};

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

pub fn asked(self: *const Advertisement, bytes: []const u8) bool {
    const m = mdns.Message(.{ .questions = 16, .records = 32 }).decode(bytes) catch return false;
    if (m.isResponse()) return false;
    for (m.questionSlice()) |q| {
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

/// Send two startup announcements a second apart, then answer queries to refresh
/// caches (RFC 6762 sections 8, 10).
/// Cancellation sends a best-effort TTL-zero goodbye before the socket closes.
pub fn run(self: *const Advertisement, io: Io, socket: Io.net.Socket) !void {
    try self.send(io, socket, false);
    defer self.send(io, socket, true) catch {};
    try io.sleep(.fromSeconds(1), .awake);
    try self.send(io, socket, false);
    var next_reply = Io.Clock.awake.now(io).nanoseconds + std.time.ns_per_s;
    var bytes: [mdns.datagram_most]u8 = undefined;
    while (true) {
        const message = try socket.receive(io, &bytes);
        if (!self.asked(message.data)) continue;
        // Never repeat these multicast records more than once per second.
        const delay = @max(50 * std.time.ns_per_ms, next_reply - Io.Clock.awake.now(io).nanoseconds);
        try io.sleep(.fromNanoseconds(delay), .awake);
        try self.send(io, socket, false);
        next_reply = Io.Clock.awake.now(io).nanoseconds + std.time.ns_per_s;
    }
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
    var w: mdns.Writer(8) = try .init(&bytes, 0, 0);
    try w.question(.{ .name = a.service, .type = .ptr });
    try t.expect(a.asked(w.finish()));
    w = try .init(&bytes, 0, 0);
    try w.question(.{ .name = try .of(&.{ "_other", "_tcp", "local" }), .type = .ptr });
    try t.expect(!a.asked(w.finish()));
    try t.expect(!a.asked("broken"));
    try t.expect(!a.asked(try a.packet(&bytes, false)));
    try t.expectError(error.BadAdvertisement, init(.from(1), 5640, .{ 192, 0, 2, 1 }, "bad\nname"));
}
