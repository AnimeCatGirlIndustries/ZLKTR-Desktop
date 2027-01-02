//! The application driven as a shell drives it: commands posted, published state read,
//! events taken. Over loopback, with core's machines for the other device.
const std = @import("std");
const core = @import("zlktr_core");
const App = @import("App.zig");
const Command = @import("Command.zig").Command;
const State = @import("State.zig");
const Host = @import("Host.zig");
const Store = @import("Store.zig");
const Discovery = @import("net/Discovery.zig");
const Report = @import("net/Report.zig");
const Serve = @import("net/Serve.zig");
const Wire = @import("net/Wire.zig");
const T = @import("net/testing.zig");

const testing = std.testing;
const Io = std.Io;
const ninep = core.ninep;

/// A shell for a test: it counts wakes, and reads what a shell reads.
const Shell = struct {
    io: Io,
    data: std.testing.TmpDir,
    network: Host.Network,
    wakes: std.atomic.Value(u32) = .init(0),
    published_events: std.atomic.Value(u32) = .init(0),
    active: bool = false,
    app: *App = undefined,
    owner: Io.Future(Io.Cancelable!void) = undefined,
    /// Every event taken so far, a line each.
    said: std.ArrayList(u8) = .empty,
    last_event: u32 = 0,

    /// A data directory of its own, asking for any free port.
    fn make(io: Io, network: Host.Network) !Shell {
        var shell: Shell = .{ .io = io, .data = testing.tmpDir(.{}), .network = network };
        try shell.data.dir.writeFile(io, .{ .sub_path = Store.file_name, .data = "uid = 00000000000000d0\nport = 0\n" });
        return shell;
    }

    fn close(self: *Shell) void {
        if (self.active) self.stop();
        self.said.deinit(testing.allocator);
        self.data.cleanup();
    }

    fn woke(context: *anyopaque) void {
        const self: *Shell = @ptrCast(@alignCast(context));
        // The owner pushes events before publishing the corresponding state. Only
        // consume up to the event number seen at the end of this publication.
        self.published_events.store(self.app.events_said, .release);
        _ = self.wakes.fetchAdd(1, .monotonic);
    }

    /// The application started over this shell's data.
    fn start(self: *Shell) !void {
        self.app = try testing.allocator.create(App);
        errdefer testing.allocator.destroy(self.app);
        self.published_events.store(0, .release);
        self.said.clearRetainingCapacity();
        self.last_event = 0;
        self.app.init(self.io, testing.allocator, .{ .context = self, .wake = woke, .data = self.data.dir, .network = self.network }, .{ .loopback = true, .look_s = 1 });
        self.owner = try self.io.concurrent(App.run, .{self.app});
        self.active = true;
    }

    fn stop(self: *Shell) void {
        self.owner.cancel(self.io) catch {};
        self.stopped();
    }

    /// Its owner has ended, by whoever stopped it.
    fn stopped(self: *Shell) void {
        self.active = false;
        testing.allocator.destroy(self.app);
    }

    fn post(self: *Shell, line: []const u8) !void {
        try testing.expect(self.app.post(try Command.parse(line)));
    }

    /// A section, read until a read does not meet a write.
    fn read(self: *Shell, comptime section: []const u8) @FieldType(@FieldType(State, section), "value") {
        var value: @FieldType(@FieldType(State, section), "value") = undefined;
        while (@field(self.app.state, section).read(&value) == null) std.atomic.spinLoopHint();
        return value;
    }

    fn devices(self: *Shell, into: *[State.devices_most]State.Device) []State.Device {
        while (true) if (self.app.state.devices.read(into)) |got| return into[0..got.len];
    }

    fn networks(self: *Shell, into: *[State.networks_most]State.Network) []State.Network {
        while (true) if (self.app.state.networks.read(into)) |got| return into[0..got.len];
    }

    /// Whether a scan of the first root is published as under way.
    fn scanning(self: *Shell) bool {
        var into: [State.roots_most]State.Root = undefined;
        while (true) if (self.app.state.roots.read(&into)) |got| return got.len != 0 and into[0].scanning;
    }

    /// The roots as published with no scan of any under way: each has one as it is served.
    fn roots(self: *Shell, into: *[State.roots_most]State.Root) []State.Root {
        for (0..500) |_| {
            if (self.app.state.roots.read(into)) |got| {
                const all = into[0..got.len];
                for (all) |*root| {
                    if (root.scanning) break;
                } else return all;
            }
            self.io.sleep(.fromMilliseconds(10), .awake) catch break;
        }
        @panic("a scan is still under way after five seconds");
    }

    /// A folder added, as it is then published.
    fn add(self: *Shell, folder: []const u8) !State.Root {
        var line: [1100]u8 = undefined;
        try self.post(try std.fmt.bufPrint(&line, "add {s}", .{folder}));
        try self.hear(try std.fmt.bufPrint(&line, "serving {s} as lib/", .{folder}));
        var into: [State.roots_most]State.Root = undefined;
        for (self.roots(&into)) |root| if (std.mem.eql(u8, root.folder.slice(), folder)) return root;
        return error.NotPublished;
    }

    fn drain(self: *Shell) !void {
        var event: State.Event = undefined;
        const published = self.published_events.load(.acquire);
        while (self.last_event < published) {
            try testing.expect(self.app.state.events.pop(&event));
            // every event arrives, in order: none was lost to a full ring
            try testing.expectEqual(self.last_event + 1, event.number);
            self.last_event = event.number;
            try self.said.appendSlice(testing.allocator, event.slice());
            try self.said.append(testing.allocator, '\n');
        }
    }

    fn has(self: *Shell, text: []const u8) !bool {
        try self.drain();
        return std.mem.indexOf(u8, self.said.items, text) != null;
    }

    /// Waits, up to five seconds, for an event that holds `text`.
    fn hear(self: *Shell, text: []const u8) !void {
        for (0..500) |_| {
            if (try self.has(text)) return;
            try self.io.sleep(.fromMilliseconds(10), .awake);
        }
        std.debug.print("never said \"{s}\"; said:\n{s}", .{ text, self.said.items });
        return error.NeverSaid;
    }

    /// Waits, up to five seconds, until a field of a section is published as `value`.
    fn publishes(self: *Shell, comptime section: []const u8, comptime field: []const u8, value: @FieldType(@FieldType(@FieldType(State, section), "value"), field)) !void {
        for (0..500) |_| {
            if (std.meta.eql(@field(self.read(section), field), value)) return;
            try self.io.sleep(.fromMilliseconds(10), .awake);
        }
        std.debug.print("{s}.{s} never came to {any}\n", .{ section, field, value });
        return error.NeverPublished;
    }

    /// No device heard any longer, as discovery tells when its network goes.
    fn hearNone(self: *Shell) void {
        self.app.shared.sink.tell(.{ .devices = @splat(null) });
    }

    /// A controller heard on this computer at a port, as discovery tells of one.
    fn hearController(self: *Shell, port: u16) !void {
        var table: Report.Devices = @splat(null);
        table[0] = .{ .uid = controller_uid, .kind = .deck, .name = .cut("XZ"), .address = .{ 127, 0, 0, 1 }, .port = port, .until_ns = 0 };
        self.app.shared.sink.tell(.{ .devices = table });
        try self.hear("heard deck \"XZ\" 00000000000012ab at 127.0.0.1:");
    }

    /// The text after `before` on the first line that holds it, up to the line's end or
    /// the next space.
    fn word(self: *Shell, before: []const u8) []const u8 {
        const at = std.mem.indexOf(u8, self.said.items, before).? + before.len;
        const end = std.mem.indexOfAnyPos(u8, self.said.items, at, " \n:") orelse self.said.items.len;
        return self.said.items[at..end];
    }
};

