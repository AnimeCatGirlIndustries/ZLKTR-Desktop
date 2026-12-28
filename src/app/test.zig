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
const Remote = @import("net/Remote.zig");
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
        self.app.init(self.io, testing.allocator, .{ .context = self, .wake = woke, .data = self.data.dir, .network = self.network }, .{ .loopback = true, .look_s = 1 });
        self.owner = try self.io.concurrent(App.run, .{self.app});
        self.active = true;
    }

    fn stop(self: *Shell) void {
        self.owner.cancel(self.io) catch {};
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

    /// The text after `before` on the first line that holds it, up to the line's end or
    /// the next space.
    fn word(self: *Shell, before: []const u8) []const u8 {
        const at = std.mem.indexOf(u8, self.said.items, before).? + before.len;
        const end = std.mem.indexOfAnyPos(u8, self.said.items, at, " \n:") orelse self.said.items.len;
        return self.said.items[at..end];
    }
};

fn noDiscovery(_: Io, _: []const u8) anyerror!Discovery.Options {
    return error.NoDiscoveryInThisTest;
}

fn noNetworks(_: Io, _: *[State.networks_most]State.Network) usize {
    return 0;
}

fn oneNetwork(_: Io, out: *[State.networks_most]State.Network) usize {
    out[0] = .{ .name = State.Interface.of("test0").?, .address = .{ 192, 0, 2, 20 } };
    return 1;
}

const quiet: Host.Network = .{ .advertisement = noDiscovery, .accepted = null, .networks = noNetworks, .listen = null };

fn connect(io: Io, port: u16) !Io.net.Stream {
    return Io.net.IpAddress.connect(&.{ .ip4 = .loopback(port) }, io, .{ .mode = .stream });
}

fn freshRandom(io: Io) ninep.pairing.Random {
    var random: ninep.pairing.Random = undefined;
    io.random(&random);
    return random;
}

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
    try testing.expect(first.uid != 0 and first.port != 0);
    try testing.expectEqualStrings(Store.default_name, first.name.slice());
    var into: [State.roots_most]State.Root = undefined;
    try testing.expectEqual(0, shell.roots(&into).len);
    try testing.expect(shell.wakes.load(.monotonic) != 0);

    try shell.post("name Studio Mac");
    try music.tmp.dir.createDirPath(io, "one/Sets");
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
    for ([_][]const u8{ "", "/one", "/one/Sets" }) |path| {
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
    shell.said.clearRetainingCapacity();
    shell.last_event = 0;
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
    try shell.post(try std.fmt.bufPrint(&line_buffer, "remove {s}", .{&State.uidText(one.uid)}));
    try shell.hear("removed Sets: ");
    try testing.expectEqualDeep(@as([]const State.Root, &.{two}), shell.roots(&into));
    const kept = (try Store.load(io, shell.data.dir)).kept;
    try testing.expectEqual(1, kept.roots_len);
    try testing.expectEqualStrings("Sets 2", kept.roots[0].name.slice());
}

test "the folder an earlier version shared is served as a root, and kept as one from then on" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    var music = Music.make();
    defer music.tmp.cleanup();
    const folder = try music.real(io);
    var settings: [1200]u8 = undefined;
    try shell.data.dir.writeFile(io, .{ .sub_path = Store.file_name, .data = try std.fmt.bufPrint(&settings, "uid = 0123456789abcdef\nname = Studio Mac\nport = 0\nshare = {s}\ninterface =\n", .{folder}) });
    try shell.start();
    var line_buffer: [1200]u8 = undefined;
    try shell.hear(try std.fmt.bufPrint(&line_buffer, "serving {s} as lib/", .{folder}));
    var into: [State.roots_most]State.Root = undefined;
    const root = shell.roots(&into)[0];
    try testing.expectEqual(0x0123_4567_89ab_cdef, shell.read("this").uid);
    const library = shell.read("share").library;
    shell.stop();
    const loaded = try Store.load(io, shell.data.dir);
    try testing.expect(loaded.wrong == null and loaded.kept.share == null);
    try testing.expectEqual(root.uid, loaded.kept.roots[0].uid.value());
    // and the library is one of its own, drawn then and kept
    try testing.expectEqualSlices(u8, &library, &loaded.kept.library.?.text());
    try testing.expect(loaded.kept.library.?.value() != 0x0123_4567_89ab_cdef);
    try testing.expectEqualStrings(folder, loaded.kept.roots[0].path.slice());
}

