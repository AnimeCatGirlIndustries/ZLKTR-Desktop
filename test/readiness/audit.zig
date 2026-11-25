//! Characterization probes for the 2026-11-25 readiness audit. A pass here confirms
//! the observed defect, not a production readiness assertion. Synthetic files only.
const std = @import("std");
const core = @import("zlktr_core");
const Serve = @import("app").net.Serve;
const p = core.ninep.protocol;
const cp = core.ninep.pairing;
const Io = std.Io;
const t = std.testing;
const Machine = core.ninep.server.Server(Serve.Host, .{ .fids = 32, .pending = 3 });
const library = "0123456789abcdef";
const name = "0000000000000042";

const Rig = struct {
    host: Serve.Host,
    machine: Machine = .init(65536),
    input: [65536]u8 = undefined,
    output: [65536]u8 = undefined,
    tag: u16 = 0,

    fn init(root: Io.Dir, log: *Io.Writer) Rig {
        return .{ .host = .{
            .io = t.io, .gpa = t.allocator, .root = root,
            .uid = .from(0x123), .library = .from(0x0123456789abcdef),
            .library_text = library.*, .device_text = "name synthetic-audit\n",
            .out = log, .code_random = 123456,
        } };
    }

    fn deinit(self: *Rig) void {
        self.machine.reset(&self.host);
        // Reclaim slots the current machine leaked, to keep the probe itself clean.
        for (self.host.table, 0..) |s, i| if (s.used) self.host.clunk(@intCast(i));
    }

    fn ask(self: *Rig, message: p.Message) !p.Message {
        const tag = if (message == .tversion) p.no_tag else self.tag;
        self.tag +%= 1;
        const bytes = try core.ninep.encode(&self.input, 65536, tag, message);
        const reply = switch (self.machine.answer(&self.host, bytes, &self.output)) {
            .reply => |r| r,
            else => return error.NoReply,
        };
        const decoded = try core.ninep.decode(reply, 65536);
        try t.expectEqual(tag, decoded.tag);
        return decoded.message;
    }

    fn pair(self: *Rig) !void {
        _ = (try self.ask(.{ .tversion = .{ .msize = 65536, .version = "9P2000" } })).rversion;
        _ = (try self.ask(.{ .tauth = .{ .afid = 1, .uname = name, .aname = "" } })).rauth;
        const bytes = (try self.ask(.{ .tread = .{ .fid = 1, .offset = 0, .count = cp.challenge_bytes } })).rread.data;
        const challenge = try cp.Challenge.decode(bytes[0..cp.challenge_bytes]);
        const code = cp.codeFrom(123456);
        const paired = try cp.pair(&code, challenge, .from(0x42), @splat(0x55));
        var response: [cp.response_bytes]u8 = undefined;
        paired.response.encode(&response);
        _ = (try self.ask(.{ .twrite = .{ .fid = 1, .offset = 0, .data = &response } })).rwrite;
        const confirmation_bytes = (try self.ask(.{ .tread = .{ .fid = 1, .offset = 0, .count = cp.confirmation_bytes } })).rread.data;
        const confirmation = try cp.Confirmation.decode(confirmation_bytes[0..cp.confirmation_bytes]);
        try t.expect(paired.pending.confirm(confirmation) != null);
    }

    fn attach(self: *Rig, fid: u32, aname: []const u8) !p.Message {
        return self.ask(.{ .tattach = .{ .fid = fid, .afid = 1, .uname = name, .aname = aname } });
    }

    fn walk(self: *Rig, from: u32, to: u32, names: []const []const u8) !p.Message {
        return self.ask(.{ .twalk = try p.Twalk.init(from, to, names) });
    }

    fn opened(self: *Rig, fid: u32) !void {
        _ = (try self.ask(.{ .topen = .{ .fid = fid, .mode = p.open_mode.read } })).ropen;
    }

    fn used(self: *Rig) usize {
        var n: usize = 0;
        for (self.host.table) |s| n += @intFromBool(s.used);
        return n;
    }
};

