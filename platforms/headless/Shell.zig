//! The shell with no window (docs/spec/shell.md, The headless shell). Commands are read as
//! lines of text on standard input, in the application's own words (`app.Command.parse`),
//! and what the application publishes and says is written as lines on standard output. It
//! has no flags and decides nothing.
//!
//!     event N TEXT           one thing that happened, numbered from 1
//!     this ...               this computer: uid, name, port, interface, address, discovery
//!     unkept TEXT            why nothing set is kept in this run, after `this`, while so
//!     share ...              the library's name in the tree, connections
//!     roots N                then a `root` line each: uid, name, standing, its files found, where it is
//!     files N ...            the audio files found: how many, their order, the first of those
//!                            shown; then a `file` line each, once `rows` asked for some
//!     devices N              then a `device` line each: uid, kind, name, address, heard, paired
//!     networks N             then a `network` line each: the interface's name and its address
//!     pairing ...            this computer's code while one is shown; an outward pairing
//!     refused TEXT           a line that was no command, or one the application could not take
//!
//! `quit`, or the process told to stop, ends it. The end of the input does not: a script
//! may say what it wants and leave the application serving.
const std = @import("std");
const Io = std.Io;
const app = @import("app");
const platform_network = @import("platform_network");

const Shell = @This();
const State = app.State;

/// The environment variable that names the directory the application's files are kept in.
pub const data_variable = "ZLKTR_DATA";

io: Io,
data: Io.Dir,
/// Set by `wake`: something was published or said.
woken: Io.Event = .unset,
/// The generation of each section last written.
seen: Seen = .{},

const Seen = struct {
    this: u32 = 0,
    share: u32 = 0,
    roots: u32 = 0,
    files: u32 = 0,
    devices: u32 = 0,
    networks: u32 = 0,
    pairing: u32 = 0,
};

pub const InitError = error{ NoDataDirectory, DataDirectoryUnusable };

pub fn init(self: *Shell, process: std.process.Init) InitError!void {
    const path = process.environ_map.get(data_variable) orelse return error.NoDataDirectory;
    const data = Io.Dir.cwd().createDirPathOpen(process.io, path, .{}) catch return error.DataDirectoryUnusable;
    self.* = .{ .io = process.io, .data = data };
}

pub fn deinit(self: *Shell) void {
    self.data.close(self.io);
}

