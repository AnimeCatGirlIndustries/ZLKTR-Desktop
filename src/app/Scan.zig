//! One walk of a root's folders, reading what each audio file says of itself into `Files`
//! (docs/spec/library.md, The scan). A task of its own, one file open at a time; it decides
//! nothing of rows, and stops between any two reads once it is told to.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Files = @import("Files.zig");
const Serve = @import("net/Serve.zig");
const State = @import("State.zig");

const Scan = @This();

io: Io,
gpa: std.mem.Allocator,
files: *Files,
root: *const Serve.Root,
/// Where the root's folder is.
path: []const u8,
/// The scan's, by `Files.begin`: it goes on while it is the root's.
number: u32,
/// Files known at their version are read too.
again: bool,
work: *Work,
/// Folders still to be walked, by their paths below the root; the last goes first.
folders: std.ArrayList([]const u8) = .empty,
unread_folders: Files.Folders = .empty,
said: Said = .{},

/// What a walk has to say when it is over.
pub const Said = struct {
    end: enum { whole, stopped, out_of_memory } = .stopped,
    /// Audio files met, and of them those opened and read.
    met: u32 = 0,
    read: u32 = 0,
    /// Files, and folders, that could not be read, and the first of them.
    unread: u32 = 0,
    first_unread: State.Path = .{},
    /// Names no controller could be served by, and files past the most that are held.
    left_out: u32 = 0,
};

/// Folders waiting to be walked, or not read: past it a folder is one not read, and with no room
/// to say so nothing is taken for gone.
const folders_most = 65_536;

const Work = struct {
    room: core.import.Room = .{},
    source: [16 * 1024]u8 = undefined,
};

/// The walk, until it is over, by the task that calls. `root` is held by the caller.
pub fn run(io: Io, gpa: std.mem.Allocator, files: *Files, root: *const Serve.Root, path: []const u8, number: u32, again: bool) Said {
    const work = gpa.create(Work) catch return .{ .end = .out_of_memory };
    defer gpa.destroy(work);
    work.* = .{};
    var self: Scan = .{ .io = io, .gpa = gpa, .files = files, .root = root, .path = path, .number = number, .again = again, .work = work };
    self.said.end = if (self.walk()) .whole else |e| switch (e) {
        error.Stopped => .stopped,
        error.OutOfMemory => .out_of_memory,
    };
    for (self.folders.items) |folder| gpa.free(folder);
    self.folders.deinit(gpa);
    self.forgetUnread();
    self.unread_folders.deinit(gpa);
    return self.said;
}

const Error = error{ Stopped, OutOfMemory };

fn walk(self: *Scan) Error!void {
    try self.push("");
    while (self.folders.pop()) |folder| {
        defer self.gpa.free(folder);
        self.walkFolder(folder) catch |e| switch (e) {
            error.Stopped, error.OutOfMemory => |own| return own,
            error.Unread => try self.folderUnread(folder),
        };
    }
    // a folder deleted, or on a disk that went, lists as one with nothing in it
    if (!self.isThere()) return error.Stopped;
    if (!self.files.finish(self.number, self.root.uid, &self.unread_folders)) return error.Stopped;
}

fn push(self: *Scan, path: []const u8) error{OutOfMemory}!void {
    const kept = try self.gpa.dupe(u8, path);
    errdefer self.gpa.free(kept);
    try self.folders.append(self.gpa, kept);
}

fn forgetUnread(self: *Scan) void {
    var paths = self.unread_folders.keyIterator();
    while (paths.next()) |path| self.gpa.free(path.*);
    self.unread_folders.clearRetainingCapacity();
}

/// Whether the folder walked is the one at the root's path still.
fn isThere(self: *Scan) bool {
    const walked = self.root.dir.stat(self.io) catch |e| return self.gone(e);
    const found = Io.Dir.cwd().statFile(self.io, self.path, .{}) catch |e| return self.gone(e);
    return walked.inode == found.inode;
}

fn gone(self: *Scan, e: anyerror) bool {
    if (e == error.Canceled) self.io.recancel();
    return false;
}

/// Told to stop, another begun in its place, or its root served no longer.
fn check(self: *Scan) error{Stopped}!void {
    if (self.root.gone.load(.acquire) or !self.files.isUnderWay(self.number, self.root.uid)) return error.Stopped;
}

