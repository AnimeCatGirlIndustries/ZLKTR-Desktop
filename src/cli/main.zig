//! `zlktr`: the desktop's command-line program. Every target, no window.
//!
//!     zlktr serve --root DIR [--port N] [--listen-any --i-know-it-is-unsealed] [--code NNNNNN] [--trace]
//!                                                   serve DIR read-only as /lib/<uid>/audio
//!         [--advertise INTERFACE_OR_LOCAL_IPV4] [--name NAME]
//!         [--pair PEER:PORT [--pair-code NNNNNN]]
//! serve pairs with the controller using its own server identity, keeps the shared key
//! in memory, and announces that identity so the controller can connect back.
//!
//! serve's --code fixes the code it shows, so a test can be given it before it connects:
//! every code issued (at a Tauth that finds none live, again once one lapses) is those six
//! digits. Development only: a code known in advance is no secret.
//!     zlktr fake-deck [--port N] [--trace]          a stand-in controller on 127.0.0.1
//!     zlktr probe <addr:port> [CODE]                 pair, attach, list /, read device, list lib
//!     zlktr ls    <addr:port> [path] [CODE]
//!     zlktr cat   <addr:port> <path> [CODE]
//!
//! CODE is one of:
//!     --code NNNNNN          the code the device shows
//!     --code-command CMD     a shell command that prints it, run after Tauth (the code
//!                            may be issued only then); run once before Tauth too, and
//!                            polled up to 2 s for a new answer, so a spent code is not taken
//!     (neither)              asked for on standard input, after Tauth
//!
//! --msize N asks for N bytes at Tversion (a deck asks 65536).
//!
//! A pairing key lives in memory only and a code is spent once accepted, so each
//! invocation pairs anew. Connections are unsealed: development only, until the seal exists.
const std = @import("std");
const Io = std.Io;
const app = @import("app");
const core = @import("zlktr_core");
const platform_network = @import("platform_network");

const Remote = app.net.Remote;
const FakeDeck = app.net.FakeDeck;

