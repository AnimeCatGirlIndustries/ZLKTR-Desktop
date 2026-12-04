//! What the network's tasks tell whoever started them: the application's owner, or a test.
//! A value, copied; nothing in it is borrowed. A task never changes application state
//! itself: it says what happened here and the owner does the rest (docs/spec/app.md).
const std = @import("std");
const core = @import("zlktr_core");
const Discovery = @import("Discovery.zig");

pub const Report = union(enum) {
    connection: enum {
        accepted,
        closed,
        /// Closed as it was accepted: as many as are served at once already are.
        turned_away,
    },
    /// A client attached: who it is and how it proved it.
    attached: struct { client: core.ids.Uid, proved: core.ninep.server.Peer.Proved },
    /// The code shown was answered or has lapsed: its view is to be read again.
    pairing,
    discovery: Standing,
    /// The devices heard now, whole: core's table, copied.
    devices: Devices,
};

pub const Devices = [Discovery.peers]?Discovery.Peer;

pub const Standing = union(enum) {
    /// Announced on this interface, at this address.
    announced: Discovery.Interface,
    /// An attempt failed at `stage`, and the next is `seconds` away.
    retrying: struct { stage: Discovery.Stage, why: anyerror, seconds: u8 },
};

/// Where reports go. `call` may be made from any task, and returns without waiting on
/// anything but room for the report.
pub const Sink = struct {
    context: *anyopaque,
    call: *const fn (context: *anyopaque, report: Report) void,

    pub fn tell(self: Sink, report: Report) void {
        self.call(self.context, report);
    }
};
