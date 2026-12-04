//! The network path end to end, over loopback: a client link and a server link, each
//! driven as the program drives it. Every server takes any free port.
const std = @import("std");
const core = @import("zlktr_core");
const Wire = @import("Wire.zig");
const Remote = @import("Remote.zig");
const Serve = @import("Serve.zig");
const T = @import("testing.zig");

const testing = std.testing;
const Io = std.Io;
const ninep = core.ninep;

const code_random: u64 = 0x0123_4567_89AB_CDEF;
const deck_msize = T.controller_msize;

fn connect(io: Io, port: u16) !Io.net.Stream {
    return Io.net.IpAddress.connect(&.{ .ip4 = .loopback(port) }, io, .{ .mode = .stream });
}

/// A client paired by the code every test server shows, attached to the device's tree.
fn paired(io: Io, port: u16, me: core.ids.Uid) !Remote {
    var remote = try Remote.init(io, testing.allocator, try connect(io, port));
    errdefer remote.deinit();
    const code = ninep.pairing.codeFrom(code_random);
    const session = try remote.open(me, "", .{ .code = &code }, @splat(0x55), deck_msize, null);
    try testing.expectEqual(@as(u32, deck_msize), session.msize);
    return remote;
}

fn names(bytes: []const u8, into: [][]const u8) !usize {
    var at: usize = 0;
    var count: usize = 0;
    while (try core.listing.next(bytes, &at)) |e| : (count += 1) into[count] = e.name;
    std.mem.sort([]const u8, into[0..count], {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
    return count;
}

fn now(io: Io) core.units.MonoNs {
    return .from(@intCast(@max(Io.Clock.awake.now(io).nanoseconds, 0)));
}

test "a client pairs with a controller, attaches, lists the root and reads device" {
    const io = testing.io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    var record_buffer: [128]u8 = undefined;
    var host: T.Host = .{ .io = io, .uid = .from(0xC0), .device_record = try T.device(.from(0xC0)).encode(&record_buffer) };
    host.pairs.pair(code_random, now(io));
    var server = try io.concurrent(T.serveOne, .{ io, &listener, &host });
    defer _ = server.cancel(io) catch {};

    var remote = try paired(io, listener.socket.address.getPort(), .from(0x0102_0304_0506_0708));
    const listing = try remote.readPath("", testing.allocator);
    defer testing.allocator.free(listing);
    var found: [4][]const u8 = undefined;
    try testing.expectEqual(@as(usize, 2), try names(listing, &found));
    try testing.expectEqualStrings("device", found[0]);
    try testing.expectEqualStrings("lib", found[1]);

    const device = try remote.readPath("device", testing.allocator);
    defer testing.allocator.free(device);
    const said = (try core.model.device.Device.decode(device)).device;
    try testing.expectEqual(@as(?core.model.enums.DeviceKind, .xdj_xz), said.kind);
    try testing.expectEqualStrings("controller", said.name);

    // a name the tree does not hold, and a write, are refused and the session goes on
    try testing.expectError(error.Refused, remote.openPath("nope"));
    try testing.expectEqual(@as(?core.Refusal, .no_such_file), remote.refused);
    try testing.expectError(error.Refused, remote.request(.{ .open = .{ .path = "device", .access = .write } }));
    try testing.expectEqual(@as(?core.Refusal, .read_only), remote.refused);
    const again = try remote.readPath("device", testing.allocator);
    defer testing.allocator.free(again);
    try testing.expectEqualSlices(u8, device, again);

    remote.deinit();
    try server.await(io);
}

/// A folder served, and what its server reported.
const Folder = struct {
    tmp: std.testing.TmpDir,
    said: T.Recorder = .{},
    shared: Serve.Shared = undefined,
    listener: Io.net.Server = undefined,

    /// In place: the server's sink points here.
    fn make(self: *Folder, io: Io) !void {
        self.* = .{ .tmp = testing.tmpDir(.{}) };
        const root = try self.tmp.dir.openDir(io, ".", .{ .iterate = true });
        var real: [1024]u8 = undefined;
        const real_len = try root.realPath(io, &real);
        self.shared = .{ .io = io, .gpa = testing.allocator, .uid = .from(0xD0), .sink = self.said.sink() };
        self.shared.setName("zlktr desktop");
        self.shared.share(root, real[0..real_len]);
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        self.listener = try address.listen(io, .{});
    }

    fn close(self: *Folder, io: Io) void {
        self.listener.deinit(io);
        self.shared.root.?.close(io);
        self.tmp.cleanup();
    }

    fn port(self: *const Folder) u16 {
        return self.listener.socket.address.getPort();
    }

    /// A client paired by a code a person asked for: a code is spent by each pairing.
    fn client(self: *Folder, io: Io, me: core.ids.Uid) !Remote {
        self.shared.showCode(code_random);
        return paired(io, self.port(), me);
    }

    /// The library's directory under the tree's root: `lib/<uid>/audio`.
    fn audio(remote: *Remote, buffer: []u8) ![]const u8 {
        const libs = try remote.readPath("lib", testing.allocator);
        defer testing.allocator.free(libs);
        var at: usize = 0;
        const lib = (try core.listing.next(libs, &at)).?;
        try testing.expect(lib.directory and lib.name.len == 16);
        return std.fmt.bufPrint(buffer, "lib/{s}/audio", .{lib.name});
    }
};

fn pattern(i: usize) u8 {
    return @truncate(i *% 2654435761 >> 7);
}

test "a deck-sized client pairs, finds the library, lists audio and reads a track whole; with no code shown it is refused" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    // 300,000 bytes: several reads at a deck's 64 KiB
    const track = try testing.allocator.alloc(u8, 300_000);
    defer testing.allocator.free(track);
    for (track, 0..) |*b, i| b.* = pattern(i);
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "track.wav", .data = track });
    try folder.tmp.dir.writeFile(io, .{ .sub_path = ".hidden", .data = "no" });
    try folder.tmp.dir.createDirPath(io, "crate");
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "crate/b.wav", .data = "bb" });

    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};

    // no code is shown until a person asks: a Tauth does not make one
    {
        var stranger = try Remote.init(io, testing.allocator, try connect(io, folder.port()));
        defer stranger.deinit();
        const code = ninep.pairing.codeFrom(code_random);
        try testing.expectError(error.Ended, stranger.open(.from(0x99), "", .{ .code = &code }, @splat(0x55), deck_msize, null));
        try testing.expectEqual(ninep.link.Ended{ .opening = .no_code_shown }, stranger.ended.?);
    }
    var remote = try folder.client(io, .from(0x1213_1415_1617_1819));

    var audio_buffer: [64]u8 = undefined;
    const audio = try Folder.audio(&remote, &audio_buffer);
    const listing = try remote.readPath(audio, testing.allocator);
    defer testing.allocator.free(listing);
    var found: [4][]const u8 = undefined;
    try testing.expectEqual(@as(usize, 2), try names(listing, &found)); // .hidden is not served
    try testing.expectEqualStrings("crate", found[0]);
    try testing.expectEqualStrings("track.wav", found[1]);

    var path_buffer: [128]u8 = undefined;
    const track_path = try std.fmt.bufPrint(&path_buffer, "{s}/track.wav", .{audio});
    const opened = try remote.openPath(track_path);
    try testing.expectEqual(@as(u64, track.len), opened.bytes);
    try testing.expect(!opened.directory);
    const got = try remote.readAll(opened.file, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, track, got);
    // a read at an offset is the file's bytes there, not a copy's
    var middle: [1000]u8 = undefined;
    try testing.expectEqual(@as(u32, 1000), (try remote.request(.{ .read = .{ .file = opened.file, .offset = 123_456, .into = &middle } })).read);
    try testing.expectEqualSlices(u8, track[123_456..][0..1000], &middle);
    try remote.close(opened.file);

    var nested_buffer: [128]u8 = undefined;
    const got_b = try remote.readPath(try std.fmt.bufPrint(&nested_buffer, "{s}/crate/b.wav", .{audio}), testing.allocator);
    defer testing.allocator.free(got_b);
    try testing.expectEqualStrings("bb", got_b);

    // a dot name is not served, a file is no directory to walk through, and nothing is written
    var refused_buffer: [128]u8 = undefined;
    try testing.expectError(error.Refused, remote.openPath(try std.fmt.bufPrint(&refused_buffer, "{s}/.hidden", .{audio})));
    try testing.expectEqual(@as(?core.Refusal, .no_such_file), remote.refused);
    try testing.expectError(error.Refused, remote.openPath(try std.fmt.bufPrint(&refused_buffer, "{s}/track.wav/x", .{audio})));
    try testing.expectError(error.Refused, remote.openPath(try std.fmt.bufPrint(&refused_buffer, "{s}/gone.wav", .{audio})));
    try testing.expectError(error.Refused, remote.request(.{ .open = .{ .path = track_path, .access = .write } }));
    try testing.expectEqual(@as(?core.Refusal, .read_only), remote.refused);

    remote.deinit();
    try testing.expectError(error.Canceled, server.cancel(io));
    // what happened was reported: both connections, and the one that attached, by the code
    var attached: usize = 0;
    for (folder.said.reports[0..folder.said.count]) |r| switch (r) {
        .attached => |a| {
            try testing.expectEqual(core.ids.Uid.from(0x1213_1415_1617_1819), a.client);
            try testing.expect(a.proved == .code);
            attached += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), attached);
}

