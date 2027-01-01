//! The network path end to end, over loopback: a client link and a server link, each
//! driven as the program drives it. Every server takes any free port.
const std = @import("std");
const core = @import("zlktr_core");
const Wire = @import("Wire.zig");
const Outward = @import("Outward.zig");
const Serve = @import("Serve.zig");
const Log = @import("Log.zig");
const T = @import("testing.zig");

const testing = std.testing;
const Io = std.Io;
const ninep = core.ninep;

const code: ninep.pairing.Code = "004217".*;
/// The key a client and this computer both hold, as after a pairing.
const key: ninep.pairing.Key = @splat(7);

fn names(bytes: []const u8, into: [][]const u8) !usize {
    var at: usize = 0;
    var count: usize = 0;
    while (try core.listing.next(bytes, &at)) |e| : (count += 1) into[count] = e.name;
    sort(into[0..count]);
    return count;
}

fn sort(list: [][]const u8) void {
    std.mem.sort([]const u8, list, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
}

/// A folder served as the one root, called `Music`, and what its server reported.
const Folder = struct {
    const root_uid: core.ids.Uid = .from(0xF0);

    tmp: std.testing.TmpDir,
    said: T.Recorder = .{},
    shared: Serve.Shared = undefined,
    listener: Io.net.Server = undefined,

    /// In place: the server's sink points here.
    fn make(self: *Folder, io: Io) !void {
        self.* = .{ .tmp = testing.tmpDir(.{}) };
        self.shared = .init(io, testing.allocator, .from(0xD0), .from(0x11B), T.asItIs, self.said.sink());
        self.shared.setName("zlktr desktop");
        try self.serve(io, root_uid, "Music", ".");
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        self.listener = try address.listen(io, .{});
    }

    fn close(self: *Folder, io: Io) void {
        self.listener.deinit(io);
        self.shared.deinit();
        self.tmp.cleanup();
    }

    /// A folder of the test's served as a root.
    fn serve(self: *Folder, io: Io, uid: core.ids.Uid, name: []const u8, path: []const u8) !void {
        const dir = try self.tmp.dir.openDir(io, path, .{ .iterate = true });
        errdefer dir.close(io);
        try self.shared.add(uid, Serve.RootName.of(name).?, dir);
    }

    /// A root served no longer.
    fn unserve(self: *Folder, uid: core.ids.Uid) void {
        self.shared.release(self.shared.remove(uid).?);
    }

    fn port(self: *const Folder) u16 {
        return self.listener.socket.address.getPort();
    }

    /// A client that resumes by the key both hold, as a deck does.
    fn client(self: *Folder, io: Io, me: core.ids.Uid) !T.Client {
        self.shared.keepSession(me, &key);
        return .resumed(io, self.port(), me, &key);
    }

    /// The root's folder in the tree: `lib/<uid>/audio/Music`.
    fn audio(remote: *T.Client, buffer: []u8) ![]const u8 {
        const libs = try T.readPath(remote, "lib");
        defer testing.allocator.free(libs);
        var at: usize = 0;
        const lib = (try core.listing.next(libs, &at)).?;
        try testing.expect(lib.directory and lib.name.len == 16);
        return std.fmt.bufPrint(buffer, "lib/{s}/audio/Music", .{lib.name});
    }
};

fn pattern(i: usize) u8 {
    return @truncate(i *% 2654435761 >> 7);
}

test "a deck-sized client finds the library, lists audio and reads a track whole; one that gives a code is refused" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    // 300,000 bytes: several reads at a deck's 64 KiB
    const track = try testing.allocator.alloc(u8, 300_000);
    defer testing.allocator.free(track);
    for (track, 0..) |*b, i| b.* = pattern(i);
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "track.wav", .data = track });
    try folder.tmp.dir.writeFile(io, .{ .sub_path = ".hidden", .data = "no" });
    try folder.tmp.dir.createDirPath(io, "crate");
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "crate/b.wav", .data = "bb" });

    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};

    // this computer shows no code, whoever asks
    {
        var stranger: T.Client = try .init(io, folder.port());
        defer stranger.deinit();
        try testing.expectError(error.Ended, stranger.open(.from(0x99), .{ .code = &code }));
        try testing.expectEqual(ninep.link.Ended{ .opening = .no_code_shown }, stranger.far.ended.?);
    }
    var remote = try folder.client(io, .from(0x1213_1415_1617_1819));

    var audio_buffer: [64]u8 = undefined;
    const audio = try Folder.audio(&remote, &audio_buffer);
    const listing = try T.readPath(&remote, audio);
    defer testing.allocator.free(listing);
    var found: [4][]const u8 = undefined;
    try testing.expectEqual(@as(usize, 2), try names(listing, &found)); // .hidden is not served
    try testing.expectEqualStrings("crate", found[0]);
    try testing.expectEqualStrings("track.wav", found[1]);

    var path_buffer: [128]u8 = undefined;
    const track_path = try std.fmt.bufPrint(&path_buffer, "{s}/track.wav", .{audio});
    const opened = try T.openPath(&remote, track_path);
    try testing.expectEqual(@as(u64, track.len), opened.bytes);
    try testing.expect(!opened.directory);
    const got = try T.readAll(&remote, opened.file, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, track, got);
    // a read at an offset is the file's bytes there, not a copy's
    var middle: [1000]u8 = undefined;
    try testing.expectEqual(@as(u32, 1000), (try remote.request(.{ .read = .{ .file = opened.file, .offset = 123_456, .into = &middle } })).read);
    try testing.expectEqualSlices(u8, track[123_456..][0..1000], &middle);
    try T.close(&remote, opened.file);

    var nested_buffer: [128]u8 = undefined;
    const got_b = try T.readPath(&remote, try std.fmt.bufPrint(&nested_buffer, "{s}/crate/b.wav", .{audio}));
    defer testing.allocator.free(got_b);
    try testing.expectEqualStrings("bb", got_b);

    // a dot name is not served, a file is no directory to walk through, and nothing is written
    var refused_buffer: [128]u8 = undefined;
    try testing.expectError(error.Refused, T.openPath(&remote, try std.fmt.bufPrint(&refused_buffer, "{s}/.hidden", .{audio})));
    try testing.expectEqual(@as(?core.Refusal, .no_such_file), remote.refused);
    try testing.expectError(error.Refused, T.openPath(&remote, try std.fmt.bufPrint(&refused_buffer, "{s}/track.wav/x", .{audio})));
    try testing.expectError(error.Refused, T.openPath(&remote, try std.fmt.bufPrint(&refused_buffer, "{s}/gone.wav", .{audio})));
    try testing.expectError(error.Refused, remote.request(.{ .open = .{ .path = track_path, .access = .write } }));
    try testing.expectEqual(@as(?core.Refusal, .read_only), remote.refused);

    remote.deinit();
    try testing.expectError(error.Canceled, server.cancel(io));
    // what happened was reported: both connections, and the one that attached
    var attached: usize = 0;
    for (folder.said.reports[0..folder.said.count]) |r| switch (r) {
        .attached => |client| {
            try testing.expectEqual(core.ids.Uid.from(0x1213_1415_1617_1819), client);
            attached += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), attached);
}

/// What a play's line written to `ctl` comes to, in an open of its own, as a deck writes one.
fn told(remote: *T.Client, line: []const u8) !?core.Refusal {
    const ctl = (try remote.request(.{ .open = .{ .path = "ctl", .access = .write } })).opened;
    const answer = remote.request(.{ .write = .{ .file = ctl.file, .offset = 0, .bytes = line } });
    try T.close(remote, ctl.file);
    const wrote = answer catch |e| return if (e == error.Refused) remote.refused.? else e;
    try testing.expectEqual(@as(u32, @intCast(line.len)), wrote.wrote);
    return null;
}

test "a play of a file served is kept once: reported again, after a restart, and with its file gone; any other is refused by its word" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    try folder.tmp.dir.createDirPath(io, "crate/deep");
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "crate/deep/b tone.wav", .data = "bb" });
    try folder.tmp.dir.symLink(io, "crate", "linked", .{ .is_directory = true });
    try folder.tmp.dir.createDirPath(io, "shut");
    try folder.tmp.dir.setFilePermissions(io, "shut", .fromMode(0), .{});
    defer folder.tmp.dir.setFilePermissions(io, "shut", .fromMode(0o755), .{}) catch {};
    var data = testing.tmpDir(.{});
    defer data.cleanup();
    const deck: core.ids.Uid = .from(0x1213);
    const song = "Music/crate/deep/b tone.wav";
    var version: u32 = undefined;
    var line_buffer: [core.ctl.played_bytes_most]u8 = undefined;
    for (0..2) |run| {
        folder.shared.plays = .{ .io = io, .gpa = testing.allocator, .dir = data.dir };
        defer {
            folder.shared.plays.?.deinit();
            folder.shared.plays = null;
        }
        var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
        defer _ = server.cancel(io) catch {};
        var remote = try folder.client(io, deck);
        defer remote.deinit();
        if (run == 0) {
            const opened = try T.openPath(&remote, "lib/000000000000011b/audio/" ++ song);
            version = opened.version;
            try T.close(&remote, opened.file);
        } else try folder.tmp.dir.deleteFile(io, "crate/deep/b tone.wav");

        const Case = struct { in: core.ids.Uid = .from(0x11B), play: u64 = 2, later: u32 = 0, path: []const u8 = song, to: ?core.Refusal };
        for ([_]Case{
            .{ .later = 1, .to = .unknown_item },
            .{ .path = "Music/crate/deep/c.wav", .to = .unknown_item },
            .{ .path = "Music/crate/deep", .to = .unknown_item },
            .{ .path = "Music/linked/deep/b tone.wav", .to = .unknown_item },
            .{ .path = "Music", .to = .unknown_item },
            .{ .path = "Music/shut/a.wav", .to = .unknown_item },
            .{ .path = "Other/crate/deep/b tone.wav", .to = .unknown_item },
            .{ .in = .from(0x11C), .to = .no_such_library },
            .{ .play = 1, .to = null },
            .{ .play = 1, .to = null },
            .{ .play = 1, .later = 1, .to = null },
        }) |case| {
            const line = try core.ctl.writePlayed(&line_buffer, .{ .library = case.in, .play = .from(case.play), .what = .{ .file = .{ .version = version + case.later, .path = case.path } } });
            try testing.expectEqual(case.to, try told(&remote, line));
        }
        try testing.expectEqual(core.Refusal.unknown_item, (try told(&remote, "played 000000000000011b 0000000000000002 track 0000000000000003\n")).?);
        try testing.expectEqual(core.Refusal.malformed, (try told(&remote, "play\n")).?);
        try testing.expectError(error.Refused, T.openPath(&remote, "ctl"));
        try testing.expectEqual(@as(?core.Refusal, .read_only), remote.refused);
    }
    const bytes = try data.dir.readFileAlloc(io, "plays.log", testing.allocator, .unlimited);
    defer testing.allocator.free(bytes);
    var log: core.plays.kept.Log = .{ .bytes = bytes };
    const entry = log.next().?;
    try testing.expectEqualDeep(core.plays.kept.Entry{ .at = entry.at, .by = deck, .play = .from(1), .root = Folder.root_uid, .version = version, .path = "crate/deep/b tone.wav" }, entry);
    try testing.expectEqual(null, log.next());
    try testing.expectEqual(bytes.len, log.whole);
    try testing.expectEqual(0, log.wrong);

    // a server that keeps none has no `ctl`
    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};
    var remote = try folder.client(io, deck);
    defer remote.deinit();
    try testing.expectError(error.Refused, told(&remote, "play\n"));
    try testing.expectEqual(@as(?core.Refusal, .no_such_file), remote.refused);
}

