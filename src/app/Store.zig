//! What the application keeps between runs, in one text file in the directory its host
//! gives: this computer's uid, its name, the port, the folder shared, the interface
//! announced and the memory converted tracks may take (docs/spec/app.md, What is kept
//! between runs). The file's form is Core's (`config_file.Lines`): one `key = value` a line,
//! `#` at a line's start a comment. A pairing key is never kept.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const State = @import("State.zig");
const value = @import("value.zig");

pub const file_name = "desktop.conf";
const new_name = file_name ++ ".new";
/// The form's most (Core's `config_file`).
const bytes_most = core.config_file.max_bytes;

pub const default_name = "zlktr desktop";
pub const default_port: u16 = core.constants.ninep.port;
/// The most memory converted tracks are held in, in MiB (docs/spec/net.md, Converted files).
pub const default_converted_mib: u32 = @import("net/Converted.zig").limit_default / (1024 * 1024);

pub const Kept = struct {
    /// Drawn once, at the first run.
    uid: ?core.ids.Uid = null,
    name: State.Name = State.Name.of(default_name).?,
    port: u16 = default_port,
    share: ?State.Path = null,
    /// Where discovery runs; none when it is off.
    interface: ?State.Interface = null,
    /// A person, or the first run, has said where discovery runs or that it does not:
    /// until then the application may choose.
    interface_chosen: bool = false,
    /// The most memory converted tracks are held in, in MiB. Written to the file only when
    /// it is not the default.
    converted_mib: u32 = default_converted_mib,
};

pub const LoadError = Io.Dir.ReadFileError || error{
    /// The file is longer than the form's most.
    TooLong,
    /// The file is a link, and what it names is not there now.
    TargetMissing,
    /// The file has no `uid` line, or one that is no uid: whose it is cannot be said.
    NoUid,
};

pub const Loaded = struct {
    kept: Kept = .{},
    /// The first line that is wrong. What the others set is in `kept`.
    wrong: ?Wrong = null,
};

pub const Wrong = struct {
    /// Counted from 1.
    line: usize,
    why: Why,

    pub const Why = enum {
        not_a_setting,
        unknown,
        wrong_value,
        given_twice,

        pub fn words(self: Why) []const u8 {
            return switch (self) {
                .not_a_setting => "is no setting",
                .unknown => "names a setting this program does not have",
                .wrong_value => "has a value its setting does not take",
                .given_twice => "gives a setting a second time",
            };
        }
    };
};

/// What the file holds. No file is a first run: every value at its default, and no uid. A
/// file that is there and cannot be read whole, or does not say whose it is, is an error,
/// never defaults: what it holds is still this computer's, and whoever saved over it would
/// lose it. A file with a wrong line gives what its other lines set, and names that line:
/// whoever saved over it would lose what the line was meant to say.
pub fn load(io: Io, dir: Io.Dir) LoadError!Loaded {
    var buffer: [bytes_most + 1]u8 = undefined;
    const bytes = dir.readFile(io, file_name, &buffer) catch |e| {
        if (e != error.FileNotFound) return e;
        // a link whose target is away reads as no file, and a save would replace the link
        _ = dir.statFile(io, file_name, .{ .follow_symlinks = false }) catch |s| return if (s == error.FileNotFound) .{} else error.TargetMissing;
        return error.TargetMissing;
    };
    if (bytes.len > bytes_most) return error.TooLong;
    const loaded = parse(bytes);
    return if (loaded.kept.uid == null) error.NoUid else loaded;
}

const Key = enum { uid, name, port, share, interface, converted_mib };

fn parse(bytes: []const u8) Loaded {
    var loaded: Loaded = .{};
    var given: std.EnumSet(Key) = .empty;
    var lines: core.config_file.Lines = .init(bytes);
    while (lines.next()) |line| {
        const why = set(&loaded.kept, &given, line) orelse continue;
        if (loaded.wrong == null) loaded.wrong = .{ .line = lines.number, .why = why };
    }
    return loaded;
}

/// One line's value into `kept`, or why the line is wrong: it then changes nothing.
fn set(kept: *Kept, given: *std.EnumSet(Key), line: core.config_file.Lines.Line) ?Wrong.Why {
    const setting = switch (line) {
        .setting => |s| s,
        .not_a_setting => return .not_a_setting,
    };
    const key = std.meta.stringToEnum(Key, setting.key) orelse return .unknown;
    if (given.contains(key)) return .given_twice;
    const text = setting.value;
    switch (key) {
        .uid => kept.uid = core.ids.Uid.parse(text) orelse return .wrong_value,
        .name => kept.name = value.name(text) orelse return .wrong_value,
        .port => kept.port = value.port(text) orelse return .wrong_value,
        .share => kept.share = if (text.len == 0) null else value.folder(text) catch return .wrong_value,
        // the key alone says discovery was chosen off
        .interface => {
            kept.interface = if (text.len == 0) null else value.interface(text) orelse return .wrong_value;
            kept.interface_chosen = true;
        },
        .converted_mib => kept.converted_mib = value.number(u32, text) orelse return .wrong_value,
    }
    given.insert(key);
    return null;
}

