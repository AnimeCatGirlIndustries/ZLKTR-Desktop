//! The application as a library for the macOS program (docs/spec/shell.md, The macOS
//! shell): `libzlktr.a`, which the Xcode project beside this file links. The program is
//! Swift and owns the process; this starts the application for it, takes its commands and
//! copies out what the application publishes and says. Nothing here or there decides
//! anything of the application's.
//!
//! The C declarations are `zlktr.h`. The build translates that header and this file is
//! compiled against the translation: the structs are the header's own, and each function
//! exported here is checked, at compile time, to have the type the header declares for it.
//!
//! One application a process: the functions take no context, so the application they
//! speak for is held here.
const std = @import("std");
const Io = std.Io;
const app = @import("app");
const platform_network = @import("platform_network");
const c = @import("zlktr_h");

const Bridge = @This();
const State = app.State;
const gpa = std.heap.c_allocator;

/// The application and everything it runs on, placed once by `zl_open`.
const Running = struct {
    threaded: Io.Threaded,
    data: Io.Dir,
    log_buffer: [1024]u8,
    log_file: Io.File.Writer,
    log: app.net.Log,
    application: app.App,
    owner: Io.Future(Io.Cancelable!void),
    wake: *const fn () callconv(.c) void,
    /// `zl_close` gave up waiting for the application, which wakes nobody from then on. The
    /// lock is held across a wake, so none is under way once this is set.
    waking: Io.Mutex,
    given_up: bool,

    fn woke(context: *anyopaque) void {
        const self: *Running = @ptrCast(@alignCast(context));
        const io = self.threaded.io();
        self.waking.lockUncancelable(io);
        defer self.waking.unlock(io);
        if (!self.given_up) self.wake();
    }
};

var running: ?*Running = null;
/// An application given up may still write its files: no other is opened beside it.
var given_up = false;

export fn zl_open(data: [*c]const u8, len: usize, loopback: bool, wake: c.ZlWake) [*c]const u8 {
    if (running != null) return "the application is already open";
    if (given_up) return "the application before it has not ended";
    const self = gpa.create(Running) catch return "no memory for the application";
    self.threaded = .init(gpa, .{});
    const io = self.threaded.io();
    self.data = Io.Dir.cwd().createDirPathOpen(io, data[0..len], .{}) catch {
        self.threaded.deinit();
        gpa.destroy(self);
        return "the directory for the application's files cannot be made or opened";
    };
    // The trace's lines, on the process's standard error.
    self.log_file = .initStreaming(.stderr(), io, &self.log_buffer);
    self.log = .{ .io = io, .writer = &self.log_file.interface };
    self.wake = wake.?;
    self.waking = .init;
    self.given_up = false;
    self.application.init(io, gpa, .{
        .context = self,
        .wake = Running.woke,
        .data = self.data,
        .network = .{ .advertisement = platform_network.advertisement, .accepted = platform_network.accepted, .networks = platform_network.networks, .listen = platform_network.listen },
    }, .{ .loopback = loopback, .trace = &self.log, .tracing = std.c.getenv("ZLKTR_TRACE") != null });
    self.owner = io.concurrent(app.App.run, .{&self.application}) catch {
        self.data.close(io);
        self.threaded.deinit();
        gpa.destroy(self);
        return "no thread for the application";
    };
    running = self;
    return null;
}

export fn zl_close() void {
    const self = running orelse return;
    running = null;
    const io = self.threaded.io();
    // The owner stops what it started and waits for it before its task ends.
    if (self.application.end(&self.owner, app.App.stop_most)) |what| {
        given_up = true;
        self.waking.lockUncancelable(io);
        self.given_up = true;
        self.waking.unlock(io);
        self.log.print("zlktr: ended without waiting longer for {s}\n", .{what}) catch {};
        // the task that waits still uses all of this, so it stays until the process ends
        return;
    }
    self.data.close(io);
    self.threaded.deinit();
    gpa.destroy(self);
}