/// Core's session as a volume over a stream, as a deck reads this server: its sizes are a
/// deck's. Placed once, for its buffers.
const Volume = struct {
    const session = core.files.peer;
    const Peer = session.Peer(u32, .{ .files = 4, .requests = 4, .msize = Wire.msize, .flush_within_ns = 10 * std.time.ns_per_s });
    const at: core.files.op.Volume = .of(0);
    /// The file is in what is held: this caller keeps no table for the op to name.
    const unnamed: core.files.op.File = .{ .slot = 0, .generation = 0 };
    /// A server that stopped answering fails the test, and does not hold it.
    const limit: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } };

    io: Io,
    stream: Io.net.Stream,
    peer: Peer = .{},

    fn make(io: Io, port: u16, me: core.ids.Uid) !*Volume {
        const self = try testing.allocator.create(Volume);
        errdefer testing.allocator.destroy(self);
        self.* = .{ .io = io, .stream = try T.connect(io, port) };
        errdefer self.stream.close(io);
        self.peer.begin(me, .{ .session = &key }, @splat(0x55), Wire.msize);
        try testing.expectEqual(core.ids.Uid.from(0xD0), (try self.next()).opened);
        return self;
    }

    fn destroy(self: *Volume) void {
        self.stream.close(self.io);
        testing.allocator.destroy(self);
    }

    /// All that is due, sent.
    fn send(self: *Volume) !void {
        while (self.peer.link.pending()) |bytes| {
            try Wire.writeAll(self.io, self.stream, bytes, limit);
            self.peer.link.sent(bytes.len);
        }
    }

    /// What happened next, the stream's bytes moved until something has.
    fn next(self: *Volume) !Peer.Event {
        const link = &self.peer.link;
        while (true) {
            const event = self.peer.next();
            if (event != .none) return event;
            if (link.pending() != null) {
                try self.send();
                continue;
            }
            if (Wire.read(self.io, self.stream, link.space(), limit)) |n| link.arrived(n) else |e| {
                if (e != error.Closed) return e;
                link.closed();
            }
        }
    }

    fn do(self: *Volume, asked: core.files.op.Op, held: ?session.Held) !session.Result {
        try testing.expectEqual(session.Submit.flying, self.peer.submit(77, asked, held));
        const done = (try self.next()).done;
        try testing.expectEqual(@as(u32, 77), done.id);
        return done.result;
    }

    fn open(self: *Volume, path: [:0]const u8, access: core.files.op.Access) !session.Result {
        return self.do(.{ .open = .{ .volume = at, .path = path, .access = access } }, null);
    }

    fn readOf(offset: u64, into: []u8) core.files.op.Op {
        return .{ .read = .{ .file = unnamed, .offset = offset, .into = into } };
    }

    /// A folder's names, in order, each list going on from the last; the caller frees each.
    fn list(self: *Volume, path: [:0]const u8, into: [][]const u8) !struct { count: usize, lists: usize } {
        var held = (try self.open(path, .directory)).opened.held;
        var bytes: [2 * core.files.op.list_least]u8 = undefined;
        var count: usize = 0;
        errdefer for (into[0..count]) |name| testing.allocator.free(name);
        var lists: usize = 0;
        while (true) {
            const listed = (try self.do(.{ .list = .{ .file = unnamed, .into = &bytes } }, held)).listed;
            if (listed.bytes == 0) break;
            lists += 1;
            held.next = listed.next;
            var from: usize = 0;
            while (try core.listing.next(bytes[0..listed.bytes], &from)) |e| : (count += 1) into[count] = try testing.allocator.dupe(u8, e.name);
        }
        try testing.expectEqual(session.Result.ok, try self.do(.{ .close = unnamed }, held));
        sort(into[0..count]);
        return .{ .count = count, .lists = lists };
    }
};

test "a deck's file ops, by Core's session as a volume, are answered by this server: a folder listed piece by piece, reads together, one given up, faults, the end" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    const track = try testing.allocator.alloc(u8, 300_000);
    defer testing.allocator.free(track);
    for (track, 0..) |*b, i| b.* = pattern(i);
    // more names than one list holds
    const tracks = 40;
    var name_buffer: [120]u8 = undefined;
    for (0..tracks) |i| {
        const name = try std.fmt.bufPrint(&name_buffer, "{d:0>2} {s}.wav", .{ i, &@as([80]u8, @splat('n')) });
        try folder.tmp.dir.writeFile(io, .{ .sub_path = name, .data = "x" });
    }
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "track.wav", .data = track });

    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};
    folder.shared.keepSession(.from(0x1213_1415_1617_1819), &key);
    const volume = try Volume.make(io, folder.port(), .from(0x1213_1415_1617_1819));
    defer volume.destroy();

    var found: [tracks + 1][]const u8 = undefined;
    var libs: [2][]const u8 = undefined;
    const shared = (try volume.list("lib", &libs)).count;
    defer for (libs[0..shared]) |name| testing.allocator.free(name);
    try testing.expectEqual(@as(usize, 1), shared);
    var audio_buffer: [64]u8 = undefined;
    const audio = try std.fmt.bufPrintSentinel(&audio_buffer, "lib/{s}/audio/Music", .{libs[0]}, 0);
    const listed = try volume.list(audio, &found);
    defer for (found[0..listed.count]) |name| testing.allocator.free(name);
    try testing.expectEqual(found.len, listed.count);
    try testing.expect(listed.lists > 1);
    for (found[0..tracks], 0..) |name, i| try testing.expectEqual(i, try std.fmt.parseInt(usize, name[0..2], 10));
    try testing.expectEqualStrings("track.wav", found[tracks]);

    var path_buffer: [128]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buffer, "{s}/track.wav", .{audio}, 0);
    const opened = (try volume.open(path, .read)).opened;
    try testing.expectEqual(@as(u64, track.len), opened.bytes);

    // four reads outstanding together, each its own bytes, the last of them the file's end
    const piece = 60_000;
    const pieces = try testing.allocator.create([4][piece]u8);
    defer testing.allocator.destroy(pieces);
    const offsets = [4]u64{ 0, 60_001, 150_000, track.len - 1000 };
    for (pieces, offsets, 0..) |*into, offset, i| try testing.expectEqual(Volume.session.Submit.flying, volume.peer.submit(@intCast(i), Volume.readOf(offset, into), opened.held));
    try testing.expectEqual(Volume.session.Submit.full, volume.peer.submit(4, Volume.readOf(0, &pieces[0]), opened.held));
    var came: [4]bool = @splat(false);
    for (0..4) |_| {
        const done = (try volume.next()).done;
        try testing.expect(!came[done.id]);
        came[done.id] = true;
        const n = done.result.read;
        try testing.expectEqual(@as(u32, if (done.id == 3) 1000 else piece), n);
        try testing.expectEqualSlices(u8, track[@intCast(offsets[done.id])..][0..n], pieces[done.id][0..n]);
    }

    // one given up after it was sent fails at once, and its buffer is left alone whatever the
    // server answers; the server answers its flush, and the session goes on
    @memset(&pieces[0], '.');
    try testing.expectEqual(Volume.session.Submit.flying, volume.peer.submit(5, Volume.readOf(0, &pieces[0]), opened.held));
    try volume.send();
    volume.peer.late(5, T.now(io));
    try testing.expect(volume.peer.link.pending() != null);
    const late = volume.peer.next().done;
    try testing.expectEqual(@as(u32, 5), late.id);
    try testing.expectEqual(Volume.session.Result{ .failed = .late }, late.result);
    try testing.expectEqual(Volume.session.Result{ .read = piece }, try volume.do(Volume.readOf(7, &pieces[1]), opened.held));
    try testing.expectEqualSlices(u8, track[7..][0..piece], &pieces[1]);
    try testing.expect(std.mem.allEqual(u8, &pieces[0], '.'));
    // past the flush's time: one not answered would end the session
    volume.peer.overdue(.from(std.math.maxInt(u64)));

    var gone_buffer: [128]u8 = undefined;
    const faults = [_]struct { [:0]const u8, core.files.op.Access, core.files.op.Fault }{
        .{ try std.fmt.bufPrintSentinel(&gone_buffer, "{s}/gone.wav", .{audio}, 0), .read, .not_found },
        .{ path, .directory, .not_a_file },
        .{ audio, .read, .not_a_file },
        .{ path, .write, .read_only },
    };
    for (faults) |f| try testing.expectEqual(Volume.session.Result{ .failed = f[2] }, try volume.open(f[0], f[1]));
    try testing.expectEqual(Volume.session.Result.ok, try volume.do(.{ .close = Volume.unnamed }, opened.held));

    // the server stops: the end is said, and nothing more is asked
    try testing.expectError(error.Canceled, server.cancel(io));
    try testing.expectEqual(ninep.link.Ended{ .session = .closed }, (try volume.next()).ended);
    try testing.expectEqual(Volume.session.Submit{ .refused = .gone }, volume.peer.submit(6, .{ .close = Volume.unnamed }, opened.held));
}

test "a traced connection says when each request came and when each reply was sent" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "note.txt", .data = &@as([1000]u8, @splat('n')) });
    var buffer: [16 * 1024]u8 = undefined;
    var writer: Io.Writer = .fixed(&buffer);
    var log: Log = .{ .io = io, .writer = &writer };
    folder.shared.trace = &log;
    folder.shared.tracing.store(true, .monotonic);
    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};
    const before = Io.Clock.awake.now(io).toMicroseconds();
    {
        var remote = try folder.client(io, .from(0x1213_1415_1617_1819));
        defer remote.deinit();
        var audio_buffer: [64]u8 = undefined;
        var path: [128]u8 = undefined;
        testing.allocator.free(try T.readPath(&remote, try std.fmt.bufPrint(&path, "{s}/note.txt", .{try Folder.audio(&remote, &audio_buffer)})));
    }
    // ended and waited for: no line is being written
    _ = server.cancel(io) catch {};
    const after = Io.Clock.awake.now(io).toMicroseconds();

    var lines = std.mem.tokenizeScalar(u8, writer.buffered(), '\n');
    var last = before;
    var requests: usize = 0;
    var replies: usize = 0;
    var reads: usize = 0;
    var sealed: usize = 0;
    while (lines.next()) |line| {
        errdefer std.debug.print("{s}\n", .{line});
        var words = std.mem.tokenizeAny(u8, line, " ,");
        try testing.expectEqualStrings("9P", words.next().?);
        try testing.expectEqualStrings("#1", words.next().?);
        const at = try std.fmt.parseInt(i64, words.next().?, 10);
        try testing.expect(at >= last and at <= after);
        last = at;
        try testing.expectEqualStrings("us", words.next().?);
        const asks = std.mem.eql(u8, words.next().?, "<-");
        const kind = words.next().?;
        try testing.expect(try std.fmt.parseInt(usize, words.next().?, 10) >= 7);
        try testing.expectEqualStrings("bytes", words.next().?);
        // this client asks one thing at a time
        if (asks) {
            try testing.expectEqual(replies, requests);
            requests += 1;
            if (std.mem.eql(u8, kind, "tread")) reads += 1;
            try testing.expectEqualStrings("waited for", words.rest()[0.."waited for".len]);
        } else {
            replies += 1;
            try testing.expectEqual(requests, replies);
            // once one is sealed, every one after it is
            if (std.mem.eql(u8, kind, "sealed")) sealed += 1 else {
                try testing.expectEqual(0, sealed);
                try testing.expect(kind[0] == 'r');
            }
            try testing.expectEqualStrings("held up for", words.rest()[0.."held up for".len]);
        }
        while (words.next()) |word| if (std.fmt.parseInt(i64, word, 10)) |us| try testing.expect(us >= 0 and us <= after - before) else |_| {};
    }
    // in the clear: the version, the auth, and pairing's two records with the write between them
    try testing.expectEqual(5, replies - sealed);
    try testing.expect(reads >= 2 and sealed >= 4);
}

test "a directory of the tree's own read with no room for its next entry is refused malformed, not answered as its end" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};
    var remote = try folder.client(io, .from(0x1213_1415_1617_1819));
    defer remote.deinit();

    var audio_buffer: [64]u8 = undefined;
    const audio = try Folder.audio(&remote, &audio_buffer);
    const library = audio[0 .. audio.len - "/audio/Music".len];
    for ([_]struct { path: []const u8, first: []const u8 }{
        .{ .path = "", .first = "device" },
        .{ .path = "lib", .first = library["lib/".len..] },
        .{ .path = library, .first = "audio" },
        .{ .path = audio[0 .. audio.len - "/Music".len], .first = "Music" },
    }) |case| {
        const opened = try T.openPath(&remote, case.path);
        var into: [128]u8 = undefined;
        const one = core.listing.entryBytes(case.first.len);
        try testing.expectError(error.Refused, remote.request(.{ .read = .{ .file = opened.file, .offset = 0, .into = into[0 .. one - 1] } }));
        try testing.expectEqual(@as(?core.Refusal, .malformed), remote.refused);
        // with just its room, the entry
        const n = (try remote.request(.{ .read = .{ .file = opened.file, .offset = 0, .into = into[0..one] } })).read;
        var at: usize = 0;
        try testing.expectEqualStrings(case.first, (try core.listing.next(into[0..n], &at)).?.name);
        try testing.expectEqual(one, at);
        try T.close(&remote, opened.file);
    }
}

