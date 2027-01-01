//! What a shell may ask of the application (docs/spec/app.md, Commands). A value: its text
//! is held inside, so a command posted is the application's from then on.
//!
//! Every command has one form as a line of text, which the headless shell reads; a window
//! makes the value itself.
const std = @import("std");
const core = @import("zlktr_core");
const State = @import("State.zig");
const value = @import("value.zig");

const Uid = core.ids.Uid;
const code_digits = core.constants.ninep.pairing.code_digits;

pub const Command = union(enum) {
    /// `name TEXT`: the name this computer announces and its `device` record gives.
    name: State.Name,
    /// `add FOLDER`: a folder served, beside those served already.
    add: State.Path,
    /// `remove ROOT`: a folder served no longer, by its uid.
    remove: Uid,
    /// `scan`: every root's folders walked, and its new and changed files read.
    scan,
    /// `rescan`: the same, with every file read again.
    rescan,
    /// `stop_scan`: every scan ended where it is.
    stop_scan,
    /// `sort COLUMN` or `sort COLUMN down`: the order of the files.
    sort: struct { column: State.Files.Column, down: bool = false },
    /// `rows N`: the files shown are those from the one at N on, the first being 0.
    rows: u32,
    /// `port N`: the TCP port served on; 0 for any free one.
    port: u16,
    /// `announce INTERFACE`, or `announce` alone for none: where discovery runs.
    announce: ?State.Interface,
    /// `pair DEVICE DIGITS`: pair with a device as its client, by the code it shows.
    pair: struct { device: Device, code: [code_digits]u8 },
    /// `show_code`: issue this computer's own code.
    show_code,
    /// `hide_code`: withdraw it.
    hide_code,
    /// `list DEVICE [PATH]`: a directory of a paired device's tree.
    list: Read,
    /// `fetch DEVICE PATH`: a file of a paired device's tree, read whole and checked.
    fetch: Read,
    /// `trace on` or `trace off`: each 9P message's type, size and times, to the log.
    trace: bool,

    pub const Read = struct { device: Device, path: State.TreePath };

    /// The longest line a command takes, without its newline: a `fetch` from a device named
    /// by the longest address there is.
    pub const line_most = "fetch ".len + device_most + " ".len + State.TreePath.max;
    const device_most = "ffff:ffff:ffff:ffff:ffff:ffff:255.255.255.255:65535".len;

    /// A device named by its uid (16 hex digits), or by where it is (`ADDRESS:PORT`).
    pub const Device = union(enum) {
        uid: Uid,
        address: std.Io.net.IpAddress,

        fn parse(text: []const u8) ?Device {
            if (Uid.parse(text)) |uid| return .{ .uid = uid };
            const colon = std.mem.lastIndexOfScalar(u8, text, ':') orelse return null;
            const port = std.fmt.parseInt(u16, text[colon + 1 ..], 10) catch return null;
            if (port == 0) return null;
            return .{ .address = std.Io.net.IpAddress.parse(text[0..colon], port) catch return null };
        }
    };

    pub const ParseError = error{
        /// No such command.
        Unknown,
        /// The command wants something it was not given.
        Missing,
        /// Something given is not what the command takes.
        Wrong,
        /// The path given is longer than one may be.
        TooLong,
        /// The settings could not give the folder's path back as it is.
        NotCarried,
    };

    /// Why a line was no command, in words a shell shows.
    pub fn explain(e: ParseError) [:0]const u8 {
        return switch (e) {
            error.Unknown => "no such command",
            error.Missing => "something it needs is missing",
            error.Wrong => "something given is not what it takes",
            error.TooLong => "the path given is longer than one may be",
            error.NotCarried => "a folder whose path begins or ends with a space or a tab, or has a line's end in it, cannot be kept: name it otherwise",
        };
    }

    /// One line, without its newline.
    pub fn parse(line: []const u8) ParseError!Command {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        const split = std.mem.indexOfAny(u8, trimmed, " \t") orelse trimmed.len;
        const word = trimmed[0..split];
        const rest = std.mem.trim(u8, trimmed[split..], " \t");

        if (eql(word, "name")) {
            if (rest.len == 0) return error.Missing;
            return .{ .name = value.name(rest) orelse return error.Wrong };
        }
        if (eql(word, "add")) {
            if (rest.len == 0) return error.Missing;
            // one space or tab after the word, and the rest as it is: a path trimmed would be
            // another folder's
            return .{ .add = try value.folder(line[@intFromPtr(trimmed.ptr) - @intFromPtr(line.ptr) + split + 1 ..]) };
        }
        if (eql(word, "remove")) {
            if (rest.len == 0) return error.Missing;
            return .{ .remove = Uid.parse(rest) orelse return error.Wrong };
        }
        if (eql(word, "scan")) return .scan;
        if (eql(word, "rescan")) return .rescan;
        if (eql(word, "stop_scan")) return .stop_scan;
        if (eql(word, "sort")) {
            if (rest.len == 0) return error.Missing;
            const column, const way = two(rest) orelse .{ rest, "" };
            if (way.len != 0 and !eql(way, "down")) return error.Wrong;
            return .{ .sort = .{ .column = std.meta.stringToEnum(State.Files.Column, column) orelse return error.Wrong, .down = way.len != 0 } };
        }
        if (eql(word, "rows")) {
            if (rest.len == 0) return error.Missing;
            return .{ .rows = value.number(u32, rest) orelse return error.Wrong };
        }
        if (eql(word, "port")) {
            if (rest.len == 0) return error.Missing;
            return .{ .port = value.port(rest) orelse return error.Wrong };
        }
        if (eql(word, "announce")) {
            if (rest.len == 0) return .{ .announce = null };
            return .{ .announce = value.interface(rest) orelse return error.Wrong };
        }
        if (eql(word, "pair")) {
            const target, const digits = two(rest) orelse return error.Missing;
            if (digits.len != code_digits) return error.Wrong;
            for (digits) |c| if (c < '0' or c > '9') return error.Wrong;
            return .{ .pair = .{ .device = Device.parse(target) orelse return error.Wrong, .code = digits[0..code_digits].* } };
        }
        if (eql(word, "show_code")) return .show_code;
        if (eql(word, "hide_code")) return .hide_code;
        if (eql(word, "list") or eql(word, "fetch")) {
            if (rest.len == 0) return error.Missing;
            const target, const path = two(rest) orelse .{ rest, "" };
            const read: Read = .{ .device = Device.parse(target) orelse return error.Wrong, .path = State.TreePath.of(path) orelse return error.TooLong };
            if (eql(word, "list")) return .{ .list = read };
            if (path.len == 0) return error.Missing;
            return .{ .fetch = read };
        }
        if (eql(word, "trace")) {
            if (eql(rest, "on")) return .{ .trace = true };
            if (eql(rest, "off")) return .{ .trace = false };
            return if (rest.len == 0) error.Missing else error.Wrong;
        }
        return error.Unknown;
    }

    fn eql(a: []const u8, b: []const u8) bool {
        return std.mem.eql(u8, a, b);
    }

    /// The first word and all that follows it, which may hold spaces; null for one word.
    fn two(text: []const u8) ?struct { []const u8, []const u8 } {
        const split = std.mem.indexOfAny(u8, text, " \t") orelse return null;
        return .{ text[0..split], std.mem.trim(u8, text[split..], " \t") };
    }
};

