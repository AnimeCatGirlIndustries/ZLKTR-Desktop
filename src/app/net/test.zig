//! Rung 2 of docs/streaming/plan.md: the desktop's client against the fake deck over
//! loopback TCP: version, pairing, attach, a walk, a directory and a file read.
const std = @import("std");
const core = @import("zlktr_core");
const Transport = @import("Transport.zig");
const Client = @import("Client.zig");
const FakeDeck = @import("FakeDeck.zig");
const Serve = @import("Serve.zig");
const Discovery = @import("Discovery.zig");

const testing = std.testing;
const Io = std.Io;

const port: u16 = 56401;
const code_random: u64 = 0x0123_4567_89AB_CDEF;

fn serveOnce(io: Io) void {
    var discard: [256]u8 = undefined;
    var w: Io.Writer = .fixed(&discard);
    FakeDeck.serve(io, testing.allocator, .{ .port = port, .connections = 1, .code_random = code_random }, &w) catch {};
}

fn connect(io: Io) !Io.net.Stream {
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    var tries: u32 = 0;
    while (true) : (tries += 1) {
        return address.connect(io, .{ .mode = .stream }) catch |err| {
            if (tries == 200) return err;
            try io.sleep(.fromMilliseconds(10), .awake);
            continue;
        };
    }
}

test "pair with the fake deck, attach, list the root and read device" {
    if (!FakeDeck.available) {
        if (@import("build_options").without_server_machine) return error.SkipZigTest;
        std.debug.print(
            \\
            \\this zlktr-core has no server machine (core plan step 16, branch ninep-machine), so the
            \\loopback test cannot run. Build with -Dzlktr-core=<a checkout that has it>, or say
            \\-Dwithout-server-machine to skip it knowingly.
            \\
        , .{});
        return error.NoServerMachine;
    }
    const io = testing.io;
    const server = try std.Thread.spawn(.{}, serveOnce, .{io});
    defer server.join();

    var transport: Transport = undefined;
    transport.init(io, try connect(io));
    defer transport.close();
    const tx = try testing.allocator.alloc(u8, core.constants.ninep.msize_asked);
    defer testing.allocator.free(tx);
    const rx = try testing.allocator.alloc(u8, core.constants.ninep.msize_asked);
    defer testing.allocator.free(rx);
    var client: Client = .init(&transport, tx, rx);

    try client.version();
    try testing.expectEqual(FakeDeck.msize, client.msize);

    const me: core.ids.Uid = .from(0x0A0B_0C0D_0E0F_1011);
    // a wrong code costs a try and is refused
    try testing.expectError(error.Refused, client.pair(me, "000000", @splat(0x33)));
    try testing.expectEqualStrings("not_paired", client.refusal());

    const code = core.ninep.pairing.codeFrom(code_random);
    const paired = try client.pair(me, &code, @splat(0x44));
    const root = try client.attach(me, paired.afid, "");

    const dir = try client.walk(root, "");
    _ = try client.open(dir, core.ninep.protocol.open_mode.read);
    const listing = try client.readAll(dir, testing.allocator);
    defer testing.allocator.free(listing);
    var at: usize = 0;
    try testing.expectEqualStrings("device", (try Client.nextEntry(listing, &at)).?.name);
    try testing.expectEqualStrings("lib", (try Client.nextEntry(listing, &at)).?.name);
    try testing.expectEqual(@as(?Client.Entry, null), try Client.nextEntry(listing, &at));
    try client.clunk(dir);

    const device = try client.walk(root, "device");
    _ = try client.open(device, core.ninep.protocol.open_mode.read);
    const text = try client.readAll(device, testing.allocator);
    defer testing.allocator.free(text);
    try testing.expect(std.mem.startsWith(u8, text, "uid "));
    try testing.expect(std.mem.indexOf(u8, text, "name fake-deck") != null);

    try testing.expectError(error.Refused, client.walk(root, "nothing"));
    try testing.expectEqualStrings("no_such_file", client.refusal());
}

const serve_port: u16 = 56402;

fn serveFolderOnce(io: Io, root: []const u8) void {
    var discard: [1024]u8 = undefined;
    var w: Io.Writer = .fixed(&discard);
    var l: Io.Writer = .fixed(&discard);
    Serve.serve(io, testing.allocator, .{ .root = root, .port = serve_port, .connections = 1, .code_random = code_random }, &w, &l) catch |e| {
        std.debug.print("serve failed: {s}\n", .{@errorName(e)});
    };
}