fn format(kept: *const Kept, buffer: *[bytes_most]u8) []const u8 {
    var w: Io.Writer = .fixed(buffer);
    if (kept.uid) |uid| w.print("uid = {s}\n", .{&uid.text()}) catch unreachable;
    w.print("name = {s}\nport = {d}\n", .{ kept.name.slice(), kept.port }) catch unreachable;
    if (kept.share) |share| w.print("share = {s}\n", .{share.slice()}) catch unreachable;
    if (kept.interface_chosen) w.print("interface = {s}\n", .{if (kept.interface) |interface| interface.slice() else ""}) catch unreachable;
    if (kept.converted_mib != default_converted_mib) w.print("converted_mib = {d}\n", .{kept.converted_mib}) catch unreachable;
    return w.buffered();
}

/// The file written whole beside itself, then put in its place: a reader finds the old
/// file or the new, never half of one. Its bytes are asked onto the disk first, which
/// makes it less likely that a power cut leaves an empty file in the place of the old; the
/// drive's own cache is not asked.
pub fn save(io: Io, dir: Io.Dir, kept: *const Kept) !void {
    var buffer: [bytes_most]u8 = undefined;
    {
        const file = try dir.createFile(io, new_name, .{});
        defer file.close(io);
        try file.writeStreamingAll(io, format(kept, &buffer));
        try file.sync(io);
    }
    try dir.rename(new_name, dir, file_name, io);
}

test "what is saved is what is loaded" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    // nothing there: the defaults, and no uid
    const fresh = (try load(t.io, tmp.dir)).kept;
    try t.expect(fresh.uid == null and fresh.share == null and fresh.interface == null and !fresh.interface_chosen);
    try t.expectEqualStrings(default_name, fresh.name.slice());
    try t.expectEqual(default_port, fresh.port);
    try t.expectEqual(@as(u32, 2048), fresh.converted_mib);

    const kept: Kept = .{
        .uid = .from(0x0123_4567_89ab_cdef),
        .name = State.Name.of("Studio Mac").?,
        .port = 5700,
        .share = State.Path.of("/Music/C# = 2026").?,
        .interface = State.Interface.of("en0").?,
        .interface_chosen = true,
        .converted_mib = 512,
    };
    try save(t.io, tmp.dir, &kept);
    const loaded = try load(t.io, tmp.dir);
    try t.expect(loaded.wrong == null);
    const again = loaded.kept;
    try t.expectEqual(kept.uid, again.uid);
    try t.expectEqualStrings("Studio Mac", again.name.slice());
    try t.expectEqual(@as(u16, 5700), again.port);
    // a value may hold a number sign and an equals sign: the first equals sign divides
    try t.expectEqualStrings("/Music/C# = 2026", again.share.?.slice());
    try t.expectEqualStrings("en0", again.interface.?.slice());
    try t.expectEqual(@as(u32, 512), again.converted_mib);

    // discovery chosen off is kept as chosen: the application does not choose again
    var off = kept;
    off.interface = null;
    try save(t.io, tmp.dir, &off);
    const quiet = (try load(t.io, tmp.dir)).kept;
    try t.expect(quiet.interface == null and quiet.interface_chosen);
}

test "a file that is there and cannot be read whole is an error, not a first run" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    // the most that is read, and a byte more
    const uid = "uid = 00000000000000a7\n";
    const most = uid ++ @as([bytes_most + 1 - uid.len]u8, @splat('#'));
    try tmp.dir.writeFile(t.io, .{ .sub_path = file_name, .data = most[0..bytes_most] });
    try t.expectEqual(core.ids.Uid.from(0xa7), (try load(t.io, tmp.dir)).kept.uid.?);
    try tmp.dir.writeFile(t.io, .{ .sub_path = file_name, .data = most });
    try t.expectError(error.TooLong, load(t.io, tmp.dir));
    // one that does not say whose it is, an empty one that a power cut left among them. A uid
    // is sixteen hexadecimal digits and nothing else (core.ids.Uid.parse)
    for ([_][]const u8{ "", "port = 0\n", "uid =\n", "uid = a7\n", "uid = +0000000000000a7\n", "uid = 0000000_000000a7\n", "uid = 000000000000000a7\n", "#" ++ uid }) |text| {
        try tmp.dir.writeFile(t.io, .{ .sub_path = file_name, .data = text });
        try t.expectError(error.NoUid, load(t.io, tmp.dir));
    }
    // a read the system refuses
    try tmp.dir.deleteFile(t.io, file_name);
    try tmp.dir.createDir(t.io, file_name, .default_dir);
    try t.expectError(error.IsDir, load(t.io, tmp.dir));
    // a link to a file that is not there now, on a volume not mounted for one
    try tmp.dir.deleteDir(t.io, file_name);
    try tmp.dir.symLink(t.io, "elsewhere.conf", file_name, .{});
    try t.expectError(error.TargetMissing, load(t.io, tmp.dir));
}

