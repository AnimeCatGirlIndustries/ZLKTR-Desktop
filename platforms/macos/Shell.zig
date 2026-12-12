//! The macOS shell's Zig half (docs/spec/shell.md, The macOS shell): the contract every
//! shell meets, and the bridge to the Objective-C that draws. The window, its views and
//! its menus are `main.m`; nothing here or there decides anything of the application's.
//!
//! The bridge's C declarations are `zlktr.h`. The build translates that header and this
//! file is compiled against the translation: the structs are the header's own, and each
//! function exported here is checked, at compile time, to have the type the header
//! declares for it.
//!
//! One application a process: the bridge's functions take no context, so the shell and
//! the application they speak for are held here.
const std = @import("std");
const Io = std.Io;
const app = @import("app");
const platform_network = @import("platform_network");
const c = @import("zlktr_h");

const Shell = @This();
const State = app.State;

io: Io,
data: Io.Dir,
/// The window is built, filled and looked at, and nothing is started: `zlktr --smoke`.
inspect_only: bool,
/// Where the window's picture goes with `--smoke PATH`.
snapshot: ?[:0]const u8,

var application: ?*app.App = null;

pub const InitError = error{ NoHome, DataDirectoryUnusable, BadArguments };

/// `zlktr`, or `zlktr --smoke [PNG]`.
pub fn init(self: *Shell, process: std.process.Init) InitError!void {
    const io = process.io;
    const args = process.minimal.args.toSlice(process.arena.allocator()) catch return error.BadArguments;
    var inspect_only = false;
    var snapshot: ?[:0]const u8 = null;
    if (args.len > 1) {
        if (!std.mem.eql(u8, args[1], "--smoke") or args.len > 3) return error.BadArguments;
        inspect_only = true;
        if (args.len == 3) snapshot = args[2];
    }
    // Looked at only, the application keeps its files where nothing of the person's is.
    const base = process.environ_map.get(if (inspect_only) "TMPDIR" else "HOME") orelse return error.NoHome;
    var path_buffer: [1024]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "{s}/{s}", .{ base, if (inspect_only) "zlktr-smoke" else "Library/Application Support/ZLKTR" }) catch return error.DataDirectoryUnusable;
    const data = Io.Dir.cwd().createDirPathOpen(io, path, .{}) catch return error.DataDirectoryUnusable;
    self.* = .{ .io = io, .data = data, .inspect_only = inspect_only, .snapshot = snapshot };
}

pub fn deinit(self: *Shell) void {
    self.data.close(self.io);
}

/// Why `init` failed, for a person.
pub fn explain(e: InitError) []const u8 {
    return switch (e) {
        error.NoHome => "no home directory is named in the environment",
        error.DataDirectoryUnusable => "~/Library/Application Support/ZLKTR cannot be made or opened",
        error.BadArguments => "usage: zlktr [--smoke [PICTURE.png]]",
    };
}

pub fn host(self: *Shell) app.Host {
    return .{
        .context = self,
        .wake = wake,
        .data = self.data,
        .network = .{ .advertisement = platform_network.advertisement, .accepted = platform_network.accepted, .networks = platform_network.networks, .listen = platform_network.listen },
    };
}

fn wake(_: *anyopaque) void {
    c.zl_shell_wake();
}

/// AppKit's loop, on this thread, until the person quits.
pub fn run(self: *Shell, running: *app.App) u8 {
    application = running;
    defer application = null;
    const status = c.zl_shell_run(self.inspect_only, if (self.snapshot) |path| path.ptr else null);
    return @intCast(std.math.clamp(status, 0, 255));
}

// ---- the bridge: what Objective-C calls

export fn zl_post(line: [*c]const u8, len: usize) [*c]const u8 {
    const running = application orelse return "the application is not running";
    const command = app.Command.parse(line[0..len]) catch |e| return app.Command.explain(e).ptr;
    return if (running.post(command)) null else "the application is busy";
}

export fn zl_read_this(out: [*c]c.ZlThis) bool {
    var this: State.This = undefined;
    _ = (application orelse return false).state.this.read(&this) orelse return false;
    out.* = .{
        .uid = this.uid,
        .name = text(c.ZL_NAME_MOST, this.name.slice()),
        .name_len = this.name.len,
        .port = this.port,
        .ifname = text(c.ZL_INTERFACE_MOST, this.interface.slice()),
        .ifname_len = this.interface.len,
        .address = this.address,
        .discovery = @backingInt(this.discovery),
    };
    return true;
}

export fn zl_read_share(out: [*c]c.ZlShare) bool {
    var share: State.Share = undefined;
    _ = (application orelse return false).state.share.read(&share) orelse return false;
    out.* = .{
        .folder = text(c.ZL_PATH_MOST, share.folder.slice()),
        .folder_len = share.folder.len,
        .library = share.library,
        .connections = share.connections,
    };
    return true;
}

export fn zl_read_pairing(out: [*c]c.ZlPairing) bool {
    var pairing: State.Pairing = undefined;
    _ = (application orelse return false).state.pairing.read(&pairing) orelse return false;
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
    const read = (application orelse return -1).state.devices.read(&devices) orelse return -1;
    for (devices[0..read.len], 0..) |device, i| {
        const kind = @tagName(device.kind);
        out[i] = .{
            .uid = device.uid,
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
    return @intCast(read.len);
}

export fn zl_read_networks(out: [*c]c.ZlNetwork) c_int {
    var networks: [State.networks_most]State.Network = undefined;
    const read = (application orelse return -1).state.networks.read(&networks) orelse return -1;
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
    if (!(application orelse return false).state.events.pop(&event)) return false;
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
    std.debug.assert(c.ZL_INTERFACE_MOST == State.Interface.max);
    std.debug.assert(c.ZL_DEVICES_MOST == State.devices_most);
    std.debug.assert(c.ZL_NETWORKS_MOST == State.networks_most);
    std.debug.assert(c.ZL_EVENT_MOST == State.Event.text_most);
    std.debug.assert(c.ZL_CODE_DIGITS == State.Pairing.digits);
    for (std.meta.tags(@FieldType(State.Device, "kind"))) |kind| std.debug.assert(@tagName(kind).len <= c.ZL_KIND_MOST);
    // Every function exported here has the type the header declares for it.
    for (.{ "zl_post", "zl_read_this", "zl_read_share", "zl_read_pairing", "zl_read_devices", "zl_read_networks", "zl_take_event" }) |name| {
        const here = @TypeOf(@field(Shell, name));
        const declared = @TypeOf(@field(c, name));
        if (here != declared) @compileError(name ++ " is " ++ @typeName(here) ++ " here and " ++ @typeName(declared) ++ " in zlktr.h");
    }
}
