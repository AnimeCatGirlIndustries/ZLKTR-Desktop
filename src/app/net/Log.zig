//! Serialize complete lines from the connection and discovery tasks.
const std = @import("std");
const Io = std.Io;
const Log = @This();

io: Io,
writer: *Io.Writer,
mutex: Io.Mutex = .init,

pub fn print(self: *Log, comptime format: []const u8, args: anytype) !void {
    try self.mutex.lock(self.io);
    defer self.mutex.unlock(self.io);
    try self.writer.print(format, args);
    try self.writer.flush();
}
