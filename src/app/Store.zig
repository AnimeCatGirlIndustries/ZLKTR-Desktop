//! What the application keeps between runs, in one text file in the directory its host
//! gives: this computer's uid, its name, the port, the folder shared, the interface
//! announced and the memory converted tracks may take (docs/spec/app.md, What is kept between runs). One `key = value` a line; `#`
//! starts a comment. A pairing key is never kept.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const State = @import("State.zig");

pub const file_name = "desktop.conf";
const new_name = file_name ++ ".new";
const bytes_most = 4096;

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
    /// The file is as long as the most that is read, or longer.
    TooLong,
    /// The file is a link, and what it names is not there now.
    TargetMissing,
};

/// What the file holds. No file is a first run: every value at its default, and no uid. A
/// line that is not understood leaves what it would have set at its default. A file that is
/// there and cannot be read whole is an error, never defaults: what it holds is still this
/// computer's, and whoever saved over it would lose it.
pub fn load(io: Io, dir: Io.Dir) LoadError!Kept {
    var buffer: [bytes_most]u8 = undefined;
    const bytes = dir.readFile(io, file_name, &buffer) catch |e| {
        if (e != error.FileNotFound) return e;
        // a link whose target is away reads as no file, and a save would replace the link
        _ = dir.statFile(io, file_name, .{ .follow_symlinks = false }) catch |s| return if (s == error.FileNotFound) .{} else error.TargetMissing;
        return error.TargetMissing;
    };
    // a full buffer may be the start of more
    if (bytes.len == buffer.len) return error.TooLong;
    return parse(bytes);
}

fn parse(bytes: []const u8) Kept {
    var kept: Kept = .{};
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        const text = std.mem.trim(u8, line, " \t\r");
        if (text.len == 0 or text[0] == '#') continue;
        const equals = std.mem.indexOfScalar(u8, text, '=') orelse continue;
        const key = std.mem.trim(u8, text[0..equals], " \t");
        const value = std.mem.trim(u8, text[equals + 1 ..], " \t");
        if (std.mem.eql(u8, key, "uid")) {
            if (core.ids.Uid.parse(value)) |uid| kept.uid = uid;
        } else if (std.mem.eql(u8, key, "name")) {
            if (core.discovery.nameOk(value)) kept.name = State.Name.of(value).?;
        } else if (std.mem.eql(u8, key, "port")) {
            if (std.fmt.parseInt(u16, value, 10)) |port| kept.port = port else |_| {}
        } else if (std.mem.eql(u8, key, "share")) {
            if (value.len != 0) kept.share = State.Path.of(value);
        } else if (std.mem.eql(u8, key, "interface")) {
            // the key alone says discovery was chosen off
            kept.interface_chosen = true;
            kept.interface = if (value.len != 0) State.Interface.of(value) else null;
        } else if (std.mem.eql(u8, key, "converted_mib")) {
            if (std.fmt.parseInt(u32, value, 10)) |mib| kept.converted_mib = mib else |_| {}
        }
    }
    return kept;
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
    const fresh = try load(t.io, tmp.dir);
    try t.expect(fresh.uid == null and fresh.share == null and fresh.interface == null and !fresh.interface_chosen);
    try t.expectEqualStrings(default_name, fresh.name.slice());
    try t.expectEqual(default_port, fresh.port);
    try t.expectEqual(@as(u32, 2048), fresh.converted_mib);

    const kept: Kept = .{
        .uid = .from(0x0123_4567_89ab_cdef),
        .name = State.Name.of("Studio Mac").?,
        .port = 5700,
        .share = State.Path.of("/Music/Sets = 2026").?,
        .interface = State.Interface.of("en0").?,
        .interface_chosen = true,
        .converted_mib = 512,
    };
    try save(t.io, tmp.dir, &kept);
    const again = try load(t.io, tmp.dir);
    try t.expectEqual(kept.uid, again.uid);
    try t.expectEqualStrings("Studio Mac", again.name.slice());
    try t.expectEqual(@as(u16, 5700), again.port);
    // a value may hold an equals sign: only the first on a line divides
    try t.expectEqualStrings("/Music/Sets = 2026", again.share.?.slice());
    try t.expectEqualStrings("en0", again.interface.?.slice());
    try t.expectEqual(@as(u32, 512), again.converted_mib);

    // discovery chosen off is kept as chosen: the application does not choose again
    var off = kept;
    off.interface = null;
    try save(t.io, tmp.dir, &off);
    const quiet = try load(t.io, tmp.dir);
    try t.expect(quiet.interface == null and quiet.interface_chosen);
}

test "a file that is there and cannot be read whole is an error, not a first run" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    // the most that is read, and a byte more than fits
    const most: [bytes_most]u8 = @splat('#');
    try tmp.dir.writeFile(t.io, .{ .sub_path = file_name, .data = most[1..] });
    try t.expect((try load(t.io, tmp.dir)).uid == null);
    try tmp.dir.writeFile(t.io, .{ .sub_path = file_name, .data = &most });
    try t.expectError(error.TooLong, load(t.io, tmp.dir));
    // a read the system refuses
    try tmp.dir.deleteFile(t.io, file_name);
    try tmp.dir.createDir(t.io, file_name, .default_dir);
    try t.expectError(error.IsDir, load(t.io, tmp.dir));
    // a link to a file that is not there now, on a volume not mounted for one
    try tmp.dir.deleteDir(t.io, file_name);
    try tmp.dir.symLink(t.io, "elsewhere.conf", file_name, .{});
    try t.expectError(error.TargetMissing, load(t.io, tmp.dir));
}

test "a line that is not understood changes nothing" {
    const t = std.testing;
    const kept = parse("# a comment\nuid = not hex\nname = bad\x01name\nport = many\nnonsense\nunknown = 1\nport = 0\n");
    try t.expect(kept.uid == null);
    try t.expectEqualStrings(default_name, kept.name.slice());
    try t.expectEqual(@as(u16, 0), kept.port);
    // a uid is sixteen hexadecimal digits and nothing else (core.ids.Uid.parse)
    for ([_][]const u8{ "uid = a7\n", "uid = +0000000000000a7\n", "uid = -0000000000000a7\n", "uid = 0000000_000000a7\n", "uid = 000000000000000a7\n" }) |text|
        try t.expect(parse(text).uid == null);
    try t.expectEqual(core.ids.Uid.from(0xa7), parse("uid = 00000000000000A7\n").uid.?);
    // written in lower case, sixteen digits
    var buffer: [bytes_most]u8 = undefined;
    try t.expectEqualStrings("uid = 00000000000000a7\nname = " ++ default_name ++ "\nport = 0\n", format(&.{ .uid = .from(0xa7), .port = 0 }, &buffer));
    // the memory for converted tracks: a number of MiB, or the default
    try t.expectEqual(@as(u32, 256), parse("converted_mib = 256\n").converted_mib);
    try t.expectEqual(default_converted_mib, parse("converted_mib = lots\n").converted_mib);
}