fn noDiscovery(_: []const u8) anyerror!Discovery.Options {
    return error.NoDiscoveryInThisTest;
}

fn noNetworks(_: Io, _: *[State.networks_most]State.Network) usize {
    return 0;
}

fn oneNetwork(_: Io, out: *[State.networks_most]State.Network) usize {
    out[0] = .{ .name = State.Interface.of("test0").?, .address = .{ 192, 0, 2, 20 } };
    return 1;
}

/// Any free port of the loopback, by `std.Io`'s own listener.
fn plainListener(address: Io.net.IpAddress) anyerror!Io.net.Server {
    return address.listen(testing.io, .{});
}

/// A network with nothing on it, but for what a test gives.
fn networkOf(with: struct {
    advertisement: @FieldType(Host.Network, "advertisement") = noDiscovery,
    networks: @FieldType(Host.Network, "networks") = noNetworks,
    listen: @FieldType(Host.Network, "listen") = plainListener,
}) Host.Network {
    return .{ .advertisement = with.advertisement, .accepted = T.asItIs, .networks = with.networks, .listen = with.listen };
}

const quiet = networkOf(.{});

/// A folder of the test's, and its path as a command takes it.
const Music = struct {
    tmp: std.testing.TmpDir,
    path_buffer: [1024]u8 = undefined,
    path: []const u8 = "",

    fn make() Music {
        return .{ .tmp = testing.tmpDir(.{}) };
    }

    fn real(self: *Music, io: Io) ![]const u8 {
        self.path = self.path_buffer[0..try self.tmp.dir.realPath(io, &self.path_buffer)];
        return self.path;
    }
};

test "commands change what is published, and what is kept outlasts the application" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    var music = Music.make();
    defer music.tmp.cleanup();
    const folder = try music.real(io);

    try shell.start();
    try shell.hear("listening on port ");
    const first = shell.read("this");
    try testing.expect(first.uid.value() != 0 and first.port != 0);
    try testing.expectEqualStrings(Store.default_name, first.name.slice());
    var into: [State.roots_most]State.Root = undefined;
    try testing.expectEqual(0, shell.roots(&into).len);
    try testing.expect(shell.wakes.load(.monotonic) != 0);

    try shell.post("name Studio Mac");
    try music.tmp.dir.createDirPath(io, "one/Sets/In");
    try music.tmp.dir.createDirPath(io, "two/Sets");
    var path_buffer: [1100]u8 = undefined;
    const one = try shell.add(try std.fmt.bufPrint(&path_buffer, "{s}/one/Sets", .{folder}));
    const two = try shell.add(try std.fmt.bufPrint(&path_buffer, "{s}/two/Sets", .{folder}));
    try testing.expectEqualStrings("Studio Mac", shell.read("this").name.slice());
    try testing.expect(one.uid != two.uid);
    try testing.expectEqualStrings("Sets", one.name.slice());
    try testing.expectEqualStrings("Sets 2", two.name.slice());
    const library = shell.read("share").library;

    // what cannot be added is refused in words, and those served stand
    var line_buffer: [1200]u8 = undefined;
    try shell.post("add /no/such/folder/anywhere");
    try shell.hear("cannot add: FileNotFound, /no/such/folder/anywhere\n");
    for ([_][]const u8{ "", "/one", "/one/Sets", "/one/Sets/In" }) |path| {
        try shell.drain();
        shell.said.clearRetainingCapacity();
        try shell.post(try std.fmt.bufPrint(&line_buffer, "add {s}{s}", .{ folder, path }));
        try shell.hear("cannot add: it is Sets, or one of the two is in the other: ");
    }
    try shell.post("remove 0000000000000001");
    try shell.hear("remove refused: there is no such folder here");
    try testing.expectEqualDeep(@as([]const State.Root, &.{ one, two }), shell.roots(&into));
    shell.stop();

    // a second run over the same data is the same device, with the same name and folders
    try shell.start();
    defer shell.stop();
    try shell.hear("/audio/Sets\n");
    try shell.hear("/audio/Sets 2\n");
    const second = shell.read("this");
    try testing.expectEqual(first.uid, second.uid);
    try testing.expectEqualStrings("Studio Mac", second.name.slice());
    try testing.expectEqualDeep(@as([]const State.Root, &.{ one, two }), shell.roots(&into));
    try testing.expectEqualSlices(u8, &library, &shell.read("share").library);

    // the one left is called what it was
    try shell.post(try std.fmt.bufPrint(&line_buffer, "remove {s}", .{&one.uid.text()}));
    try shell.hear("removed Sets: ");
    try testing.expectEqualDeep(@as([]const State.Root, &.{two}), shell.roots(&into));
    const kept = (try Store.load(io, shell.data.dir)).kept;
    try testing.expectEqual(1, kept.roots_len);
    try testing.expectEqualStrings("Sets 2", kept.roots[0].name.slice());
}