const usage =
    \\usage:
    \\  zlktr serve --root DIR [--port N] [--listen-any --i-know-it-is-unsealed] [--code NNNNNN] [--trace]
    \\      [--advertise INTERFACE_OR_LOCAL_IPV4] [--name NAME] [--pair PEER:PORT [--pair-code NNNNNN]]
    \\  zlktr fake-deck [--port N] [--trace]
    \\  zlktr probe <addr:port> [--code NNNNNN | --code-command CMD]
    \\  zlktr ls    <addr:port> [path] [--code NNNNNN | --code-command CMD]
    \\  zlktr cat   <addr:port> <path> [--code NNNNNN | --code-command CMD]
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    var out_buffer: [4096]u8 = undefined;
    var out_file: Io.File.Writer = .init(.stdout(), io, &out_buffer);
    const out = &out_file.interface;
    var err_buffer: [1024]u8 = undefined;
    var err_file: Io.File.Writer = .init(.stderr(), io, &err_buffer);
    const err = &err_file.interface;
    defer out.flush() catch {};
    defer err.flush() catch {};

    if (args.len < 2) {
        try err.writeAll(usage);
        return 2;
    }
    const command = args[1];
    var positional: std.ArrayList([]const u8) = .empty;
    var code: CodeSource = .prompt;
    var port: u16 = 5640;
    var trace = false;
    var listen_any = false;
    var unsealed_ok = false;
    var root: ?[]const u8 = null;
    var msize: ?u32 = null;
    var advertise: ?[]const u8 = null;
    var display_name: []const u8 = "zlktr desktop";
    var peer: ?[]const u8 = null;
    var peer_code: ?[]const u8 = null;
    var i: usize = 2;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--code") and i + 1 < args.len) {
            i += 1;
            code = .{ .given = args[i] };
        } else if (std.mem.eql(u8, a, "--code-command") and i + 1 < args.len) {
            i += 1;
            code = .{ .command = args[i] };
        } else if (std.mem.eql(u8, a, "--port") and i + 1 < args.len) {
            i += 1;
            port = std.fmt.parseInt(u16, args[i], 10) catch {
                try err.print("zlktr: --port wants a number, not {s}\n", .{args[i]});
                return 2;
            };
        } else if (std.mem.eql(u8, a, "--root") and i + 1 < args.len) {
            i += 1;
            root = args[i];
        } else if (std.mem.eql(u8, a, "--msize") and i + 1 < args.len) {
            i += 1;
            msize = std.fmt.parseInt(u32, args[i], 10) catch {
                try err.print("zlktr: --msize wants a number, not {s}\n", .{args[i]});
                return 2;
            };
        } else if (std.mem.eql(u8, a, "--listen-any")) {
            listen_any = true;
        } else if (std.mem.eql(u8, a, "--i-know-it-is-unsealed")) {
            unsealed_ok = true;
        } else if (std.mem.eql(u8, a, "--trace")) {
            trace = true;
        } else if (std.mem.eql(u8, a, "--advertise") and i + 1 < args.len) {
            i += 1;
            advertise = args[i];
        } else if (std.mem.eql(u8, a, "--name") and i + 1 < args.len) {
            i += 1;
            display_name = args[i];
        } else if (std.mem.eql(u8, a, "--pair") and i + 1 < args.len) {
            i += 1;
            peer = args[i];
        } else if (std.mem.eql(u8, a, "--pair-code") and i + 1 < args.len) {
            i += 1;
            peer_code = args[i];
        } else try positional.append(arena, a);
    }

    if (std.mem.eql(u8, command, "serve")) {
        if (positional.items.len != 0 or (peer_code != null and peer == null)) {
            try err.writeAll("zlktr: unknown serve argument, missing option value, or --pair-code without --pair\n");
            return 2;
        }
        if (!app.net.Advertisement.validName(display_name)) {
            try err.writeAll("zlktr: --name wants 1 to 32 UTF-8 bytes with no control characters\n");
            return 2;
        }
        if (advertise != null and !listen_any) {
            try err.writeAll("zlktr: --advertise needs --listen-any and --i-know-it-is-unsealed\n");
            return 2;
        }
        const dir = root orelse {
            try err.writeAll("zlktr: serve wants --root DIR\n");
            return 2;
        };
        if (listen_any and !unsealed_ok) {
            // until the seal exists (core plan step 15), everything served crosses the
            // network in the clear, pairing or not
            try err.writeAll("zlktr: --listen-any would serve this folder UNSEALED to the whole network, readable by anyone on it. Add --i-know-it-is-unsealed to do it anyway (development only)\n");
            return 2;
        }
        var code_random: ?u64 = null;
        switch (code) {
            .prompt => {},
            .given => |digits| {
                code_random = fixedCode(digits) orelse {
                    try err.print("zlktr: serve's --code wants {d} decimal digits, not {s}\n", .{ code_digits, digits });
                    return 2;
                };
                try err.print("zlktr serve: every pairing code is {s}, fixed by --code: development only\n", .{digits});
            },
            .command => {
                try err.writeAll("zlktr: serve takes --code NNNNNN, not --code-command\n");
                return 2;
            },
        }
        var advertisement: ?app.net.Discovery.Options = null;
        if (advertise) |text| {
            advertisement = platform_network.advertisement(io, text) catch |e| {
                try err.print("zlktr: --advertise wants an interface name or its assigned local IPv4 address: {s}\n", .{@errorName(e)});
                return 2;
            };
        }
        var pair_options: ?app.net.Serve.PairOptions = null;
        var peer_code_buffer: [6]u8 = undefined;
        if (peer) |where| {
            const address = peerAddress(io, where) catch {
                try err.writeAll("zlktr: --pair wants an address and port, for example 192.0.2.30:564\n");
                return 2;
            };
            const digits = if (peer_code) |given| given else blk: {
                try out.writeAll("Choose NETWORK > PAIR on the controller, then enter its six-digit code: ");
                try out.flush();
                var input_buffer: [64]u8 = undefined;
                var input = Io.File.stdin().reader(io, &input_buffer);
                const line = (input.interface.takeDelimiter('\n') catch null) orelse {
                    try err.writeAll("zlktr: no controller pairing code was given\n");
                    return 2;
                };
                const trimmed = std.mem.trim(u8, line, " \t\r");
                if (fixedCode(trimmed) == null) {
                    try err.writeAll("zlktr: the controller pairing code must contain six digits\n");
                    return 2;
                }
                @memcpy(&peer_code_buffer, trimmed);
                break :blk &peer_code_buffer;
            };
            if (fixedCode(digits) == null) {
                try err.writeAll("zlktr: --pair-code wants six decimal digits\n");
                return 2;
            }
            pair_options = .{ .address = address, .code = digits };
        }
        serveWithSignals(io, init.gpa, .{
            .root = dir,
            .port = port,
            .listen_any = listen_any,
            .trace = trace,
            .code_random = code_random,
            .name = display_name,
            .pair = pair_options,
            .advertise = advertisement,
            .accepted = platform_network.accepted,
        }, out, err) catch |e| {
            if (e == error.NoRoot) {
                try err.print("zlktr: cannot open {s}\n", .{dir});
                return 1;
            }
            try err.print("zlktr serve: {s}\n", .{@errorName(e)});
            return 1;
        };
        return 0;
    }

    if (std.mem.eql(u8, command, "fake-deck")) {
        try FakeDeck.serve(io, init.gpa, .{ .port = port, .trace = trace }, err);
        return 0;
    }

    const known = std.mem.eql(u8, command, "probe") or std.mem.eql(u8, command, "ls") or std.mem.eql(u8, command, "cat");
    if (!known or positional.items.len < 1 or (std.mem.eql(u8, command, "cat") and positional.items.len < 2)) {
        try err.writeAll(usage);
        return 2;
    }

    var session: Session = .{};
    defer session.close();
    session.open(io, init.gpa, positional.items[0], code, msize, out, err) catch |e| {
        try err.print("zlktr: {s}\n", .{describe(e, &session)});
        return 1;
    };

    const result = if (std.mem.eql(u8, command, "probe"))
        probe(&session, arena, out)
    else if (std.mem.eql(u8, command, "ls"))
        list(&session, arena, if (positional.items.len > 1) positional.items[1] else "", out)
    else
        cat(&session, arena, positional.items[1], out);
    result catch |e| {
        try err.print("zlktr: {s}\n", .{describe(e, &session)});
        return 1;
    };
    return 0;
}

