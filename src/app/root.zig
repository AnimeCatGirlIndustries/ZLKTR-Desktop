//! The desktop's engine: no OS, no UI (docs/spec/platform.md). It takes `std.Io` and an
//! allocator from its host and drives zlktr-core's pure code.
pub const net = struct {
    /// A stream's bytes for one of core's links.
    pub const Wire = @import("net/Wire.zig");
    /// A device reached as a client: core's client link, driven by its caller.
    pub const Remote = @import("net/Remote.zig");
    /// One accepted connection of a server: core's server link, a task a connection.
    pub const Server = @import("net/Server.zig");
    pub const FakeDeck = @import("net/FakeDeck.zig");
    pub const Serve = @import("net/Serve.zig");
    pub const Advertisement = @import("net/Advertisement.zig");
    pub const Discovery = @import("net/Discovery.zig");
};

test {
    _ = net.Wire;
    _ = net.Remote;
    _ = net.Server;
    _ = net.FakeDeck;
    _ = net.Serve;
    _ = net.Advertisement;
    _ = net.Discovery;
    _ = @import("net/test.zig");
}