test "a folder that goes is away until it is back, with others served beside it, and is the same root then" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    var music = Music.make();
    defer music.tmp.cleanup();
    const folder = try music.real(io);
    try music.tmp.dir.createDirPath(io, "disk");
    try music.tmp.dir.createDirPath(io, "stays");
    try shell.start();
    var path_buffer: [1100]u8 = undefined;
    const disk = try shell.add(try std.fmt.bufPrint(&path_buffer, "{s}/disk", .{folder}));
    const stays = try shell.add(try std.fmt.bufPrint(&path_buffer, "{s}/stays", .{folder}));

    try music.tmp.dir.rename("disk", music.tmp.dir, "unplugged", io);
    try shell.hear("disk is not there (FileNotFound), and is looked for until it is: ");
    var into: [State.roots_most]State.Root = undefined;
    var away = disk;
    away.standing = .away;
    try testing.expectEqualDeep(@as([]const State.Root, &.{ away, stays }), shell.roots(&into));
    try testing.expect(shell.app.shared.hold(disk.uid) == null);
    shell.app.shared.release(shell.app.shared.hold(stays.uid).?);
    // kept though it is away: a start without it changes nothing of it
    shell.stop();
    try shell.start();
    try shell.hear("disk is not there (FileNotFound)");
    try testing.expectEqualDeep(@as([]const State.Root, &.{ away, stays }), shell.roots(&into));

    try music.tmp.dir.rename("unplugged", music.tmp.dir, "disk", io);
    try shell.hear("/audio/disk\n");
    try testing.expectEqualDeep(@as([]const State.Root, &.{ disk, stays }), shell.roots(&into));
    // another folder in its place is served in its place
    try shell.drain();
    shell.said.clearRetainingCapacity();
    try music.tmp.dir.rename("disk", music.tmp.dir, "first", io);
    try music.tmp.dir.createDirPath(io, "disk/new");
    try shell.hear("/audio/disk\n");
    const root = shell.app.shared.hold(disk.uid).?;
    defer shell.app.shared.release(root);
    _ = try root.dir.statFile(io, "new", .{});

    // with no handle to be had a look tells nothing, and what is served stays served
    const usual = try std.posix.getrlimit(.NOFILE);
    try std.posix.setrlimit(.NOFILE, .{ .cur = 0, .max = usual.max });
    // two looks and more
    io.sleep(.fromMilliseconds(2500), .awake) catch {};
    try std.posix.setrlimit(.NOFILE, usual);
    try testing.expectEqualDeep(@as([]const State.Root, &.{ disk, stays }), shell.roots(&into));
    try testing.expectError(error.FileNotFound, Io.Dir.cwd().openDir(io, "/no/such/folder", .{}));

    // one removed while it is away, ahead of one that is served: that one is served still
    shell.said.clearRetainingCapacity();
    try music.tmp.dir.rename("disk", music.tmp.dir, "second", io);
    try shell.hear("disk is not there (FileNotFound)");
    try shell.post(try std.fmt.bufPrint(&path_buffer, "remove {s}", .{&disk.uid.text()}));
    try shell.hear("removed disk: ");
    try testing.expectEqualDeep(@as([]const State.Root, &.{stays}), shell.roots(&into));
}

test "a root is scanned as it is served, and on asking; the files are published in the order chosen from the row asked for; one stopped is said, and a root removed takes its files" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    var music = Music.make();
    defer music.tmp.cleanup();
    const count = 1500;
    {
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(testing.allocator);
        try T.wavOf(&bytes, 48_000, 48, "0000 title");
        const at = std.mem.indexOf(u8, bytes.items, "0000 title").?;
        for (0..count) |i| {
            var digits: [4]u8 = undefined;
            _ = std.fmt.bufPrint(&digits, "{d:0>4}", .{i}) catch unreachable;
            bytes.items[at..][0..4].* = digits;
            try music.tmp.dir.writeFile(io, .{ .sub_path = "f" ++ digits ++ ".wav", .data = bytes.items });
        }
    }
    try shell.start();
    defer shell.stop();
    const root = try shell.add(try music.real(io));
    var into: [State.roots_most]State.Root = undefined;
    try testing.expectEqual(count, shell.roots(&into)[0].files);
    try shell.hear(std.fmt.comptimePrint(": {0d} audio files met, {0d} read\n", .{count}));
    // no row is published before one is asked for
    try testing.expectEqual(count, shell.read("files").count);
    try testing.expectEqual(0, shell.read("files").len);

    try shell.post("sort title down");
    try shell.post("rows 1490");
    try shell.post("name Asked");
    try shell.hear("name is \"Asked\"");
    const files = shell.read("files");
    try testing.expectEqual(1490, files.first);
    try testing.expectEqual(10, files.len);
    try testing.expectEqualStrings("0009 title", files.rows[0].title.slice());
    try testing.expectEqualStrings("0000 title", files.rows[9].title.slice());

    // known at its version, none is read; one begun in another's place says nothing of that one
    try shell.post("scan");
    try shell.hear(std.fmt.comptimePrint(": {d} audio files met, 0 read\n", .{count}));
    try shell.drain();
    shell.said.clearRetainingCapacity();
    try shell.post("rescan");
    try shell.post("rescan");
    try shell.post("stop_scan");
    try shell.hear("scan stopped, ");
    _ = shell.roots(&into);
    try testing.expectEqual(1, std.mem.count(u8, shell.said.items, "scan"));
    try testing.expectEqual(count, shell.read("files").count);

    try shell.post("rescan");
    var line_buffer: [64]u8 = undefined;
    try shell.post(try std.fmt.bufPrint(&line_buffer, "remove {s}", .{&root.uid.text()}));
    try shell.hear("removed ");
    try testing.expectEqual(0, shell.read("files").count);
}

test "a controller reads while a root is scanned" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    var music = Music.make();
    defer music.tmp.cleanup();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(testing.allocator);
    try T.wavOf(&bytes, 48_000, 48, null);
    var name: [16]u8 = undefined;
    // a converted track carries its file's time in whole seconds, so the files are given one
    for (0..1000) |i| {
        const path = try std.fmt.bufPrint(&name, "f{d:0>4}.wav", .{i});
        try music.tmp.dir.writeFile(io, .{ .sub_path = path, .data = bytes.items });
        try music.tmp.dir.setTimestamps(io, path, .{ .modify_timestamp = .{ .new = .{ .nanoseconds = 1_700_000_000 * std.time.ns_per_s } } });
    }
    try shell.start();
    defer shell.stop();
    const root = try shell.add(try music.real(io));
    var into: [State.roots_most]State.Root = undefined;
    _ = shell.roots(&into);
    const key: ninep.pairing.Key = @splat(7);
    shell.app.shared.keepSession(.from(0xA7), &key);
    var remote: T.Client = try .resumed(io, shell.read("this").port, .from(0xA7), shell.read("this").uid, &key);
    defer remote.deinit();
    var path_buffer: [128]u8 = undefined;
    var first: ?[]u8 = null;
    defer if (first) |held| testing.allocator.free(held);
    // each turn a scan is begun again: a read with one under way before it and after was made in it
    var during: u32 = 0;
    for (0..20) |i| {
        try shell.post("rescan");
        const before = shell.scanning();
        const got = try T.readPath(&remote, try std.fmt.bufPrint(&path_buffer, "lib/{s}/audio/{s}/f{d:0>4}.wav", .{ &shell.read("share").library, root.name.slice(), i * 50 }));
        during += @intFromBool(before and shell.scanning());
        const wanted = first orelse {
            first = got;
            continue;
        };
        defer testing.allocator.free(got);
        try testing.expectEqualSlices(u8, wanted, got);
    }
    try testing.expect(during != 0);
    _ = shell.roots(&into);
    try testing.expectEqual(1000, shell.read("files").count);
}

