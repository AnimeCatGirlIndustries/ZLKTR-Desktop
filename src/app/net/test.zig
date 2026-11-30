//! The network path end to end, over loopback: a client link and a server link, each
//! driven as the program drives it. Every server takes any free port.
const std = @import("std");
const core = @import("zlktr_core");
const Wire = @import("Wire.zig");
const Remote = @import("Remote.zig");
const FakeDeck = @import("FakeDeck.zig");
const Serve = @import("Serve.zig");
const Discovery = @import("Discovery.zig");

const testing = std.testing;
const Io = std.Io;
const ninep = core.ninep;

const code_random: u64 = 0x0123_4567_89AB_CDEF;
const deck_msize = 64 * 1024;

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

fn serveFake(io: Io, ready: *FakeDeck.Ready, connections: u32) void {
    var buffer: [4096]u8 = undefined;
    var w: Io.Writer = .fixed(&buffer);
    FakeDeck.serve(io, testing.allocator, .{ .port = 0, .connections = connections, .code_random = code_random, .ready = ready }, &w) catch {};
}

test "pair with the fake deck, attach, list the root and read device" {
    const io = testing.io;
    var ready: FakeDeck.Ready = .{};
    var server = try io.concurrent(serveFake, .{ io, &ready, 1 });
    defer server.cancel(io);
    try ready.event.wait(io);

    var remote = try paired(io, ready.port, .from(0x0102_0304_0506_0708));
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
    try testing.expectEqualStrings("fake-deck", said.name);

    // a name the tree does not hold, and a write, are refused and the session goes on
    try testing.expectError(error.Refused, remote.openPath("nope"));
    try testing.expectEqual(@as(?core.Refusal, .no_such_file), remote.refused);
    try testing.expectError(error.Refused, remote.request(.{ .open = .{ .path = "device", .access = .write } }));
    try testing.expectEqual(@as(?core.Refusal, .read_only), remote.refused);
    const again = try remote.readPath("device", testing.allocator);
    defer testing.allocator.free(again);
    try testing.expectEqualSlices(u8, device, again);

    remote.deinit();
    server.await(io);
}

/// A folder served, and what its server wrote.
const Folder = struct {
    tmp: std.testing.TmpDir,
    root_buffer: [128]u8 = undefined,
    root: []const u8 = "",
    ready: Serve.Ready = .{},
    out_buffer: [2048]u8 = undefined,
    log_buffer: [4096]u8 = undefined,
    out: Io.Writer = undefined,
    log: Io.Writer = undefined,

    fn make(self: *Folder) !void {
        self.* = .{ .tmp = testing.tmpDir(.{}) };
        self.root = try std.fmt.bufPrint(&self.root_buffer, ".zig-cache/tmp/{s}", .{&self.tmp.sub_path});
        self.out = .fixed(&self.out_buffer);
        self.log = .fixed(&self.log_buffer);
    }

    fn serve(self: *Folder, io: Io, connections: u32) anyerror!void {
        return Serve.serve(io, testing.allocator, .{ .root = self.root, .port = 0, .connections = connections, .code_random = code_random, .ready = &self.ready }, &self.out, &self.log);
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

test "zlktr serve: a deck-sized client pairs, finds the library, lists audio and reads a track whole" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make();
    defer folder.tmp.cleanup();
    // 300,000 bytes: several reads at a deck's 64 KiB
    const track = try testing.allocator.alloc(u8, 300_000);
    defer testing.allocator.free(track);
    for (track, 0..) |*b, i| b.* = pattern(i);
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "track.wav", .data = track });
    try folder.tmp.dir.writeFile(io, .{ .sub_path = ".hidden", .data = "no" });
    try folder.tmp.dir.createDirPath(io, "crate");
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "crate/b.wav", .data = "bb" });

    var server = try io.concurrent(Folder.serve, .{ &folder, io, 1 });
    defer _ = server.cancel(io) catch {};
    try folder.ready.event.wait(io);
    var remote = try paired(io, folder.ready.port, .from(0x1213_1415_1617_1819));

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
    try server.await(io);
}

test "zlktr serve: a second connection is served while the first is open and idle; requests outstanding together are each answered; no node is lost to opens refused" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make();
    defer folder.tmp.cleanup();
    const track = try testing.allocator.alloc(u8, 400_000);
    defer testing.allocator.free(track);
    for (track, 0..) |*b, i| b.* = pattern(i);
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "track.wav", .data = track });

    var server = try io.concurrent(Folder.serve, .{ &folder, io, 2 });
    defer _ = server.cancel(io) catch {};
    try folder.ready.event.wait(io);

    // the first connection is opened and left with nothing asked
    var idle = try paired(io, folder.ready.port, .from(0x1111));
    // the second pairs and reads while the first is still there
    var busy = try paired(io, folder.ready.port, .from(0x2222));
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
    try testing.expectEqualStrings("zlktr serve", said.program);
    // this connection is one of the eight: the record says what is left now
    try testing.expect(said.connections_free < Serve.connections_most);

    busy.deinit();
    idle.deinit();
    try server.await(io);
}

const controller_uid: core.ids.Uid = .from(0x1234);
var discovery_opens: std.atomic.Value(u32) = .init(0);

fn currentTestInterface(_: Io, name: Io.net.Interface.Name, _: ?[4]u8) !?Discovery.Interface {
    // A replacement address between failed attempts must not replace the host
    // identity or the already-authenticated 9P connection.
    const suffix: u8 = 20 + @as(u8, @intCast(discovery_opens.load(.acquire) & 1));
    return .{ .name = name, .index = 7, .address = .{ 192, 0, 2, suffix } };
}