/// A failure of the system's is one of what was asked, unless the task was cancelled.
fn failed(self: *Scan, e: anyerror) error{ Stopped, Unread } {
    if (e == error.Canceled) {
        self.io.recancel();
        return error.Stopped;
    }
    self.check() catch |stopped| return stopped;
    return error.Unread;
}

fn walkFolder(self: *Scan, folder: []const u8) (Error || error{Unread})!void {
    const io = self.io;
    try self.check();
    var dir = self.root.dir.openDir(io, if (folder.len == 0) "." else folder, .{ .iterate = true, .follow_symlinks = false }) catch |e| {
        // gone since the folder it is in was read; the root's own is asked for at the end
        if (e == error.FileNotFound and folder.len != 0) return;
        return self.failed(e);
    };
    defer dir.close(io);
    var entries = dir.iterate();
    var buffer: [Serve.path_max]u8 = undefined;
    while (entries.next(io) catch |e| return self.failed(e)) |entry| {
        try self.check();
        if (entry.name.len == 0 or core.listing.hidden(entry.name)) continue;
        if (entry.kind == .file and !core.import.isAudioName(entry.name)) continue;
        const above = if (folder.len == 0) 0 else folder.len + 1;
        if (!self.root.takes(above, entry.name)) {
            self.said.left_out += 1;
            continue;
        }
        const path = if (above == 0) entry.name else std.fmt.bufPrint(&buffer, "{s}/{s}", .{ folder, entry.name }) catch unreachable;
        const st = dir.statFile(io, entry.name, .{ .follow_symlinks = false }) catch |e| {
            // gone since the folder was read
            if (e == error.FileNotFound) continue;
            switch (self.failed(e)) {
                error.Stopped => return error.Stopped,
                error.Unread => {},
            }
            // where the system does not say what it is, a name that is no file's is a folder's
            const audio = core.import.isAudioName(entry.name);
            if (entry.kind == .directory or (entry.kind == .unknown and !audio)) try self.folderUnread(path) else if (audio) try self.fileUnread(path);
            continue;
        };
        switch (st.kind) {
            .directory => if (self.folders.items.len == folders_most) try self.folderUnread(path) else try self.push(path),
            .file => if (core.import.isAudioName(entry.name)) try self.file(dir, entry.name, path, st),
            else => {},
        }
    }
}

fn file(self: *Scan, dir: Io.Dir, name: []const u8, path: []const u8, st: Io.File.Stat) Error!void {
    self.said.met += 1;
    const what = self.files.met(self.number, self.root.uid, path, .of(st)) orelse return error.Stopped;
    if (what == .no_room) return self.notHeld(error.Full);
    if (what == .known and !self.again) return;
    self.readFile(dir, name, path, st) catch |e| switch (e) {
        error.Stopped, error.OutOfMemory => |own| return own,
        error.Unread => return self.fileUnread(path),
    };
}

fn readFile(self: *Scan, dir: Io.Dir, name: []const u8, path: []const u8, before: Io.File.Stat) (Error || error{Unread})!void {
    const io = self.io;
    const open = dir.openFile(io, name, .{}) catch |e| {
        // gone since it was met: the next scan lets go of what is known of it
        if (e == error.FileNotFound) return;
        return self.failed(e);
    };
    defer open.close(io);
    // the version is the open file's, taken before a byte of it is read
    const st = open.stat(io) catch |e| return self.failed(e);
    if (st.kind != .file or st.inode != before.inode) return error.Unread;
    var source: Source = .{ .scan = self, .file = open };
    const room = &self.work.room;
    const found = core.import.read(&source, st.size, room, null) catch return if (source.stopped) error.Stopped else self.failed(error.ReadFailed);
    self.said.read += 1;
    const kept = self.files.put(self.number, self.root.uid, path, .of(st), factsOf(&found, room)) catch |e| return self.notHeld(e);
    if (!kept) return error.Stopped;
}

fn factsOf(found: *const core.import.Read, room: *const core.import.Room) Files.Facts {
    const facts = switch (found.*) {
        .refused => |why| return .{ .refusal = why },
        .audio => |*facts| facts,
    };
    // the row's uid and when it was added are the library's, which there is none of yet
    const row = core.import.trackRow(facts, room, .{ .uid = .from(0), .added_ms = null });
    return .{
        .title = row.title,
        .artist = row.artist,
        .album = row.album,
        .tempo_micro_bpm = row.tempo_micro_bpm,
        .rating = @backingInt(row.rating),
        .length_ms = facts.frames() * 1000 / facts.rate(),
        .format = facts.container,
        .rate_hz = facts.rate(),
        .bits = facts.header.bits() orelse 0,
        .refusal = facts.unplayable,
    };
}

