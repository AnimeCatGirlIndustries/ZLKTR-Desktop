//! A TCP stream's bytes, for one of zlktr-core's links: some bytes received into the space
//! a link gives, and a link's bytes sent whole. Nothing here knows 9P: gathering bytes into
//! messages, and holding a message until it is sent, are the link's (core's
//! docs/spec/ninep.md, The link). The seal (core plan step 15) will sit in the link.
const std = @import("std");
const Io = std.Io;

pub const Error = error{
    /// The peer closed the connection or it failed.
    Closed,
    Canceled,
};

/// Some bytes into `into`: how many, at least one. Waits for them.
pub fn read(io: Io, stream: Io.net.Stream, into: []u8) Error!usize {
    var data = [_][]u8{into};
    const n = stream.read(io, &data) catch |e| return if (e == error.Canceled) error.Canceled else error.Closed;
    if (n == 0) return error.Closed;
    return n;
}

/// All of `bytes`.
pub fn writeAll(io: Io, stream: Io.net.Stream, bytes: []const u8) Error!void {
    var at: usize = 0;
    while (at < bytes.len) {
        const data = [_][]const u8{bytes[at..]};
        const result = io.operate(.{ .net_write = .{ .socket_handle = stream.socket.handle, .data = &data } }) catch return error.Canceled;
        const n = result.net_write catch |e| return if (e == error.Canceled) error.Canceled else error.Closed;
        if (n == 0) return error.Closed;
        at += n;
    }
}
