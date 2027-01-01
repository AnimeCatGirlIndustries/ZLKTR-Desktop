//! A TCP stream's bytes, for one of zlktr-core's links: some bytes received into the space
//! a link gives, and a link's bytes sent whole. Nothing here knows 9P: gathering bytes into
//! messages, and holding a message until it is sent, are the link's (core's
//! docs/spec/ninep.md, The link). The seal is the link's.
const std = @import("std");
const Io = std.Io;

pub const Error = error{
    /// The peer closed the connection or it failed.
    Closed,
    /// No byte moved within the limit given, or the deadline given has passed.
    Late,
    /// This computer could not wait for the socket: nothing the peer did.
    Unwaited,
    Canceled,
};

/// The largest message: what this computer asks as a client and the most it offers as a server.
/// It is what a deck asks; more bought nothing when it was read on the unit (zlktr-core's
/// docs/ninep-plan.md, Readings).
pub const msize: u32 = 64 * 1024;

/// The most sent at once under a limit. The limit is on the wait for room; the send after it
/// waits too, for all it is given, so it is given no more than a socket with room takes: 2 KiB
/// is the least macOS calls room.
const limited_send = 2048;

/// Some bytes into `into`: how many, at least one. Waits for them as long as `limit` says, and
/// takes none once it is a deadline that has passed: a peer that always has more to say gains
/// nothing by it.
pub fn read(io: Io, stream: Io.net.Stream, into: []u8, limit: Io.Timeout) Error!usize {
    if (passed(io, limit)) return error.Late;
    var data = [_][]u8{into};
    const result = io.operateTimeout(.{ .net_read = .{ .socket_handle = stream.socket.handle, .data = &data } }, limit) catch |e| return failed(e);
    const got = result.net_read catch return error.Closed;
    if (got.data_len == 0) return error.Closed;
    return got.data_len;
}

/// All of `bytes`. A `limit` that is a duration is each send's own, and starts again when
/// bytes were taken; a deadline is for them all.
pub fn writeAll(io: Io, stream: Io.net.Stream, bytes: []const u8, limit: Io.Timeout) Error!void {
    var at: usize = 0;
    while (at < bytes.len) {
        if (passed(io, limit)) return error.Late;
        const most = if (limit == .none) bytes.len - at else @min(bytes.len - at, limited_send);
        const data = [_][]const u8{bytes[at..][0..most]};
        const result = io.operateTimeout(.{ .net_write = .{ .socket_handle = stream.socket.handle, .data = &data } }, limit) catch |e| return failed(e);
        const n = result.net_write catch return error.Closed;
        if (n == 0) return error.Closed;
        at += n;
    }
}

fn passed(io: Io, limit: Io.Timeout) bool {
    return switch (limit) {
        .none, .duration => false,
        .deadline => |by| by.untilNow(io).raw.nanoseconds >= 0,
    };
}

fn failed(e: Io.OperateTimeoutError) Error {
    return switch (e) {
        error.Canceled => error.Canceled,
        error.Timeout => error.Late,
        error.ConcurrencyUnavailable => error.Unwaited,
    };
}