test "zlktr serve: a deck-sized client pairs, finds the library, lists audio and reads a track whole" {
    if (!Serve.available) {
        if (@import("build_options").without_server_machine) return error.SkipZigTest;
        return error.NoServerMachine;
    }
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // 300,000 bytes: several reads at a deck's 64 KiB
    const track = try testing.allocator.alloc(u8, 300_000);
    defer testing.allocator.free(track);
    for (track, 0..) |*b, i| b.* = @truncate(i *% 2654435761 >> 7);
    try tmp.dir.writeFile(io, .{ .sub_path = "track.wav", .data = track });
    try tmp.dir.writeFile(io, .{ .sub_path = ".hidden", .data = "no" });
    try tmp.dir.createDirPath(io, "crate");
    try tmp.dir.writeFile(io, .{ .sub_path = "crate/b.wav", .data = "bb" });

    var root_buffer: [128]u8 = undefined;
    const root = try std.fmt.bufPrint(&root_buffer, ".zig-cache/tmp/{s}", .{&tmp.sub_path});
    const server = try std.Thread.spawn(.{}, serveFolderOnce, .{ io, root });
    defer server.join();

    var transport: Transport = undefined;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(serve_port) };
    var tries: u32 = 0;
    const stream = while (true) : (tries += 1) {
        break address.connect(io, .{ .mode = .stream }) catch |err| {
            if (tries == 200) return err;
            try io.sleep(.fromMilliseconds(10), .awake);
            continue;
        };
    };
    transport.init(io, stream);
    defer transport.close();
    const tx = try testing.allocator.alloc(u8, core.constants.ninep.msize_asked);
    defer testing.allocator.free(tx);
    const rx = try testing.allocator.alloc(u8, core.constants.ninep.msize_asked);
    defer testing.allocator.free(rx);
    var client: Client = .init(&transport, tx, rx);
    client.ask = 64 * 1024;
    try client.version();
    try testing.expectEqual(@as(u32, 64 * 1024), client.msize);

    const me: core.ids.Uid = .from(0x1213_1415_1617_1819);
    const code = core.ninep.pairing.codeFrom(code_random);
    const paired = try client.pair(me, &code, @splat(0x55));
    const top = try client.attach(me, paired.afid, "");

    const libs = try readAt(&client, top, "lib");
    defer testing.allocator.free(libs);
    var at: usize = 0;
    const lib = (try Client.nextEntry(libs, &at)).?;
    try testing.expect(lib.dir and lib.name.len == 16);

    var path_buffer: [128]u8 = undefined;
    const audio_path = try std.fmt.bufPrint(&path_buffer, "lib/{s}/audio", .{lib.name});
    const audio = try readAt(&client, top, audio_path);
    defer testing.allocator.free(audio);
    var names: [4][]const u8 = undefined;
    var count: usize = 0;
    at = 0;
    while (try Client.nextEntry(audio, &at)) |e| : (count += 1) names[count] = e.name;
    try testing.expectEqual(@as(usize, 2), count); // .hidden is not served
    std.mem.sort([]const u8, names[0..count], {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
    try testing.expectEqualStrings("crate", names[0]);
    try testing.expectEqualStrings("track.wav", names[1]);

    var track_path_buffer: [128]u8 = undefined;
    const track_path = try std.fmt.bufPrint(&track_path_buffer, "{s}/track.wav", .{audio_path});
    const got = try readAt(&client, top, track_path);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, track, got);

    var nested_buffer: [128]u8 = undefined;
    const got_b = try readAt(&client, top, try std.fmt.bufPrint(&nested_buffer, "{s}/crate/b.wav", .{audio_path}));
    defer testing.allocator.free(got_b);
    try testing.expectEqualStrings("bb", got_b);

    var hidden_buffer: [128]u8 = undefined;
    // a walk of several names that stops short is an Rwalk with fewer qids, not an Rerror
    try testing.expectError(error.Refused, client.walk(top, try std.fmt.bufPrint(&hidden_buffer, "{s}/.hidden", .{audio_path})));
    try testing.expectEqualStrings("no such name: .hidden", client.refusal());
    // a write is refused: the tree is read-only
    const f = try client.walk(top, track_path);
    try testing.expectError(error.Refused, client.open(f, core.ninep.protocol.open_mode.write));
    try testing.expectEqualStrings("read_only", client.refusal());
}

fn readAt(client: *Client, root: u32, path: []const u8) ![]u8 {
    const f = try client.walk(root, path);
    defer client.clunk(f) catch {};
    _ = try client.open(f, core.ninep.protocol.open_mode.read);
    return client.readAll(f, testing.allocator);
}

const reciprocal_port: u16 = 56403;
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

