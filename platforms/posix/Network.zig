//! Socket options absent from std.Io, and process signals. Datagrams and tasks
//! themselves remain on std.Io. This module is selected by the build target.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const posix = std.posix;
const mdns = @import("zlktr_core").constants.mdns;
const Discovery = @import("app").net.Discovery;
const State = @import("app").State;
const Interfaces = @import("Interfaces.zig");

pub fn advertisement(io: Io, selection: []const u8) !Discovery.Options {
    var name: Io.net.Interface.Name = undefined;
    var preferred: ?[4]u8 = null;
    if (Io.net.Ip4Address.parse(selection, 0)) |ip| {
        if (!Interfaces.validAddress(ip.bytes)) return error.NotLocalUnicast;
        const list = try Interfaces.snapshot(io);
        name = try list.nameForAddress(ip.bytes);
        preferred = ip.bytes;
    } else |_| {
        if (selection.len == 0) return error.BadInterfaceName;
        for (selection) |ch| if (ch <= 0x20 or ch == 0x7f or ch == '/' or ch == '\\') return error.BadInterfaceName;
        name = try .fromSlice(selection);
    }
    return .{ .interface = name, .preferred_address = preferred, .current = Interfaces.current, .open = multicast, .receive = receive };
}

/// Join mDNS on the explicit local IPv4 interface, sharing UDP 5353 with Bonjour.
pub fn multicast(io: Io, selected: Discovery.Interface) !Io.net.Socket {
    const current = (try Interfaces.current(io, selected.name, selected.address)) orelse return error.InterfaceUnavailable;
    if (!current.eql(selected)) return error.InterfaceChanged;
    const fd = std.c.socket(posix.AF.INET, posix.SOCK.DGRAM, 0);
    if (fd < 0) return error.MulticastSocketFailed;
    const socket: Io.net.Socket = .{ .handle = fd, .address = .{ .ip4 = .unspecified(mdns.port) } };
    errdefer socket.close(io);
    if (std.c.fcntl(fd, posix.F.SETFD, @as(c_int, posix.FD_CLOEXEC)) < 0) return error.SocketFlagsFailed;
    const yes: c_int = 1;
    try posix.setsockopt(fd, posix.SOL.SOCKET, posix.SO.REUSEADDR, std.mem.asBytes(&yes));
    if (@hasDecl(posix.SO, "REUSEPORT")) try posix.setsockopt(fd, posix.SOL.SOCKET, posix.SO.REUSEPORT, std.mem.asBytes(&yes));
    const local: std.c.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, mdns.port), .addr = 0 };
    if (std.c.bind(fd, @ptrCast(&local), @sizeOf(@TypeOf(local))) != 0) return error.MulticastBindFailed;
    if (builtin.os.tag == .linux) {
        const membership: extern struct { group: [4]u8, address: [4]u8, index: c_int } = .{ .group = mdns.group, .address = selected.address, .index = @intCast(selected.index) };
        try posix.setsockopt(fd, posix.IPPROTO.IP, posix.IP.ADD_MEMBERSHIP, std.mem.asBytes(&membership));
        try posix.setsockopt(fd, posix.IPPROTO.IP, posix.IP.MULTICAST_IF, std.mem.asBytes(&membership));
        const no: c_int = 0;
        try posix.setsockopt(fd, posix.IPPROTO.IP, posix.IP.MULTICAST_ALL, std.mem.asBytes(&no));
    } else {
        const membership: extern struct { group: [4]u8, address: [4]u8 } = .{ .group = mdns.group, .address = selected.address };
        try posix.setsockopt(fd, posix.IPPROTO.IP, posix.IP.ADD_MEMBERSHIP, std.mem.asBytes(&membership));
        try posix.setsockopt(fd, posix.IPPROTO.IP, posix.IP.MULTICAST_IF, &selected.address);
        try posix.setsockopt(fd, posix.IPPROTO.IP, posix.IP.BOUND_IF, std.mem.asBytes(&selected.index));
    }
    const ttl: u8 = mdns.ip_ttl;
    try posix.setsockopt(fd, posix.IPPROTO.IP, posix.IP.MULTICAST_TTL, std.mem.asBytes(&ttl));
    try receiveMetadata(socket);
    return socket;
}