fn noListener(_: Io.net.IpAddress) anyerror!Io.net.Server {
    return error.NoListenerInThisTest;
}

test "settings that are there and cannot be read are left as they are: a run without them keeps nothing and chooses no network, and the next that reads them is the same device" {
    const io = testing.io;
    // without the settings the port is the default one, which a test must not take
    var shell = try Shell.make(io, networkOf(.{ .networks = oneNetwork, .listen = noListener }));
    defer shell.close();
    const settings = "uid = 0123456789abcdef\nname = Studio Mac\nport = 0\ninterface =\n";
    // more than the store reads: a refusal that needs no permission taken away, which a
    // test run by root would not see
    const long = @as([core.config_file.max_bytes]u8, @splat('#')) ++ "\n" ++ settings;
    try shell.data.dir.writeFile(io, .{ .sub_path = Store.file_name, .data = long });

    try shell.start();
    try shell.hear("settings: desktop.conf was not read: TooLong");
    try testing.expect(std.mem.startsWith(u8, shell.read("this").unkept.slice(), "desktop.conf was not read: TooLong"));
    try testing.expect(shell.read("this").uid.value() != 0x0123_4567_89ab_cdef);
    // nor a play: a device that reports one finds no `ctl`
    try testing.expect(shell.app.shared.plays == null);
    try shell.post("name Another");
    try shell.hear("settings not kept");
    try shell.hear("name is \"Another\"");
    try testing.expect(!try shell.has("the one network"));
    shell.stop();
    var buffer: [long.len + 1]u8 = undefined;
    try testing.expectEqualStrings(long, try shell.data.dir.readFile(io, Store.file_name, &buffer));

    try shell.data.dir.writeFile(io, .{ .sub_path = Store.file_name, .data = settings });
    try shell.start();
    try shell.hear("cannot listen on port 0");
    try testing.expectEqual(@as(u64, 0x0123_4567_89ab_cdef), shell.read("this").uid.value());
    try testing.expectEqualStrings("Studio Mac", shell.read("this").name.slice());
    try testing.expectEqual(0, shell.read("this").unkept.len);
    // the file names no library: one is drawn, its own and not the computer's, and kept
    const library = shell.read("share").library;
    shell.stop();
    const kept = (try Store.load(io, shell.data.dir)).kept;
    try testing.expectEqualSlices(u8, &library, &kept.library.?.text());
    try testing.expect(kept.library.?.value() != 0x0123_4567_89ab_cdef);
}

test "a second copy with the same files is another device and keeps nothing, and the next start after the first ends is the first's" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    try shell.start();
    try shell.hear("listening on port ");
    // it has saved, so its settings are another file than the one it read
    try shell.post("name First");
    try shell.hear("name is \"First\"");

    // without the settings its port is the default one, which a test must not take
    var second: Shell = .{ .io = io, .data = shell.data, .network = networkOf(.{ .listen = noListener }) };
    defer {
        if (second.active) second.stop();
        second.said.deinit(testing.allocator);
    }
    for (0..2) |run| {
        try second.start();
        const why = "another copy of this program runs with these files: this run is another device, and keeps nothing. Quit this one, or quit both and start again";
        if (run == 0) {
            try second.hear("settings: " ++ why);
            try testing.expectEqualStrings(why, second.read("this").unkept.slice());
            try testing.expect(second.read("this").uid.value() != 0xd0);
            try testing.expect(second.app.shared.plays == null);
            try second.post("name Second");
            try second.hear("settings not kept");
            shell.stop();
        } else {
            try second.hear("cannot listen on port");
            try testing.expectEqual(@as(u64, 0xd0), second.read("this").uid.value());
            try testing.expectEqualStrings("First", second.read("this").name.slice());
            try testing.expectEqual(0, second.read("this").unkept.len);
        }
        second.stop();
    }
}

test "where there is no lock to be had the run says why, and keeps what is set" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    try shell.data.dir.createDir(io, "lock", .default_dir);
    try shell.start();
    try shell.hear("settings: no lock on them, so another copy of this program would write over what this one keeps: IsDir");
    try shell.post("name Kept");
    try shell.hear("name is \"Kept\"");
    shell.stop();
    try testing.expectEqualStrings("Kept", (try Store.load(io, shell.data.dir)).kept.name.slice());
}

test "settings with no uid are left as they are, and how to get out of it is said whole" {
    const io = testing.io;
    var shell = try Shell.make(io, networkOf(.{ .listen = noListener }));
    defer shell.close();
    const settings = "name = Studio Mac\nport = 0\n";
    try shell.data.dir.writeFile(io, .{ .sub_path = Store.file_name, .data = settings });
    try shell.start();
    const why = "desktop.conf has no uid line, or a wrong one: this run is another device, and keeps nothing. Write uid = and this computer's 16 digits in it, or delete it to begin as a new device";
    try shell.hear("settings: " ++ why);
    try testing.expectEqualStrings(why, shell.read("this").unkept.slice());
    shell.stop();
    var buffer: [settings.len + 1]u8 = undefined;
    try testing.expectEqualStrings(settings, try shell.data.dir.readFile(io, Store.file_name, &buffer));
}