fn application() ?*app.App {
    return if (running) |self| &self.application else null;
}

// ---- commands, published state and events

export fn zl_post(line: [*c]const u8, len: usize) [*c]const u8 {
    const open = application() orelse return "the application is not running";
    const command = app.Command.parse(line[0..len]) catch |e| return app.Command.explain(e).ptr;
    return if (open.post(command)) null else "the application is busy";
}

export fn zl_read_this(out: [*c]c.ZlThis) bool {
    var this: State.This = undefined;
    _ = (application() orelse return false).state.this.read(&this) orelse return false;
    out.* = .{
        .uid = State.uidText(this.uid),
        .name = text(c.ZL_NAME_MOST, this.name.slice()),
        .name_len = this.name.len,
        .port = this.port,
        .ifname = text(c.ZL_INTERFACE_MOST, this.interface.slice()),
        .ifname_len = this.interface.len,
        .address = this.address,
        .discovery = @backingInt(this.discovery),
        .unkept = text(c.ZL_UNKEPT_MOST, this.unkept.slice()),
        .unkept_len = this.unkept.len,
    };
    return true;
}

export fn zl_read_connections(out: [*c]u8) bool {
    var share: State.Share = undefined;
    _ = (application() orelse return false).state.share.read(&share) orelse return false;
    out.* = share.connections;
    return true;
}

export fn zl_read_roots(out: [*c]c.ZlRoot) c_int {
    var roots: [State.roots_most]State.Root = undefined;
    const read = (application() orelse return -1).state.roots.read(&roots) orelse return -1;
    for (roots[0..read.len], 0..) |*root, i| out[i] = .{
        .uid = State.uidText(root.uid),
        .name = text(c.ZL_ROOT_NAME_MOST, root.name.slice()),
        .name_len = root.name.len,
        .folder = text(c.ZL_PATH_MOST, root.folder.slice()),
        .folder_len = root.folder.len,
        .standing = @backingInt(root.standing),
        .files = root.files,
        .scanning = root.scanning,
    };
    return @intCast(read.len);
}

export fn zl_read_files(out: [*c]c.ZlFiles, rows: [*c]c.ZlFile) bool {
    var files: State.Files = undefined;
    _ = (application() orelse return false).state.files.read(&files) orelse return false;
    out.* = .{ .count = files.count, .first = files.first, .len = files.len, .column = @backingInt(files.column), .down = files.down };
    for (files.rows[0..files.len], 0..) |*file, i| rows[i] = .{
        .title = text(c.ZL_SHOWN_MOST, file.title.slice()),
        .title_len = file.title.len,
        .artist = text(c.ZL_SHOWN_MOST, file.artist.slice()),
        .artist_len = file.artist.len,
        .album = text(c.ZL_SHOWN_MOST, file.album.slice()),
        .album_len = file.album.len,
        .file = text(c.ZL_SHOWN_MOST, file.file.slice()),
        .file_len = file.file.len,
        .folder = text(c.ZL_SHOWN_MOST, file.folder.slice()),
        .folder_len = file.folder.len,
        .refusal = text(c.ZL_REFUSAL_MOST, file.refusal.slice()),
        .refusal_len = file.refusal.len,
        .format = text(c.ZL_FORMAT_MOST, file.format.slice()),
        .format_len = file.format.len,
        .tempo_micro_bpm = file.tempo_micro_bpm,
        .rate_hz = file.rate_hz,
        .length_ms = file.length_ms orelse 0,
        .bits = file.bits,
        .rating = file.rating,
    };
    return true;
}

export fn zl_read_pairing(out: [*c]c.ZlPairing) bool {
    var pairing: State.Pairing = undefined;
    _ = (application() orelse return false).state.pairing.read(&pairing) orelse return false;
    out.* = .{
        .showing = pairing.code != null,
        .code = pairing.code orelse @splat('0'),
        .seconds_left = pairing.seconds_left,
        .tries_left = pairing.tries_left,
        .outward = pairing.outward,
    };
    return true;
}