test "reproduce: in-place walks exhaust host slots and reset does not recover them" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var log_buffer: [4096]u8 = undefined;
    var log: Io.Writer = .fixed(&log_buffer);
    var r = Rig.init(tmp.dir, &log);
    defer r.deinit();
    try r.pair();
    _ = (try r.attach(10, "")).rattach;
    var succeeded: usize = 0;
    while (succeeded < 128) : (succeeded += 1) {
        const reply = try r.walk(10, 10, &.{});
        if (reply == .rerror) {
            try t.expectEqualStrings("out_of_memory", reply.rerror.ename);
            break;
        }
        try t.expectEqual(@as(u8, 0), reply.rwalk.count);
    }
    try t.expectEqual(@as(usize, 63), succeeded);
    r.machine.reset(&r.host);
    try t.expectEqual(@as(usize, 63), r.used());
    try r.pair();
    _ = (try r.attach(10, "")).rattach;
    const next = try r.walk(10, 11, &.{"lib"});
    try t.expectEqualStrings("out_of_memory", next.rerror.ename);
    std.debug.print("OBSERVED: 63 legal same-fid walks succeeded; the 64th refused; 63 slots survived reset and a fresh session cannot walk lib.\n", .{});
}

test "reproduce: clunking an attached library root lets a surviving fid escape its tree" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var log_buffer: [4096]u8 = undefined;
    var log: Io.Writer = .fixed(&log_buffer);
    var r = Rig.init(tmp.dir, &log);
    defer r.deinit();
    try r.pair();
    _ = (try r.attach(10, library)).rattach;
    _ = (try r.walk(10, 11, &.{"audio"})).rwalk;
    const names: []const []const u8 = &.{ "..", "..", "..", "device" };
    try t.expectEqual(@as(u8, 3), (try r.walk(11, 12, names)).rwalk.count);
    _ = (try r.ask(.{ .tclunk = .{ .fid = 10 } })).rclunk;
    try t.expectEqual(@as(u8, 4), (try r.walk(11, 12, names)).rwalk.count);
    try r.opened(12);
    const text = (try r.ask(.{ .tread = .{ .fid = 12, .offset = 0, .count = 100 } })).rread.data;
    try t.expectEqualStrings("name synthetic-audit\n", text);
    std.debug.print("OBSERVED: library-confined fid can reach /device after its original attach fid is clunked.\n", .{});
}

test "reproduce: a file swapped for a symlink after walk serves bytes outside the root" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDir(t.io, "export", .default_dir);
    try tmp.dir.writeFile(t.io, .{ .sub_path = "export/track.wav", .data = "inside" });
    try tmp.dir.writeFile(t.io, .{ .sub_path = "outside.wav", .data = "SYNTHETIC OUTSIDE ROOT" });
    var root = try tmp.dir.openDir(t.io, "export", .{ .iterate = true });
    defer root.close(t.io);
    var log_buffer: [4096]u8 = undefined;
    var log: Io.Writer = .fixed(&log_buffer);
    var r = Rig.init(root, &log);
    defer r.deinit();
    try r.pair();
    _ = (try r.attach(10, library)).rattach;
    _ = (try r.walk(10, 11, &.{ "audio", "track.wav" })).rwalk;
    try root.deleteFile(t.io, "track.wav");
    try root.symLink(t.io, "../outside.wav", "track.wav", .{});
    try r.opened(11);
    const bytes = (try r.ask(.{ .tread = .{ .fid = 11, .offset = 0, .count = 100 } })).rread.data;
    try t.expectEqualStrings("SYNTHETIC OUTSIDE ROOT", bytes);
    std.debug.print("OBSERVED: leaf symlink replacement between Twalk and Topen exposes an outside file.\n", .{});
}

