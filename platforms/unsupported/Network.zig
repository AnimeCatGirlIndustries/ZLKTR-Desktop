const std = @import("std");

pub fn multicast(_: std.Io, _: [4]u8) !std.Io.net.Socket {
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