/// Why `init` failed, for a person.
pub fn explain(e: InitError) []const u8 {
    return switch (e) {
        error.NoDataDirectory => "set " ++ data_variable ++ " to the directory this computer's settings are kept in",
        error.DataDirectoryUnusable => "the directory " ++ data_variable ++ " names cannot be made or opened",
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

fn wake(context: *anyopaque) void {
    const self: *Shell = @ptrCast(@alignCast(context));
    self.woken.set(self.io);
}

/// The longest line of a command, and the end of a line: `\r` and `\n`.
const line_bytes = app.Command.line_most + 2;

/// Until a `quit` line or a signal to stop. The process's exit status.
pub fn run(self: *Shell, application: *app.App) u8 {
    const io = self.io;
    var out_buffer: [4096]u8 = undefined;
    var out_file: Io.File.Writer = .init(.stdout(), io, &out_buffer);
    var out: app.net.Log = .{ .io = io, .writer = &out_file.interface };
    var in_buffer: [line_bytes]u8 = undefined;
    var in_file = Io.File.stdin().reader(io, &in_buffer);

    const signals = platform_network.Signals.install();
    defer signals.restore();
    const Result = union(enum) { talk: anyerror!void, stop: anyerror!void };
    var results: [2]Result = undefined;
    var tasks: Io.Select(Result) = .init(io, &results);
    defer tasks.cancelDiscard();
    tasks.concurrent(.talk, talk, .{ self, application, &in_file.interface, &out }) catch return 1;
    tasks.concurrent(.stop, platform_network.Signals.wait, .{io}) catch return 1;
    const first = tasks.await() catch return 1;
    const result = switch (first) {
        inline else => |r| r,
    };
    result catch return 1;
    // what was said last is written before the process ends
    self.write(application, &out) catch {};
    return 0;
}

/// Commands read from `input` and what the application publishes and says written to
/// `out`, until a `quit` line.
fn talk(self: *Shell, application: *app.App, input: *Io.Reader, out: *app.net.Log) anyerror!void {
    var written = try self.io.concurrent(writing, .{ self, application, out });
    defer _ = written.cancel(self.io) catch {};
    if (try commands(application, input, out)) return;
    // the input's end is not the shell's: it waits to be cancelled
    while (true) try self.io.sleep(.fromSeconds(3600), .awake);
}

/// Until a `quit` line, true, or the end of the input, false. A read that
/// fails is passed on: a cancellation arrives as one, and swallowing it would leave this
/// task waiting for a second that never comes.
fn commands(application: *app.App, input: *Io.Reader, out: *app.net.Log) anyerror!bool {
    while (true) {
        const line = (input.takeDelimiter('\n') catch |e| switch (e) {
            error.StreamTooLong => {
                try out.print("refused a line longer than the {d} bytes a command may be\n", .{app.Command.line_most});
                _ = input.discardDelimiterInclusive('\n') catch |end| if (end == error.EndOfStream) break else return end;
                continue;
            },
            else => return e,
        }) orelse break;
        const text = std.mem.trim(u8, line, " \t\r");
        if (text.len == 0) continue;
        if (std.mem.eql(u8, text, "quit")) return true;
        // the line as it came, without its end, `\n` or `\r\n`: a folder's path runs to there
        const command = app.Command.parse(if (line[line.len - 1] == '\r') line[0 .. line.len - 1] else line) catch |e| {
            try out.print("refused {s}: {s}\n", .{ text, app.Command.explain(e) });
            continue;
        };
        if (!application.post(command)) try out.print("refused {s}: the application is busy\n", .{text});
    }
    return false;
}

test "a last line that is too long and has no end is refused, and is the end of the input" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const long: [2 * line_bytes]u8 = @splat('x');
    try tmp.dir.writeFile(t.io, .{ .sub_path = "input", .data = &long });
    const file = try tmp.dir.openFile(t.io, "input", .{});
    defer file.close(t.io);
    var buffer: [line_bytes]u8 = undefined;
    var input = file.reader(t.io, &buffer);
    var bytes: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    var out: app.net.Log = .{ .io = t.io, .writer = &writer };
    // no line of it is a command, so the application is not asked
    try t.expect(!try commands(undefined, &input.interface, &out));
    try t.expectEqualStrings(std.fmt.comptimePrint("refused a line longer than the {d} bytes a command may be\n", .{app.Command.line_most}), writer.buffered());
}

fn writing(self: *Shell, application: *app.App, out: *app.net.Log) anyerror!void {
    while (true) {
        try self.woken.wait(self.io);
        self.woken.reset();
        try self.write(application, out);
    }
}

/// Every event not yet written, then each section whose generation moved. A section met
/// mid-write is left for the next wake, which is asked for.
fn write(self: *Shell, application: *app.App, out: *app.net.Log) !void {
    const state = &application.state;
    const seen = &self.seen;
    var event: State.Event = undefined;
    while (state.events.pop(&event)) try out.print("event {d} {s}\n", .{ event.number, event.slice() });

    if (state.this.generation() != seen.this) {
        var this: State.This = undefined;
        if (state.this.read(&this)) |generation| {
            seen.this = generation;
            try out.print("this uid={s} name=\"{s}\" port={d} interface={s} address={d}.{d}.{d}.{d} discovery={s}\n", .{
                &State.uidText(this.uid),                                        this.name.slice(), this.port,
                if (this.interface.len != 0) this.interface.slice() else "none", this.address[0],   this.address[1],
                this.address[2],                                                 this.address[3],   @tagName(this.discovery),
            });
            if (this.unkept.len != 0) try out.print("unkept {s}\n", .{this.unkept.slice()});
        } else self.woken.set(self.io);
    }
    if (state.share.generation() != seen.share) {
        var share: State.Share = undefined;
        if (state.share.read(&share)) |generation| {
            seen.share = generation;
            try out.print("share library={s} connections={d}\n", .{ &share.library, share.connections });
        } else self.woken.set(self.io);
    }
    if (state.roots.generation() != seen.roots) {
        var roots: [State.roots_most]State.Root = undefined;
        if (state.roots.read(&roots)) |read| {
            seen.roots = read.generation;
            try out.print("roots {d}\n", .{read.len});
            for (roots[0..read.len]) |*r| {
                try out.print("root {s} name=\"{s}\" standing={t} files={d} scanning={s} folder=\"{s}\"\n", .{ &State.uidText(r.uid), r.name.slice(), r.standing, r.files, yes(r.scanning), r.folder.slice() });
            }
        } else self.woken.set(self.io);
    }
    if (state.files.generation() != seen.files) {
        var files: State.Files = undefined;
        if (state.files.read(&files)) |generation| {
            seen.files = generation;
            try out.print("files {d} sort={t} down={s} first={d}\n", .{ files.count, files.column, yes(files.down), files.first });
            for (files.rows[0..files.len]) |*f| {
                try out.print("file title=\"{s}\" artist=\"{s}\" album=\"{s}\" tempo={d}.{d:0>6} rating={d} length_ms={d} format={s} rate={d} bits={d} refused={s} file=\"{s}\" folder=\"{s}\"\n", .{
                    f.title.slice(),                                       f.artist.slice(),
                    f.album.slice(),                                       f.tempo_micro_bpm / 1_000_000,
                    f.tempo_micro_bpm % 1_000_000,                         f.rating,
                    f.length_ms orelse 0,                                  if (f.format.len != 0) f.format.slice() else "none",
                    f.rate_hz,                                             f.bits,
                    if (f.refusal.len != 0) f.refusal.slice() else "none", f.file.slice(),
                    f.folder.slice(),
                });
            }
        } else self.woken.set(self.io);
    }
    if (state.devices.generation() != seen.devices) {
        var devices: [State.devices_most]State.Device = undefined;
        if (state.devices.read(&devices)) |read| {
            seen.devices = read.generation;
            try out.print("devices {d}\n", .{read.len});
            for (devices[0..read.len]) |d| {
                try out.print("device {s} kind={s} name=\"{s}\" address={d}.{d}.{d}.{d}:{d} heard={s} paired={s}\n", .{
                    &State.uidText(d.uid), @tagName(d.kind), d.name.slice(),
                    d.address[0],          d.address[1],     d.address[2],
                    d.address[3],          d.port,           yes(d.heard),
                    yes(d.paired),
                });
            }
        } else self.woken.set(self.io);
    }
    if (state.networks.generation() != seen.networks) {
        var networks: [State.networks_most]State.Network = undefined;
        if (state.networks.read(&networks)) |read| {
            seen.networks = read.generation;
            try out.print("networks {d}\n", .{read.len});
            for (networks[0..read.len]) |n| {
                try out.print("network {s} address={d}.{d}.{d}.{d}\n", .{ n.name.slice(), n.address[0], n.address[1], n.address[2], n.address[3] });
            }
        } else self.woken.set(self.io);
    }
    if (state.pairing.generation() != seen.pairing) {
        var pairing: State.Pairing = undefined;
        if (state.pairing.read(&pairing)) |generation| {
            seen.pairing = generation;
            if (pairing.code) |code| {
                try out.print("pairing code={s} seconds={d} tries={d} outward={s}\n", .{ &code, pairing.seconds_left, pairing.tries_left, yes(pairing.outward) });
            } else try out.print("pairing none outward={s}\n", .{yes(pairing.outward)});
        } else self.woken.set(self.io);
    }
}

test "why nothing is kept is written after this computer's line, and nothing of it while what is set is kept" {
    const t = std.testing;
    const io = t.io;
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "", null },
        .{ "nonsense\n", "unkept line 3 of desktop.conf is no setting." },
    }) |case| {
        var data = t.tmpDir(.{});
        defer data.cleanup();
        var buffer: [64]u8 = undefined;
        try data.dir.writeFile(io, .{ .sub_path = "desktop.conf", .data = try std.fmt.bufPrint(&buffer, "uid = 00000000000000d0\nport = 0\n{s}", .{case[0]}) });
        var shell: Shell = .{ .io = io, .data = data.dir };
        const application = try t.allocator.create(app.App);
        defer t.allocator.destroy(application);
        // what it publishes before it runs is enough
        application.init(io, t.allocator, shell.host(), .{ .loopback = true });
        var bytes: [4096]u8 = undefined;
        var writer: Io.Writer = .fixed(&bytes);
        var out: app.net.Log = .{ .io = io, .writer = &writer };
        try shell.write(application, &out);
        const written = writer.buffered();
        const this = std.mem.indexOf(u8, written, "this uid=00000000000000d0 ").?;
        const after = written[std.mem.indexOfScalarPos(u8, written, this, '\n').? + 1 ..];
        if (case[1]) |line| try t.expect(std.mem.startsWith(u8, after, line)) else try t.expect(std.mem.indexOf(u8, written, "unkept") == null);
    }
}

