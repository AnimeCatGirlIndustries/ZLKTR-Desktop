//! Optional contract test against the current XZ checkout, without running its hardware.
const std = @import("std");
const app = @import("app");
const deck = @import("deck");
const core = @import("zlktr_core");

test "desktop discovery consumed by the current XZ decoder" {
    const uid = core.ids.Uid.from(0x42);
    const address = [4]u8{ 192, 0, 2, 20 };
    const advertisement = try app.net.Advertisement.init(uid, 5640, address, "Studio");
    var discovery = deck.net.discovery.Discovery(4).init(.from(0x1234), 564, "DECK");
    var bytes: [512]u8 = undefined;
    discovery.heard(try advertisement.packet(&bytes, false), 0);
    const peer = discovery.peer(uid) orelse return error.DesktopNotDiscovered;
    try std.testing.expectEqual(deck.net.discovery.Peer.Kind.desktop, peer.kind);
    try std.testing.expectEqualStrings("Studio", peer.nameText());
    try std.testing.expectEqual(address, peer.address);
    try std.testing.expectEqual(@as(u16, 5640), peer.port);
    discovery.heard(try advertisement.packet(&bytes, true), 100);
    try std.testing.expect(discovery.peer(uid) == null);
}