test "roots come and go while a controller is connected: each is a folder of audio, what is open of one removed is read on, and nothing more of it is found" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    try folder.tmp.dir.createDirPath(io, "more/crate");
    // one name in two roots, of one size and time or not: each is its own file
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "song.wav", .data = "first" });
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "more/song.wav", .data = "other" });
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "more/crate/deep.wav", .data = "deep" });
    var converted: std.ArrayList(u8) = .empty;
    defer converted.deinit(testing.allocator);
    try T.wavOf(&converted, 48_000, 60_000, null);
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "more/long.wav", .data = converted.items });

    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};
    var remote = try folder.client(io, .from(0x1213_1415_1617_1819));
    defer remote.deinit();
    var audio_buffer: [64]u8 = undefined;
    const first = try Folder.audio(&remote, &audio_buffer);
    const audio = first[0 .. first.len - "/Music".len];
    const Listed = struct {
        fn expect(client: *T.Client, path: []const u8, wanted: []const []const u8) !void {
            const listing = try T.readPath(client, path);
            defer testing.allocator.free(listing);
            var found: [Serve.roots_most][]const u8 = undefined;
            try testing.expectEqual(wanted.len, try names(listing, &found));
            for (wanted, found[0..wanted.len]) |name, got| try testing.expectEqualStrings(name, got);
        }
    };
    try Listed.expect(&remote, audio, &.{"Music"});

    const more: core.ids.Uid = .from(0xF1);
    try folder.serve(io, more, "More", "more");
    try Listed.expect(&remote, audio, &.{ "More", "Music" });
    var path: [128]u8 = undefined;
    // one converted of the root that stays, closed and held
    testing.allocator.free(try T.readPath(&remote, try std.fmt.bufPrint(&path, "{s}/Music/more/long.wav", .{audio})));
    const stays = T.held(&folder.shared.converted);
    try testing.expect(stays != 0);
    for ([_][]const u8{ "Music", "More" }, [_][]const u8{ "first", "other" }) |root, wanted| {
        const got = try T.readPath(&remote, try std.fmt.bufPrint(&path, "{s}/{s}/song.wav", .{ audio, root }));
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(wanted, got);
    }
    // up from one root and down into the other, in one walk
    {
        const got = try T.readPath(&remote, try std.fmt.bufPrint(&path, "{s}/More/crate/deep.wav", .{audio}));
        defer testing.allocator.free(got);
        try testing.expectEqualStrings("deep", got);
    }

    const plain = try T.openPath(&remote, try std.fmt.bufPrint(&path, "{s}/More/song.wav", .{audio}));
    const long = try T.openPath(&remote, try std.fmt.bufPrint(&path, "{s}/More/long.wav", .{audio}));
    folder.unserve(more);
    try Listed.expect(&remote, audio, &.{"Music"});
    for ([_][]const u8{ "More", "More/song.wav" }) |rel| {
        try testing.expectError(error.Refused, T.openPath(&remote, try std.fmt.bufPrint(&path, "{s}/{s}", .{ audio, rel })));
        try testing.expectEqual(@as(?core.Refusal, .no_such_file), remote.refused);
    }
    // the deck still plays what it had open
    const rest = try T.readAll(&remote, plain.file, testing.allocator);
    defer testing.allocator.free(rest);
    try testing.expectEqualStrings("other", rest);
    const whole = try T.readAll(&remote, long.file, testing.allocator);
    defer testing.allocator.free(whole);
    try testing.expectEqual(long.bytes, whole.len);
    try testing.expectEqual(2 * stays, T.held(&folder.shared.converted));
    try T.close(&remote, plain.file);
    try T.close(&remote, long.file);
    // and with the last of it closed, what was converted of it goes, the other root's not
    for (0..500) |_| {
        if (T.held(&folder.shared.converted) == stays) break;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    try testing.expectEqual(stays, T.held(&folder.shared.converted));

    // the last root gone, the library is there and empty
    const old = try T.openPath(&remote, try std.fmt.bufPrint(&path, "{s}/Music/song.wav", .{audio}));
    folder.unserve(Folder.root_uid);
    try Listed.expect(&remote, audio, &.{});
    // and one that comes back under its uid and name is found; the last file closed of the
    // folder as it was takes nothing converted of the one served now
    try folder.serve(io, Folder.root_uid, "Music", ".");
    try Listed.expect(&remote, audio, &.{"Music"});
    try T.close(&remote, old.file);
    try Listed.expect(&remote, audio, &.{"Music"});
    try testing.expectEqual(stays, T.held(&folder.shared.converted));
}

test "a root removed whose last file is closed while its conversion is being stopped lets the track go once" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    try folder.tmp.dir.createDirPath(io, "more");
    var wav: std.ArrayList(u8) = .empty;
    defer wav.deinit(testing.allocator);
    // hundreds of chunks: the conversion is still at work when it is stopped
    try T.wavOf(&wav, 48_000, 48_000 * 30, null);
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "more/long.wav", .data = wav.items });
    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};
    var remote = try folder.client(io, .from(0x1213));
    defer remote.deinit();
    var audio_buffer: [64]u8 = undefined;
    const audio = try Folder.audio(&remote, &audio_buffer);
    var path: [128]u8 = undefined;
    // nothing is held past its last close, so a close stops the conversion
    T.limit(&folder.shared.converted, 0);
    for (0..10) |i| {
        try folder.serve(io, .from(0x100 + i), "More", "more");
        const long = try T.openPath(&remote, try std.fmt.bufPrint(&path, "{s}/More/long.wav", .{audio[0 .. audio.len - "/Music".len]}));
        folder.unserve(.from(0x100 + i));
        try T.close(&remote, long.file);
    }
    for (0..500) |_| {
        if (T.held(&folder.shared.converted) == 0) break;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    try testing.expectEqual(0, T.held(&folder.shared.converted));
}

test "no more roots are served than there is room for, and a node on one removed is refused" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    var name: [8]u8 = undefined;
    for (1..Serve.roots_most) |i| try folder.serve(io, .from(i), try std.fmt.bufPrint(&name, "r{d}", .{i}), ".");
    try testing.expectError(error.Full, folder.serve(io, .from(99), "one more", "."));

    var host: Serve.Host = undefined;
    const scratch = try testing.allocator.alloc(u8, Serve.Host.scratch_bytes);
    defer testing.allocator.free(scratch);
    host.init(&folder.shared, undefined, scratch);
    defer host.deinit();
    const root = host.attach("", .{ .client = .from(0x1213), .proved = .session, .binding = undefined }, undefined).done.node;
    var qids: [ninep.protocol.max_walk_names]ninep.protocol.Qid = undefined;
    // from one root to another in one walk: the node is in the last, and holds no other
    const walked = host.walk(root, root, &.{ "lib", &folder.shared.library_text, "audio", "r1", "..", "r2" }, &qids, undefined).done;
    try testing.expectEqual(6, walked.count);
    try testing.expect(qids[3].path != qids[5].path);
    try testing.expectEqual(ninep.tree.qid(.audio), qids[4]);
    var text: [64]u8 = undefined;
    const stat = host.stat(walked.node, &text, undefined).done;
    try testing.expectEqualStrings("r2", stat.name);
    try testing.expectEqual(qids[5], stat.qid);

    folder.unserve(.from(2));
    folder.unserve(.from(1));
    try testing.expectEqual(core.Refusal.no_such_file, host.stat(walked.node, &text, undefined).refused);
    try testing.expectEqual(core.Refusal.no_such_file, host.open(walked.node, ninep.protocol.open_mode.read, undefined).refused);
    try testing.expectEqual(core.Refusal.no_such_file, host.walk(root, walked.node, &.{"a"}, &qids, undefined).refused);
    // up from it goes on
    try testing.expectEqual(ninep.tree.qid(.audio), q: {
        _ = host.walk(root, walked.node, &.{".."}, &qids, undefined).done;
        break :q qids[0];
    });
}

test "a name that is not 9P's text is left out of a listing, which a client reads whole" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    try folder.tmp.dir.createDir(io, "crate", .default_dir);
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "crate/a.txt", .data = "in" });
    folder.tmp.dir.writeFile(io, .{ .sub_path = "crate/b\xff.txt", .data = "out" }) catch |e| return switch (e) {
        // a system that takes no such name (macOS) has none to list
        error.BadPathName => error.SkipZigTest,
        else => e,
    };

    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};
    var remote = try folder.client(io, .from(0x2122_2324_2526_2728));
    defer remote.deinit();
    var audio_buffer: [64]u8 = undefined;
    var path: [128]u8 = undefined;
    const listing = try T.readPath(&remote, try std.fmt.bufPrint(&path, "{s}/crate", .{try Folder.audio(&remote, &audio_buffer)}));
    defer testing.allocator.free(listing);
    var found: [4][]const u8 = undefined;
    try testing.expectEqual(@as(usize, 1), try names(listing, &found));
    try testing.expectEqualStrings("a.txt", found[0]);
}

test "a path is served as far as this system opens one and a controller can ask for it: a name at the limit is listed and opens, one a byte past it is neither listed nor walked" {
    const io = testing.io;
    // a client's path has `lib/`, the library, `audio/` and the root's name before the file's, 33
    // bytes here, and all of it is held to Core's cap; the system's own limit is its longest
    // path, less the byte that ends it. macOS has the shorter of the two, Linux has not
    const most = core.constants.files.path_bytes;
    const limit = @min(std.fs.max_path_bytes - 1, most - 33);
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);

    // a folder whose path below the root is 24 bytes short of the limit, made a name
    // at a time since no call takes the whole path from outside
    const target = limit - 24;
    const whole = (target - 1) / 100;
    var rel: [core.constants.files.path_bytes]u8 = undefined;
    var rel_len: usize = 0;
    var at = try folder.tmp.dir.openDir(io, ".", .{});
    for (0..whole + 1) |i| {
        var name: [100]u8 = @splat('d');
        const len: usize = if (i < whole) 99 else target - 100 * whole;
        try at.createDir(io, name[0..len], .default_dir);
        const next = try at.openDir(io, name[0..len], .{});
        at.close(io);
        at = next;
        if (rel_len != 0) {
            rel[rel_len] = '/';
            rel_len += 1;
        }
        @memcpy(rel[rel_len..][0..len], name[0..len]);
        rel_len += len;
    }
    defer at.close(io);
    try testing.expectEqual(target, rel_len);
    const at_limit: [23]u8 = @splat('a');
    const past_limit: [24]u8 = @splat('b');
    const folder_past: [30]u8 = @splat('c');
    try at.writeFile(io, .{ .sub_path = &at_limit, .data = "in" });
    try at.writeFile(io, .{ .sub_path = &past_limit, .data = "out" });
    try at.createDir(io, &folder_past, .default_dir);

    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};
    var remote = try folder.client(io, .from(0x2122_2324_2526_2728));
    defer remote.deinit();
    var audio_buffer: [64]u8 = undefined;
    const audio = try Folder.audio(&remote, &audio_buffer);
    var path: [core.constants.files.path_bytes]u8 = undefined;

    const listing = try T.readPath(&remote, try std.fmt.bufPrint(&path, "{s}/{s}", .{ audio, rel[0..rel_len] }));
    defer testing.allocator.free(listing);
    var found: [4][]const u8 = undefined;
    try testing.expectEqual(@as(usize, 1), try names(listing, &found));
    try testing.expectEqualStrings(&at_limit, found[0]);

    const longest = try std.fmt.bufPrint(&path, "{s}/{s}/{s}", .{ audio, rel[0..rel_len], &at_limit });
    try testing.expectEqual(33 + limit, longest.len);
    const got = try T.readPath(&remote, longest);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("in", got);
    // where a client's own path has room for them, they are asked for
    if (33 + limit + 7 <= most) for ([_][]const u8{ &past_limit, &folder_past }) |past| {
        try testing.expectError(error.Refused, T.openPath(&remote, try std.fmt.bufPrint(&path, "{s}/{s}/{s}", .{ audio, rel[0..rel_len], past })));
        try testing.expectEqual(@as(?core.Refusal, .no_such_file), remote.refused);
    };

    try testing.expectError(error.Canceled, server.cancel(io));
}