test "a folder an earlier version shared that is a root already, or in one, is not added, and the settings stay ones that are read" {
    const io = testing.io;
    for ([_][]const u8{ "/none/a", "/none/a/in", "/none" }) |shared| {
        var shell = try Shell.make(io, quiet);
        defer shell.close();
        var settings: [256]u8 = undefined;
        try shell.data.dir.writeFile(io, .{ .sub_path = Store.file_name, .data = try std.fmt.bufPrint(&settings, "uid = 0123456789abcdef\nport = 0\nshare = {s}\nroot.00000000000000b0 = /none/a\n", .{shared}) });
        try shell.start();
        try shell.hear("cannot add: it is a, or one of the two is in the other: ");
        shell.stop();
        const loaded = try Store.load(io, shell.data.dir);
        try testing.expect(loaded.wrong == null and loaded.kept.share == null);
        try testing.expectEqual(1, loaded.kept.roots_len);
    }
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
    try testing.expect(shell.app.shared.hold(.from(disk.uid)) == null);
    shell.app.shared.release(shell.app.shared.hold(.from(stays.uid)).?);
    // kept though it is away: a start without it changes nothing of it
    shell.stop();
    shell.said.clearRetainingCapacity();
    shell.last_event = 0;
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
    const root = shell.app.shared.hold(.from(disk.uid)).?;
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
    try shell.post(try std.fmt.bufPrint(&path_buffer, "remove {s}", .{&State.uidText(disk.uid)}));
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
    try shell.post(try std.fmt.bufPrint(&line_buffer, "remove {s}", .{&State.uidText(root.uid)}));
    try shell.hear("removed ");
    try testing.expectEqual(0, shell.read("files").count);
}

test "a controller lists and reads while a root is scanned" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    var music = Music.make();
    defer music.tmp.cleanup();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(testing.allocator);
    try T.wavOf(&bytes, 48_000, 48, null);
    var name: [16]u8 = undefined;
    for (0..1000) |i| try music.tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name, "f{d:0>4}.wav", .{i}), .data = bytes.items });
    try shell.start();
    defer shell.stop();
    const root = try shell.add(try music.real(io));
    var into: [State.roots_most]State.Root = undefined;
    _ = shell.roots(&into);
    try shell.post("show_code");
    try shell.hear("shown: a minute");
    var remote = try Remote.init(io, testing.allocator, try connect(io, shell.read("this").port));
    defer remote.deinit();
    _ = try remote.open(.from(0xA7), "", .{ .code = &shell.read("pairing").code.? }, freshRandom(io), T.controller_msize);
    var path_buffer: [128]u8 = undefined;
    var first: ?[]u8 = null;
    defer if (first) |held| testing.allocator.free(held);
    // each turn a scan is begun again, so one is under way at every read
    for (0..20) |i| {
        try shell.post("rescan");
        const got = try T.readPath(&remote, try std.fmt.bufPrint(&path_buffer, "lib/{s}/audio/{s}/f{d:0>4}.wav", .{ &shell.read("share").library, root.name.slice(), i * 50 }));
        const wanted = first orelse {
            first = got;
            continue;
        };
        defer testing.allocator.free(got);
        try testing.expectEqualSlices(u8, wanted, got);
    }
    _ = shell.roots(&into);
    try testing.expectEqual(1000, shell.read("files").count);
}

fn noListener(_: Io.net.IpAddress) anyerror!Io.net.Server {
    return error.NoListenerInThisTest;
}