test "a second connection is served while the first is open and idle; requests outstanding together are each answered; no node is lost to opens refused" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    const track = try testing.allocator.alloc(u8, 400_000);
    defer testing.allocator.free(track);
    for (track, 0..) |*b, i| b.* = pattern(i);
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "track.wav", .data = track });

    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};

    // the first connection is opened and left with nothing asked
    var idle = try folder.client(io, .from(0x1111));
    // the second pairs and reads while the first is still there
    var busy = try folder.client(io, .from(0x2222));
    var audio_buffer: [64]u8 = undefined;
    const audio = try Folder.audio(&busy, &audio_buffer);
    var path_buffer: [128]u8 = undefined;
    const track_path = try std.fmt.bufPrint(&path_buffer, "{s}/track.wav", .{audio});

    // more opens refused than a connection has nodes: each lets its node go
    var gone_buffer: [128]u8 = undefined;
    const gone = try std.fmt.bufPrint(&gone_buffer, "{s}/gone.wav", .{audio});
    for (0..100) |_| try testing.expectError(error.Refused, busy.openPath(gone));

    // four reads outstanding together, each of a different part of the file
    const opened = try busy.openPath(track_path);
    var parts: [4][50_000]u8 = undefined;
    var tokens: [4]ninep.client.Token = undefined;
    for (&tokens, 0..) |*t, i| t.* = busy.link.submit(.{ .read = .{ .file = opened.file, .offset = i * 100_000, .into = &parts[i] } }).token;
    var answered: [4]bool = @splat(false);
    for (0..4) |_| {
        const done = (try busy.next()).done;
        const which = for (tokens, 0..) |t, i| {
            if (t.slot == done.token.slot and t.generation == done.token.generation) break i;
        } else return error.TestUnexpectedResult;
        try testing.expectEqual(@as(u32, 50_000), done.done.read);
        answered[which] = true;
    }
    for (answered, 0..) |was, i| {
        try testing.expect(was);
        try testing.expectEqualSlices(u8, track[i * 100_000 ..][0..50_000], &parts[i]);
    }

    // and the first, idle all this time, is still served
    const device = try idle.readPath("device", testing.allocator);
    defer testing.allocator.free(device);
    const said = (try core.model.device.Device.decode(device)).device;
    try testing.expectEqual(@as(?core.model.enums.DeviceKind, .desktop), said.kind);
    try testing.expectEqualStrings("zlktr", said.program);
    // this connection is one of the eight: the record says what is left now
    try testing.expect(said.connections_free < Serve.connections_most);

    busy.deinit();
    idle.deinit();
    try testing.expectError(error.Canceled, server.cancel(io));
}

fn waitForBytes(io: Io, stream: Io.net.Stream) Wire.Error!usize {
    var bytes: [64]u8 = undefined;
    return Wire.read(io, stream, &bytes);
}

test "a receive waiting on an idle peer is canceled, and says so" {
    const io = testing.io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    const client = try connect(io, listener.socket.address.getPort());
    defer client.close(io);
    const accepted = try listener.accept(io);
    defer accepted.close(io);
    var reading = try io.concurrent(waitForBytes, .{ io, accepted });
    try testing.expectError(error.Canceled, reading.cancel(io));
}