fn notHeld(self: *Scan, e: error{ OutOfMemory, Full }) error{OutOfMemory}!void {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    self.said.left_out += 1;
}

fn fileUnread(self: *Scan, path: []const u8) Error!void {
    self.sayUnread(path);
    const kept = self.files.unread(self.number, self.root.uid, path) catch |e| return self.notHeld(e);
    if (!kept) return error.Stopped;
}

fn folderUnread(self: *Scan, path: []const u8) error{OutOfMemory}!void {
    self.sayUnread(path);
    if (self.unread_folders.contains("")) return;
    // with no room for one more, the root's own stands for them all
    const full = self.unread_folders.count() == folders_most;
    if (full) self.forgetUnread();
    const kept = try self.gpa.dupe(u8, if (full) "" else path);
    const entry = self.unread_folders.getOrPut(self.gpa, kept) catch |e| {
        self.gpa.free(kept);
        return e;
    };
    if (entry.found_existing) self.gpa.free(kept);
}

fn sayUnread(self: *Scan, path: []const u8) void {
    if (self.said.unread == 0) self.said.first_unread.len = @intCast(State.words(&self.said.first_unread.bytes, "{s}", .{path}).len);
    self.said.unread += 1;
}

/// A file's bytes as Core's readers ask for them: most asks are short and near the last, so a
/// piece is kept.
const Source = struct {
    scan: *Scan,
    file: Io.File,
    at: u64 = 0,
    len: usize = 0,
    stopped: bool = false,

    pub fn readAt(self: *Source, offset: u64, buffer: []u8) error{ReadFailed}!usize {
        const piece = &self.scan.work.source;
        if (offset >= self.at and offset + buffer.len <= self.at + self.len) {
            @memcpy(buffer, piece[@intCast(offset - self.at)..][0..buffer.len]);
            return buffer.len;
        }
        if (buffer.len >= piece.len) return self.read(offset, buffer);
        self.len = 0;
        self.len = try self.read(offset, piece);
        self.at = offset;
        const n = @min(buffer.len, self.len);
        @memcpy(buffer[0..n], piece[0..n]);
        return n;
    }

    fn read(self: *Source, offset: u64, into: []u8) error{ReadFailed}!usize {
        self.scan.check() catch {
            self.stopped = true;
            return error.ReadFailed;
        };
        return self.file.readPositionalAll(self.scan.io, into, offset) catch |e| {
            if (e == error.Canceled) {
                self.scan.io.recancel();
                self.stopped = true;
            }
            return error.ReadFailed;
        };
    }
};

const t = std.testing;
const T = @import("net/testing.zig");

/// A root over a folder of the test's own, and what is known of it.
const Bench = struct {
    tmp: t.TmpDir,
    root: Serve.Root,
    path: State.Path,
    files: Files,

    fn make() !Bench {
        const tmp = t.tmpDir(.{ .iterate = true });
        var path: State.Path = .{};
        path.len = @intCast(try tmp.dir.realPath(t.io, &path.bytes));
        return .{ .tmp = tmp, .path = path, .files = .init(t.io, t.allocator), .root = .{ .uid = .from(1), .name = State.RootName.of("Music").?, .dir = tmp.dir } };
    }

    fn close(self: *Bench) void {
        self.files.deinit();
        self.tmp.cleanup();
    }

    fn scan(self: *Bench, again: bool) Said {
        return run(t.io, t.allocator, &self.files, &self.root, self.path.slice(), self.files.begin(self.root.uid, self.root.name), again);
    }

    fn wav(self: *Bench, path: []const u8, rate: u32, title: ?[]const u8) !void {
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(t.allocator);
        try T.wavOf(&bytes, rate, 480, title);
        try self.tmp.dir.writeFile(t.io, .{ .sub_path = path, .data = bytes.items });
    }

    /// The files known, a line each in the order of their names.
    fn expect(self: *Bench, wanted: []const u8) !void {
        const shown = try t.allocator.create(State.Files);
        defer t.allocator.destroy(shown);
        self.files.sort(.file, false);
        self.files.window(0, shown);
        var room: [2048]u8 = undefined;
        var out: Io.Writer = .fixed(&room);
        for (shown.rows[0..shown.len]) |*row| try out.print("{s}/{s} '{s}' {d} {d} {s}\n", .{ row.folder.slice(), row.file.slice(), row.title.slice(), row.tempo_micro_bpm / 1_000_000, row.rate_hz, row.refusal.slice() });
        try t.expectEqualStrings(wanted, out.buffered());
        try t.expectEqual(shown.len, self.files.countOf(self.root.uid));
    }
};