test "a second connection is served while the first is open and idle; requests outstanding together are each answered; no node is lost to opens refused" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    const track = try testing.allocator.alloc(u8, 400_000);
    defer testing.allocator.free(track);
    for (track, 0..) |*b, i| b.* = pattern(i);
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "track.wav", .data = track });

    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};

    // the first connection is opened and left with nothing asked
    var idle = try folder.client(io, .from(0x1111));
    // the second resumes and reads while the first is still there
    var busy = try folder.client(io, .from(0x2222));
    var audio_buffer: [64]u8 = undefined;
    const audio = try Folder.audio(&busy, &audio_buffer);
    var path_buffer: [128]u8 = undefined;
    const track_path = try std.fmt.bufPrint(&path_buffer, "{s}/track.wav", .{audio});

    // more opens refused than a connection has nodes: each lets its node go
    var gone_buffer: [128]u8 = undefined;
    const gone = try std.fmt.bufPrint(&gone_buffer, "{s}/gone.wav", .{audio});
    for (0..100) |_| try testing.expectError(error.Refused, T.openPath(&busy, gone));

    // four reads outstanding together, each of a different part of the file
    const opened = try T.openPath(&busy, track_path);
    var parts: [4][50_000]u8 = undefined;
    var tokens: [4]ninep.client.Token = undefined;
    for (&tokens, 0..) |*t, i| t.* = busy.far.link.submit(.{ .read = .{ .file = opened.file, .offset = i * 100_000, .into = &parts[i] } }).token;
    var answered: [4]bool = @splat(false);
    for (0..4) |_| {
        const done = try busy.next();
        const which = for (tokens, 0..) |t, i| {
            if (t.slot == done.token.slot and t.generation == done.token.generation) break i;
        } else return error.TestUnexpectedResult;
        try testing.expectEqual(@as(u32, 50_000), done.done.read);
        answered[which] = true;
    }
    for (answered, 0..) |was, i| {
        try testing.expect(was);
        try testing.expectEqualSlices(u8, track[i * 100_000 ..][0..50_000], &parts[i]);
    }

    // and the first, idle all this time, is still served
    const device = try T.readPath(&idle, "device");
    defer testing.allocator.free(device);
    const said = (try core.model.device.Device.decode(device)).device;
    try testing.expectEqual(@as(?core.model.device.DeviceKind, .desktop), said.kind);
    try testing.expectEqualStrings("zlktr", said.program);
    // this connection is one of the eight: the record says what is left now
    try testing.expect(said.connections_free < Serve.connections_most);

    busy.deinit();
    idle.deinit();
    try testing.expectError(error.Canceled, server.cancel(io));
}

/// A peer that proves no key and keeps its connection busy: whether it was closed.
const Busy = struct {
    const version = "\x13\x00\x00\x00\x64\xff\xff\x00\x00\x01\x00\x06\x009P2000";
    const moment: Io.Timeout = .{ .duration = .{ .raw = .fromMilliseconds(50), .clock = .awake } };

    how: enum { a_byte_at_a_time, many_at_once, reading_no_reply },
    closed: bool = false,

    fn run(self: *Busy, io: Io, port: u16) Io.Cancelable!void {
        const stream = T.connect(io, port) catch return;
        defer stream.close(io);
        const began = T.now(io).value();
        var at: usize = 0;
        // far past any host's delay: a peer that is never closed ends the test all the same
        while (T.now(io).value() - began < 60 * std.time.ns_per_s) {
            const piece = switch (self.how) {
                .a_byte_at_a_time => version[at % version.len ..][0..1],
                // the next are there before these are answered
                .many_at_once, .reading_no_reply => &@as([100 * version.len]u8, @bitCast(@as([100][version.len]u8, @splat(version.*)))),
            };
            at += 1;
            self.turn(io, stream, piece) catch |e| switch (e) {
                // no room, or nothing said: a message this short is sent whole or not at all
                error.Late => {},
                error.Closed => {
                    self.closed = true;
                    return;
                },
                error.Canceled => return error.Canceled,
                error.Unwaited => return,
            };
        }
    }

    fn turn(self: *Busy, io: Io, stream: Io.net.Stream, piece: []const u8) Wire.Error!void {
        try Wire.writeAll(io, stream, piece, moment);
        var bytes: [4096]u8 = undefined;
        if (self.how != .reading_no_reply) _ = try Wire.read(io, stream, &bytes, moment);
    }
};

test "a connection that proves no key is closed when an opening's time is out, however busy it keeps, and one that did is kept past it" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    folder.shared.open_ms = 3000;
    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};
    var deck = try folder.client(io, .from(0x1111));
    defer deck.deinit();

    // accepted after the deck, so their time is out after the deck's would be
    var peers = [_]Busy{ .{ .how = .a_byte_at_a_time }, .{ .how = .many_at_once }, .{ .how = .reading_no_reply } };
    var running: Io.Group = .init;
    defer running.cancel(io);
    for (&peers) |*peer| try running.concurrent(io, Busy.run, .{ peer, io, folder.port() });
    try running.await(io);
    for (&peers) |*peer| {
        errdefer std.debug.print("never closed: {t}\n", .{peer.how});
        try testing.expect(peer.closed);
    }
    testing.allocator.free(try T.readPath(&deck, "device"));
}

const Converted = @import("Converted.zig");

/// A file of a folder that is a root of the test's own.
fn placeIn(dir: Io.Dir, rel: []const u8) Converted.Place {
    return .{ .root = .from(0xF0), .dir = dir, .rel = rel };
}

const form = core.audio.form;
const form_tags = core.audio.form_tags;
const converting = core.audio.converting;
const Converting = converting.Converting(@import("zlktr_mp3").Decoder);

/// A FLAC of `count` frames of 4,096 samples, 48,000 Hz, 16 bits, stereo: frame `i` holds
/// `i + 1` on the left and twice its negative on the right. A tempo and a title in its
/// comments, and a cover.
fn flacOf(list: *std.ArrayList(u8), count: u7) !void {
    const a = testing.allocator;
    // the front cover: its kind, its type, no description, no size said, nine bytes
    const picture = "\x00\x00\x00\x03" ++ "\x00\x00\x00\x0aimage/jpeg" ++ "\x00\x00\x00\x00" ++ @as([16]u8, @splat(0)) ++ "\x00\x00\x00\x09\xff\xd8cover\xff\xd9";
    const comments = "\x00\x00\x00\x00" ++ "\x02\x00\x00\x00" ++ "\x07\x00\x00\x00BPM=126" ++ "\x0c\x00\x00\x00TITLE=A song";
    try list.appendSlice(a, "fLaC\x00\x00\x00\x22");
    // the block's least and most samples, a frame's bytes not said; the rate in 20 bits,
    // the channels less one in 3, the bits less one in 5, the samples in 36; no digest
    try list.appendSlice(a, "\x10\x00\x10\x00\x00\x00\x00\x00\x00\x00");
    var word: [8]u8 = undefined;
    std.mem.writeInt(u64, &word, @as(u64, 48_000) << 44 | 1 << 41 | 15 << 36 | @as(u64, count) * 4096, .big);
    try list.appendSlice(a, &word);
    try list.appendNTimes(a, 0, 16);
    try list.appendSlice(a, "\x04\x00\x00" ++ .{comments.len});
    try list.appendSlice(a, comments);
    try list.appendSlice(a, "\x86\x00\x00" ++ .{picture.len});
    try list.appendSlice(a, picture);
    for (0..count) |i| {
        // fixed blocks, their size in 16 bits at the header's end; two channels, 16 bits;
        // the frame's number, its samples less one, the header's check; each channel a
        // constant subframe; the frame's check
        var frame: [16]u8 = .{ 0xFF, 0xF8, 0x70, 0x18, @as(u8, @intCast(i)), 0x0F, 0xFF } ++ @as([9]u8, @splat(0));
        const v: i16 = @intCast(i + 1);
        frame[7] = std.hash.crc.@"CRC-8/SMBUS".hash(frame[0..7]);
        std.mem.writeInt(i16, frame[9..11], v, .big);
        std.mem.writeInt(i16, frame[12..14], -2 * v, .big);
        std.mem.writeInt(u16, frame[14..16], std.hash.crc.@"CRC-16/UMTS".hash(frame[0..14]), .big);
        try list.appendSlice(a, &frame);
    }
}

/// An ID3v2.3 tag of a tempo and a cover, of odd length.
const tempo_and_cover = "ID3\x03\x00\x00\x00\x00\x00\x2f" ++ "TBPM\x00\x00\x00\x04\x00\x00\x00126" ++
    "APIC\x00\x00\x00\x17\x00\x00\x00image/jpeg\x00\x03\x00\xff\xd8cover\xff\xd9";

/// An AIFF at 48,000 Hz of `frames` frames, 16 bits, stereo, the first byte of a sample the
/// high one: a sawtooth left and half its negative right. `tempo_and_cover` after them.
fn aiffOf(list: *std.ArrayList(u8), frames: u32) !void {
    const a = testing.allocator;
    var word: [4]u8 = undefined;
    std.mem.writeInt(u32, &word, @intCast(4 + 26 + 16 + frames * 4 + 8 + tempo_and_cover.len + 1), .big);
    try list.appendSlice(a, "FORM");
    try list.appendSlice(a, &word);
    // two channels, the frames, 16 bits, the rate as an 80-bit float: 48,000 is 0xBB80
    // at the mantissa's top, 2 to the 15th
    try list.appendSlice(a, "AIFFCOMM\x00\x00\x00\x12\x00\x02");
    std.mem.writeInt(u32, &word, frames, .big);
    try list.appendSlice(a, &word);
    try list.appendSlice(a, "\x00\x10\x40\x0e\xbb\x80\x00\x00\x00\x00\x00\x00SSND");
    std.mem.writeInt(u32, &word, 8 + frames * 4, .big);
    try list.appendSlice(a, &word);
    try list.appendNTimes(a, 0, 8);
    for (0..frames) |i| {
        const left: i16 = @intCast(@as(i32, @intCast(i * 257 % 60_000)) - 30_000);
        std.mem.writeInt(i16, word[0..2], left, .big);
        std.mem.writeInt(i16, word[2..4], -@divTrunc(left, 2), .big);
        try list.appendSlice(a, &word);
    }
    std.mem.writeInt(u32, &word, tempo_and_cover.len, .big);
    try list.appendSlice(a, "ID3 ");
    try list.appendSlice(a, &word);
    try list.appendSlice(a, tempo_and_cover ++ "\x00");
}

/// An MP3 of `count` frames of silence, MPEG-1 at 128 kbit/s, 44,100 Hz, stereo, after
/// `tempo_and_cover` and the encoder's frame, which counts them.
fn mp3Of(list: *std.ArrayList(u8), count: u32) !void {
    const a = testing.allocator;
    try list.appendSlice(a, tempo_and_cover);
    var frame: [417]u8 = .{ 0xFF, 0xFB, 0x90, 0x00 } ++ @as([413]u8, @splat(0));
    frame[36..44].* = "Xing\x00\x00\x00\x01".*;
    std.mem.writeInt(u32, frame[44..48], count, .big);
    try list.appendSlice(a, &frame);
    @memset(frame[36..48], 0);
    for (0..count) |_| try list.appendSlice(a, &frame);
}

/// The tempo a deck reads of `file`.
fn tempoOf(file: []const u8) !?u32 {
    const source: core.tags.Bytes = .{ .bytes = file };
    var where: core.tags.Where = .{};
    return core.tags.tempoAt(source, where.step(source, file.len).at);
}

