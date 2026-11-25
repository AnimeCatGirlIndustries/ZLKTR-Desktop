//! The desktop's engine: no OS, no UI (docs/spec/platform.md). It takes `std.Io` and an
//! allocator from its host and drives zlktr-core's pure code.
pub const net = struct {
    pub const Transport = @import("net/Transport.zig");
    pub const Client = @import("net/Client.zig");
    pub const FakeDeck = @import("net/FakeDeck.zig");
    pub const Serve = @import("net/Serve.zig");
    pub const Advertisement = @import("net/Advertisement.zig");
    pub const Discovery = @import("net/Discovery.zig");
};

test {
    _ = net.Transport;
    _ = net.Client;
    _ = net.FakeDeck;
    _ = net.Serve;
    _ = net.Advertisement;
    _ = net.Discovery;
    _ = @import("net/mdns.zig");
    _ = @import("net/dirent.zig");
    _ = @import("net/test.zig");
}