test "settings that are there and cannot be read are left as they are: a run without them keeps nothing and chooses no network, and the next that reads them is the same device" {
    const io = testing.io;
    // without the settings the port is the default one, which a test must not take
    var shell = try Shell.make(io, .{ .advertisement = noDiscovery, .accepted = null, .networks = oneNetwork, .listen = noListener });
    defer shell.close();
    const settings = "uid = 0123456789abcdef\nname = Studio Mac\nport = 0\ninterface =\n";
    // more than the store reads: a refusal that needs no permission taken away, which a
    // test run by root would not see
    const long = @as([core.config_file.max_bytes]u8, @splat('#')) ++ "\n" ++ settings;
    try shell.data.dir.writeFile(io, .{ .sub_path = Store.file_name, .data = long });

    try shell.start();
    try shell.hear("settings: desktop.conf was not read: TooLong");
    try testing.expect(std.mem.startsWith(u8, shell.read("this").unkept.slice(), "desktop.conf was not read: TooLong"));
    try testing.expect(shell.read("this").uid != 0x0123_4567_89ab_cdef);
    try shell.post("name Another");
    try shell.hear("settings not kept");
    try shell.hear("name is \"Another\"");
    try testing.expect(!try shell.has("the one network"));
    shell.stop();
    var buffer: [long.len + 1]u8 = undefined;
    try testing.expectEqualStrings(long, try shell.data.dir.readFile(io, Store.file_name, &buffer));

    try shell.data.dir.writeFile(io, .{ .sub_path = Store.file_name, .data = settings });
    shell.said.clearRetainingCapacity();
    shell.last_event = 0;
    try shell.start();
    try shell.hear("cannot listen on port 0");
    try testing.expectEqual(@as(u64, 0x0123_4567_89ab_cdef), shell.read("this").uid);
    try testing.expectEqualStrings("Studio Mac", shell.read("this").name.slice());
    try testing.expectEqual(0, shell.read("this").unkept.len);
}