fn peerAddress(io: Io, text: []const u8) !Io.net.IpAddress {
    const colon = std.mem.lastIndexOfScalar(u8, text, ':') orelse return error.BadAddress;
    const port = std.fmt.parseInt(u16, text[colon + 1 ..], 10) catch return error.BadAddress;
    if (port == 0) return error.BadAddress;
    return Io.net.IpAddress.resolve(io, text[0..colon], port);
}

fn serveWithSignals(io: Io, gpa: std.mem.Allocator, options: app.net.Serve.Options, out: *Io.Writer, log: *Io.Writer) !void {
    const signals = platform_network.Signals.install();
    defer signals.restore();
    const Result = union(enum) { server: anyerror!void, stop: anyerror!void };
    var results: [2]Result = undefined;
    var tasks: Io.Select(Result) = .init(io, &results);
    defer tasks.cancelDiscard();
    try tasks.concurrent(.server, app.net.Serve.serve, .{ io, gpa, options, out, log });
    try tasks.concurrent(.stop, platform_network.Signals.wait, .{io});
    switch (try tasks.await()) {
        .server => |result| try result,
        .stop => |result| try result,
    }
}

/// A paired, attached connection to one device: core's client link, driven from here.
const Session = struct {
    remote: ?Remote = null,
    /// The code the proof points to: written before the device's challenge is answered.
    typed: [code_digits]u8 = @splat('0'),
    /// How the code is had, and why it could not be.
    code: struct {
        io: Io = undefined,
        gpa: std.mem.Allocator = undefined,
        source: CodeSource = .prompt,
        before: ?[code_digits]u8 = null,
        out: *Io.Writer = undefined,
        failed: anyerror = error.NoCode,
    } = .{},

    fn open(self: *Session, io: Io, gpa: std.mem.Allocator, where: []const u8, source: CodeSource, msize: ?u32, out: *Io.Writer, err: *Io.Writer) !void {
        const colon = std.mem.lastIndexOfScalar(u8, where, ':') orelse return error.BadAddress;
        const port = std.fmt.parseInt(u16, where[colon + 1 ..], 10) catch return error.BadAddress;
        const address = Io.net.IpAddress.resolve(io, where[0..colon], port) catch return error.BadAddress;
        const stream = try address.connect(io, .{ .mode = .stream });
        self.remote = Remote.init(io, gpa, stream) catch |e| {
            stream.close(io);
            return e;
        };
        const remote = &self.remote.?;

        var uid_bits: [8]u8 = undefined;
        io.random(&uid_bits);
        const me: core.ids.Uid = .from(std.mem.readInt(u64, &uid_bits, .little));

        self.code = .{ .io = io, .gpa = gpa, .source = source, .out = out };
        switch (source) {
            .given => |c| {
                if (c.len != code_digits) return error.NotACode;
                @memcpy(&self.typed, c);
            },
            // a command's answer before Tauth, so the code issued at Tauth is told from an older one
            .command => |cmd| {
                var before: [code_digits]u8 = undefined;
                if (try runForCode(io, gpa, cmd, &before)) |_| self.code.before = before;
            },
            .prompt => {},
        }

        var random: core.ninep.pairing.Random = undefined;
        io.random(&random);
        const asked = @min(msize orelse Remote.msize, Remote.msize);
        const session = remote.open(me, "", .{ .code = &self.typed }, random, asked, .{ .context = self, .call = challenged }) catch |e| return switch (e) {
            error.NoCode => self.code.failed,
            else => e,
        };
        try err.print("zlktr: connected to {s}, msize {d}, UNSEALED (development only)\n", .{ where, session.msize });
        try err.print("zlktr: paired and attached as {s}\n", .{&Remote.uname(me)});
        try err.flush();
    }

    /// The device has taken the Tauth: a code it issues only then is shown now.
    fn challenged(context: *anyopaque) bool {
        const self: *Session = @ptrCast(@alignCast(context));
        self.obtain() catch |e| {
            self.code.failed = e;
            return false;
        };
        return true;
    }

    fn obtain(self: *Session) !void {
        const io = self.code.io;
        switch (self.code.source) {
            .given => {},
            .command => |cmd| {
                // up to 2 s for a new code; then the latest, which may be one shown before
                // Tauth and still live
                var found = false;
                var tries: u32 = 0;
                while (tries < 10) : (tries += 1) {
                    var latest: [code_digits]u8 = undefined;
                    if (try runForCode(io, self.code.gpa, cmd, &latest)) |_| {
                        self.typed = latest;
                        found = true;
                        if (self.code.before == null or !std.mem.eql(u8, &latest, &self.code.before.?)) return;
                    }
                    try io.sleep(.fromMilliseconds(200), .awake);
                }
                if (!found) return error.NoCode;
            },
            .prompt => {
                const out = self.code.out;
                try out.writeAll("pairing code shown on the device: ");
                try out.flush();
                var in_buffer: [64]u8 = undefined;
                var stdin = Io.File.stdin().reader(io, &in_buffer);
                const line = (stdin.interface.takeDelimiter('\n') catch return error.NoCode) orelse return error.NoCode;
                const trimmed = std.mem.trim(u8, line, " \t\r");
                if (trimmed.len != code_digits) return error.NotACode;
                @memcpy(&self.typed, trimmed);
            },
        }
    }

    fn close(self: *Session) void {
        if (self.remote) |*remote| remote.deinit();
    }
};

