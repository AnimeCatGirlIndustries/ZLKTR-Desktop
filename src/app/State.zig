//! What a shell may read: sections the owner publishes, and the events it says
//! (docs/spec/app.md, Published state). A section is core's published value: the owner is
//! its one writer, and a shell copies it out in one attempt, trying again on its next turn
//! if it met a write. Nothing here points anywhere: every value is copied whole.
const std = @import("std");
const core = @import("zlktr_core");
const rt = core.rt;

const Text = core.text.Text;

pub const Name = Text(core.discovery.name_most);
/// A folder of this computer's, as its system names one.
pub const Path = Text(1024);
/// A folder's name under `audio/`.
pub const RootName = @import("net/Serve.zig").RootName;
/// A path in another device's tree: as long as any device holds one.
pub const TreePath = Text(core.constants.files.path_bytes);
pub const Unkept = Text(200);
pub const Interface = Text(std.Io.net.Interface.Name.max_len);

/// A uid as text, for a shell's line: the published sections hold a uid as its number, and
/// its text is Core's (`core.ids.Uid.text`).
pub fn uidText(uid: u64) [core.ids.Uid.text_bytes]u8 {
    return core.ids.Uid.from(uid).text();
}

test "a uid's text for a shell is Core's: sixteen digits, lower case" {
    try std.testing.expectEqualStrings("00000000000000a7", &uidText(0xa7));
    try std.testing.expectEqualStrings("fedcba9876543210", &uidText(0xfedc_ba98_7654_3210));
}

/// This computer on the network.
pub const This = struct {
    uid: u64 = 0,
    name: Name = .{},
    /// The port listened on; 0 while not listening.
    port: u16 = 0,
    /// The interface discovery is asked to run on; empty for none.
    interface: Interface = .{},
    /// The address announced, while announced.
    address: [4]u8 = @splat(0),
    discovery: enum(u8) { off, announced, retrying } = .off,
    /// Why nothing is kept in this run, in words; empty while what is set is kept.
    unkept: Unkept = .{},
};

/// What is served, and to how many.
pub const Share = struct {
    /// The library's name in the tree: `lib/<library>/audio`.
    library: [16]u8 = @splat('0'),
    /// Connections being served.
    connections: u8 = 0,
};

/// A folder a person added.
pub const Root = struct {
    uid: u64 = 0,
    /// Its folder's name under `audio/`.
    name: RootName = .{},
    /// Where it is on this computer.
    folder: Path = .{},
    standing: Standing = .opening,
    /// Its audio files, as its last scans found them.
    files: u32 = 0,
    /// A scan of it is under way.
    scanning: bool = false,

    pub const Standing = enum(u8) {
        /// Asked of the system, which has not answered.
        opening,
        served,
        /// Not there, or not to be opened: a disk unplugged. Looked for again and again.
        away,
    };
};

pub const roots_most = @import("net/Serve.zig").roots_most;

/// The roots' audio files: how many, their order, and those of the window a shell asked for.
pub const Files = struct {
    /// What a list shows of a text; a longer one ends in `…`.
    pub const Shown = Text(128);
    pub const window_most = 128;
    pub const Column = enum(u8) { title, artist, album, tempo, rating, length, format, rate, bits, file, folder };

    count: u32 = 0,
    column: Column = .title,
    down: bool = false,
    /// The first of `rows` in that order, counted from 0, and how many there are.
    first: u32 = 0,
    len: u32 = 0,
    rows: [window_most]File = @splat(.{}),
};

pub const File = struct {
    /// Its tag's, or the file's name where it has none.
    title: Files.Shown = .{},
    artist: Files.Shown = .{},
    album: Files.Shown = .{},
    file: Files.Shown = .{},
    /// Its root's name, and the folders to it.
    folder: Files.Shown = .{},
    /// Why no controller plays it, by Core's word; empty for one that plays, as far as its
    /// header says.
    refusal: Text(24) = .{},
    format: Text(8) = .{},
    /// 0 where the file does not say: tempo, stars, rate, bits.
    tempo_micro_bpm: u32 = 0,
    length_ms: ?u64 = null,
    rate_hz: u32 = 0,
    bits: u8 = 0,
    rating: u8 = 0,
};

/// A device heard or paired.
pub const Device = struct {
    uid: u64 = 0,
    kind: core.discovery.Kind = .other,
    name: Name = .{},
    /// Where it is reached, when known: port 0 when not.
    address: [4]u8 = @splat(0),
    port: u16 = 0,
    /// Its announcement stands now.
    heard: bool = false,
    /// A key is held for it.
    paired: bool = false,
};

pub const devices_most = 16;

/// A network this computer is on now, which a controller could reach it by: an interface
/// that is up and can multicast, and its IPv4 address.
pub const Network = struct {
    name: Interface = .{},
    address: [4]u8 = @splat(0),
};

pub const networks_most = 8;

pub const Pairing = struct {
    pub const digits = core.constants.ninep.pairing.code_digits;

    /// This computer's code, as ASCII digits, while one is shown.
    code: ?[digits]u8 = null,
    seconds_left: u8 = 0,
    tries_left: u8 = 0,
    /// A pairing with another device is under way.
    outward: bool = false,
};

const cut_mark = "…";

/// Words written into `buffer`. Longer than it, they end in `…`, cut between characters:
/// what is cut is seen to be. `buffer` has room for the mark.
pub fn words(buffer: []u8, comptime format: []const u8, args: anytype) []const u8 {
    var w: std.Io.Writer = .fixed(buffer);
    if (w.print(format, args)) |_| return w.buffered() else |_| {}
    var at = @min(w.end, buffer.len - cut_mark.len);
    // a byte that goes on a character is cut with the character's start
    while (at != 0 and at < w.end and buffer[at] & 0xC0 == 0x80) at -= 1;
    @memcpy(buffer[at..][0..cut_mark.len], cut_mark);
    return buffer[0 .. at + cut_mark.len];
}

test "words longer than their room end in a mark, cut between characters" {
    const t = std.testing;
    var room: [10]u8 = undefined;
    try t.expectEqualStrings("0123456789", words(&room, "{s}", .{"0123456789"}));
    try t.expectEqualStrings("0123456…", words(&room, "{s}", .{"0123456789a"}));
    // a character of two bytes across the cut goes whole
    try t.expectEqualStrings("012345…", words(&room, "{s}", .{"012345é789a"}));
    try t.expectEqualStrings("01234é…", words(&room, "{s}{s}", .{ "01234é", "789a" }));
}

/// One thing that happened, in the application's words: a shell shows the text as it is.
/// Longer than its room, it ends in `…` (`words`), so what matters is said first.
pub const Event = struct {
    pub const text_most = 506;

    /// Counts from 1; a gap is events a full ring lost.
    number: u32 = 0,
    len: u16 = 0,
    text: [text_most]u8 = undefined,

    pub fn slice(self: *const Event) []const u8 {
        return self.text[0..self.len];
    }
};

pub const Events = rt.Ring(Event, .{ .capacity = 256, .element_bytes = 512 });

this: rt.Published(This) = .{},
share: rt.Published(Share) = .{},
roots: rt.PublishedList(Root, roots_most) = .{},
files: rt.Published(Files) = .{},
devices: rt.PublishedList(Device, devices_most) = .{},
networks: rt.PublishedList(Network, networks_most) = .{},
pairing: rt.Published(Pairing) = .{},
/// The owner pushes; the one shell pops.
events: Events = .{},