test "a wrong library line is not written over by a start, which says that discovery is off for it; corrected, the library is the one it names" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    const settings = "uid = 0123456789abcdef\nlibrary = 00000000000011b\nport = 0\n";
    try shell.data.dir.writeFile(io, .{ .sub_path = Store.file_name, .data = settings });
    try shell.start();
    try shell.hear("settings: line 2 of desktop.conf has a value its setting does not take");
    try shell.hear("settings: desktop.conf has a wrong line and no right one for interface, so discovery is off until a network is chosen");
    try shell.hear("listening on port");
    shell.stop();
    var buffer: [4096]u8 = undefined;
    try testing.expectEqualStrings(settings, try shell.data.dir.readFile(io, Store.file_name, &buffer));

    try shell.data.dir.writeFile(io, .{ .sub_path = Store.file_name, .data = "uid = 0123456789abcdef\nlibrary = 000000000000011b\nport = 0\n" });
    try shell.start();
    try shell.hear("listening on port");
    try testing.expectEqualStrings("000000000000011b", &shell.read("share").library);
    try testing.expect(!try shell.has("discovery is off until"));
}

test "a save that fails is said and published until one succeeds, and a folder its file has no room for is refused in those words" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    var music = Music.make();
    defer music.tmp.cleanup();
    const head = "uid = 0123456789abcdef\nlibrary = 000000000000011b\nname = A\nport = 0\ninterface = \n#";
    const full = head ++ @as([core.config_file.max_bytes - head.len - 1]u8, @splat('.')) ++ "\n";
    try shell.data.dir.writeFile(io, .{ .sub_path = Store.file_name, .data = full });
    try shell.start();
    try shell.hear("listening on port");
    try testing.expectEqual(0, shell.read("this").unkept.len);
    var line: [1100]u8 = undefined;
    try shell.post(try std.fmt.bufPrint(&line, "add {s}", .{try music.real(io)}));
    try shell.hear("cannot add: desktop.conf has no room for one more line");
    const why = "desktop.conf was not written: it would be longer than 16 KiB";
    try shell.post("name A longer one");
    try shell.hear("settings not kept: " ++ why);
    try shell.hear("name is \"A longer one\"");
    try testing.expect(std.mem.startsWith(u8, shell.read("this").unkept.slice(), why));
    var buffer: [full.len + 1]u8 = undefined;
    try testing.expectEqualStrings(full, try shell.data.dir.readFile(io, Store.file_name, &buffer));
    try shell.post("name B");
    try shell.hear("name is \"B\"");
    try shell.publishes("this", "unkept", .{});
}

test "settings with wrong lines keep what the others set and go on being kept: each is named, and is a comment in the next that are kept" {
    const io = testing.io;
    var shell = try Shell.make(io, networkOf(.{ .networks = oneNetwork }));
    defer shell.close();
    var music = Music.make();
    defer music.tmp.cleanup();
    try music.tmp.dir.createDirPath(io, "Old");
    try music.tmp.dir.createDirPath(io, "New");
    const folder = try music.real(io);
    // as a file is after an update that took a setting away; the other may be the choice of a
    // network, off among them
    var settings_buffer: [2048]u8 = undefined;
    const settings = try std.fmt.bufPrint(&settings_buffer, "uid = 0123456789abcdef\nlibrary = 000000000000011b\nname = Studio Mac\nport = 0\nshare = /Music\ninterfce =\nroot.00000000000000b0 = {s}/Old\n", .{folder});
    try shell.data.dir.writeFile(io, .{ .sub_path = Store.file_name, .data = settings });
    try shell.start();
    try shell.hear("settings: line 5 of desktop.conf names a setting this program does not have");
    try shell.hear("settings: line 6 of desktop.conf names a setting this program does not have");
    try shell.hear("listening on port");
    try testing.expectEqual(@as(u64, 0x0123_4567_89ab_cdef), shell.read("this").uid.value());
    try testing.expectEqual(0, shell.read("this").unkept.len);
    try testing.expect(!try shell.has("the one network"));
    // a start alone writes nothing over them
    var buffer: [4096]u8 = undefined;
    try testing.expectEqualStrings(settings, try shell.data.dir.readFile(io, Store.file_name, &buffer));

    var path_buffer: [1100]u8 = undefined;
    _ = try shell.add(try std.fmt.bufPrint(&path_buffer, "{s}/New", .{folder}));
    shell.stop();
    try shell.start();
    try shell.hear("listening on port");
    try testing.expect(!try shell.has("settings:"));
    // what may have been the choice of a network, off, is still that
    try testing.expect(!try shell.has("the one network"));
    try testing.expectEqual(0, shell.read("this").interface.len);
    var into: [State.roots_most]State.Root = undefined;
    const roots = shell.roots(&into);
    try testing.expectEqual(2, roots.len);
    try testing.expectEqualStrings("Old", roots[0].name.slice());
    try testing.expectEqualStrings("New", roots[1].name.slice());
    shell.stop();
    const after = try shell.data.dir.readFile(io, Store.file_name, &buffer);
    try testing.expect(std.mem.endsWith(u8, after, "# share = /Music\n# interfce =\n"));
}

var listen_reached: Io.Event = .unset;
var listen_go: Io.Event = .unset;

/// A listener that is not made until the test says: the owner is then busy, and told to stop.
fn heldListener(_: Io.net.IpAddress) anyerror!Io.net.Server {
    listen_reached.set(testing.io);
    listen_go.waitUncancelable(testing.io);
    return error.NoListenerInThisTest;
}

fn stopOwner(shell: *Shell, stopped: *Io.Event) void {
    shell.owner.cancel(shell.io) catch {};
    stopped.set(shell.io);
}

test "told to stop while it is busy, the application first keeps what it was keeping, and stops" {
    const io = testing.io;
    listen_reached = .unset;
    listen_go = .unset;
    // on its one network the application keeps that choice right after it has listened
    var shell = try Shell.make(io, networkOf(.{ .networks = oneNetwork, .listen = heldListener }));
    defer shell.close();
    try shell.start();
    listen_reached.waitUncancelable(io);
    var stopped: Io.Event = .unset;
    var stopping = try io.concurrent(stopOwner, .{ &shell, &stopped });
    // the stop is asked while the owner is held: a stop asked later passes too, so a slow
    // host does not fail this
    try io.sleep(.fromMilliseconds(50), .awake);
    listen_go.set(io);
    const ended = for (0..500) |_| {
        if (stopped.isSet()) break true;
        try io.sleep(.fromMilliseconds(10), .awake);
    } else false;
    // an owner that missed the stop is let out, for the test to end
    if (!ended) shell.app.mailbox.close(io);
    stopping.await(io);
    shell.stopped();
    try testing.expect(ended);
    const kept = (try Store.load(io, shell.data.dir)).kept;
    try testing.expectEqualStrings("test0", kept.interface.?.slice());
}