/// The page-form file core makes of `source`, a file whose version is `version`: every part
/// by core's own functions, the file held whole. What a served file is held against.
fn pageForm(source: []const u8, version: u32, out: *std.ArrayList(u8)) !void {
    const a = testing.allocator;
    const from: core.tags.Bytes = .{ .bytes = source };
    const header = try core.audio.parse(from, source.len);
    const room = try a.alloc(u8, form_tags.texts_bytes + form_tags.bytes_most);
    defer a.free(room);
    const tag = try form_tags.write(from, source.len, room[0..form_tags.texts_bytes], room[form_tags.texts_bytes..]);
    var count: form_tags.Pictures = .{};
    while (try count.next(from, source.len)) |_| {}
    const layout: form.Layout = .{ .frames = converting.framesOf(header).?, .tags = @intCast(tag.len), .pictures = count.chunkBytes() };

    try out.appendSlice(a, &layout.head(.{ .converter = core.constants.audio_form.converter_version, .version = version, .rate = header.rate(), .frames = header.frames() }));
    if (tag.len != 0) {
        try out.appendSlice(a, &layout.tagsHead());
        try out.appendSlice(a, tag);
        if (tag.len & 1 == 1) try out.append(a, 0);
    }
    try out.appendSlice(a, &layout.dataHead());
    const made = try a.create(Converting);
    defer a.destroy(made);
    made.begin(header);
    var rows: std.ArrayList(u8) = .empty;
    defer rows.deinit(a);
    var chunk: [converting.chunk_bytes]u8 = undefined;
    var chunk_rows: [converting.chunk_rows]core.model.waveform.Column = undefined;
    while (true) switch (made.step(.{ .bytes = source, .file_bytes = source.len, .read_end = true }, &chunk, &chunk_rows)) {
        .made => |m| {
            try out.appendSlice(a, chunk[0 .. m.frames * form.frame_bytes]);
            try rows.appendSlice(a, std.mem.sliceAsBytes(chunk_rows[0..m.rows]));
        },
        .done => break,
        .wait, .lost => return error.TestUnexpectedResult,
    };
    try out.appendSlice(a, &layout.waveformHead());
    try out.appendSlice(a, std.mem.sliceAsBytes(&made.overview.columns));
    try out.appendSlice(a, rows.items);
    if (count.chunkBytes() != 0) {
        try out.appendSlice(a, &layout.picturesHead());
        try out.appendSlice(a, &form_tags.picturesTagHead(count.chunkBytes()));
        var walk: form_tags.Pictures = .{};
        var head: [form_tags.Picture.head_most]u8 = undefined;
        while (try walk.next(from, source.len)) |picture| {
            try out.appendSlice(a, picture.head(&head));
            try out.appendSlice(a, source[@intCast(picture.bytes().offset)..][0..@intCast(picture.bytes().len)]);
        }
        if (count.chunkBytes() & 1 == 1) try out.append(a, 0);
    }
    try testing.expectEqual(layout.size(), out.items.len);
}

/// The entry called `name` in the directory at `path`.
fn entryOf(remote: *T.Client, path: []const u8, name: []const u8) !struct { bytes: u64, version: u32 } {
    const listing = try T.readPath(remote, path);
    defer testing.allocator.free(listing);
    var at: usize = 0;
    while (try core.listing.next(listing, &at)) |e| if (std.mem.eql(u8, e.name, name)) return .{ .bytes = e.bytes, .version = e.version };
    return error.TestUnexpectedResult;
}

test "a file a deck takes is served in a deck's page form: its size in a listing before a sample is made and the same at its open, its bytes core's, read from its end first or in order" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    // 48,000 Hz: converted. Several chunks, and several reads at a deck's 64 KiB.
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(testing.allocator);
    try T.wavOf(&source, 48_000, 60_000, "A song");
    try folder.tmp.dir.createDirPath(io, "crate");
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "crate/song.wav", .data = source.items });
    var plain: std.ArrayList(u8) = .empty;
    defer plain.deinit(testing.allocator);
    try T.wavOf(&plain, 44_100, 5000, null);
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "plain.wav", .data = plain.items });

    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};
    var remote = try folder.client(io, .from(0x2122_2324_2526_2728));
    defer remote.deinit();
    var audio_buffer: [64]u8 = undefined;
    const audio = try Folder.audio(&remote, &audio_buffer);
    var crate_buffer: [96]u8 = undefined;
    const crate = try std.fmt.bufPrint(&crate_buffer, "{s}/crate", .{audio});
    var path_buffer: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "{s}/song.wav", .{crate});

    // the listing says the served size and the source's version, with nothing converted
    const listed = try entryOf(&remote, crate, "song.wav");
    try testing.expectEqual(@as(u64, 0), T.held(&folder.shared.converted));
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(testing.allocator);
    try pageForm(source.items, listed.version, &expected);
    try testing.expectEqual(@as(u64, expected.items.len), listed.bytes);
    try testing.expect(listed.bytes != source.items.len);

    // from its end first: the pictures' chunk is made last
    const opened = try T.openPath(&remote, path);
    try testing.expectEqual(listed.bytes, opened.bytes);
    try testing.expectEqual(listed.version, opened.version);
    var tail: [40]u8 = undefined;
    const tail_at = expected.items.len - tail.len;
    try testing.expectEqual(@as(u32, tail.len), (try remote.request(.{ .read = .{ .file = opened.file, .offset = tail_at, .into = &tail } })).read);
    try testing.expectEqualSlices(u8, expected.items[tail_at..], &tail);
    const got = try T.readAll(&remote, opened.file, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, expected.items, got);
    try T.close(&remote, opened.file);

    // what a deck reads of it: the form by its first 84 bytes, the source by its mark, its
    // tempo from the tags before the audio and its cover from the pictures after
    const mark = (try form.markOf(got[0..form.head_bytes])).?;
    try testing.expectEqual(@as(u32, 48_000), mark.source_rate);
    try testing.expectEqual(@as(u64, 60_000), mark.source_frames);
    try testing.expectEqual(@as(u64, 55_125), mark.frames);
    try testing.expectEqual(listed.version, mark.source_version);
    try testing.expectEqual(@as(?u32, 126_000_000), try tempoOf(got));
    var cover: [16]u8 = undefined;
    var find: core.audio.picture.Find = .of(try core.audio.parse(core.tags.Bytes{ .bytes = got }, got.len));
    try testing.expectEqual(core.audio.picture.Result{ .jpeg = 9 }, find.step(core.tags.Bytes{ .bytes = got }, got.len, &cover));

    // a second open is the same track, held once
    const again = try T.readPath(&remote, path);
    defer testing.allocator.free(again);
    try testing.expectEqualSlices(u8, expected.items, again);
    try testing.expectEqual(@as(u64, expected.items.len), T.held(&folder.shared.converted));

    // a file in the page form already is served as it is, and nothing is made of it
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "made.wav", .data = expected.items });
    const held = T.held(&folder.shared.converted);
    try testing.expectEqual(@as(u64, expected.items.len), (try entryOf(&remote, audio, "made.wav")).bytes);
    var made_path: [96]u8 = undefined;
    const made_got = try T.readPath(&remote, try std.fmt.bufPrint(&made_path, "{s}/made.wav", .{audio}));
    defer testing.allocator.free(made_got);
    try testing.expectEqualSlices(u8, expected.items, made_got);
    try testing.expectEqual(held, T.held(&folder.shared.converted));

    // a file already at a deck's rate, with no tags: its own samples, a zero byte under
    // each, and no chunk of tags or pictures
    var plain_path: [96]u8 = undefined;
    const plain_got = try T.readPath(&remote, try std.fmt.bufPrint(&plain_path, "{s}/plain.wav", .{audio}));
    defer testing.allocator.free(plain_got);
    try testing.expectEqual(form.head_bytes + 8 + 5000 * 6 + form.Wave.lead_bytes + form.Wave.overview_bytes + 4 * 12, plain_got.len);
    for (0..5000) |i| {
        const from = plain.items[44 + i * 4 ..][0..4];
        try testing.expectEqualSlices(u8, &.{ 0, from[0], from[1], 0, from[2], from[3] }, plain_got[form.head_bytes + 8 + i * 6 ..][0..6]);
    }
}

test "an AIFF, and a FLAC and an MP3 of more frames than the decoding keeps places of, are served in a deck's page form: their bytes core's, their tempo and cover read from what was served" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    var flac: std.ArrayList(u8) = .empty;
    defer flac.deinit(testing.allocator);
    try flacOf(&flac, 100);
    var mp3: std.ArrayList(u8) = .empty;
    defer mp3.deinit(testing.allocator);
    try mp3Of(&mp3, 100);
    var aiff: std.ArrayList(u8) = .empty;
    defer aiff.deinit(testing.allocator);
    try aiffOf(&aiff, 60_000);
    // the same samples as a WAV: its audio is the AIFF's, whatever order the bytes lie in
    var wav: std.ArrayList(u8) = .empty;
    defer wav.deinit(testing.allocator);
    try T.wavOf(&wav, 48_000, 60_000, null);
    var same: std.ArrayList(u8) = .empty;
    defer same.deinit(testing.allocator);
    try pageForm(wav.items, 0, &same);
    const sources = [_]struct { name: []const u8, bytes: []const u8 }{
        .{ .name = "song.flac", .bytes = flac.items },
        .{ .name = "song.mp3", .bytes = mp3.items },
        .{ .name = "song.aiff", .bytes = aiff.items },
    };
    for (sources) |source| try folder.tmp.dir.writeFile(io, .{ .sub_path = source.name, .data = source.bytes });

    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};
    var remote = try folder.client(io, .from(0x5152_5354_5556_5758));
    defer remote.deinit();
    var audio_buffer: [64]u8 = undefined;
    const audio = try Folder.audio(&remote, &audio_buffer);
    for (sources) |source| {
        const listed = try entryOf(&remote, audio, source.name);
        var path_buffer: [96]u8 = undefined;
        const got = try T.readPath(&remote, try std.fmt.bufPrint(&path_buffer, "{s}/{s}", .{ audio, source.name }));
        defer testing.allocator.free(got);
        var expected: std.ArrayList(u8) = .empty;
        defer expected.deinit(testing.allocator);
        try pageForm(source.bytes, listed.version, &expected);
        try testing.expectEqual(@as(u64, expected.items.len), listed.bytes);
        try testing.expectEqualSlices(u8, expected.items, got);
        try testing.expectEqual(@as(?u32, 126_000_000), try tempoOf(got));
        var cover: [16]u8 = undefined;
        var find: core.audio.picture.Find = .of(try core.audio.parse(core.tags.Bytes{ .bytes = got }, got.len));
        try testing.expectEqual(core.audio.picture.Result{ .jpeg = 9 }, find.step(core.tags.Bytes{ .bytes = got }, got.len, &cover));
        const at: usize = @intCast((try core.audio.parse(core.tags.Bytes{ .bytes = got }, got.len)).audioOffset());
        if (std.mem.endsWith(u8, source.name, "aiff")) {
            const audio_bytes = 55_125 * form.frame_bytes;
            try testing.expectEqualSlices(u8, same.items[form.head_bytes + 8 ..][0..audio_bytes], got[at..][0..audio_bytes]);
        } else if (std.mem.endsWith(u8, source.name, "flac")) {
            // well inside the 51st frame of the source: 51 on the left, twice its negative
            // on the right, a zero byte under each
            const frame: usize = (50 * 4096 + 2048) * 147 / 160;
            try testing.expectEqualSlices(u8, &.{ 0, 51, 0, 0, 0x9a, 0xff }, got[at + frame * form.frame_bytes ..][0..6]);
        }
    }
}