test "a scan reads each audio file of the root's folders once, and again only what changed; one no controller plays is told with why" {
    const io = t.io;
    var bench = try Bench.make();
    defer bench.close();
    const dir = bench.tmp.dir;
    try dir.createDirPath(io, "sets/deep");
    try dir.createDirPath(io, ".hidden");
    try bench.wav("a.wav", 48_000, "One");
    try bench.wav("sets/b.wav", 44_100, "Two");
    try bench.wav("sets/deep/c.WAV", 64_000, null);
    try bench.wav(".hidden/d.wav", 48_000, null);
    try bench.wav("._a.wav", 48_000, null);
    try dir.writeFile(io, .{ .sub_path = "junk.wav", .data = "no audio at all" });
    try dir.writeFile(io, .{ .sub_path = "empty.flac", .data = "" });
    try dir.writeFile(io, .{ .sub_path = "notes.txt", .data = "one" });
    try dir.symLink(io, "a.wav", "link.wav", .{});
    try dir.symLink(io, "sets", "around", .{ .is_directory = true });
    // a tag whose first length runs past the tag: the audio stands without it
    {
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(t.allocator);
        try T.wavOf(&bytes, 48_000, 480, "Torn");
        const at = std.mem.indexOf(u8, bytes.items, "TBPM").?;
        bytes.items[at + 4 ..][0..4].* = @splat(0x7f);
        try dir.writeFile(io, .{ .sub_path = "torn.wav", .data = bytes.items });
    }

    var said = bench.scan(false);
    try t.expectEqual(.whole, said.end);
    try t.expectEqual(6, said.met);
    try t.expectEqual(6, said.read);
    try t.expect(said.unread == 0 and said.left_out == 0);
    const first =
        \\Music/a.wav 'One' 126 48000 
        \\Music/sets/b.wav 'Two' 126 44100 
        \\Music/sets/deep/c.WAV 'c.WAV' 0 64000 unsupported_rate
        \\Music/empty.flac 'empty.flac' 0 0 unknown_format
        \\Music/junk.wav 'junk.wav' 0 0 unknown_format
        \\Music/torn.wav 'torn.wav' 0 48000 
        \\
    ;
    try bench.expect(first);

    // each is known at its version, one refused too
    said = bench.scan(false);
    try t.expectEqual(6, said.met);
    try t.expectEqual(0, said.read);
    try bench.expect(first);
    said = bench.scan(true);
    try t.expectEqual(6, said.read);

    // one changed, one gone, one moved
    try bench.wav("a.wav", 48_000, "One again");
    try dir.deleteFile(io, "junk.wav");
    try dir.rename("sets/b.wav", dir, "sets/deep/b.wav", io);
    said = bench.scan(false);
    try t.expectEqual(5, said.met);
    try t.expectEqual(2, said.read);
    try bench.expect(
        \\Music/a.wav 'One again' 126 48000 
        \\Music/sets/deep/b.wav 'Two' 126 44100 
        \\Music/sets/deep/c.WAV 'c.WAV' 0 64000 unsupported_rate
        \\Music/empty.flac 'empty.flac' 0 0 unknown_format
        \\Music/torn.wav 'torn.wav' 0 48000 
        \\
    );
}