fn failingDiscovery(_: Io, _: Discovery.Interface) !Io.net.Socket {
    _ = discovery_opens.fetchAdd(1, .release);
    return error.TestDiscoveryUnavailable;
}

fn unusedReceive(_: Io, _: Io.net.Socket, _: []u8, _: Io.Timeout) !Discovery.Datagram {
    return error.UnexpectedReceive;
}

/// A resume makes a fresh exchange (core O42, H1), so its random bytes are a scalar:
/// all zeros mask to zero and the opening fails `bad_random`, as only a failed source would.
fn freshRandom(io: Io) ninep.pairing.Random {
    var random: ninep.pairing.Random = undefined;
    io.random(&random);
    return random;
}

fn waitForDiscoveryRetries(io: Io, target: u32) !void {
    for (0..500) |_| {
        if (discovery_opens.load(.acquire) >= target) return;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    return error.DiscoveryDidNotRetry;
}

/// A controller receives the desktop's code pairing, then uses the resulting
/// identity and key to connect back twice. No second code is available.
fn reciprocalController(io: Io, listener: *Io.net.Server, ready: *Serve.Ready, want: []const u8) !void {
    const now = Io.Clock.awake.now(io).nanoseconds;
    var host: FakeDeck.Host = .{
        .io = io,
        .uid = controller_uid,
        .device_record = "synthetic controller",
    };
    host.pairs.pair(code_random, .from(@intCast(@max(now, 0))));
    {
        const conn = try testing.allocator.create(FakeDeck.Conn);
        defer testing.allocator.destroy(conn);
        const stream = try listener.accept(io);
        defer stream.close(io);
        conn.init(io, stream, &host, null);
        conn.run();
    }
    const session = host.pairs.kept[0] orelse return error.NoRetainedSession;
    try ready.event.wait(io);
    for (0..2) |round| {
        if (round == 0) {
            // a key the desktop does not hold for this controller is refused
            var wrong = session.key;
            wrong[0] ^= 1;
            var stranger = try Remote.init(io, testing.allocator, try connect(io, ready.port));
            defer stranger.deinit();
            try testing.expectError(error.Ended, stranger.open(controller_uid, "", .{ .session = &wrong }, freshRandom(io), deck_msize, null));
            try testing.expectEqual(ninep.link.Ended{ .opening = .{ .refused = .not_paired } }, stranger.ended.?);
        }
        var remote = try Remote.init(io, testing.allocator, try connect(io, ready.port));
        defer remote.deinit();
        const resumed = try remote.open(controller_uid, "", .{ .session = &session.key }, freshRandom(io), deck_msize, null);
        // the server that answered is the one the key was made with
        try testing.expectEqual(session.client, resumed.server);
        // Keep the authenticated connection open across discovery retries, then
        // read through it and resume again on the next connection.
        if (round == 0) try waitForDiscoveryRetries(io, @max(2, discovery_opens.load(.acquire) + 1));
        var audio_buffer: [64]u8 = undefined;
        const audio = try Folder.audio(&remote, &audio_buffer);
        var path_buffer: [128]u8 = undefined;
        const actual = try remote.readPath(try std.fmt.bufPrint(&path_buffer, "{s}/selected.wav", .{audio}), testing.allocator);
        defer testing.allocator.free(actual);
        try testing.expectEqualSlices(u8, want, actual);
    }
}

test "discovery failures preserve active file access and retained reciprocal pairing across reconnects" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const track = try testing.allocator.alloc(u8, 150_000);
    defer testing.allocator.free(track);
    for (track, 0..) |*b, i| b.* = @truncate(i *% 131);
    try tmp.dir.writeFile(io, .{ .sub_path = "selected.wav", .data = track });
    try tmp.dir.writeFile(io, .{ .sub_path = "other.wav", .data = "not the selected track" });
    var path_buffer: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, ".zig-cache/tmp/{s}", .{&tmp.sub_path});
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var controller = try address.listen(io, .{});
    defer controller.deinit(io);
    var ready: Serve.Ready = .{};
    var peer = try io.concurrent(reciprocalController, .{ io, &controller, &ready, track });
    defer peer.cancel(io) catch {};
    var out_buffer: [2048]u8 = undefined;
    var log_buffer: [4096]u8 = undefined;
    var out: Io.Writer = .fixed(&out_buffer);
    var log: Io.Writer = .fixed(&log_buffer);
    const code = ninep.pairing.codeFrom(code_random);
    discovery_opens.store(0, .release);
    // the stranger's connection, and the controller's two
    var server = try io.concurrent(Serve.serve, .{ io, testing.allocator, Serve.Options{
        .root = path,
        .port = 0,
        .connections = 3,
        .listen_any = true,
        .advertise = .{ .interface = .fromSliceUnchecked("test0"), .current = currentTestInterface, .open = failingDiscovery, .receive = unusedReceive },
        .pair = .{ .address = controller.socket.address, .code = &code },
        .ready = &ready,
    }, &out, &log });
    defer server.cancel(io) catch {};
    try peer.await(io);
    try server.await(io);
    try testing.expect(std.mem.indexOf(u8, out.buffered(), "pairing code") == null);
    try testing.expect(discovery_opens.load(.acquire) >= 2);
    try testing.expect(std.mem.indexOf(u8, log.buffered(), "opening: TestDiscoveryUnavailable") != null);
    try testing.expect(std.mem.indexOf(u8, log.buffered(), "retry in 2s") != null);
    try testing.expect(std.mem.indexOf(u8, log.buffered(), "discovery announced") == null);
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