test "each command's line" {
    const t = std.testing;
    try t.expectEqualStrings("Studio Mac", (try Command.parse("name Studio Mac")).name.slice());
    try t.expectEqualStrings("/Music/Sets of 2026", (try Command.parse("  add /Music/Sets of 2026")).add.slice());
    try t.expectEqual(Uid.from(0xa7), (try Command.parse("remove 00000000000000a7")).remove);
    try t.expect(try Command.parse("scan") == .scan);
    try t.expect(try Command.parse("rescan") == .rescan);
    try t.expect(try Command.parse("stop_scan") == .stop_scan);
    try t.expectEqual(State.Files.Column.tempo, (try Command.parse("sort tempo")).sort.column);
    try t.expect((try Command.parse("sort artist down")).sort.down);
    try t.expectEqual(4096, (try Command.parse("rows 4096")).rows);
    try t.expectEqual(@as(u16, 5641), (try Command.parse("port 5641")).port);
    try t.expectEqualStrings("en0", (try Command.parse("announce en0")).announce.?.slice());
    try t.expect((try Command.parse("announce")).announce == null);
    try t.expect(try Command.parse("show_code") == .show_code);
    try t.expect(try Command.parse("hide_code") == .hide_code);
    try t.expect((try Command.parse("trace on")).trace);
    try t.expect(!(try Command.parse("trace off")).trace);

    const by_uid = (try Command.parse("pair 00000000000000a7 004217")).pair;
    try t.expectEqual(Uid.from(0xa7), by_uid.device.uid);
    try t.expectEqualStrings("004217", &by_uid.code);
    const by_address = (try Command.parse("pair 192.0.2.30:564 123456")).pair;
    try t.expectEqual(@as(u16, 564), by_address.device.address.getPort());

    const listed = (try Command.parse("list 00000000000000a7")).list;
    try t.expectEqualStrings("", listed.path.slice());
    const fetched = (try Command.parse("fetch 00000000000000a7 lib/x/audio/a track.wav")).fetch;
    try t.expectEqualStrings("lib/x/audio/a track.wav", fetched.path.slice());
}