test "commands posted before a stop are carried out, though the stop meets the mailbox while another task has it" {
    const io = testing.io;
    listen_reached = .unset;
    listen_go = .unset;
    var shell = try Shell.make(io, networkOf(.{ .listen = heldListener }));
    defer shell.close();
    try shell.start();
    listen_reached.waitUncancelable(io);
    try shell.post("name Late");
    // held as a task that posts holds it: the owner then waits for the mailbox itself, and
    // is told to stop there
    const mailbox = &shell.app.mailbox.type_erased.mutex;
    mailbox.lockUncancelable(io);
    var stopped: Io.Event = .unset;
    var stopping = try io.concurrent(stopOwner, .{ &shell, &stopped });
    // time for the owner to come to it: too little of it passes, and does not fail
    try io.sleep(.fromMilliseconds(50), .awake);
    listen_go.set(io);
    try io.sleep(.fromMilliseconds(50), .awake);
    mailbox.unlock(io);
    stopping.await(io);
    shell.stopped();
    try testing.expectEqualStrings("Late", (try Store.load(io, shell.data.dir)).kept.name.slice());
}

test "a stop waits so long and no longer for what does not answer, and says what that was" {
    const io = testing.io;
    listen_reached = .unset;
    listen_go = .unset;
    var shell = try Shell.make(io, networkOf(.{ .listen = heldListener }));
    defer shell.close();
    try shell.start();
    listen_reached.waitUncancelable(io);
    // held until this test lets it go, so no bound is too short for a slow host
    const abandoned = shell.app.end(&shell.owner, .fromMilliseconds(20));
    listen_go.set(io);
    shell.app.ending.await(io);
    shell.stopped();
    try testing.expectEqualStrings("listening on the port", abandoned.?);

    // one that nothing holds is waited for to its end
    listen_reached = .unset;
    try shell.start();
    const none = shell.app.end(&shell.owner, .fromSeconds(60));
    shell.stopped();
    try testing.expect(none == null);
}

test "a connection is said as it is made and as it closes, and one past the most that are served is said to be turned away" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    try shell.start();
    defer shell.stop();
    try shell.hear("listening on port ");
    // none of them proves a key, and none is to be closed for that while this looks
    shell.app.shared.open_ms = 60_000;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(shell.read("this").port) };
    var made: [Serve.connections_most]Io.net.Stream = undefined;
    var open: usize = 0;
    defer for (made[0..open]) |stream| stream.close(io);
    while (open < made.len) : (open += 1) made[open] = try address.connect(io, .{ .mode = .stream });
    try shell.publishes("share", "connections", Serve.connections_most);
    const past = try address.connect(io, .{ .mode = .stream });
    defer past.close(io);
    try shell.hear(std.fmt.comptimePrint("a connection was turned away: {d} are being served\n", .{Serve.connections_most}));
    // each is said by its own task, maybe after it is counted
    for (0..500) |_| {
        try shell.drain();
        if (std.mem.count(u8, shell.said.items, "connection accepted\n") >= Serve.connections_most) break;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    try testing.expect(!try shell.has("connection closed"));

    open -= 1;
    made[open].close(io);
    try shell.hear("connection closed\n");
    try shell.publishes("share", "connections", Serve.connections_most - 1);
    try shell.drain();
    for ([_][]const u8{ "connection accepted\n", "connection closed\n", "turned away" }, [_]usize{ Serve.connections_most, 1, 1 }) |text, times| {
        try testing.expectEqual(times, std.mem.count(u8, shell.said.items, text));
    }
}

test "a new port is kept before the old one's connections are waited for" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    try shell.start();
    try shell.hear("listening on port");
    var line: [64]u8 = undefined;
    // the owner held where it counts the connections it is about to close. A tick that came
    // first holds it before the command instead: that says nothing, and another value is
    // asked for
    for (1..20) |attempt| {
        // what was said before is no answer to this
        try shell.drain();
        shell.said.clearRetainingCapacity();
        shell.app.shared.mutex.lockUncancelable(io);
        const posted = shell.post(try std.fmt.bufPrint(&line, "port {d}", .{attempt}));
        const reached = for (0..200) |_| {
            if (shell.app.doing.load(.acquire) == .closing_connections) break true;
            io.sleep(.fromMilliseconds(5), .awake) catch {};
        } else false;
        const kept = Store.load(io, shell.data.dir);
        shell.app.shared.mutex.unlock(io);
        try posted;
        // done with before the next is asked for: it is not seen in this one's place
        try shell.hear(try std.fmt.bufPrint(&line, "on port {d}", .{attempt}));
        if (!reached) continue;
        return testing.expectEqual(attempt, (try kept).kept.port);
    }
    return error.NeverHeld;
}

const controller_uid: core.ids.Uid = .from(0x12ab);
var discovery_opens: std.atomic.Value(u32) = .init(0);

