//! What the application asks of its platform: the few things `std.Io` cannot answer
//! (docs/contracts/shells.md#the-contract). A shell makes one and hands it to the application.
//! A member is added with its first caller.
const std = @import("std");
const Io = std.Io;
const Discovery = @import("net/Discovery.zig");
const State = @import("State.zig");

context: *anyopaque,
/// Something was published or said. Called from any task; returns at once. The shell
/// reads on its own thread.
wake: *const fn (context: *anyopaque) void,
/// The directory the application's own files are kept in.
data: Io.Dir,
network: Network,

pub const Network = struct {
    /// Discovery's sockets and interface facts for an interface named by a person.
    advertisement: *const fn (interface: []const u8) anyerror!Discovery.Options,
    /// The options of a connection just accepted.
    accepted: *const fn (stream: Io.net.Stream) void,
    /// The networks this computer is on now, into `out`: how many.
    networks: *const fn (io: Io, out: *[State.networks_most]State.Network) usize,
    /// A TCP listener at an address, refused when another server holds its port: never with
    /// `std.Io`'s `reuse_address`, which lets a second server share the port.
    listen: *const fn (address: Io.net.IpAddress) anyerror!Io.net.Server,
};
