//! What each value a person sets may be: one rule a value, for the command that sets it
//! (`Command.zig`) and for the line it is kept in (`Store.zig`).
const std = @import("std");
const core = @import("zlktr_core");
const State = @import("State.zig");

/// The name this computer announces.
pub fn name(text: []const u8) ?State.Name {
    return if (core.discovery.nameOk(text)) State.Name.of(text) else null;
}

pub fn port(text: []const u8) ?u16 {
    return number(u16, text);
}

/// An interface's name. One that is not there is waited for, so it is not looked for here.
pub fn interface(text: []const u8) ?State.Interface {
    return if (text.len != 0 and carried(text)) State.Interface.of(text) else null;
}

pub const FolderError = error{ TooLong, NotCarried };

/// A folder of this computer's. One whose path a line of the settings could not give back is
/// refused, for it would be another folder at the next start.
pub fn folder(text: []const u8) FolderError!State.Path {
    if (!carried(text)) return error.NotCarried;
    return State.Path.of(text) orelse error.TooLong;
}

/// Decimal digits alone: no sign and no separator.
pub fn number(comptime T: type, text: []const u8) ?T {
    for (text) |c| if (!std.ascii.isDigit(c)) return null;
    return std.fmt.parseInt(T, text, 10) catch null;
}

/// Whether a text kept as a line's value is read back the same (core's
/// docs/spec/config-file.md, "A program whose values are text").
pub fn carried(text: []const u8) bool {
    if (std.mem.indexOfScalar(u8, text, '\n') != null) return false;
    return std.mem.trimEnd(u8, std.mem.trimStart(u8, text, " \t"), " \t\r").len == text.len;
}

test "a folder is one that a line of the settings gives back the same" {
    const t = std.testing;
    for ([_][]const u8{ "/Music/C# sets", "/Music = 2026", "/a\rb", "relative" }) |text| {
        try t.expectEqualStrings(text, (try folder(text)).slice());
        var buffer: [64]u8 = undefined;
        var lines: core.config_file.Lines = .init(try std.fmt.bufPrint(&buffer, "root = {s}\n", .{text}));
        try t.expectEqualStrings(text, lines.next().?.setting.value);
    }
    for ([_][]const u8{ " /a", "\t/a", "/a ", "/a\t", "/a\r", "/a\nport = 1", "/a\n" }) |text|
        try t.expectError(error.NotCarried, folder(text));
    const long: [State.Path.max + 1]u8 = @splat('a');
    try t.expectEqual(State.Path.max, (try folder(long[1..])).len);
    try t.expectError(error.TooLong, folder(&long));
}

test "a number is digits alone, within its type" {
    const t = std.testing;
    try t.expectEqual(@as(?u16, 0), port("0"));
    try t.expectEqual(@as(?u16, 65535), port("65535"));
    for ([_][]const u8{ "", "65536", "+1", "-1", "5_640", "56a", " 1" }) |text| try t.expectEqual(@as(?u16, null), port(text));
}