fn currentTestInterface(_: Io, name: Io.net.Interface.Name, _: ?[4]u8) !?Discovery.Interface {
    // A replacement address between failed attempts must not replace the device's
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

fn failingAdvertisement(interface: []const u8) anyerror!Discovery.Options {
    return .{ .interface = try .fromSlice(interface), .current = currentTestInterface, .open = failingDiscovery, .receive = unusedReceive };
}

/// A deck on the air: what the application sends to the mDNS group reaches Core's
/// machine as a deck runs it, and no network.
const Air = struct {
    var mutex: Io.Mutex = .init;
    var deck: Discovery.Machine = undefined;

    fn quiet() !void {
        // Its uid and port are not the application's, so that one taken for the other shows.
        deck = try .init(.{ .uid = controller_uid, .kind = .deck, .name = "XZ", .host_prefix = "deck", .port = 5641 });
        deck.addressIs(.{ 192, 0, 2, 30 }, 0);
    }

    /// The test's `Io`, with a datagram sent heard by the deck instead.
    fn io() Io {
        const over = struct {
            const vtable: Io.VTable = table: {
                var table = testing.io.vtable.*;
                table.operate = operate;
                break :table table;
            };
        };
        return .{ .userdata = testing.io.userdata, .vtable = &over.vtable };
    }

    fn operate(userdata: ?*anyopaque, operation: Io.Operation) Io.Cancelable!Io.Operation.Result {
        const send = switch (operation) {
            .net_send => |send| send,
            else => return testing.io.vtable.operate(userdata, operation),
        };
        mutex.lockUncancelable(testing.io);
        defer mutex.unlock(testing.io);
        for (send.messages) |message| {
            std.debug.assert(message.address.eql(&Discovery.group));
            deck.heard(message.data_ptr[0..message.data_len], 0);
        }
        return .{ .net_send = .{ null, send.messages.len } };
    }

    /// Waits, up to five seconds, until the deck knows `uid` at `port`, or with none does
    /// not know it.
    fn hears(uid: core.ids.Uid, port: ?u16) !void {
        var last: ?u16 = null;
        for (0..500) |_| {
            {
                mutex.lockUncancelable(testing.io);
                defer mutex.unlock(testing.io);
                last = if (deck.peer(uid)) |peer| peer.port else null;
            }
            if (last == port) return;
            try testing.io.sleep(.fromMilliseconds(10), .awake);
        }
        std.debug.print("the deck never heard {x} at port {any}; last {any}\n", .{ uid.value(), port, last });
        return error.NeverHeard;
    }

    fn open(real: Io, _: Discovery.Interface) !Io.net.Socket {
        return Io.net.IpAddress.bind(&.{ .ip4 = .loopback(0) }, real, .{ .mode = .dgram });
    }

    fn receive(real: Io, _: Io.net.Socket, _: []u8, timeout: Io.Timeout) !Discovery.Datagram {
        try timeout.sleep(real);
        return error.Timeout;
    }

    fn current(_: Io, name: Io.net.Interface.Name, _: ?[4]u8) !?Discovery.Interface {
        return .{ .name = name, .index = 7, .address = .{ 192, 0, 2, 20 } };
    }

    fn advertisement(interface: []const u8) anyerror!Discovery.Options {
        return .{ .interface = try .fromSlice(interface), .current = current, .open = open, .receive = receive };
    }
};

test "a deck hears the uid and port that the application answers with, also after the port has changed, and that it is gone when discovery is turned off" {
    try Air.quiet();
    const io = Air.io();
    var shell = try Shell.make(io, networkOf(.{ .advertisement = Air.advertisement }));
    defer shell.close();
    try shell.start();
    try shell.hear("listening on port ");
    try shell.post("announce test0");
    for ([_]core.ids.Uid{ .from(0xA7), .from(0xA8) }, 0..) |client, round| {
        if (round != 0) {
            const before = shell.read("this").port;
            // any free port; the system may give the one just let go, and is asked again
            for (0..20) |_| {
                shell.said.clearRetainingCapacity();
                try shell.post("port 0");
                try shell.hear("listening on port ");
                if (shell.read("this").port != before) break;
            } else return error.NoOtherPort;
        }
        const key: ninep.pairing.Key = @splat(7);
        shell.app.shared.keepSession(client, &key);
        // what is heard is who answers at the port listened on: a session opens with no other
        const this = shell.read("this");
        var remote: T.Client = try .resumed(io, this.port, client, this.uid, &key);
        defer remote.deinit();
        try Air.hears(this.uid, this.port);
        shell.said.clearRetainingCapacity();
    }
    // discovery turned off is said to the deck, which then knows no such device
    try shell.post("announce");
    try Air.hears(shell.read("this").uid, null);
}

test "the application pairs with a controller, which then resumes into it and reads while discovery fails" {
    const io = testing.io;
    var shell = try Shell.make(io, networkOf(.{ .advertisement = failingAdvertisement }));
    defer shell.close();
    var music = Music.make();
    defer music.tmp.cleanup();
    const track = try testing.allocator.alloc(u8, 150_000);
    defer testing.allocator.free(track);
    for (track, 0..) |*b, i| b.* = @truncate(i *% 131);
    try music.tmp.dir.writeFile(io, .{ .sub_path = "selected.wav", .data = track });

    // the controller: a server of its own, showing a code a person asked it for
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    var host: T.Host = .{ .io = io, .uid = controller_uid };
    const code_random: u64 = 0x0123_4567_89AB_CDEF;
    host.pairs.pair(code_random, T.now(io));
    var serving = try io.concurrent(T.serveOne, .{ io, &listener, &host });
    defer _ = serving.cancel(io) catch {};

    discovery_opens.store(0, .release);
    try shell.start();
    defer shell.stop();
    var line_buffer: [1100]u8 = undefined;
    const root = try shell.add(try music.real(io));
    try shell.post("announce test0");
    try shell.hear("discovery unavailable (opening: TestDiscoveryUnavailable); again in 1 s");

    // pairing outward, where the controller is heard, by the digits it shows
    const code = ninep.pairing.codeFrom(code_random);
    const controller_port = listener.socket.address.getPort();
    try shell.hearController(controller_port);
    try shell.post(try std.fmt.bufPrint(&line_buffer, "pair 00000000000012ab {s}", .{&code}));
    // it is no longer heard, at once: it is kept for the pairing, and then for its key
    shell.hearNone();
    try shell.hear("paired with 00000000000012ab");
    try shell.hear("00000000000012ab is no longer heard");
    const session = host.pairs.kept[0] orelse return error.NoRetainedSession;
    var table: [State.devices_most]State.Device = undefined;
    const known = shell.devices(&table);
    try testing.expectEqual(@as(usize, 1), known.len);
    try testing.expectEqual(controller_uid, known[0].uid);
    try testing.expect(known[0].paired and !known[0].heard);
    try testing.expectEqual(controller_port, known[0].port);

    // the controller connects back: a key the application does not hold is refused
    const port = shell.read("this").port;
    {
        var wrong = session.key;
        wrong[0] ^= 1;
        var stranger: T.Client = try .init(io, port);
        defer stranger.deinit();
        try testing.expectError(error.Ended, stranger.open(controller_uid, shell.read("this").uid, .{ .session = &wrong }));
        try testing.expectEqual(ninep.link.Ended{ .opening = .{ .refused = .not_paired } }, stranger.far.ended.?);
    }
    // and its own key resumes, twice, with file access held across discovery's retries
    var path_buffer: [64]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "lib/{s}/audio/{s}/selected.wav", .{ &shell.read("share").library, root.name.slice() });
    for (0..2) |round| {
        var remote: T.Client = try .resumed(io, port, controller_uid, shell.read("this").uid, &session.key);
        defer remote.deinit();
        if (round == 0) try shell.hear("again in 2 s");
        try shell.publishes("share", "connections", 1);
        const actual = try T.readPath(&remote, path);
        defer testing.allocator.free(actual);
        try testing.expectEqualSlices(u8, track, actual);
        // the play the controller reports of it, each time the same one
        const opened = try T.openPath(&remote, path);
        var line: [core.ctl.played_bytes_most]u8 = undefined;
        const played = try core.ctl.writePlayed(&line, .{ .library = core.ids.Uid.parse(&shell.read("share").library).?, .play = .from(1), .what = .{ .file = .{ .version = opened.version, .path = path["lib/0123456789abcdef/audio/".len..] } } });
        const ctl = (try remote.request(.{ .open = .{ .path = "ctl", .access = .write } })).opened;
        try testing.expectEqual(played.len, (try remote.request(.{ .write = .{ .file = ctl.file, .offset = 0, .bytes = played } })).wrote);
    }
    const plays = try shell.data.dir.readFileAlloc(io, "plays.log", testing.allocator, .unlimited);
    defer testing.allocator.free(plays);
    var log: core.plays.kept.Log = .{ .bytes = plays };
    const play = log.next().?;
    try testing.expectEqual(controller_uid, play.by);
    try testing.expectEqual(root.uid, play.root);
    try testing.expectEqualStrings("selected.wav", play.path);
    try testing.expectEqual(null, log.next());
    try shell.hear("attached, sealed: 00000000000012ab");
    try shell.publishes("share", "connections", 0);
    try testing.expect(discovery_opens.load(.acquire) >= 2);
    try testing.expect(!try shell.has("announced on"));
    try serving.await(io);
}

