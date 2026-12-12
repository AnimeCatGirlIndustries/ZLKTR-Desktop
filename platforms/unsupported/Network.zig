const std = @import("std");

pub fn advertisement(_: std.Io, _: []const u8) !@import("app").net.Discovery.Options {
    return error.MulticastUnsupported;
}

pub const Signals = struct {
    pub fn install() Signals {
        return .{};
    }
    pub fn restore(_: *const Signals) void {}
    pub fn wait(io: std.Io) anyerror!void {
        while (true) try io.sleep(.fromSeconds(60), .awake);
    }
};

pub fn accepted(_: std.Io.net.Stream) void {}

/// No listener of the platform's: `std.Io`'s own is used.
pub const listen: ?*const fn (std.Io.net.IpAddress) anyerror!std.Io.net.Server = null;

/// No networks are found here.
pub fn networks(_: std.Io, _: *[@import("app").State.networks_most]@import("app").State.Network) usize {
    return 0;
}