test "the longest line is a command, and a byte more of path is refused as too long" {
    const t = std.testing;
    const head = "fetch ffff:ffff:ffff:ffff:ffff:ffff:255.255.255.255:65535 ";
    const line: [Command.line_most + 1]u8 = (head ++ @as([Command.line_most + 1 - head.len]u8, @splat('p'))).*;
    const longest = (try Command.parse(line[0..Command.line_most])).fetch;
    try t.expectEqual(core.constants.files.path_bytes, longest.path.slice().len);
    try t.expectError(error.TooLong, Command.parse(&line));
    const add = "add /" ++ @as([State.Path.max]u8, @splat('p'));
    try t.expectEqual(State.Path.max, (try Command.parse(add[0 .. add.len - 1])).add.slice().len);
    try t.expectError(error.TooLong, Command.parse(add));
}

test "a line that is no command says why" {
    const t = std.testing;
    try t.expectError(error.Unknown, Command.parse("serve --root x"));
    try t.expectError(error.Unknown, Command.parse(""));
    try t.expectError(error.Missing, Command.parse("name"));
    try t.expectError(error.Missing, Command.parse("add"));
    try t.expectError(error.Missing, Command.parse("remove"));
    try t.expectError(error.Wrong, Command.parse("remove /Music"));
    try t.expectError(error.Wrong, Command.parse("name bad\x01name"));
    try t.expectError(error.Missing, Command.parse("pair 192.0.2.30:564"));
    try t.expectError(error.Wrong, Command.parse("pair 192.0.2.30:564 12345"));
    try t.expectError(error.Wrong, Command.parse("pair 192.0.2.30:564 12345a"));
    try t.expectError(error.Wrong, Command.parse("pair nowhere 123456"));
    // a uid is sixteen hexadecimal digits and nothing else (core.ids.Uid.parse)
    try t.expectError(error.Wrong, Command.parse("pair 0000000_000000a7 123456"));
    try t.expectError(error.Wrong, Command.parse("pair +0000000000000a7 123456"));
    try t.expectError(error.Wrong, Command.parse("pair -0000000000000a7 123456"));
    try t.expectError(error.Wrong, Command.parse("pair 000000000000000a7 123456"));
    try t.expectEqual(Uid.from(0xa7), (try Command.parse("pair 00000000000000A7 123456")).pair.device.uid);
    try t.expectError(error.Wrong, Command.parse("pair 192.0.2.30:0 123456"));
    try t.expectError(error.Missing, Command.parse("fetch 00000000000000a7"));
    try t.expectError(error.Wrong, Command.parse("port many"));
    try t.expectError(error.Missing, Command.parse("sort"));
    try t.expectError(error.Wrong, Command.parse("sort colour"));
    try t.expectError(error.Wrong, Command.parse("sort title up"));
    try t.expectError(error.Missing, Command.parse("rows"));
    try t.expectError(error.Wrong, Command.parse("rows -1"));
    // the settings would give it back as two lines
    try t.expectError(error.Wrong, Command.parse("announce en0\nport = 1"));
    // not another folder in its place
    for ([_][]const u8{ "add  /Music/A", "add \t/Music/A", "add /Music/A ", "add /Music/A\r", "add /Music/A\nport = 1" }) |line| try t.expectError(error.NotCarried, Command.parse(line));
    try t.expectError(error.Wrong, Command.parse("trace maybe"));
}