test "a wrong line changes nothing, the first is named with why, and the others are used" {
    const t = std.testing;
    const Case = struct { line: []const u8, why: ?Wrong.Why };
    for ([_]Case{
        .{ .line = "# a comment", .why = null },
        .{ .line = "nonsense", .why = .not_a_setting },
        .{ .line = "por#t = 1", .why = .not_a_setting },
        .{ .line = "unknown = 1", .why = .unknown },
        .{ .line = " = 1", .why = .unknown },
        .{ .line = "name = bad\x01name", .why = .wrong_value },
        .{ .line = "name =", .why = .wrong_value },
        .{ .line = "port = many", .why = .wrong_value },
        .{ .line = "port = 5640 # the usual one", .why = .wrong_value },
        .{ .line = "interface = longer than any name", .why = .wrong_value },
        .{ .line = "share = " ++ @as([State.Path.max + 1]u8, @splat('p')), .why = .wrong_value },
        .{ .line = "converted_mib = lots", .why = .wrong_value },
        .{ .line = "uid = 00000000000000a7", .why = .given_twice },
    }) |case| {
        errdefer std.debug.print("line: {s}\n", .{case.line});
        var buffer: [2048]u8 = undefined;
        const loaded = parse(try std.fmt.bufPrint(&buffer, "uid = 00000000000000A7\n\n{s}\nmore nonsense\nshare = /Music\n", .{case.line}));
        try t.expectEqual(Wrong{ .line = if (case.why == null) 4 else 3, .why = case.why orelse .not_a_setting }, loaded.wrong.?);
        // a share after a wrong one is the first that is given
        try t.expectEqualDeep(Kept{ .uid = .from(0xa7), .share = State.Path.of("/Music").? }, loaded.kept);
    }
    // whose the file is, is what its good line says
    const mended = parse("uid = a7\nuid = 00000000000000a7\n");
    try t.expectEqual(Wrong{ .line = 1, .why = .wrong_value }, mended.wrong.?);
    try t.expectEqual(core.ids.Uid.from(0xa7), mended.kept.uid.?);
}

test "a file the application wrote before its settings were read by Core's form reads the same" {
    const t = std.testing;
    const head = "uid = 00000000000000a7\nname = Studio Mac\nport = 5640\nshare = ";
    // its writer took any path without a space, a tab or a carriage return at an end
    for ([_][]const u8{ "/Volumes/Crate/My Music", "/Music/C# = 2026 #1", "/Música/Ångström 音楽", "/a\rb", "/#", "/=" }) |path| {
        for ([_][]const u8{ "", "en0" }) |interface| {
            errdefer std.debug.print("share: {s}\n", .{path});
            var buffer: [256]u8 = undefined;
            const written = try std.fmt.bufPrint(&buffer, head ++ "{s}\ninterface = {s}\n", .{ path, interface });
            const loaded = parse(written);
            try t.expect(loaded.wrong == null);
            try t.expectEqualDeep(Kept{
                .uid = .from(0xa7),
                .name = State.Name.of("Studio Mac").?,
                .share = State.Path.of(path).?,
                .interface = if (interface.len == 0) null else State.Interface.of(interface).?,
                .interface_chosen = true,
            }, loaded.kept);
            // and it is the file this writer makes, byte for byte
            var again: [bytes_most]u8 = undefined;
            try t.expectEqualStrings(written, format(&loaded.kept, &again));
        }
    }
    // a path with a line's end in it was cut short by that reader, with nothing said, and is
    // cut the same here. The rest of it is a line of its own: named where it is a wrong one,
    // and passed over, as by that reader, where it is blank or a comment
    const cut = parse(head ++ "/Music/two\nlines\ninterface =\n");
    try t.expectEqual(Wrong{ .line = 5, .why = .not_a_setting }, cut.wrong.?);
    try t.expectEqual(core.ids.Uid.from(0xa7), cut.kept.uid.?);
    const passed = parse(head ++ "/Music/two\n#lines\ninterface =\n");
    try t.expect(passed.wrong == null);
    try t.expectEqualStrings("/Music/two", passed.kept.share.?.slice());
    // written with a space at an end by hand, it is the folder it was for that reader
    try t.expectEqualStrings("/Music", parse("share = /Music \n").kept.share.?.slice());
}

test "the largest settings there are fit the file" {
    const t = std.testing;
    var buffer: [bytes_most]u8 = undefined;
    const largest: Kept = .{
        .uid = .from(std.math.maxInt(u64)),
        .name = State.Name.of(&@as([State.Name.max]u8, @splat('n'))).?,
        .port = std.math.maxInt(u16),
        .share = State.Path.of(&@as([State.Path.max]u8, @splat('p'))).?,
        .interface = State.Interface.of(&@as([State.Interface.max]u8, @splat('i'))).?,
        .interface_chosen = true,
        .converted_mib = std.math.maxInt(u32),
    };
    const loaded = parse(format(&largest, &buffer));
    try t.expect(loaded.wrong == null);
    try t.expectEqualDeep(largest, loaded.kept);
}
