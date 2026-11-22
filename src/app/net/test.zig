//! Rung 2 of docs/streaming/plan.md: the desktop's client against the fake deck over
//! loopback TCP: version, pairing, attach, a walk, a directory and a file read.
const std = @import("std");
const core = @import("zlktr_core");
const Transport = @import("Transport.zig");
const Client = @import("Client.zig");
const FakeDeck = @import("FakeDeck.zig");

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