fn receiveMetadata(socket: Io.net.Socket) !void {
    const yes: c_int = 1;
    try posix.setsockopt(socket.handle, posix.IPPROTO.IP, posix.IP.PKTINFO, std.mem.asBytes(&yes));
    try posix.setsockopt(socket.handle, posix.IPPROTO.IP, posix.IP.RECVTTL, std.mem.asBytes(&yes));
}

pub fn receive(io: Io, socket: Io.net.Socket, bytes: []u8, timeout: Io.Timeout) !Discovery.Datagram {
    var control: [128]u8 align(posix.cmsg_align) = undefined;
    var message: Io.net.IncomingMessage = .init;
    message.control = &control;
    const failure, const count = socket.receiveManyTimeout(io, (&message)[0..1], bytes, .{}, timeout);
    if (failure) |err| return err;
    if (count != 1) return error.NoDatagram;
    var result: Discovery.Datagram = .{
        .data = message.data,
        .source = message.from,
        .truncated = message.flags.trunc,
        .control_truncated = message.flags.ctrunc,
    };
    if (!result.control_truncated) try decodeControl(&result, message.control);
    return result;
}

fn decodeControl(packet: *Discovery.Datagram, bytes: []const u8) !void {
    const header_bytes = std.mem.alignForward(usize, @sizeOf(posix.cmsghdr), posix.cmsg_align);
    var at: usize = 0;
    while (at < bytes.len) {
        if (bytes.len - at < header_bytes) return error.MalformedControl;
        const header = std.mem.bytesToValue(posix.cmsghdr, bytes[at..][0..@sizeOf(posix.cmsghdr)]);
        const length: usize = header.len;
        if (length < header_bytes or length > bytes.len - at) return error.MalformedControl;
        const data = bytes[at + header_bytes .. at + length];
        if (header.level == posix.IPPROTO.IP) {
            if (header.type == posix.IP.PKTINFO) {
                if (data.len != @sizeOf(posix.in_pktinfo)) return error.MalformedControl;
                const info = std.mem.bytesToValue(posix.in_pktinfo, data[0..@sizeOf(posix.in_pktinfo)]);
                if (info.ifindex <= 0 or packet.interface_index != null) return error.MalformedControl;
                packet.interface_index = @intCast(info.ifindex);
                packet.destination = @bitCast(info.addr);
            } else if (header.type == posix.IP.TTL or header.type == posix.IP.RECVTTL) {
                const ttl: c_int = if (data.len == 1) data[0] else if (data.len == @sizeOf(c_int))
                    std.mem.bytesToValue(c_int, data[0..@sizeOf(c_int)])
                else
                    return error.MalformedControl;
                if (ttl < 0 or ttl > 255 or packet.ttl != null) return error.MalformedControl;
                packet.ttl = @intCast(ttl);
            }
        }
        const step = std.mem.alignForward(usize, length, posix.cmsg_align);
        if (step >= bytes.len - at) break;
        at += step;
    }
}

/// The networks this computer is on now: each interface that is up, can multicast and is
/// not the loopback, once, with its first IPv4 address a device could reach.
pub fn networks(io: Io, out: *[State.networks_most]State.Network) usize {
    const list = Interfaces.snapshot(io) catch return 0;
    var count: usize = 0;
    for (list.rows[0..list.count]) |row| {
        if (!row.available or !Interfaces.validAddress(row.address)) continue;
        const name = row.name.toSlice();
        const listed = for (out[0..count]) |network| {
            if (std.mem.eql(u8, network.name.slice(), name)) break true;
        } else false;
        if (listed or count == out.len) continue;
        out[count] = .{ .name = State.Interface.of(name).?, .address = row.address };
        count += 1;
    }
    return count;
}