test "a file and a folder that cannot be read are said, and what was known of them stays" {
    const io = t.io;
    var bench = try Bench.make();
    defer bench.close();
    const dir = bench.tmp.dir;
    try dir.createDirPath(io, "shut");
    try bench.wav("a.wav", 48_000, "One");
    try bench.wav("shut/b.wav", 48_000, "Two");
    _ = bench.scan(false);

    try bench.wav("a.wav", 48_000, "One again");
    try dir.setFilePermissions(io, "a.wav", .fromMode(0), .{});
    try dir.setFilePermissions(io, "shut", .fromMode(0), .{});
    defer dir.setFilePermissions(io, "shut", .fromMode(0o755), .{}) catch {};
    // the first user reads whatever a mode says
    if (dir.openFile(io, "a.wav", .{})) |open| {
        open.close(io);
        return error.SkipZigTest;
    } else |_| {}
    var said = bench.scan(false);
    try t.expectEqual(.whole, said.end);
    try t.expectEqual(2, said.unread);
    try t.expect(std.mem.eql(u8, "a.wav", said.first_unread.slice()) or std.mem.eql(u8, "shut", said.first_unread.slice()));
    try bench.expect(
        \\Music/a.wav 'One' 126 48000 read_failed
        \\Music/shut/b.wav 'Two' 126 48000 
        \\
    );
    // read as soon as they can be, though its version is the one that could not be; also one
    // that is what it was when it was last read
    try dir.setFilePermissions(io, "a.wav", .fromMode(0o644), .{});
    _ = bench.scan(false);
    try dir.setFilePermissions(io, "a.wav", .fromMode(0), .{});
    try t.expectEqual(0, bench.scan(true).read);
    try dir.setFilePermissions(io, "a.wav", .fromMode(0o644), .{});
    try dir.setFilePermissions(io, "shut", .fromMode(0o755), .{});
    said = bench.scan(false);
    try t.expectEqual(1, said.read);
    try bench.expect(
        \\Music/a.wav 'One again' 126 48000 
        \\Music/shut/b.wav 'Two' 126 48000 
        \\
    );
}

test "a scan told to stop, of a root served no longer or with another begun ends between two reads, and lets go of nothing" {
    const io = t.io;
    var bench = try Bench.make();
    defer bench.close();
    var name: [16]u8 = undefined;
    for (0..40) |i| try bench.wav(try std.fmt.bufPrint(&name, "{d}.wav", .{i}), 48_000, "Known");
    _ = bench.scan(false);
    try t.expectEqual(40, bench.files.countOf(bench.root.uid));
    // were a walk to end as a whole one now, these would go
    for (0..20) |i| try bench.tmp.dir.deleteFile(io, try std.fmt.bufPrint(&name, "{d}.wav", .{i}));

    const halted = bench.files.begin(bench.root.uid, bench.root.name);
    bench.files.halt(bench.root.uid);
    const old = bench.files.begin(bench.root.uid, bench.root.name);
    const last = bench.files.begin(bench.root.uid, bench.root.name);
    for ([_]u32{ halted, old }) |number| {
        const said = run(io, t.allocator, &bench.files, &bench.root, bench.path.slice(), number, true);
        try t.expectEqual(.stopped, said.end);
        try t.expectEqual(0, said.read);
    }
    bench.root.gone.store(true, .release);
    try t.expectEqual(.stopped, run(io, t.allocator, &bench.files, &bench.root, bench.path.slice(), last, true).end);
    bench.root.gone.store(false, .release);
    try t.expectEqual(40, bench.files.countOf(bench.root.uid));

    // one told while it reads a file: the read that is asked for next is not made
    const open = try bench.tmp.dir.openFile(io, "30.wav", .{});
    defer open.close(io);
    const work = try t.allocator.create(Work);
    defer t.allocator.destroy(work);
    var scan: Scan = .{ .io = io, .gpa = t.allocator, .files = &bench.files, .root = &bench.root, .path = bench.path.slice(), .number = bench.files.begin(bench.root.uid, bench.root.name), .again = true, .work = work };
    var source: Source = .{ .scan = &scan, .file = open };
    var bytes: [12]u8 = undefined;
    try t.expectEqual(12, try source.readAt(0, &bytes));
    bench.files.halt(bench.root.uid);
    try t.expectError(error.ReadFailed, source.readAt(1 << 20, &bytes));
    try t.expect(source.stopped);
}