test "a device that answers in place of the one asked for is not paired with, though it holds the code" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    try shell.start();
    defer shell.stop();
    var listener = try Io.net.IpAddress.listen(&.{ .ip4 = .loopback(0) }, io, .{});
    defer listener.deinit(io);
    const another: core.ids.Uid = .from(0x77);
    var host: T.Host = .{ .io = io, .uid = another };
    host.pairs.pair(1, T.now(io));
    var serving = try io.concurrent(T.serveOne, .{ io, &listener, &host });
    defer _ = serving.cancel(io) catch {};
    try shell.hearController(listener.socket.address.getPort());
    var line: [64]u8 = undefined;
    try shell.post(try std.fmt.bufPrint(&line, "pair 00000000000012ab {s}", .{&ninep.pairing.codeFrom(1)}));
    try shell.hear("pairing failed: another device answered where this one was heard");
    for ([_]core.ids.Uid{ controller_uid, another }) |uid| try testing.expect(shell.app.shared.keyFor(uid) == null);
    // nor does the other device hold a key for this computer, and its code still stands
    try serving.await(io);
    for (host.pairs.kept) |kept| try testing.expect(kept == null);
    try testing.expectEqual(core.constants.ninep.pairing.code_tries, host.pairs.shown.?.tries_left);
}

test "with one network to be found on and none chosen, discovery runs on it and the choice is kept; turned off, it stays off" {
    const io = testing.io;
    var shell = try Shell.make(io, networkOf(.{ .advertisement = failingAdvertisement, .networks = oneNetwork }));
    defer shell.close();
    discovery_opens.store(0, .release);

    try shell.start();
    try shell.hear("announcing on test0: the one network this computer is on");
    // discovery was started on it: here its socket cannot be made, which is said
    try shell.hear("discovery unavailable (opening: TestDiscoveryUnavailable)");
    try testing.expectEqualStrings("test0", shell.read("this").interface.slice());
    var found: [State.networks_most]State.Network = undefined;
    const networks = shell.networks(&found);
    try testing.expectEqual(@as(usize, 1), networks.len);
    try testing.expectEqualStrings("test0", networks[0].name.slice());
    try testing.expectEqual([4]u8{ 192, 0, 2, 20 }, networks[0].address);

    // a person turns it off
    try shell.post("announce");
    try shell.publishes("this", "interface", .{});
    shell.stop();

    // and it stays off at the next start, the one network still there
    const opens = discovery_opens.load(.acquire);
    try shell.start();
    defer shell.stop();
    // what a start does is done before a command is taken
    try shell.post("name Started");
    try shell.hear("name is \"Started\"");
    try testing.expect(!try shell.has("announcing on test0"));
    try testing.expectEqual(@as(usize, 0), shell.read("this").interface.len);
    try testing.expectEqual(opens, discovery_opens.load(.acquire));
}

test "a pairing is published while it is under way; with a device that closes or says nothing it ends, and the next one is taken" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    try shell.start();
    defer shell.stop();
    try shell.hear("listening on port ");
    var listener = try Io.net.IpAddress.listen(&.{ .ip4 = .loopback(0) }, io, .{});
    defer listener.deinit(io);
    const line = "pair 00000000000012ab 123456";
    try shell.post(line);
    try shell.hear("pair refused: no address is known for that device");
    try shell.hearController(listener.socket.address.getPort());

    // under way until the device closes: it is given the time a person's pairing is
    try shell.post(line);
    const stream = try listener.accept(io);
    try shell.publishes("this", "pairing", true);
    stream.close(io);
    try shell.hear("pairing failed: the device closed the connection");
    try shell.publishes("this", "pairing", false);
    shell.said.clearRetainingCapacity();

    // its end is heard though it comes while the owner waits for other tasks to end, with no
    // room in the mailbox: a pairing thought to be under way refuses every later one
    {
        try shell.post(line);
        const device = try listener.accept(io);
        defer device.close(io);
        try shell.publishes("this", "pairing", true);
        shell.app.shared.mutex.lockUncancelable(io); // the owner comes to a stop as it publishes
        for (0..3) |_| {
            while (shell.app.post(.{ .rows = 0 })) {}
            io.sleep(.fromMilliseconds(5), .awake) catch {};
        }
        shell.app.gathering.store(true, .release);
        device.shutdown(io, .send) catch {};
        // closed by the pairing's task right before it tells how it went: time for it to, and
        // too little of it passes, and does not fail
        var bytes: [256]u8 = undefined;
        while (Wire.read(io, device, &bytes, .none)) |_| {} else |_| {}
        io.sleep(.fromMilliseconds(50), .awake) catch {};
        shell.app.gathering.store(false, .release);
        shell.app.shared.mutex.unlock(io);
        try shell.hear("pairing failed: the device closed the connection");
        try shell.publishes("this", "pairing", false);
        shell.said.clearRetainingCapacity();
    }

    // read by a pairing's task alone, and none is under way
    shell.app.shared.open_ms = 60;
    for (0..2) |_| {
        try shell.post(line);
        try shell.hear("pairing failed: the device did not open a session within 5 s");
        try shell.publishes("this", "pairing", false);
        shell.said.clearRetainingCapacity();
    }
}