fn waitForDiscoveryRetries(io: Io, target: u32) !void {
    for (0..500) |_| {
        if (discovery_opens.load(.acquire) >= target) return;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    return error.DiscoveryDidNotRetry;
}

/// A controller receives the desktop's code pairing, then uses the resulting
/// identity and key to connect back twice. No second code is available.
fn reciprocalController(io: Io, listener: *Io.net.Server, want: []const u8) !void {
    const now = Io.Clock.awake.now(io).nanoseconds;
    var host: FakeDeck.Host = .{
        .io = io,
        .uid = controller_uid,
        .device_text = "name synthetic controller\n",
        .shown = core.ninep.pairing.Shown.issue(code_random, .from(@intCast(@max(now, 0)))),
    };
    const Machine = core.ninep.server.Server(FakeDeck.Host, .{ .fids = 32, .pending = 3 });
    var machine: Machine = .init(FakeDeck.msize);
    defer machine.reset(&host);
    const tx = try testing.allocator.alloc(u8, core.constants.ninep.msize_asked);
    defer testing.allocator.free(tx);
    const rx = try testing.allocator.alloc(u8, core.constants.ninep.msize_asked);
    defer testing.allocator.free(rx);
    {
        var transport: Transport = undefined;
        transport.init(io, try listener.accept(io));
        defer transport.close();
        while (true) {
            const request = transport.readMessage(rx, FakeDeck.msize) catch |e| {
                if (e == error.Canceled) return e;
                break;
            };
            switch (machine.answer(&host, request, tx)) {
                .reply => |bytes| try transport.writeMessage(bytes),
                else => return error.Unexpected,
            }
        }
    }
    const session = host.sessions[0] orelse return error.NoRetainedSession;
    for (0..2) |round| {
        var transport: Transport = undefined;
        transport.init(io, try Io.net.IpAddress.connect(&.{ .ip4 = .loopback(reciprocal_port) }, io, .{ .mode = .stream }));
        defer transport.close();
        var client: Client = .init(&transport, tx, rx);
        client.ask = 65536;
        try client.version();
        if (round == 0) {
            try testing.expectError(error.WrongPeer, client.@"resume"(controller_uid, .from(session.client.value() ^ 1), &session.key));
            var wrong = session.key;
            wrong[0] ^= 1;
            try testing.expectError(error.Refused, client.@"resume"(controller_uid, session.client, &wrong));
            try testing.expectEqualStrings("not_paired", client.refusal());
        }
        const auth = try client.@"resume"(controller_uid, session.client, &session.key);
        const root = try client.attach(controller_uid, auth, "");
        // Keep the authenticated connection open across discovery retries, then
        // read through it and resume again on the next connection.
        if (round == 0) try waitForDiscoveryRetries(io, @max(2, discovery_opens.load(.acquire) + 1));
        const libs = try readAt(&client, root, "lib");
        defer testing.allocator.free(libs);
        var at: usize = 0;
        const library = (try Client.nextEntry(libs, &at)).?;
        var path_buffer: [128]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buffer, "lib/{s}/audio/selected.wav", .{library.name});
        const actual = try readAt(&client, root, path);
        defer testing.allocator.free(actual);
        try testing.expectEqualSlices(u8, want, actual);
        try client.clunk(root);
        try client.clunk(auth);
    }
}

test "discovery failures preserve active file access and retained reciprocal pairing across reconnects" {
    if (!Serve.available) {
        if (@import("build_options").without_server_machine) return error.SkipZigTest;
        return error.NoServerMachine;
    }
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
    var peer = try io.concurrent(reciprocalController, .{ io, &controller, track });
    defer peer.cancel(io) catch {};
    var out_buffer: [2048]u8 = undefined;
    var log_buffer: [2048]u8 = undefined;
    var out: Io.Writer = .fixed(&out_buffer);
    var log: Io.Writer = .fixed(&log_buffer);
    const code = core.ninep.pairing.codeFrom(code_random);
    discovery_opens.store(0, .release);
    var server = try io.concurrent(Serve.serve, .{ io, testing.allocator, Serve.Options{
        .root = path,
        .port = reciprocal_port,
        .connections = 2,
        .listen_any = true,
        .advertise = .{ .interface = .fromSliceUnchecked("test0"), .current = currentTestInterface, .open = failingDiscovery, .receive = unusedReceive },
        .pair = .{ .address = controller.socket.address, .code = &code },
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

fn waitForMessage(transport: *Transport) Transport.Error!void {
    var message: [128]u8 = undefined;
    _ = try transport.readMessage(&message, message.len);
}

test "canceling a transport with an idle peer preserves cancellation through the buffered reader" {
    const io = testing.io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    const peer = try listener.socket.address.connect(io, .{ .mode = .stream });
    defer peer.close(io);
    var transport: Transport = undefined;
    transport.init(io, try listener.accept(io));
    defer transport.close();
    var reading = try io.concurrent(waitForMessage, .{&transport});
    defer reading.cancel(io) catch {};
    try testing.expectError(error.Canceled, reading.cancel(io));
    try testing.expectError(error.Canceled, transport.writeMessage("cleanup must not block"));
}