test "settings with no uid are left as they are, and how to get out of it is said whole" {
    const io = testing.io;
    var shell = try Shell.make(io, .{ .advertisement = noDiscovery, .accepted = null, .networks = noNetworks, .listen = noListener });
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

test "settings with a wrong line are used but for it, and left as they are: the line is named for as long as it is wrong, and no network is chosen" {
    const io = testing.io;
    var shell = try Shell.make(io, .{ .advertisement = noDiscovery, .accepted = null, .networks = oneNetwork, .listen = null });
    defer shell.close();
    // the wrong line may be the choice of a network, off among them
    const settings = "uid = 0123456789abcdef\nname = Studio Mac\nport = 0\ninterfce =\n";
    try shell.data.dir.writeFile(io, .{ .sub_path = Store.file_name, .data = settings });
    try shell.start();
    try shell.hear("settings: line 4 of desktop.conf names a setting this program does not have");
    try shell.hear("listening on port");
    try shell.post("name Another");
    try shell.hear("settings not kept: line 4 of desktop.conf");
    try shell.hear("name is \"Another\"");
    const this = shell.read("this");
    try testing.expectEqual(@as(u64, 0x0123_4567_89ab_cdef), this.uid);
    try testing.expect(std.mem.startsWith(u8, this.unkept.slice(), "line 4 of desktop.conf"));
    try testing.expect(!try shell.has("the one network"));
    shell.stop();
    var buffer: [256]u8 = undefined;
    try testing.expectEqualStrings(settings, try shell.data.dir.readFile(io, Store.file_name, &buffer));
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
    var shell = try Shell.make(io, .{ .advertisement = noDiscovery, .accepted = null, .networks = oneNetwork, .listen = heldListener });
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
    shell.active = false;
    testing.allocator.destroy(shell.app);
    try testing.expect(ended);
    const kept = (try Store.load(io, shell.data.dir)).kept;
    try testing.expectEqualStrings("test0", kept.interface.?.slice());
}

test "commands posted before a stop are carried out, though the stop meets the mailbox while another task has it" {
    const io = testing.io;
    listen_reached = .unset;
    listen_go = .unset;
    var shell = try Shell.make(io, .{ .advertisement = noDiscovery, .accepted = null, .networks = noNetworks, .listen = heldListener });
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
    shell.active = false;
    testing.allocator.destroy(shell.app);
    try testing.expectEqualStrings("Late", (try Store.load(io, shell.data.dir)).kept.name.slice());
}

test "a stop waits so long and no longer for what does not answer, and says what that was" {
    const io = testing.io;
    listen_reached = .unset;
    listen_go = .unset;
    var shell = try Shell.make(io, .{ .advertisement = noDiscovery, .accepted = null, .networks = noNetworks, .listen = heldListener });
    defer shell.close();
    try shell.start();
    listen_reached.waitUncancelable(io);
    // held until this test lets it go, so no bound is too short for a slow host
    const abandoned = shell.app.end(&shell.owner, .fromMilliseconds(20));
    listen_go.set(io);
    shell.app.ending.await(io);
    shell.active = false;
    testing.allocator.destroy(shell.app);
    try testing.expectEqualStrings("listening on the port", abandoned.?);

    // one that nothing holds is waited for to its end
    listen_reached = .unset;
    try shell.start();
    const none = shell.app.end(&shell.owner, .fromSeconds(60));
    shell.active = false;
    testing.allocator.destroy(shell.app);
    try testing.expect(none == null);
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

test "a code is shown only when asked for; a client pairs by it, reads a file, and the code is spent" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    var music = Music.make();
    defer music.tmp.cleanup();
    const track = try testing.allocator.alloc(u8, 200_000);
    defer testing.allocator.free(track);
    for (track, 0..) |*b, i| b.* = @truncate(i *% 131);
    try music.tmp.dir.writeFile(io, .{ .sub_path = "track.wav", .data = track });

    try shell.start();
    defer shell.stop();
    const root = try shell.add(try music.real(io));
    const port = shell.read("this").port;
    try testing.expect(shell.read("pairing").code == null);

    // a device that asks with no code shown gets none
    {
        var stranger = try Remote.init(io, testing.allocator, try connect(io, port));
        defer stranger.deinit();
        try testing.expectError(error.Ended, stranger.open(.from(0x99), "", .{ .code = "000000" }, freshRandom(io), T.controller_msize));
        try testing.expectEqual(ninep.link.Ended{ .opening = .no_code_shown }, stranger.ended.?);
    }
    try testing.expect(shell.read("pairing").code == null);

    try shell.post("show_code");
    try shell.hear("shown: a minute");
    const pairing = shell.read("pairing");
    const code = pairing.code.?;
    try testing.expect(pairing.seconds_left > 50 and pairing.tries_left == 3);
    // the event gives the same digits, for a script to read
    try testing.expectEqualStrings(&code, shell.word("code "));

    var remote = try Remote.init(io, testing.allocator, try connect(io, port));
    defer remote.deinit();
    _ = try remote.open(.from(0xA7), "", .{ .code = &code }, freshRandom(io), T.controller_msize);
    var path_buffer: [64]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "lib/{s}/audio/{s}/track.wav", .{ &shell.read("share").library, root.name.slice() });
    const got = try T.readPath(&remote, path);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, track, got);

    try shell.hear("attached, sealed: 00000000000000a7 by the code shown");
    try shell.hear("code spent: 00000000000000a7 paired by it");
    try testing.expect(shell.read("pairing").code == null);
    try testing.expectEqual(@as(u8, 1), shell.read("share").connections);

    // a code withdrawn is said, and is gone
    shell.said.clearRetainingCapacity();
    try shell.post("show_code");
    try shell.hear("shown: a minute");
    try shell.post("hide_code");
    try shell.hear("code withdrawn");
    try testing.expect(shell.read("pairing").code == null);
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

fn failingAdvertisement(_: Io, interface: []const u8) anyerror!Discovery.Options {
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
        deck.addressesAre(.{ .v4 = .{ 192, 0, 2, 30 } }, 0);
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

    fn advertisement(_: Io, interface: []const u8) anyerror!Discovery.Options {
        return .{ .interface = try .fromSlice(interface), .current = current, .open = open, .receive = receive };
    }
};

test "a deck hears the uid and port that the application answers with, also after the port has changed, and that it is gone when discovery is turned off" {
    try Air.quiet();
    const io = Air.io();
    var shell = try Shell.make(io, .{ .advertisement = Air.advertisement, .accepted = null, .networks = noNetworks, .listen = null });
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
        try shell.post("show_code");
        try shell.hear("shown: a minute");
        const code = shell.read("pairing").code.?;
        // who answers at the port listened on, as its handshake gives it
        const port = shell.read("this").port;
        var remote = try Remote.init(io, testing.allocator, try connect(io, port));
        defer remote.deinit();
        const opened = try remote.open(client, "", .{ .code = &code }, freshRandom(io), T.controller_msize);
        try Air.hears(opened.server, port);
        shell.said.clearRetainingCapacity();
    }
    // discovery turned off is said to the deck, which then knows no such device
    try shell.post("announce");
    try Air.hears(.from(shell.read("this").uid), null);
}

