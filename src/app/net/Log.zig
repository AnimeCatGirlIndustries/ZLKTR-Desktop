//! Whole lines from concurrent tasks, one at a time: the trace of 9P messages, and what
//! the headless shell writes.
const std = @import("std");
const Io = std.Io;
const Log = @This();

io: Io,
writer: *Io.Writer,
mutex: Io.Mutex = .init,
/// Connections traced so far: each is named by its number.
traced: std.atomic.Value(u32) = .init(0),

pub fn print(self: *Log, comptime format: []const u8, args: anytype) !void {
    try self.mutex.lock(self.io);
    defer self.mutex.unlock(self.io);
    try self.writer.print(format, args);
    try self.writer.flush();
}
