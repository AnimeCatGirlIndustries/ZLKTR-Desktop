//! The application: no operating system, no toolkit (docs/architecture.md). It takes
//! `std.Io`, an allocator and a `Host` from its shell and drives zlktr-core's pure code.
//! A shell posts `Command`s to the `App` and reads its `State`.
pub const App = @import("App.zig");
pub const Command = @import("Command.zig").Command;
pub const State = @import("State.zig");
pub const Host = @import("Host.zig");
pub const net = struct {
    /// Discovery on one interface: core's machine, and the sockets a platform gives it.
    pub const Discovery = @import("net/Discovery.zig");
    /// Whole lines from concurrent tasks: the trace.
    pub const Log = @import("net/Log.zig");
};

test {
    _ = App;
    _ = @import("Command.zig");
    _ = State;
    _ = @import("Store.zig");
    _ = @import("roots.zig");
    _ = @import("Files.zig");
    _ = @import("Scan.zig");
    _ = @import("value.zig");
    _ = net.Discovery;
    _ = @import("net/Plays.zig");
    _ = @import("net/Serve.zig");
    _ = @import("net/test.zig");
}