test "what a deck does not take is served as it is; a source that changes is another track at its next open, and an open file's bytes do not change" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    // 64,000 Hz is no rate a deck takes
    var odd: std.ArrayList(u8) = .empty;
    defer odd.deinit(testing.allocator);
    try T.wavOf(&odd, 64_000, 3000, "A song");
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "odd.wav", .data = odd.items });
    var first: std.ArrayList(u8) = .empty;
    defer first.deinit(testing.allocator);
    try T.wavOf(&first, 48_000, 20_000, null);
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "song.wav", .data = first.items });

    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};
    var remote = try folder.client(io, .from(0x3132_3334_3536_3738));
    defer remote.deinit();
    var audio_buffer: [64]u8 = undefined;
    const audio = try Folder.audio(&remote, &audio_buffer);

    var odd_path: [96]u8 = undefined;
    try testing.expectEqual(@as(u64, odd.items.len), (try entryOf(&remote, audio, "odd.wav")).bytes);
    const odd_got = try T.readPath(&remote, try std.fmt.bufPrint(&odd_path, "{s}/odd.wav", .{audio}));
    defer testing.allocator.free(odd_got);
    try testing.expectEqualSlices(u8, odd.items, odd_got);
    try testing.expectEqual(@as(u64, 0), T.held(&folder.shared.converted));

    var path_buffer: [96]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "{s}/song.wav", .{audio});
    const held = try T.openPath(&remote, path);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(testing.allocator);
    try pageForm(first.items, held.version, &expected);
    try testing.expectEqual(@as(u64, expected.items.len), held.bytes);
    // read whole, so its conversion has ended: a source written while it is converted
    // fails the conversion instead
    const got_first = try T.readAll(&remote, held.file, testing.allocator);
    defer testing.allocator.free(got_first);
    try testing.expectEqualSlices(u8, expected.items, got_first);

    // a header that counts more audio than the file holds: served as it is, as a deck
    // refuses it, and no memory taken on its word
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "short.wav", .data = first.items[0 .. first.items.len / 2] });
    try testing.expectEqual(@as(u64, first.items.len / 2), (try entryOf(&remote, audio, "short.wav")).bytes);

    // the source is written again, longer, while the first open stands
    var second: std.ArrayList(u8) = .empty;
    defer second.deinit(testing.allocator);
    try T.wavOf(&second, 48_000, 30_000, null);
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "song.wav", .data = second.items });
    const later = try T.openPath(&remote, path);
    var expected_now: std.ArrayList(u8) = .empty;
    defer expected_now.deinit(testing.allocator);
    try pageForm(second.items, later.version, &expected_now);
    try testing.expectEqual(@as(u64, expected_now.items.len), later.bytes);
    try testing.expectEqual(later.bytes, (try entryOf(&remote, audio, "song.wav")).bytes);
    const got_now = try T.readAll(&remote, later.file, testing.allocator);
    defer testing.allocator.free(got_now);
    try testing.expectEqualSlices(u8, expected_now.items, got_now);
    // the first open still reads the conversion it opened, and nothing of the old source
    // is held once it is closed
    const got_held = try T.readAll(&remote, held.file, testing.allocator);
    defer testing.allocator.free(got_held);
    try testing.expectEqualSlices(u8, expected.items, got_held);
    try T.close(&remote, held.file);
    try testing.expectEqual(@as(u64, expected.items.len + expected_now.items.len), T.held(&folder.shared.converted));
    const third = try T.openPath(&remote, path);
    try testing.expectEqual(@as(u64, expected_now.items.len), T.held(&folder.shared.converted));
    try T.close(&remote, third.file);
    try T.close(&remote, later.file);
}

test "converted tracks are held up to the limit: past it the one opened longest ago goes first, never one that is open" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    var sizes: [3]u64 = undefined;
    inline for (.{ "a.wav", "b.wav", "c.wav" }, 0..) |name, i| {
        var source: std.ArrayList(u8) = .empty;
        defer source.deinit(testing.allocator);
        try T.wavOf(&source, 44_100, 10_000 + 1000 * @as(u32, i), null);
        try folder.tmp.dir.writeFile(io, .{ .sub_path = name, .data = source.items });
    }
    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};
    var remote = try folder.client(io, .from(0x4142_4344_4546_4748));
    defer remote.deinit();
    var audio_buffer: [64]u8 = undefined;
    const audio = try Folder.audio(&remote, &audio_buffer);
    const cache = &folder.shared.converted;
    var paths: [3][96]u8 = undefined;
    var names_of: [3][]const u8 = undefined;
    inline for (.{ "a.wav", "b.wav", "c.wav" }, 0..) |name, i| {
        names_of[i] = try std.fmt.bufPrint(&paths[i], "{s}/{s}", .{ audio, name });
        sizes[i] = (try entryOf(&remote, audio, name)).bytes;
    }

    // room for any two of them
    T.limit(cache, sizes[1] + sizes[2] + 1);
    const a = try T.openPath(&remote, names_of[0]);
    const whole_a = try T.readAll(&remote, a.file, testing.allocator);
    defer testing.allocator.free(whole_a);
    const b = try T.openPath(&remote, names_of[1]);
    const whole_b = try T.readAll(&remote, b.file, testing.allocator);
    defer testing.allocator.free(whole_b);
    try testing.expectEqual(sizes[0] + sizes[1], T.held(cache));
    // both open: the third is held past the limit, and neither goes
    const c = try T.openPath(&remote, names_of[2]);
    const whole_c = try T.readAll(&remote, c.file, testing.allocator);
    defer testing.allocator.free(whole_c);
    try testing.expectEqual(sizes[0] + sizes[1] + sizes[2], T.held(cache));
    // at a close what is past the limit goes: the one just closed, the only one not open
    try T.close(&remote, a.file);
    try testing.expectEqual(sizes[1] + sizes[2], T.held(cache));
    try T.close(&remote, b.file);
    try T.close(&remote, c.file);
    try testing.expectEqual(sizes[1] + sizes[2], T.held(cache));
    // at an open that needs room, the one opened longest ago goes: `b`, and `c` stays
    const a_again = try T.openPath(&remote, names_of[0]);
    try testing.expectEqual(sizes[0] + sizes[2], T.held(cache));
    const whole_again = try T.readAll(&remote, a_again.file, testing.allocator);
    defer testing.allocator.free(whole_again);
    try testing.expectEqualSlices(u8, whole_a, whole_again);
    // with room for neither, the one closed goes and the open one stays
    const c_again = try T.openPath(&remote, names_of[2]);
    T.limit(cache, 0);
    try T.close(&remote, c_again.file);
    try testing.expectEqual(sizes[0], T.held(cache));
    try T.close(&remote, a_again.file);
    try testing.expectEqual(@as(u64, 0), T.held(cache));
}

test "a track nobody has open is let go while it is still being made, and a read of a conversion that failed is refused whatever was made" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // long enough that its conversion is many chunks
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(testing.allocator);
    try T.wavOf(&source, 48_000, 2_000_000, null);
    try tmp.dir.writeFile(io, .{ .sub_path = "long.wav", .data = source.items });
    var cache: Converted = .{ .io = io, .gpa = testing.allocator };
    defer cache.clear();

    const first = try tmp.dir.openFile(io, "long.wav", .{});
    const st = try first.stat(io);
    const plan = (try cache.plan(placeIn(tmp.dir, "long.wav"), st, first)).?;
    const track = cache.open(placeIn(tmp.dir, "long.wav"), st, plan, first).?;
    var head: [84]u8 = undefined;
    try testing.expectEqual(@as(?usize, 84), track.read(0, &head, &false));
    // with room for nothing, its close stops the conversion, and its bytes go
    T.limit(&cache, 0);
    cache.close(track);
    // (were it not stopped it would end whole, and be held: the wait ends either way. A
    // conversion that had already ended at the close is let go whole, the stop not tried:
    // 450 chunks made in the time of two calls)
    cache.mutex.lockUncancelable(io);
    while (cache.tracks.items.len != 0 and cache.tracks.items[0].state != .whole) cache.changed.wait(io, &cache.mutex) catch unreachable;
    cache.mutex.unlock(io);
    try testing.expectEqual(@as(u64, 0), T.held(&cache));

    // a source cut short before its conversion begins, opened with the size kept of it
    // whole: the conversion makes what is there and fails where the file ends short of
    // the size it was opened with. The read that waited and the read of what was made are
    // refused, and the size kept is forgotten
    T.limit(&cache, Converted.limit_most);
    // (the stop forgot the size too: it is kept again)
    try testing.expectEqual(@as(?Converted.Plan, plan), try cache.plan(placeIn(tmp.dir, "long.wav"), st, null));
    try testing.expect(cache.plans.contains("00000000000000f0long.wav"));
    try tmp.dir.writeFile(io, .{ .sub_path = "long.wav", .data = source.items[0 .. source.items.len / 2] });
    const second = try tmp.dir.openFile(io, "long.wav", .{});
    const again = cache.open(placeIn(tmp.dir, "long.wav"), st, plan, second).?;
    var tail: [16]u8 = undefined;
    try testing.expectEqual(@as(?usize, null), again.read(again.size() - tail.len, &tail, &false));
    try testing.expectEqual(@as(?usize, null), again.read(0, &head, &false));
    try testing.expect(!cache.plans.contains("00000000000000f0long.wav"));
    cache.close(again);
    try testing.expectEqual(@as(u64, 0), T.held(&cache));
    const cut = try tmp.dir.openFile(io, "long.wav", .{});
    defer cut.close(io);
    try testing.expectEqual(@as(?Converted.Plan, null), try cache.plan(placeIn(tmp.dir, "long.wav"), try cut.stat(io), cut));
}

test "a source appended to or written in place between its open and its conversion's end fails the conversion; one replaced is converted as it was opened, and the next open is of the new file" {
    const io = testing.io;
    const gpa = testing.allocator;
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(gpa);
    try T.wavOf(&source, 48_000, 20_000, null);
    var other: std.ArrayList(u8) = .empty;
    defer other.deinit(gpa);
    try other.appendSlice(gpa, source.items);
    for (other.items[44..]) |*b| b.* ^= 0x55;

    for ([_]enum { left, time_moved, appended, written_in_place, replaced }{ .left, .time_moved, .appended, .written_in_place, .replaced }) |change| {
        errdefer std.debug.print("the source {s}\n", .{@tagName(change)});
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.writeFile(io, .{ .sub_path = "song.wav", .data = source.items });
        var cache: Converted = .{ .io = io, .gpa = gpa, .limit = 0 };
        defer cache.clear();

        const file = try tmp.dir.openFile(io, "song.wav", .{});
        // written long enough ago that a write now is at another time, however coarse the
        // file system's clock
        const written = (try file.stat(io)).mtime.nanoseconds - 10 * std.time.ns_per_s;
        try file.setTimestamps(io, .{ .modify_timestamp = .{ .new = .{ .nanoseconds = written } } });
        const st = try file.stat(io);
        const planned = (try cache.plan(placeIn(tmp.dir, "song.wav"), st, file)).?;
        switch (change) {
            .left => {},
            .time_moved => try file.setTimestamps(io, .{ .modify_timestamp = .now }),
            .appended, .written_in_place => {
                const writer = try tmp.dir.openFile(io, "song.wav", .{ .mode = .read_write });
                defer writer.close(io);
                if (change == .appended) try writer.writePositionalAll(io, "more", source.items.len) else try writer.writePositionalAll(io, other.items[44..], 44);
            },
            .replaced => {
                try tmp.dir.writeFile(io, .{ .sub_path = "new.wav", .data = other.items });
                try tmp.dir.rename("new.wav", tmp.dir, "song.wav", io);
            },
        }
        const track = cache.open(placeIn(tmp.dir, "song.wav"), st, planned, file).?;
        const whole = try gpa.alloc(u8, @intCast(track.size()));
        defer gpa.free(whole);
        const n = track.read(0, whole, &false);
        cache.close(track);
        try cache.workers.await(io);
        try testing.expectEqual(@as(u64, 0), T.held(&cache));
        switch (change) {
            .left, .replaced => {
                try testing.expectEqual(@as(?usize, whole.len), n);
                var expected: std.ArrayList(u8) = .empty;
                defer expected.deinit(gpa);
                try pageForm(source.items, Converted.versionOf(st), &expected);
                try testing.expectEqualSlices(u8, expected.items, whole);
            },
            .time_moved, .appended, .written_in_place => try testing.expectEqual(@as(?usize, null), n),
        }
        if (change != .replaced) continue;
        const next = try tmp.dir.openFile(io, "song.wav", .{});
        const facts = try next.stat(io);
        const again = cache.open(placeIn(tmp.dir, "song.wav"), facts, (try cache.plan(placeIn(tmp.dir, "song.wav"), facts, next)).?, next).?;
        defer cache.close(again);
        const n2 = again.read(0, whole, &false);
        var expected: std.ArrayList(u8) = .empty;
        defer expected.deinit(gpa);
        try pageForm(other.items, Converted.versionOf(facts), &expected);
        try testing.expectEqualSlices(u8, expected.items, whole[0..n2.?]);
    }
}

