//! Rung 2 of docs/streaming/plan.md: the desktop's client against the fake deck over
//! loopback TCP: version, pairing, attach, a walk, a directory and a file read.
const std = @import("std");
const core = @import("zlktr_core");
const Transport = @import("Transport.zig");
const Client = @import("Client.zig");
const FakeDeck = @import("FakeDeck.zig");
const Serve = @import("Serve.zig");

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