test "a root's folder that is deleted, or has another in its place, lets go of nothing" {
    const io = t.io;
    var bench = try Bench.make();
    defer bench.close();
    try bench.tmp.dir.createDir(io, "root", .default_dir);
    try bench.wav("root/a.wav", 48_000, "Known");
    const dir = try bench.tmp.dir.openDir(io, "root", .{ .iterate = true });
    defer dir.close(io);
    bench.root.dir = dir;
    const path = "/root";
    @memcpy(bench.path.bytes[bench.path.len..][0..path.len], path);
    bench.path.len += path.len;
    try t.expectEqual(.whole, bench.scan(false).end);
    try bench.tmp.dir.deleteTree(io, "root");
    try t.expectEqual(.stopped, bench.scan(false).end);
    try bench.tmp.dir.createDir(io, "root", .default_dir);
    try t.expectEqual(.stopped, bench.scan(false).end);
    try t.expectEqual(1, bench.files.countOf(bench.root.uid));
}

test "a scan whose task is cancelled ends there, and lets go of nothing" {
    const io = t.io;
    var bench = try Bench.make();
    defer bench.close();
    var name: [16]u8 = undefined;
    const count = 400;
    for (0..count) |i| try bench.wav(try std.fmt.bufPrint(&name, "{d}.wav", .{i}), 48_000, null);
    _ = bench.scan(false);
    // from the first call it makes on; a scan that was over before it was cancelled says nothing
    var stopped: usize = 0;
    for (0..20) |i| {
        var scanning = try io.concurrent(Bench.scan, .{ &bench, true });
        io.sleep(.fromMicroseconds(@intCast(i * 200)), .awake) catch {};
        const said = scanning.cancel(io);
        if (said.end == .whole) continue;
        try t.expectEqual(.stopped, said.end);
        try t.expect(said.read < count);
        try t.expectEqual(0, said.unread);
        stopped += 1;
    }
    try t.expect(stopped != 0);
    try t.expectEqual(count, bench.files.countOf(bench.root.uid));
}

test "a file past the most that are held is not opened, and is said" {
    var bench = try Bench.make();
    defer bench.close();
    for ([_][]const u8{ "a.wav", "b.wav", "c.wav" }) |path| try bench.wav(path, 48_000, null);
    bench.files.most = 2;
    for ([_]u32{ 2, 0 }) |read| {
        const said = bench.scan(false);
        try t.expectEqual(3, said.met);
        try t.expectEqual(read, said.read);
        try t.expectEqual(1, said.left_out);
        try t.expectEqual(2, bench.files.countOf(bench.root.uid));
    }
}

test "folders are walked as deep as a path may go, and what lies deeper is left out and said" {
    const io = t.io;
    var bench = try Bench.make();
    defer bench.close();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(t.allocator);
    try T.wavOf(&bytes, 48_000, 480, "Deep");
    // a file in each folder, down to the first folder whose path is too long
    const folder: [200]u8 = @splat('f');
    var dir = bench.tmp.dir;
    var above: usize = 0;
    var walked: u32 = 0;
    while (true) {
        try dir.writeFile(io, .{ .sub_path = "a.wav", .data = bytes.items });
        walked += 1;
        const fits = bench.root.takes(above, &folder);
        try dir.createDir(io, &folder, .default_dir);
        const next = try dir.openDir(io, &folder, .{});
        if (above != 0) dir.close(io);
        dir = next;
        if (!fits) break;
        above += folder.len + 1;
    }
    try dir.writeFile(io, .{ .sub_path = "a.wav", .data = bytes.items });
    dir.close(io);
    const said = bench.scan(false);
    try t.expectEqual(.whole, said.end);
    try t.expect(walked > 4);
    try t.expectEqual(walked, said.read);
    try t.expectEqual(1, said.left_out);
    try t.expectEqual(0, said.unread);
}

test "memory running out anywhere in a walk ends it with everything let go" {
    const io = t.io;
    var bench = try Bench.make();
    defer bench.close();
    try bench.tmp.dir.createDirPath(io, "a/b");
    try bench.wav("a/b/c.wav", 48_000, "Deep");
    try bench.wav("a/d.wav", 48_000, null);
    var fail_at: usize = 0;
    while (true) : (fail_at += 1) {
        var failing: std.testing.FailingAllocator = .init(t.allocator, .{ .fail_index = fail_at });
        var files: Files = .init(io, failing.allocator());
        defer files.deinit();
        const ended = run(io, failing.allocator(), &files, &bench.root, bench.path.slice(), files.begin(bench.root.uid, bench.root.name), false);
        if (ended.end == .whole) break;
        try t.expectEqual(.out_of_memory, ended.end);
    }
    try t.expect(fail_at > 8);
}