/// A TCP listener at an IPv4 address. A restart finds its port free at once
/// (`SO_REUSEADDR`), and a port another server listens on is refused: `SO_REUSEPORT`,
/// which `std.Io`'s own option also sets, would let two servers share it and the system
/// deal connections between them.
pub fn listen(address: Io.net.IpAddress) !Io.net.Server {
    const ip4 = switch (address) {
        .ip4 => |a| a,
        .ip6 => return error.AddressFamilyUnsupported,
    };
    const fd = std.c.socket(posix.AF.INET, posix.SOCK.STREAM, 0);
    if (fd < 0) return error.SocketFailed;
    errdefer _ = std.c.close(fd);
    if (std.c.fcntl(fd, posix.F.SETFD, @as(c_int, posix.FD_CLOEXEC)) < 0) return error.SocketFlagsFailed;
    const yes: c_int = 1;
    try posix.setsockopt(fd, posix.SOL.SOCKET, posix.SO.REUSEADDR, std.mem.asBytes(&yes));
    var local: std.c.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, ip4.port), .addr = @bitCast(ip4.bytes) };
    switch (posix.errno(std.c.bind(fd, @ptrCast(&local), @sizeOf(@TypeOf(local))))) {
        .SUCCESS => {},
        .ADDRINUSE => return error.AddressInUse,
        .ACCES => return error.AccessDenied,
        else => return error.BindFailed,
    }
    switch (posix.errno(std.c.listen(fd, 128))) {
        .SUCCESS => {},
        .ADDRINUSE => return error.AddressInUse,
        else => return error.ListenFailed,
    }
    var length: std.c.socklen_t = @sizeOf(@TypeOf(local));
    if (std.c.getsockname(fd, @ptrCast(&local), &length) != 0) return error.ListenFailed;
    return .{
        .socket = .{ .handle = fd, .address = .{ .ip4 = .{ .bytes = ip4.bytes, .port = std.mem.bigToNative(u16, local.port) } } },
        .options = {},
    };
}