test "reproduce: a directory swapped for a symlink is followed during the next walk" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(t.io, "export/crate");
    try tmp.dir.createDirPath(t.io, "outside");
    try tmp.dir.writeFile(t.io, .{ .sub_path = "outside/leak.wav", .data = "SYNTHETIC OUTSIDE DIRECTORY" });
    var root = try tmp.dir.openDir(t.io, "export", .{ .iterate = true });
    defer root.close(t.io);
    var log_buffer: [4096]u8 = undefined;
    var log: Io.Writer = .fixed(&log_buffer);
    var r = Rig.init(root, &log);
    defer r.deinit();
    try r.pair();
    _ = (try r.attach(10, library)).rattach;
    _ = (try r.walk(10, 11, &.{ "audio", "crate" })).rwalk;
    try root.rename("crate", root, "crate-old", t.io);
    try root.symLink(t.io, "../outside", "crate", .{ .is_directory = true });
    try t.expectEqual(@as(u8, 1), (try r.walk(11, 12, &.{"leak.wav"})).rwalk.count);
    try r.opened(12);
    const bytes = (try r.ask(.{ .tread = .{ .fid = 12, .offset = 0, .count = 100 } })).rread.data;
    try t.expectEqualStrings("SYNTHETIC OUTSIDE DIRECTORY", bytes);
    std.debug.print("OBSERVED: an intermediate directory symlink is followed by Twalk and Topen.\n", .{});
}

test "reproduce: an opened file reports new metadata while reading its old snapshot" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "track.wav", .data = "old" });
    var log_buffer: [4096]u8 = undefined;
    var log: Io.Writer = .fixed(&log_buffer);
    var r = Rig.init(tmp.dir, &log);
    defer r.deinit();
    try r.pair();
    _ = (try r.attach(10, library)).rattach;
    _ = (try r.walk(10, 11, &.{ "audio", "track.wav" })).rwalk;
    try r.opened(11);
    try tmp.dir.writeFile(t.io, .{ .sub_path = "track.wav", .data = "replacement-longer" });
    const stat = (try r.ask(.{ .tstat = .{ .fid = 11 } })).rstat.stat;
    try t.expectEqual(@as(u64, 18), stat.length);
    const bytes = (try r.ask(.{ .tread = .{ .fid = 11, .offset = 0, .count = 100 } })).rread.data;
    try t.expectEqualStrings("old", bytes);
    std.debug.print("OBSERVED: Tstat reports 18 bytes but Tread returns the old 3-byte snapshot.\n", .{});
}

test "reproduce: read-only host accepts truncate and remove-on-close open flags" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(t.io, .{ .sub_path = "track.wav", .data = "inside" });
    var log_buffer: [4096]u8 = undefined;
    var log: Io.Writer = .fixed(&log_buffer);
    var r = Rig.init(tmp.dir, &log);
    defer r.deinit();
    try r.pair();
    _ = (try r.attach(10, library)).rattach;
    _ = (try r.walk(10, 11, &.{ "audio", "track.wav" })).rwalk;
    _ = (try r.ask(.{ .topen = .{ .fid = 11, .mode = 0x10 | 0x40 } })).ropen;
    const bytes = (try r.ask(.{ .tread = .{ .fid = 11, .offset = 0, .count = 100 } })).rread.data;
    try t.expectEqualStrings("inside", bytes);
    std.debug.print("OBSERVED: OTRUNC|ORCLOSE succeeds on a read-only tree, with flags ignored.\n", .{});
}

test "reproduce: opening the same file twice retains two independent full copies" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const data = try t.allocator.alloc(u8, 1024 * 1024);
    defer t.allocator.free(data);
    @memset(data, 0x5a);
    try tmp.dir.writeFile(t.io, .{ .sub_path = "track.wav", .data = data });
    var log_buffer: [4096]u8 = undefined;
    var log: Io.Writer = .fixed(&log_buffer);
    var r = Rig.init(tmp.dir, &log);
    defer r.deinit();
    try r.pair();
    _ = (try r.attach(10, library)).rattach;
    _ = (try r.walk(10, 11, &.{ "audio", "track.wav" })).rwalk;
    _ = (try r.walk(10, 12, &.{ "audio", "track.wav" })).rwalk;
    try r.opened(11);
    try r.opened(12);
    var held: usize = 0;
    var copies: usize = 0;
    for (r.host.table) |s| if (s.data) |bytes| { held += bytes.len; copies += 1; };
    try t.expectEqual(@as(usize, 2 * 1024 * 1024), held);
    try t.expectEqual(@as(usize, 2), copies);
    std.debug.print("OBSERVED: two opens of a 1 MiB file retain 2 MiB; no shared cache or aggregate cap.\n", .{});
}