export fn zl_read_devices(out: [*c]c.ZlDevice) c_int {
    var devices: [State.devices_most]State.Device = undefined;
    const read = (application() orelse return -1).state.devices.read(&devices) orelse return -1;
    for (devices[0..read.len], 0..) |*device, i| out[i] = deviceOf(device);
    return @intCast(read.len);
}

fn deviceOf(device: *const State.Device) c.ZlDevice {
    const kind = @tagName(device.kind);
    return .{
        .uid = State.uidText(device.uid),
        .kind = text(c.ZL_KIND_MOST, kind),
        .kind_len = @intCast(kind.len),
        .name = text(c.ZL_NAME_MOST, device.name.slice()),
        .name_len = device.name.len,
        .address = device.address,
        .port = device.port,
        .heard = device.heard,
        .paired = device.paired,
    };
}

export fn zl_read_networks(out: [*c]c.ZlNetwork) c_int {
    var networks: [State.networks_most]State.Network = undefined;
    const read = (application() orelse return -1).state.networks.read(&networks) orelse return -1;
    for (networks[0..read.len], 0..) |network, i| {
        out[i] = .{
            .name = text(c.ZL_INTERFACE_MOST, network.name.slice()),
            .name_len = network.name.len,
            .address = network.address,
        };
    }
    return @intCast(read.len);
}

export fn zl_take_event(out: [*c]c.ZlEvent) bool {
    var event: State.Event = undefined;
    if (!(application() orelse return false).state.events.pop(&event)) return false;
    out.* = .{ .number = event.number, .len = event.len, .text = event.text };
    return true;
}

fn text(comptime most: usize, bytes: []const u8) [most]u8 {
    var made: [most]u8 = @splat(0);
    @memcpy(made[0..bytes.len], bytes);
    return made;
}

comptime {
    // The header's sizes are the application's.
    std.debug.assert(c.ZL_NAME_MOST == State.Name.max);
    std.debug.assert(c.ZL_PATH_MOST == State.Path.max);
    std.debug.assert(c.ZL_UNKEPT_MOST == State.Unkept.max);
    std.debug.assert(c.ZL_INTERFACE_MOST == State.Interface.max);
    std.debug.assert(c.ZL_ROOT_NAME_MOST == State.RootName.max);
    std.debug.assert(c.ZL_ROOTS_MOST == State.roots_most);
    std.debug.assert(c.ZL_DEVICES_MOST == State.devices_most);
    std.debug.assert(c.ZL_NETWORKS_MOST == State.networks_most);
    std.debug.assert(c.ZL_EVENT_MOST == State.Event.text_most);
    std.debug.assert(c.ZL_CODE_DIGITS == State.Pairing.digits);
    std.debug.assert(c.ZL_SHOWN_MOST == State.Files.Shown.max);
    std.debug.assert(c.ZL_REFUSAL_MOST == @FieldType(State.File, "refusal").max);
    std.debug.assert(c.ZL_FORMAT_MOST == @FieldType(State.File, "format").max);
    std.debug.assert(c.ZL_WINDOW_MOST == State.Files.window_most);
    std.debug.assert(c.ZL_UID_DIGITS == @typeInfo(@TypeOf(State.uidText(0))).array.len);
    for (std.meta.tags(@FieldType(State.Device, "kind"))) |kind| std.debug.assert(@tagName(kind).len <= c.ZL_KIND_MOST);
    // Every function exported here has the type the header declares for it.
    for (.{ "zl_open", "zl_close", "zl_post", "zl_read_this", "zl_read_connections", "zl_read_roots", "zl_read_files", "zl_read_pairing", "zl_read_devices", "zl_read_networks", "zl_take_event" }) |name| {
        const here = @TypeOf(@field(Bridge, name));
        const declared = @TypeOf(@field(c, name));
        if (here != declared) @compileError(name ++ " is " ++ @typeName(here) ++ " here and " ++ @typeName(declared) ++ " in zlktr.h");
    }
}