/// A controller's server: the pairing the application makes with it, then the
/// connections the application opens to list and fetch.
fn controller(io: Io, listener: *Io.net.Server, host: *T.Host, connections: usize) !void {
    for (0..connections) |_| try T.serveOne(io, listener, host);
}

test "the application pairs with a controller, which then resumes into it while discovery fails; the controller's tree is listed and fetched" {
    const io = testing.io;
    var shell = try Shell.make(io, .{ .advertisement = failingAdvertisement, .accepted = null, .networks = noNetworks, .listen = null });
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
    var record_buffer: [128]u8 = undefined;
    const record = try T.device(controller_uid).encode(&record_buffer);
    var host: T.Host = .{ .io = io, .uid = controller_uid, .device_record = record };
    const code_random: u64 = 0x0123_4567_89AB_CDEF;
    host.pairs.pair(code_random, .from(@intCast(@max(Io.Clock.awake.now(io).nanoseconds, 0))));
    var serving = try io.concurrent(controller, .{ io, &listener, &host, 5 });
    defer _ = serving.cancel(io) catch {};

    discovery_opens.store(0, .release);
    try shell.start();
    defer shell.stop();
    var line_buffer: [1100]u8 = undefined;
    const root = try shell.add(try music.real(io));
    try shell.post("announce test0");
    try shell.hear("discovery unavailable (opening: TestDiscoveryUnavailable); again in 1 s");

    // pairing outward, by the controller's address and the digits it shows
    const code = ninep.pairing.codeFrom(code_random);
    const controller_port = listener.socket.address.getPort();
    try shell.post(try std.fmt.bufPrint(&line_buffer, "pair 127.0.0.1:{d} {s}", .{ controller_port, &code }));
    try shell.hear("paired with 00000000000012ab");
    const session = host.pairs.kept[0] orelse return error.NoRetainedSession;
    var table: [State.devices_most]State.Device = undefined;
    const known = shell.devices(&table);
    try testing.expectEqual(@as(usize, 1), known.len);
    try testing.expectEqual(controller_uid.value(), known[0].uid);
    try testing.expect(known[0].paired and !known[0].heard);
    try testing.expectEqual(controller_port, known[0].port);
    // no code of this computer's was shown for any of it
    try testing.expect(!try shell.has("shown: a minute"));

    // the controller connects back: a key the application does not hold is refused
    const port = shell.read("this").port;
    {
        var wrong = session.key;
        wrong[0] ^= 1;
        var stranger = try Remote.init(io, testing.allocator, try connect(io, port));
        defer stranger.deinit();
        try testing.expectError(error.Ended, stranger.open(controller_uid, "", .{ .session = &wrong }, freshRandom(io), T.controller_msize));
        try testing.expectEqual(ninep.link.Ended{ .opening = .{ .refused = .not_paired } }, stranger.ended.?);
    }
    // and its own key resumes, twice, with file access held across discovery's retries
    var path_buffer: [64]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "lib/{s}/audio/{s}/selected.wav", .{ &shell.read("share").library, root.name.slice() });
    for (0..2) |round| {
        var remote = try Remote.init(io, testing.allocator, try connect(io, port));
        defer remote.deinit();
        const resumed = try remote.open(controller_uid, "", .{ .session = &session.key }, freshRandom(io), T.controller_msize);
        try testing.expectEqual(shell.read("this").uid, resumed.server.value());
        if (round == 0) try shell.hear("again in 2 s");
        const actual = try T.readPath(&remote, path);
        defer testing.allocator.free(actual);
        try testing.expectEqualSlices(u8, track, actual);
    }
    try shell.hear("attached, sealed: 00000000000012ab by its key");
    try testing.expect(discovery_opens.load(.acquire) >= 2);
    try testing.expect(!try shell.has("announced on"));

    // the application's own client: the controller's root listed, its record fetched
    try shell.post("list 00000000000012ab");
    try shell.hear("listed 00000000000012ab: 2 entries, /\n");
    var entry: [32]u8 = undefined;
    try testing.expect(try shell.has(try std.fmt.bufPrint(&entry, "  {d}\tdevice\n", .{record.len})));
    try testing.expect(try shell.has("  dir\tlib\n"));
    try shell.post(try std.fmt.bufPrint(&line_buffer, "fetch 127.0.0.1:{d} device", .{controller_port}));
    var expected: [96]u8 = undefined;
    try shell.hear(try std.fmt.bufPrint(&expected, "fetched 00000000000012ab: {d} bytes, hash {x:0>16}, /device\n", .{ record.len, std.hash.XxHash64.hash(0, record) }));

    // and at a path as long as any device holds: what is said of it comes first, and the
    // path is cut where the event ends
    var line: [Command.line_most]u8 = undefined;
    const head = "list 00000000000012ab ";
    @memcpy(line[0..head.len], head);
    const deep = line[head.len..][0..core.constants.files.path_bytes];
    @memset(deep, 'd');
    @memcpy(deep[0..4], "deep");
    var slash: usize = 4;
    while (slash < deep.len) : (slash += 256) deep[slash] = '/';
    try shell.post(line[0 .. head.len + deep.len]);
    try shell.hear("listed 00000000000012ab: 1 entries, /deep/ddd");
    try testing.expect(try shell.has("  dir\tddd"));
    // the last name is a file's
    deep[slash - 256 + 1] = 't';
    const fetch = "fetch 00000000000012ab ";
    std.mem.copyBackwards(u8, line[fetch.len..][0..deep.len], deep);
    @memcpy(line[0..fetch.len], fetch);
    try shell.post(line[0 .. fetch.len + deep.len]);
    try shell.hear(try std.fmt.bufPrint(&expected, "fetched 00000000000012ab: {d} bytes, hash {x:0>16}, /deep/ddd", .{ record.len, std.hash.XxHash64.hash(0, record) }));
    var said = std.mem.splitScalar(u8, shell.said.items, '\n');
    var cut: usize = 0;
    while (said.next()) |text| {
        if (std.mem.indexOf(u8, text, "ddd") == null) continue;
        try testing.expect(text.len <= State.Event.text_most and std.mem.endsWith(u8, text, "…"));
        cut += 1;
    }
    try testing.expectEqual(@as(usize, 3), cut);
    try serving.await(io);

    // a device no key is held for is refused in words
    try shell.post("list 00000000000000ff");
    try shell.hear("list refused: that device is not known");
}