test "one file's reads are answered while another's wait for its conversion; reads given up leave their places to what is asked next, and those still wanted are answered" {
    const io = testing.io;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(testing.allocator);
    try T.wavOf(&source, 48_000, 100_000, null);
    for ([_][]const u8{ "slow.wav", "other.wav" }) |name| try folder.tmp.dir.writeFile(io, .{ .sub_path = name, .data = source.items });
    var server = try io.concurrent(Serve.run, .{ &folder.shared, &folder.listener });
    defer _ = server.cancel(io) catch {};
    var remote = try folder.client(io, .from(0x3333));
    defer remote.deinit();
    var audio_buffer: [64]u8 = undefined;
    const audio = try Folder.audio(&remote, &audio_buffer);
    var path_buffer: [128]u8 = undefined;
    const slow = (try T.openPath(&remote, try std.fmt.bufPrint(&path_buffer, "{s}/slow.wav", .{audio}))).file;
    const again = (try T.openPath(&remote, try std.fmt.bufPrint(&path_buffer, "{s}/slow.wav", .{audio}))).file;
    const whole = try T.readAll(&remote, slow, testing.allocator);
    defer testing.allocator.free(whole);
    const other = (try T.openPath(&remote, try std.fmt.bufPrint(&path_buffer, "{s}/other.wav", .{audio}))).file;
    const expected = try T.readAll(&remote, other, testing.allocator);
    defer testing.allocator.free(expected);

    // the first is as one whose conversion has made nothing yet
    const cache = &folder.shared.converted;
    const held = cache.tracks.items[0];
    try testing.expect(std.mem.endsWith(u8, held.name, "slow.wav"));
    const made = held.made;
    setMade(cache, held, 0);
    // before the connection ends, whose end waits for its reads
    defer setMade(cache, held, made);

    const piece = 32 * 1024;
    const room = try testing.allocator.create([10][piece]u8);
    defer testing.allocator.destroy(room);
    const ask = struct {
        fn ask(from: *T.Client, file: ninep.client.File, at: usize, into: *[piece]u8) ninep.client.Token {
            return from.far.link.submit(.{ .read = .{ .file = file, .offset = at * piece, .into = into } }).token;
        }
    }.ask;
    // two by each of the slow one's fids wait; four of the other are answered with those before them
    const given_up = [2]ninep.client.Token{ ask(&remote, slow, 0, &room[0]), ask(&remote, slow, 1, &room[1]) };
    for (2..4) |i| _ = ask(&remote, again, i, &room[i]);
    for (4..8) |i| _ = ask(&remote, other, i, &room[i]);
    try readsAnswered(&remote, 4, piece);
    for (4..8) |i| try testing.expectEqualSlices(u8, expected[i * piece ..][0..piece], &room[i]);

    // two given up, as by a deck whose load ended: as many as a connection holds, less the
    // two still waiting, are asked at once
    for (given_up) |token| remote.far.link.late(token);
    _ = try remote.request(.{ .read = .{ .file = other, .offset = 0, .into = &room[0] } });
    for (4..10) |i| _ = ask(&remote, other, i, &room[i]);
    try readsAnswered(&remote, 6, piece);
    for (4..10) |i| try testing.expectEqualSlices(u8, expected[i * piece ..][0..piece], &room[i]);

    // the two wait no longer, though nothing more is made: their fid closed, only the other holds it
    try T.close(&remote, slow);
    while (true) : (try io.sleep(.fromMilliseconds(1), .awake)) {
        cache.mutex.lockUncancelable(io);
        defer cache.mutex.unlock(io);
        if (held.opens == 1) break;
    }

    // two more in their places wait as the first two of this fid do, until the bytes are made
    for (0..2) |i| _ = ask(&remote, again, i, &room[i]);
    _ = try remote.request(.{ .read = .{ .file = other, .offset = 0, .into = &room[4] } });
    setMade(cache, held, made);
    try readsAnswered(&remote, 4, piece);
    for (0..4) |i| try testing.expectEqualSlices(u8, whole[i * piece ..][0..piece], &room[i]);
}

/// The next `count` results are each a read of `bytes`.
fn readsAnswered(remote: *T.Client, count: usize, bytes: u32) !void {
    for (0..count) |_| switch ((try remote.next()).done) {
        .read => |n| try testing.expectEqual(bytes, n),
        else => return error.ReadRefused,
    };
}

/// A track's conversion put back to where it has made `made` bytes, or on to its end.
fn setMade(cache: *Converted, track: *Converted.Track, made: u64) void {
    cache.mutex.lockUncancelable(cache.io);
    track.made = made;
    track.state = if (made == track.bytes.len) .whole else .making;
    cache.mutex.unlock(cache.io);
    cache.changed.broadcast(cache.io);
}

test "a source changed part of the way through its conversion is treated as one changed before it: an append and a write in place fail it, one replaced is converted whole" {
    const io = testing.io;
    const gpa = testing.allocator;
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(gpa);
    // a conversion of hundreds of chunks: there is a middle to find
    try T.wavOf(&source, 48_000, 2_000_000, null);
    // a conversion whose audio was all made before the lock was had says nothing: it is made again
    changes: for ([_]enum { appended, written_in_place, replaced }{ .appended, .written_in_place, .replaced }) |change| for (0..20) |_| {
        errdefer std.debug.print("the source {s}\n", .{@tagName(change)});
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var cache: Converted = .{ .io = io, .gpa = gpa, .limit = 0 };
        defer cache.clear();
        try tmp.dir.writeFile(io, .{ .sub_path = "song.wav", .data = source.items });
        const file = try tmp.dir.openFile(io, "song.wav", .{});
        // written long enough ago that a write now is at another time
        const written = (try file.stat(io)).mtime.nanoseconds - 10 * std.time.ns_per_s;
        try file.setTimestamps(io, .{ .modify_timestamp = .{ .new = .{ .nanoseconds = written } } });
        const st = try file.stat(io);
        const track = cache.open(placeIn(tmp.dir, "song.wav"), st, (try cache.plan(placeIn(tmp.dir, "song.wav"), st, file)).?, file).?;

        // the conversion says each chunk under the cache's lock: with a tenth of it made
        // and the lock held here, it goes no further than the chunk it is at
        const tenth = track.size() / 10;
        var first: [1]u8 = undefined;
        const begun = track.read(tenth, &first, &false);
        cache.mutex.lockUncancelable(io);
        const made = track.made;
        const making = track.state == .making;
        const audio_end = track.plan.layout.waveformAt();
        const changed: anyerror!void = switch (change) {
            .appended, .written_in_place => write: {
                const writer = tmp.dir.openFile(io, "song.wav", .{ .mode = .read_write }) catch |e| break :write e;
                defer writer.close(io);
                break :write writer.writePositionalAll(io, "more", if (change == .appended) source.items.len else source.items.len - 4);
            },
            .replaced => replace: {
                tmp.dir.writeFile(io, .{ .sub_path = "new.wav", .data = source.items[0..1000] }) catch |e| break :replace e;
                break :replace tmp.dir.rename("new.wav", tmp.dir, "song.wav", io);
            },
        };
        cache.mutex.unlock(io);
        var last: [1]u8 = undefined;
        const n = track.read(track.size() - 1, &last, &false);
        cache.mutex.lockUncancelable(io);
        const readable = track.made;
        cache.mutex.unlock(io);
        cache.close(track);
        try changed;
        try testing.expectEqual(@as(?usize, 1), begun);
        if (!making or made >= audio_end) continue;
        try testing.expect(made > tenth);
        try testing.expectEqual(if (change == .replaced) @as(?usize, 1) else null, n);
        // nothing after the audio was ever to be read of one that failed
        if (change != .replaced) try testing.expectEqual(audio_end, readable);
        continue :changes;
    } else return error.NeverCaughtPartWay;
}

test "a folder's listing told to stop ends at the file it is at, not at the folder's end" {
    const io = testing.io;
    const gpa = testing.allocator;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(gpa);
    try T.wavOf(&source, 48_000, 100, null);
    var name: [16]u8 = undefined;
    const files = 400;
    for (0..files) |i| try folder.tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name, "{d}.wav", .{i}), .data = source.items });

    // the host alone, as below: the listing is a job of its own
    const conn = try gpa.create(Serve.Host.Conn);
    defer gpa.destroy(conn);
    const host = try gpa.create(Serve.Host);
    defer gpa.destroy(host);
    const scratch = try gpa.alloc(u8, Serve.Host.scratch_bytes);
    defer gpa.free(scratch);
    var qids: [ninep.protocol.max_walk_names]ninep.protocol.Qid = undefined;
    const token: ninep.server.Token = .{ .slot = 0, .generation = 0 };
    const peer: ninep.server.Peer = .{ .client = .from(1), .proved = .session, .binding = @splat(0) };
    const entries = try gpa.alloc(u8, Wire.msize);
    defer gpa.free(entries);
    const cache = &folder.shared.converted;
    // however slow the host is
    folder.shared.folder_turn = std.math.maxInt(u64);
    // a listing that had ended before it was told says nothing: another is begun
    for (0..20) |_| {
        conn.init(io, undefined, host, .none, null);
        host.init(&folder.shared, conn, scratch);
        defer host.deinit();
        cache.clear();
        const library = host.attach(&folder.shared.library_text, peer, token).done.node;
        const audio = host.walk(library, library, &.{ "audio", "Music" }, &qids, token).done.node;
        conn.lock();
        const opening = host.open(audio, ninep.protocol.open_mode.read, token);
        conn.unlock();
        try testing.expect(opening == .pending);
        try host.workers.await(io);
        conn.lock();
        const reading = host.read(audio, 0, entries, token);
        conn.unlock();
        try testing.expect(reading == .pending);
        // told once it has read a few files
        while (true) {
            conn.lock();
            const under_way = host.table[audio].busy != 0;
            conn.unlock();
            cache.mutex.lockUncancelable(io);
            const read = cache.plans.count();
            cache.mutex.unlock(io);
            if (read >= 5) break;
            // had ended, and with fewer read: it failed, and would pass for one stopped
            if (!under_way) return error.ListingFailed;
            try io.sleep(.fromMicroseconds(100), .awake);
        }
        host.workers.cancel(io);
        if (cache.plans.count() < files) return;
    }
    return error.ListedToTheEnd;
}