test "a device crosses with its uid as a command names it, whatever its first digits" {
    const t = std.testing;
    const device = deviceOf(&.{ .uid = 0xa7, .kind = .deck, .name = State.Name.of("Booth").?, .port = 5640, .heard = true });
    try t.expectEqualStrings("00000000000000a7", &device.uid);
    try t.expectEqualStrings("deck", device.kind[0..device.kind_len]);
    try t.expectEqualStrings("Booth", device.name[0..device.name_len]);
    try t.expectEqual(5640, device.port);
    try t.expect(device.heard and !device.paired);
}

test "the application is opened, asked, read and closed, and opened again with what it kept" {
    const t = std.testing;
    const io = t.io;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    // any free port and no discovery: the test listens on loopback and announces nowhere
    try tmp.dir.writeFile(io, .{ .sub_path = "desktop.conf", .data = "uid = 00000000000000d0\nport = 0\ninterface =\n" });
    var path_buffer: [State.Path.max]u8 = undefined;
    const path = path_buffer[0..try tmp.dir.realPath(io, &path_buffer)];

    const Woken = struct {
        var times: std.atomic.Value(u32) = .init(0);
        fn wake() callconv(.c) void {
            _ = times.fetchAdd(1, .monotonic);
        }
    };

    // a directory that cannot be made, under a file: said, and nothing is left open
    var under_file_buffer: [State.Path.max + 16]u8 = undefined;
    const under_file = try std.fmt.bufPrint(&under_file_buffer, "{s}/desktop.conf/x", .{path});
    try t.expectEqualStrings("the directory for the application's files cannot be made or opened", std.mem.span(zl_open(under_file.ptr, under_file.len, true, Woken.wake)));

    try t.expect(zl_open(path.ptr, path.len, true, Woken.wake) == null);
    try t.expectEqualStrings("the application is already open", std.mem.span(zl_open(path.ptr, path.len, true, Woken.wake)));
    var this: c.ZlThis = undefined;
    while (!zl_read_this(&this) or this.port == 0) try io.sleep(.fromMilliseconds(1), .awake);
    const uid = this.uid;
    var published: State.This = undefined;
    while (application().?.state.this.read(&published) == null) try io.sleep(.fromMilliseconds(1), .awake);
    try t.expect(published.uid != 0);
    try t.expectEqualStrings(&State.uidText(published.uid), &uid);

    try t.expectEqualStrings("no such command", std.mem.span(zl_post("dance", 5)));
    try t.expect(zl_post("name Booth", 10) == null);
    while (!zl_read_this(&this) or this.name_len != 5) try io.sleep(.fromMilliseconds(1), .awake);
    try t.expectEqualStrings("Booth", this.name[0..this.name_len]);
    try t.expect(Woken.times.load(.monotonic) != 0);
    var event: c.ZlEvent = undefined;
    try t.expect(zl_take_event(&event));
    try t.expectEqual(1, event.number);

    zl_close();
    // nothing started by the application outlives the call: no wake follows it
    const woken = Woken.times.load(.monotonic);
    try io.sleep(.fromMilliseconds(20), .awake);
    try t.expectEqual(woken, Woken.times.load(.monotonic));
    try t.expect(!zl_read_this(&this));
    try t.expectEqualStrings("the application is not running", std.mem.span(zl_post("show_code", 9)));

    try t.expect(zl_open(path.ptr, path.len, true, Woken.wake) == null);
    while (!zl_read_this(&this)) try io.sleep(.fromMilliseconds(1), .awake);
    try t.expectEqualStrings(&uid, &this.uid);
    try t.expectEqualStrings("Booth", this.name[0..this.name_len]);
    zl_close();
    zl_close();
}