/// A connection accepted: its replies sent as they are made, and a peer that vanished
/// found out and let go. With no keep-alive a peer that goes without a word (a cable, a
/// lid, a network left) holds its connection for ever. Probed after 10 s idle, every 5 s,
/// given up after 3: about 25 s. What the system refuses is left as it was.
pub fn accepted(stream: Io.net.Stream) void {
    const fd = stream.socket.handle;
    const set = struct {
        fn int(socket: posix.socket_t, level: i32, name: u32, value: c_int) void {
            posix.setsockopt(socket, level, name, std.mem.asBytes(&value)) catch {};
        }
    }.int;
    set(fd, posix.IPPROTO.TCP, posix.TCP.NODELAY, 1);
    set(fd, posix.SOL.SOCKET, posix.SO.KEEPALIVE, 1);
    set(fd, posix.IPPROTO.TCP, if (builtin.os.tag == .linux) posix.TCP.KEEPIDLE else posix.TCP.KEEPALIVE, 10);
    set(fd, posix.IPPROTO.TCP, posix.TCP.KEEPINTVL, 5);
    set(fd, posix.IPPROTO.TCP, posix.TCP.KEEPCNT, 3);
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

test {
    _ = Interfaces;
}

test "the networks found are each an interface once, never the loopback, at an address a device could reach" {
    const t = std.testing;
    var found: [State.networks_most]State.Network = undefined;
    const count = networks(t.io, &found);
    for (found[0..count], 0..) |network, i| {
        try t.expect(network.name.len != 0);
        try t.expect(Interfaces.validAddress(network.address));
        for (found[0..i]) |earlier| try t.expect(!std.mem.eql(u8, earlier.name.slice(), network.name.slice()));
    }
}

test "a port one server listens on is refused to a second, and is free again when the first has gone" {
    const t = std.testing;
    const io = t.io;
    var first = try listen(.{ .ip4 = .loopback(0) });
    const port = first.socket.address.getPort();
    try t.expect(port != 0);
    try t.expectError(error.AddressInUse, listen(.{ .ip4 = .loopback(port) }));
    // a connection made and closed by the server leaves the port waiting in the kernel:
    // the next listener takes it all the same
    const client = try first.socket.address.connect(io, .{ .mode = .stream });
    const served = try first.accept(io);
    served.close(io);
    client.close(io);
    first.deinit(io);
    var again = try listen(.{ .ip4 = .loopback(port) });
    again.deinit(io);
}

test "advertise accepts an interface name and rejects invalid local addresses and names" {
    const t = std.testing;
    const choice = try advertisement(t.io, "test0");
    try t.expectEqualStrings("test0", choice.interface.toSlice());
    try t.expect(choice.preferred_address == null);
    for ([_][]const u8{ "0.0.0.0", "127.0.0.1", "224.0.0.251", "255.255.255.255" }) |address| {
        try t.expectError(error.NotLocalUnicast, advertisement(t.io, address));
    }
    try t.expectError(error.BadInterfaceName, advertisement(t.io, "bad/name"));
    try t.expectError(error.BadInterfaceName, advertisement(t.io, "bad name"));
    try t.expectError(error.NameTooLong, advertisement(t.io, "this-interface-name-is-too-long"));
}

test "kernel UDP metadata retains source, destination, interface, TTL and truncation" {
    const t = std.testing;
    const io = t.io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const listener = try address.bind(io, .{ .mode = .dgram });
    defer listener.close(io);
    try receiveMetadata(listener);
    const sender = try address.bind(io, .{ .mode = .dgram });
    defer sender.close(io);
    const ttl: c_int = 37;
    try posix.setsockopt(sender.handle, posix.IPPROTO.IP, posix.IP.TTL, std.mem.asBytes(&ttl));
    try sender.send(io, &listener.address, "metadata");
    var bytes: [64]u8 = undefined;
    const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(2), .clock = .awake } };
    const message = try receive(io, listener, &bytes, timeout);
    try t.expectEqualStrings("metadata", message.data);
    try t.expectEqual(sender.address.getPort(), message.source.getPort());
    try t.expectEqual([4]u8{ 127, 0, 0, 1 }, message.destination.?);
    const list = try Interfaces.snapshot(io);
    const name = try list.nameForAddress(.{ 127, 0, 0, 1 });
    try t.expectEqual((try name.resolve(io)).index, message.interface_index.?);
    try t.expectEqual(@as(?u8, 37), message.ttl);
    try t.expect(!message.truncated and !message.control_truncated);
    try sender.send(io, &listener.address, "too long");
    const cut = try receive(io, listener, bytes[0..2], timeout);
    try t.expect(cut.truncated);
}

test "ancillary bounds reject malformed records and leave missing metadata explicit" {
    var packet: Discovery.Datagram = .{ .data = "", .source = .{ .ip4 = .loopback(1) } };
    try decodeControl(&packet, &.{});
    try std.testing.expect(packet.interface_index == null and packet.destination == null and packet.ttl == null);
    try std.testing.expectError(error.MalformedControl, decodeControl(&packet, &.{0}));
    var header: posix.cmsghdr = std.mem.zeroes(posix.cmsghdr);
    header.len = @intCast(@sizeOf(posix.cmsghdr) - 1);
    try std.testing.expectError(error.MalformedControl, decodeControl(&packet, std.mem.asBytes(&header)));
    header.len = @intCast(@sizeOf(posix.cmsghdr) + 1);
    try std.testing.expectError(error.MalformedControl, decodeControl(&packet, std.mem.asBytes(&header)));
}

test "an idle metadata receive is cancellable before its interface-check deadline" {
    const io = std.testing.io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try address.bind(io, .{ .mode = .dgram });
    defer socket.close(io);
    try receiveMetadata(socket);
    var bytes: [32]u8 = undefined;
    const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } };
    var reading = try io.concurrent(receive, .{ io, socket, &bytes, timeout });
    defer _ = reading.cancel(io) catch {};
    try std.testing.expectError(error.Canceled, reading.cancel(io));
}