test "a folder is read a piece at a time: its open reads no file, a read makes the entries it has room for, each once" {
    const io = testing.io;
    const gpa = testing.allocator;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(gpa);
    try T.wavOf(&source, 48_000, 100, null);
    var name: [16]u8 = undefined;
    const files = 40;
    for (0..files) |i| try folder.tmp.dir.writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&name, "{d}.wav", .{i}), .data = source.items });

    // the host alone, as below: what a read made is in the test's own memory
    const conn = try gpa.create(Serve.Host.Conn);
    defer gpa.destroy(conn);
    const host = try gpa.create(Serve.Host);
    defer gpa.destroy(host);
    const scratch = try gpa.alloc(u8, Serve.Host.scratch_bytes);
    defer gpa.free(scratch);
    conn.init(io, undefined, host, .none, null);
    host.init(&folder.shared, conn, scratch);
    defer host.deinit();
    var qids: [ninep.protocol.max_walk_names]ninep.protocol.Qid = undefined;
    const token: ninep.server.Token = .{ .slot = 0, .generation = 0 };
    const peer: ninep.server.Peer = .{ .client = .from(1), .proved = .session, .binding = @splat(0) };
    const library = host.attach(&folder.shared.library_text, peer, token).done.node;
    const audio = host.walk(library, library, &.{ "audio", "Music" }, &qids, token).done.node;
    conn.lock();
    const opening = host.open(audio, ninep.protocol.open_mode.read, token);
    conn.unlock();
    try testing.expect(opening == .pending);
    try host.workers.await(io);
    const cache = &folder.shared.converted;
    try testing.expectEqual(@as(usize, 0), cache.plans.count());

    const Read = struct {
        host: *Serve.Host,
        node: Serve.Host.Node,

        fn ask(self: @This(), offset: u64, into: []u8) ninep.server.Answer(u32) {
            self.host.conn.lock();
            defer self.host.conn.unlock();
            return self.host.read(self.node, offset, into, .{ .slot = 0, .generation = 0 });
        }

        /// What one read gives. With one asked at a time its job is the first.
        fn bytes(self: @This(), offset: u64, into: []u8) ![]const u8 {
            try testing.expect(self.ask(offset, into) == .pending);
            try self.host.workers.await(testing.io);
            const n = self.host.jobs[0].what.read.n.?;
            try testing.expectEqual(offset + n, self.host.table[self.node].folder.?.at);
            return into[0..n];
        }
    };
    const read: Read = .{ .host = host, .node = audio };
    // however slow the host is
    folder.shared.folder_turn = std.math.maxInt(u64);

    // room for two entries and part of a third, to the end: each name once, in as many
    // reads as that takes, and no file's header read before its entry is made
    var room: [160]u8 = undefined;
    var whole: std.ArrayList(u8) = .empty;
    defer whole.deinit(gpa);
    var first: usize = 0;
    while (true) {
        const got = try read.bytes(whole.items.len, &room);
        if (got.len == 0) break;
        if (first == 0) {
            first = got.len;
            try testing.expect(cache.plans.count() <= 3);
        }
        try whole.appendSlice(gpa, got);
    }
    var found: [files + 1][]const u8 = undefined;
    try testing.expectEqual(@as(usize, files), try names(whole.items, &found));
    for (found[1..files], found[0 .. files - 1]) |a, b| try testing.expect(!std.mem.eql(u8, a, b));
    // the end is still the end when asked again
    try testing.expectEqual(@as(usize, 0), (try read.bytes(whole.items.len, &room)).len);

    // from the start again, and again from its middle; entries that fill a read exactly
    try testing.expectEqualSlices(u8, whole.items[0..first], try read.bytes(0, room[0..first]));
    try testing.expectEqualSlices(u8, whole.items[0..first], try read.bytes(0, &room));
    // neither the start nor where the last read ended
    try testing.expectEqual(core.Refusal.malformed, read.ask(first + 1, &room).refused);
    try testing.expectEqual(core.Refusal.malformed, read.ask(whole.items.len, &room).refused);
    // one read at a time: no task is done while the lock is held
    conn.lock();
    const one = host.read(audio, first, &room, token);
    const other = host.read(audio, first, &room, token);
    conn.unlock();
    try testing.expect(one == .pending);
    try testing.expectEqual(core.Refusal.busy, other.refused);
    try host.workers.await(io);
    try testing.expect(host.table[audio].folder.?.at > first);

    // no room for one entry is no end, and the folder is read from its start after it
    try testing.expect(read.ask(0, room[0..8]) == .pending);
    try host.workers.await(io);
    try testing.expectEqual(core.Refusal.malformed, host.jobs[0].what.read.refused);
    try testing.expect(host.jobs[0].what.read.n == null);
    try testing.expectEqualSlices(u8, whole.items[0..first], try read.bytes(0, &room));

    // a read given up takes its entries with it, and the start is read as before
    conn.lock();
    const given_up = host.read(audio, first, &room, token);
    host.forget(token);
    conn.unlock();
    try testing.expect(given_up == .pending);
    try host.workers.await(io);
    try testing.expectEqualSlices(u8, whole.items[0..first], try read.bytes(0, &room));

    // its time up at once, a read still gives an entry, and one alone
    folder.shared.folder_turn = 0;
    var at: usize = 0;
    var alone: usize = 0;
    while (true) : (alone += 1) {
        const got = try read.bytes(at, &room);
        if (got.len == 0) break;
        try testing.expectEqual(@as(usize, 1), try names(got, &found));
        at += got.len;
    }
    try testing.expectEqual(@as(usize, files), alone);

    // let go while a read has it: the read ends, then the folder goes
    conn.lock();
    const last = host.read(audio, 0, &room, token);
    host.clunk(audio);
    const kept = host.table[audio].folder != null;
    conn.unlock();
    try testing.expect(last == .pending and kept);
    try host.workers.await(io);
    try testing.expect(!host.table[audio].used and host.table[audio].folder == null);
}

test "a folder that the system gives no handle for is refused, and opens once there is one" {
    const io = testing.io;
    const gpa = testing.allocator;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    const conn = try gpa.create(Serve.Host.Conn);
    defer gpa.destroy(conn);
    const host = try gpa.create(Serve.Host);
    defer gpa.destroy(host);
    const scratch = try gpa.alloc(u8, Serve.Host.scratch_bytes);
    defer gpa.free(scratch);
    conn.init(io, undefined, host, .none, null);
    host.init(&folder.shared, conn, scratch);
    defer host.deinit();
    var qids: [ninep.protocol.max_walk_names]ninep.protocol.Qid = undefined;
    const token: ninep.server.Token = .{ .slot = 0, .generation = 0 };
    const peer: ninep.server.Peer = .{ .client = .from(1), .proved = .session, .binding = @splat(0) };
    const library = host.attach(&folder.shared.library_text, peer, token).done.node;
    const audio = host.walk(library, library, &.{ "audio", "Music" }, &qids, token).done.node;

    const before = try std.posix.getrlimit(.NOFILE);
    for ([_]bool{ false, true }) |handles| {
        // fewer than are open already: the next is refused by the system
        try std.posix.setrlimit(.NOFILE, .{ .cur = if (handles) before.cur else 1, .max = before.max });
        defer std.posix.setrlimit(.NOFILE, before) catch {};
        conn.lock();
        const opening = host.open(audio, ninep.protocol.open_mode.read, token);
        conn.unlock();
        try testing.expect(opening == .pending);
        try host.workers.await(io);
        try testing.expectEqual(handles, host.table[audio].folder != null);
        if (!handles) {
            try testing.expect(host.jobs[0].what.open.qid == null);
            try testing.expectEqual(core.Refusal.read_failed, host.jobs[0].what.open.refused);
        }
    }
}

test "as many requests as a connection holds are taken while as many given up still have their tasks" {
    const io = testing.io;
    const gpa = testing.allocator;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    const conn = try gpa.create(Serve.Host.Conn);
    defer gpa.destroy(conn);
    const host = try gpa.create(Serve.Host);
    defer gpa.destroy(host);
    const scratch = try gpa.alloc(u8, Serve.Host.scratch_bytes);
    defer gpa.free(scratch);
    conn.init(io, undefined, host, .none, null);
    host.init(&folder.shared, conn, scratch);
    defer host.deinit();
    var qids: [ninep.protocol.max_walk_names]ninep.protocol.Qid = undefined;
    const none: ninep.server.Token = .{ .slot = 0, .generation = 0 };
    const peer: ninep.server.Peer = .{ .client = .from(1), .proved = .session, .binding = @splat(0) };
    const library = host.attach(&folder.shared.library_text, peer, none).done.node;
    const audio = host.walk(library, library, &.{ "audio", "Music" }, &qids, none).done.node;

    // no task ends while the lock is held
    const held = Serve.capacity.pending;
    var taken: usize = 0;
    conn.lock();
    for (0..2 * held) |i| {
        const token: ninep.server.Token = .{ .slot = @intCast(i % held), .generation = @intCast(i / held) };
        taken += @intFromBool(host.walk(library, audio, &.{"song.wav"}, &qids, token) == .pending);
        if (i < held) host.forget(token);
    }
    conn.unlock();
    try host.workers.await(io);
    try testing.expectEqual(2 * held, taken);
}

test "two opens of one fid outstanding together leave it one: what the later to finish made is let go, of a converted file and of a folder" {
    const io = testing.io;
    const gpa = testing.allocator;
    var folder: Folder = undefined;
    try folder.make(io);
    defer folder.close(io);
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(gpa);
    try T.wavOf(&source, 48_000, 20_000, null);
    try folder.tmp.dir.writeFile(io, .{ .sub_path = "song.wav", .data = source.items });

    // the host alone, with no client: core's own sends one open a fid. Its connection holds
    // no request, so an answer goes nowhere and its stream is never used
    const conn = try gpa.create(Serve.Host.Conn);
    defer gpa.destroy(conn);
    const host = try gpa.create(Serve.Host);
    defer gpa.destroy(host);
    const scratch = try gpa.alloc(u8, Serve.Host.scratch_bytes);
    defer gpa.free(scratch);
    conn.init(io, undefined, host, .none, null);
    host.init(&folder.shared, conn, scratch);
    defer host.deinit();

    var qids: [ninep.protocol.max_walk_names]ninep.protocol.Qid = undefined;
    const token: ninep.server.Token = .{ .slot = 0, .generation = 0 };
    const peer: ninep.server.Peer = .{ .client = .from(1), .proved = .session, .binding = @splat(0) };
    const library = host.attach(&folder.shared.library_text, peer, token).done.node;
    const audio = host.walk(library, library, &.{ "audio", "Music" }, &qids, token).done.node;
    conn.lock();
    const walking = host.walk(library, audio, &.{"song.wav"}, &qids, token);
    conn.unlock();
    try testing.expect(walking == .pending);
    try host.workers.await(io);
    const song: Serve.Host.Node = for (&host.table, 0..) |*s, i| {
        if (s.used and !s.dir) break @intCast(i);
    } else return error.NotWalked;

    for ([_]Serve.Host.Node{ song, audio }) |node| {
        // no answer is given while the lock is held: both are asked before either is
        conn.lock();
        const first = host.open(node, ninep.protocol.open_mode.read, token);
        const second = host.open(node, ninep.protocol.open_mode.read, token);
        conn.unlock();
        try testing.expect(first == .pending and second == .pending);
        try host.workers.await(io);
    }
    try testing.expectEqual(@as(u32, 1), host.table[song].track.?.opens);
    try testing.expect(host.table[audio].folder != null);

    // one close is all it takes: with nothing allowed past its close, the track goes, at
    // once when it is no longer being made. The allocator says whether a folder was
    // kept
    try folder.shared.converted.workers.await(io);
    T.limit(&folder.shared.converted, 0);
    conn.lock();
    host.clunk(song);
    host.clunk(audio);
    conn.unlock();
    try testing.expectEqual(@as(u64, 0), T.held(&folder.shared.converted));
}

/// This computer as it calls another: no folder, no connection served.
fn caller(io: Io, said: *T.Recorder, open_ms: u32) Serve.Shared {
    var shared: Serve.Shared = .init(io, testing.allocator, .from(0xD0), .from(0x11B), T.asItIs, said.sink());
    shared.open_ms = open_ms;
    return shared;
}

test "a device that takes the connection and says nothing is given up, and so is one that never takes it" {
    const io = testing.io;
    var said: T.Recorder = .{};
    var shared = caller(io, &said, 60);
    var listener = try Io.net.IpAddress.listen(&.{ .ip4 = .loopback(0) }, io, .{ .kernel_backlog = 1 });
    defer listener.deinit(io);
    const address = listener.socket.address;
    var why: []const u8 = "";
    // nothing accepts: the system takes the first, and once its short queue is full the
    // connect itself is never answered
    for (0..6) |_| {
        const before = shared.now();
        try testing.expectError(error.Failed, Outward.pair(&shared, .from(0xC0), address, &code, &why));
        try testing.expectEqualStrings("the device did not open a session within 5 s", why);
        // the system's waits are in whole milliseconds
        try testing.expect(shared.now().since(before) >= 59 * std.time.ns_per_ms);
    }
    try testing.expectEqual(@as(?ninep.pairing.Key, null), shared.keyFor(.from(0xC0)));
}

test "calling a device is canceled wherever it is: in the connect, just after it, or in the opening" {
    const io = testing.io;
    var said: T.Recorder = .{};
    // a cancelation that is lost shows as a call given up at this limit, which a test that
    // passes never waits for
    var shared = caller(io, &said, 60_000);
    var listener = try Io.net.IpAddress.listen(&.{ .ip4 = .loopback(0) }, io, .{});
    defer listener.deinit(io);
    var why: []const u8 = "";
    for (0..400) |round| {
        var calling = try io.concurrent(Outward.pair, .{ &shared, .from(0xC0), listener.socket.address, &code, &why });
        const stream = try listener.accept(io);
        defer stream.close(io);
        if (round % 4 != 0) try io.sleep(.fromMicroseconds(@intCast(round % 200)), .awake);
        try testing.expectError(error.Canceled, calling.cancel(io));
    }
}
