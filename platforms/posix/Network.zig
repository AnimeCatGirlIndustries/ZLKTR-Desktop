//! Socket options absent from std.Io, and process signals. Datagrams and tasks
//! themselves remain on std.Io. This module is selected by the build target.
const std = @import("std");
const Io = std.Io;
const posix = std.posix;
const mdns = @import("zlktr_core").constants.mdns;

/// Join mDNS on the explicit local IPv4 interface, sharing UDP 5353 with Bonjour.
pub fn multicast(io: Io, address: [4]u8) !Io.net.Socket {
    const fd = std.c.socket(posix.AF.INET, posix.SOCK.DGRAM, 0);
    if (fd < 0) return error.MulticastSocketFailed;
    const socket: Io.net.Socket = .{ .handle = fd, .address = .{ .ip4 = .unspecified(mdns.port) } };
    errdefer socket.close(io);
    const yes: c_int = 1;
    try posix.setsockopt(fd, posix.SOL.SOCKET, posix.SO.REUSEADDR, std.mem.asBytes(&yes));
    if (@hasDecl(posix.SO, "REUSEPORT")) try posix.setsockopt(fd, posix.SOL.SOCKET, posix.SO.REUSEPORT, std.mem.asBytes(&yes));
    const local: std.c.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, mdns.port), .addr = 0 };
    if (std.c.bind(fd, @ptrCast(&local), @sizeOf(@TypeOf(local))) != 0) return error.MulticastBindFailed;
    const membership: [8]u8 = .{ mdns.group[0], mdns.group[1], mdns.group[2], mdns.group[3], address[0], address[1], address[2], address[3] };
    try posix.setsockopt(fd, posix.IPPROTO.IP, posix.IP.ADD_MEMBERSHIP, &membership);
    try posix.setsockopt(fd, posix.IPPROTO.IP, posix.IP.MULTICAST_IF, &address);
    const ttl: u8 = mdns.ip_ttl;
    try posix.setsockopt(fd, posix.IPPROTO.IP, posix.IP.MULTICAST_TTL, std.mem.asBytes(&ttl));
    return socket;
}

var stopping: std.atomic.Value(bool) = .init(false);

pub const Signals = struct {
    previous_int: posix.Sigaction,
    previous_term: posix.Sigaction,

    pub fn install() Signals {
        stopping.store(false, .release);
        var signals: Signals = undefined;
        const action: posix.Sigaction = .{ .handler = .{ .handler = stop }, .mask = posix.sigemptyset(), .flags = 0 };
        posix.sigaction(.INT, &action, &signals.previous_int);
        posix.sigaction(.TERM, &action, &signals.previous_term);
        return signals;
    }

    pub fn restore(self: *const Signals) void {
        posix.sigaction(.INT, &self.previous_int, null);
        posix.sigaction(.TERM, &self.previous_term, null);
    }

    pub fn wait(io: Io) anyerror!void {
        while (!stopping.load(.acquire)) try io.sleep(.fromMilliseconds(50), .awake);
    }
};

fn stop(_: posix.SIG) callconv(.c) void {
    stopping.store(true, .release);
}