fn yes(is: bool) []const u8 {
    return if (is) "yes" else "no";
}

test "a line posts its command, what is published is written as lines, a line that is no command is refused, and the shell stops while its input is open" {
    const t = std.testing;
    const io = t.io;
    var data = t.tmpDir(.{});
    defer data.cleanup();
    // any free port, on loopback: the test listens on no network
    try data.dir.writeFile(io, .{ .sub_path = "desktop.conf", .data = "uid = 00000000000000d0\nport = 0\n" });
    var shell: Shell = .{ .io = io, .data = data.dir };
    const application = try t.allocator.create(app.App);
    defer t.allocator.destroy(application);
    application.init(io, t.allocator, shell.host(), .{ .loopback = true });
    var owner = try io.concurrent(app.App.run, .{application});
    defer owner.cancel(io) catch {};

    // The input is a stream that stays open, as a terminal's does: the shell is then
    // waiting in a read when it is told to stop.
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    const typing = try listener.socket.address.connect(io, .{ .mode = .stream });
    defer typing.close(io);
    const typed = try listener.accept(io);
    defer typed.close(io);
    var typed_buffer: [line_bytes]u8 = undefined;
    var input = typed.reader(io, &typed_buffer);
    var bytes: [4096]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    var out: app.net.Log = .{ .io = io, .writer = &writer };
    var talking = try io.concurrent(talk, .{ &shell, application, &input.interface, &out });
    var stopped = false;
    defer if (!stopped) {
        _ = talking.cancel(io) catch {};
    };
    try typing.socket.send(io, &listener.socket.address, "name Booth\n\nserve --root x\npair nowhere 123456\nadd /Music/A \nadd /Music/not there\r\nshow_code\nsort tempo down\n");

    // a line longer than any command is refused whole: what follows its first bytes is not
    // read as a command, and the next line is
    const long: [line_bytes + 100]u8 = @splat('x');
    try typing.socket.send(io, &listener.socket.address, &long);
    try typing.socket.send(io, &listener.socket.address, " \nport nowhere\n");
    // and the longest there is reaches the application
    const fetch = "fetch ffff:ffff:ffff:ffff:ffff:ffff:255.255.255.255:65535 ";
    const longest: [app.Command.line_most]u8 = (fetch ++ @as([app.Command.line_most - fetch.len]u8, @splat('p'))).*;
    try typing.socket.send(io, &listener.socket.address, &longest);
    try typing.socket.send(io, &listener.socket.address, "\r\n");
    const refused_long = std.fmt.comptimePrint("refused a line longer than the {d} bytes a command may be\n", .{app.Command.line_most});

    const wanted = [_][]const u8{
        refused_long,
        "refused port nowhere: ",
        " fetch refused: that device is not known",
        "event 1 listening on port ",
        " name=\"Booth\" ",
        " connections=0\n",
        "roots 0\n",
        "files 0 sort=tempo down=yes first=0\n",
        "devices 0\n",
        "refused serve --root x: no such command\n",
        "refused pair nowhere 123456: something given is not what it takes\n",
        "refused add /Music/A: a folder whose path begins or ends with a space",
        // a line may end as Windows ends one: its `\r` is none of the folder's path
        " cannot add: FileNotFound, /Music/not there\n",
        " shown: a minute, 3 tries\n",
        "pairing code=",
    };
    for (0..500) |_| {
        try out.mutex.lock(io);
        const all = for (wanted) |text| {
            if (std.mem.indexOf(u8, writer.buffered(), text) == null) break false;
        } else true;
        out.mutex.unlock(io);
        if (all) break;
        try io.sleep(.fromMilliseconds(10), .awake);
    } else {
        std.debug.print("written:\n{s}", .{writer.buffered()});
        return error.NotWritten;
    }

    {
        try out.mutex.lock(io);
        defer out.mutex.unlock(io);
        try t.expect(std.mem.indexOf(u8, writer.buffered(), "refused x") == null);
    }

    // this computer's uid is written as Core writes one: sixteen digits, lower case
    {
        try out.mutex.lock(io);
        defer out.mutex.unlock(io);
        const written = writer.buffered();
        const key = "this uid=";
        const at = std.mem.indexOf(u8, written, key).? + key.len;
        const uid = written[at..][0..16];
        for (uid) |c| try std.testing.expect(std.ascii.isDigit(c) or (c >= 'a' and c <= 'f'));
        try std.testing.expectEqual(@as(u8, ' '), written[at + 16]);
    }

    // Told to stop while it waits for a line, it stops: the cancelled read ends the task.
    stopped = true;
    if (talking.cancel(io)) |_| return error.TalkEndedUnasked else |_| {}
}