const CodeSource = union(enum) { prompt, given: []const u8, command: []const u8 };

/// Runs `cmd` through /bin/sh and takes the last run of six digits in what it prints.
fn runForCode(io: Io, gpa: std.mem.Allocator, cmd: []const u8, into: []u8) !?[]const u8 {
    const result = std.process.run(gpa, io, .{ .argv = &.{ "/bin/sh", "-c", cmd } }) catch return error.CodeCommandFailed;
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    const text = result.stdout;
    var found: ?usize = null;
    var run: usize = 0;
    for (text, 0..) |c, at| {
        if (c >= '0' and c <= '9') {
            run += 1;
            if (run == 6 and (at + 1 == text.len or text[at + 1] < '0' or text[at + 1] > '9')) found = at + 1 - 6;
        } else run = 0;
    }
    const start = found orelse return null;
    @memcpy(into[0..6], text[start..][0..6]);
    return into[0..6];
}

fn list(s: *Session, arena: std.mem.Allocator, path: []const u8, out: *Io.Writer) !void {
    const bytes = try s.remote.?.readPath(path, arena);
    var at: usize = 0;
    while (try core.listing.next(bytes, &at)) |e| {
        try out.print("{s}{s}\t{d}\n", .{ e.name, if (e.directory) "/" else "", e.bytes });
    }
}

