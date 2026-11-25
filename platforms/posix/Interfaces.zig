//! Local interface snapshots. No route probing or packets; selection stays on
//! the named interface when its address changes. All libc storage is released.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Discovery = @import("app").net.Discovery;
const c = @import("network_c");

pub const Row = struct {
    name: Io.net.Interface.Name,
    index: u32,
    address: [4]u8,
    available: bool,
};

const rows_most = 64;
pub const Snapshot = struct {
    rows: [rows_most]Row = undefined,
    count: usize = 0,

    pub fn nameForAddress(self: *const Snapshot, address: [4]u8) !Io.net.Interface.Name {
        var found: ?Row = null;
        for (self.rows[0..self.count]) |row| {
            if (!std.mem.eql(u8, &row.address, &address)) continue;
            if (found) |old| {
                if (old.index != row.index or !std.mem.eql(u8, old.name.toSlice(), row.name.toSlice())) return error.AmbiguousInterface;
            }
            found = row;
        }
        return (found orelse return error.AddressNotAssigned).name;
    }

    pub fn select(self: *const Snapshot, name: Io.net.Interface.Name, preferred: ?[4]u8) !?Discovery.Interface {
        var one: ?Row = null;
        var matching: ?Row = null;
        var ambiguous = false;
        for (self.rows[0..self.count]) |row| {
            if (!row.available or !validAddress(row.address) or !std.mem.eql(u8, row.name.toSlice(), name.toSlice())) continue;
            if (one) |old| {
                if (old.index != row.index or !std.mem.eql(u8, &old.address, &row.address)) ambiguous = true;
            }
            one = row;
            if (preferred) |address| if (std.mem.eql(u8, &row.address, &address)) {
                matching = row;
            };
        }
        const selected = matching orelse blk: {
            if (ambiguous) return error.AmbiguousInterfaceAddress;
            break :blk one orelse return null;
        };
        return .{ .name = selected.name, .index = selected.index, .address = selected.address };
    }
};

pub fn validAddress(address: [4]u8) bool {
    return address[0] != 0 and address[0] != 127 and address[0] < 224;
}

pub fn snapshot(io: Io) !Snapshot {
    try io.checkCancel();
    var head: [*c]c.struct_ifaddrs = null;
    if (c.getifaddrs(&head) != 0) return error.InterfaceLookupFailed;
    defer c.freeifaddrs(head);
    var result: Snapshot = .{};
    var cursor = head;
    var visited: usize = 0;
    while (cursor != null) : (cursor = cursor.*.ifa_next) {
        visited += 1;
        if (visited > 512) return error.TooManyInterfaces;
        const row = cursor.*;
        if (row.ifa_addr == null or row.ifa_addr.*.sa_family != std.posix.AF.INET) continue;
        if (result.count == rows_most) return error.TooManyInterfaceAddresses;
        if (row.ifa_name == null) return error.InterfaceWithoutName;
        const text = std.mem.span(@as([*:0]const u8, @ptrCast(row.ifa_name)));
        const name = try Io.net.Interface.Name.fromSlice(text);
        const index = c.if_nametoindex(row.ifa_name);
        if (index == 0) return error.InterfaceLookupChanged;
        const address: *const std.c.sockaddr.in = @ptrCast(@alignCast(row.ifa_addr));
        const needed = c.IFF_UP | c.IFF_RUNNING | c.IFF_MULTICAST;
        result.rows[result.count] = .{
            .name = name,
            .index = @intCast(index),
            .address = @bitCast(address.addr),
            .available = row.ifa_flags & needed == needed and row.ifa_flags & c.IFF_LOOPBACK == 0,
        };
        result.count += 1;
    }
    try io.checkCancel();
    return result;
}

pub fn current(io: Io, name: Io.net.Interface.Name, preferred: ?[4]u8) !?Discovery.Interface {
    const list = try snapshot(io);
    var selected = (try list.select(name, preferred)) orelse return null;
    if (builtin.os.tag == .macos) {
        // IFF_RUNNING means resources allocated on BSD, not necessarily carrier.
        // Media status is optional for virtual interfaces, explicit for physical ones.
        const fd = std.c.socket(std.posix.AF.INET, std.posix.SOCK.DGRAM, 0);
        if (fd < 0) return error.InterfaceStatusSocketFailed;
        defer _ = std.c.close(fd);
        var request: c.struct_ifmediareq = std.mem.zeroes(c.struct_ifmediareq);
        @memcpy(request.ifm_name[0..name.toSlice().len], name.toSlice());
        if (c.ioctl(fd, c.SIOCGIFMEDIA, &request) == 0) {
            if (request.ifm_status & c.IFM_AVALID != 0 and request.ifm_status & c.IFM_ACTIVE == 0) return null;
        } else {
            // Darwin's UNIX03 EOPNOTSUPP is distinct from ENOTSUP; use the
            // target headers, not a conflated errno alias.
            const err = std.c._errno().*;
            if (err == c.ENXIO or err == c.ENODEV) return null;
            if (err != c.ENOTSUP and err != c.EOPNOTSUPP and err != c.EINVAL and err != c.ENOTTY) return error.InterfaceStatusFailed;
        }
    } else if (builtin.os.tag == .linux) {
        // The counter also catches a carrier cycle with the same address between
        // polls. Missing sysfs leaves it explicitly unavailable.
        var path_buffer: [96]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buffer, "/sys/class/net/{s}/carrier_changes", .{name.toSlice()});
        var bytes: [22]u8 = undefined;
        const text = Io.Dir.cwd().readFile(io, path, &bytes) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            else => return selected,
        };
        selected.link_generation = std.fmt.parseInt(u64, std.mem.trim(u8, text, "\r\n"), 10) catch return error.InvalidCarrierGeneration;
    }
    return selected;
}

test "interface selection follows one name, retains a preferred address and refuses ambiguity" {
    const t = std.testing;
    const name: Io.net.Interface.Name = .fromSliceUnchecked("test0");
    const first: Row = .{ .name = name, .index = 7, .address = .{ 192, 0, 2, 20 }, .available = true };
    var list: Snapshot = .{};
    list.rows[0] = first;
    list.count = 1;
    try t.expectEqual(first.address, (try list.select(name, null)).?.address);
    list.rows[1] = .{ .name = name, .index = 7, .address = .{ 192, 0, 2, 21 }, .available = true };
    list.count = 2;
    try t.expectError(error.AmbiguousInterfaceAddress, list.select(name, null));
    try t.expectEqual(first.address, (try list.select(name, first.address)).?.address);
    list.rows[0].available = false;
    try t.expectEqual(list.rows[1].address, (try list.select(name, first.address)).?.address);
    list.rows[1].name = .fromSliceUnchecked("other0");
    try t.expect((try list.select(name, first.address)) == null);
    list.rows[1].address = first.address;
    try t.expectError(error.AmbiguousInterface, list.nameForAddress(first.address));
}

test "kernel interface snapshot has bounded, usable names and indexes" {
    const list = try snapshot(std.testing.io);
    try std.testing.expect(list.count > 0);
    for (list.rows[0..list.count]) |row| {
        try std.testing.expect(row.name.toSlice().len > 0);
        try std.testing.expect(row.index != 0);
        if (row.available and validAddress(row.address)) {
            if (try current(std.testing.io, row.name, row.address)) |selected| {
                try std.testing.expectEqualStrings(row.name.toSlice(), selected.name.toSlice());
                try std.testing.expect(validAddress(selected.address));
            }
        }
    }
}
