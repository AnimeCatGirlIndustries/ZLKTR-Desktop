//! One TCP connection carrying whole 9P messages, over `std.Io`.
//!
//! A message is read whole: its 4-byte size, then the rest, into the caller's buffer. The
//! seal (zlktr-core plan step 15) will sit here, between the socket and the codec; until it
//! exists, every connection is unsealed and is for development only.
//! docs/streaming/design.md, "Where each piece lives".
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");

const Transport = @This();

io: Io,
stream: Io.net.Stream,
reader: Io.net.Stream.Reader,
writer: Io.net.Stream.Writer,
read_buffer: [4096]u8,
write_buffer: [4096]u8,
/// Cancellation may interrupt a frame; never reuse it or block on cleanup RPCs.
canceled: bool = false,

pub const Error = error{
    /// The size field is below a header, or above the negotiated msize or the buffer.
    Malformed,
    /// The peer closed the connection or it failed.
    Closed,
    Canceled,
};

/// Wraps a connected stream. `self` must not move afterwards: the reader and writer point
/// into it.
pub fn init(self: *Transport, io: Io, stream: Io.net.Stream) void {
    self.* = .{
        .io = io,
        .stream = stream,
        .reader = undefined,
        .writer = undefined,
        .read_buffer = undefined,
        .write_buffer = undefined,
    };
    self.reader = stream.reader(io, &self.read_buffer);
    self.writer = stream.writer(io, &self.write_buffer);
}

pub fn close(self: *Transport) void {
    self.stream.close(self.io);
}

/// The next whole message, as a slice of `buffer`. `limit` is the negotiated msize (or the
/// most this end accepts, before `Tversion`).
pub fn readMessage(self: *Transport, buffer: []u8, limit: u32) Error![]u8 {
    if (self.canceled) return error.Canceled;
    const r = &self.reader.interface;
    r.readSliceAll(buffer[0..4]) catch return self.streamFailure(self.reader.err);
    const size = std.mem.readInt(u32, buffer[0..4], .little);
    if (size < core.ninep.protocol.header_bytes or size > limit or size > buffer.len) return error.Malformed;
    r.readSliceAll(buffer[4..size]) catch return self.streamFailure(self.reader.err);
    return buffer[0..size];
}

/// Sends one whole message.
pub fn writeMessage(self: *Transport, bytes: []const u8) Error!void {
    if (self.canceled) return error.Canceled;
    const w = &self.writer.interface;
    w.writeAll(bytes) catch return self.streamFailure(self.writer.err);
    w.flush() catch return self.streamFailure(self.writer.err);
}

fn streamFailure(self: *Transport, cause: ?anyerror) Error {
    if (cause) |e| if (e == error.Canceled) {
        self.canceled = true;
        return error.Canceled;
    };
    return error.Closed;
}