fn cat(s: *Session, arena: std.mem.Allocator, path: []const u8, out: *Io.Writer) !void {
    try out.writeAll(try s.remote.?.readPath(path, arena));
}

fn probe(s: *Session, arena: std.mem.Allocator, out: *Io.Writer) !void {
    try out.writeAll("== /\n");
    try list(s, arena, "", out);
    try out.writeAll("== /device\n");
    try cat(s, arena, "device", out);
    try out.writeAll("== /lib\n");
    try list(s, arena, "lib", out);
}

fn describe(e: anyerror, s: *const Session) []const u8 {
    return switch (e) {
        error.Refused => if (s.remote) |r| (if (r.refused) |why| why.word() else "refused, in a word this build does not know") else "refused",
        error.Ended => if (s.remote) |r| (if (r.ended) |why| ended(why) else "the session ended") else "the session ended",
        error.BadAddress => "the address must be <ipv4 or ipv6>:<port>",
        error.NoCode => "no pairing code was given (or the code command never printed a new one)",
        error.CodeCommandFailed => "the code command could not be run",
        error.NotACode => "a pairing code is six digits",
        error.ConnectionRefused => "connection refused: is the device serving on that port?",
        error.Closed => "the device closed the connection",
        else => @errorName(e),
    };
}

/// Why a session is over, in a person's words.
fn ended(why: core.ninep.link.Ended) []const u8 {
    return switch (why) {
        .opening => |failed| switch (failed) {
            .refused => |word| if (word) |w| w.word() else "refused, in a word this build does not know",
            .version => "the device does not speak 9P2000 at a message size this build takes",
            .no_code_shown => "the device is showing no pairing code; ask it for one",
            .not_a_code => "a pairing code is six digits",
            .bad_random => "this machine's random source gave nothing",
            .impostor => "the device did not confirm the code: it may not be the device that showed it",
            .ended => |end| @tagName(end),
        },
        .session => |end| switch (end) {
            .closed => "the device closed the connection",
            .malformed => "the device sent what is no 9P",
            .unknown_tag => "the device answered a request that was not asked",
            .late => "the device stopped answering",
            .short_buffer => "a buffer of this program's is too short",
        },
    };
}

const code_digits = core.constants.ninep.pairing.code_digits;

/// The random bits that make exactly these digits: core's `codeFrom` takes them modulo
/// 10^code_digits, so the number itself does. Null for anything but that many digits.
fn fixedCode(digits: []const u8) ?u64 {
    if (digits.len != code_digits) return null;
    for (digits) |c| if (c < '0' or c > '9') return null;
    return std.fmt.parseInt(u64, digits, 10) catch null;
}

test fixedCode {
    const pairing = core.ninep.pairing;
    try std.testing.expectEqualStrings("004217", &pairing.codeFrom(fixedCode("004217").?));
    try std.testing.expectEqualStrings("999999", &pairing.codeFrom(fixedCode("999999").?));
    try std.testing.expect(fixedCode("12345") == null);
    try std.testing.expect(fixedCode("12345a") == null);
    try std.testing.expect(fixedCode("+12345") == null);
}