test "with one network to be found on and none chosen, discovery runs on it and the choice is kept; turned off, it stays off" {
    const io = testing.io;
    var shell = try Shell.make(io, .{ .advertisement = failingAdvertisement, .accepted = null, .networks = oneNetwork, .listen = null });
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
    for (0..500) |_| {
        if (shell.read("this").interface.len == 0) break;
        try io.sleep(.fromMilliseconds(10), .awake);
    } else return error.StillAnnouncing;
    shell.stop();

    // and it stays off at the next start, the one network still there
    shell.said.clearRetainingCapacity();
    shell.last_event = 0;
    const opens = discovery_opens.load(.acquire);
    try shell.start();
    defer shell.stop();
    try shell.hear("listening on port ");
    try io.sleep(.fromMilliseconds(100), .awake);
    try testing.expect(!try shell.has("announcing on test0"));
    try testing.expectEqual(@as(usize, 0), shell.read("this").interface.len);
    try testing.expectEqual(opens, discovery_opens.load(.acquire));
}

test "a pairing with a device that says nothing ends, and the next one is taken" {
    const io = testing.io;
    var shell = try Shell.make(io, quiet);
    defer shell.close();
    try shell.start();
    defer shell.stop();
    try shell.hear("listening on port ");
    // read by a pairing's task alone, and none is started yet
    shell.app.shared.outward.open_ms = 60;
    var listener = try Io.net.IpAddress.listen(&.{ .ip4 = .loopback(0) }, io, .{});
    defer listener.deinit(io);
    var line_buffer: [64]u8 = undefined;
    const line = try std.fmt.bufPrint(&line_buffer, "pair 127.0.0.1:{d} 123456", .{listener.socket.address.getPort()});
    for (0..2) |_| {
        try shell.post(line);
        try shell.hear("pairing failed: the device did not open a session within 5 s");
        while (shell.read("pairing").outward) try io.sleep(.fromMilliseconds(1), .awake);
        shell.said.clearRetainingCapacity();
    }
}
