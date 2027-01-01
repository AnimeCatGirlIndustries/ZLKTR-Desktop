//! The shared folders' audio as a deck's page form: which files are served converted, how
//! large each is before a sample is made, and the converted tracks held in memory
//! (docs/spec/net.md, "Converted files"; core's docs/spec/audio-form.md).
//!
//! Which file is converted, and what is written of it, is core's (`audio.form_file`): one
//! whose header core reads, of a rate a deck takes and a length the form holds. Any other
//! is served as it is, one in the page form already among them. A converted file's size
//! is known from its header, its tags and its pictures, and for an MP3 that does not say its
//! length from its frames' headers (`plan`), and is kept by its place and the file's own
//! facts, so a listing reads each file once. A track is converted when it is opened: one task a track, front to back, into memory of the file's whole
//! size; a read waits for the bytes it asks until they are made or it is given up. What is
//! held is bounded by `limit`: past it the track least recently opened goes first, never one that is open.
//! A track still being made that nobody has open goes like any other: its conversion is
//! told to stop.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Mp3 = @import("zlktr_mp3").Decoder;

const form_file = core.audio.form_file;
const Column = core.model.waveform.Column;

const Cache = @This();

/// The most held when nothing sets it: about twelve tracks of ten minutes.
pub const limit_default: u64 = 2 * 1024 * 1024 * 1024;
/// Sizes kept, by place; past it all are let go and read again when asked.
const plans_most = 16 * 1024;

io: Io,
gpa: std.mem.Allocator,
/// Everything below is under it.
mutex: Io.Mutex = .init,
/// A track made more bytes, ended or failed.
changed: Io.Condition = .init,
limit: u64 = limit_default,
/// The bytes of every track held.
held: u64 = 0,
/// Counts opens: a track's `used` is the count at its last.
tick: u64 = 0,
tracks: std.ArrayList(*Track) = .empty,
plans: std.StringHashMapUnmanaged(Planned) = .empty,
/// The conversions.
workers: Io.Group = .init,

/// What tells one state of a source file from another.
pub const Key = struct {
    inode: Io.File.INode,
    size: u64,
    mtime: i96,

    pub fn of(st: Io.File.Stat) Key {
        return .{ .inode = st.inode, .size = st.size, .mtime = st.mtime.nanoseconds };
    }

    fn eql(a: Key, b: Key) bool {
        return a.inode == b.inode and a.size == b.size and a.mtime == b.mtime;
    }
};

/// Where a source file is: its root by its uid, which no other folder ever has, and its path
/// below it.
pub const Place = struct {
    root: core.ids.Uid,
    dir: Io.Dir,
    rel: []const u8,

    /// What tells one place from another, as one text: the uid's text, then the path.
    fn name(self: Place, buffer: *[name_most]u8) []const u8 {
        buffer[0..core.ids.Uid.text_bytes].* = self.root.text();
        @memcpy(buffer[core.ids.Uid.text_bytes..][0..self.rel.len], self.rel);
        return buffer[0 .. core.ids.Uid.text_bytes + self.rel.len];
    }

    const name_most = core.ids.Uid.text_bytes + core.constants.files.path_bytes;
};

/// A converted file before it is made: its size, and what is written of it.
pub const Plan = form_file.Plan;

const Planned = struct { key: Key, plan: ?Plan };

/// A file's bytes at an offset, as core's readers ask for them.
const Source = struct {
    io: Io,
    file: Io.File,

    pub fn readAt(self: Source, offset: u64, buffer: []u8) error{ReadFailed}!usize {
        return self.file.readPositionalAll(self.io, buffer, offset) catch |e| {
            keepCancel(self.io, e);
            return error.ReadFailed;
        };
    }
};

/// A cancellation is given once: where it is taken for a file that cannot be read, the
/// task is given it again at its next wait, so a folder's listing ends there.
fn keepCancel(io: Io, e: anyerror) void {
    if (e == error.Canceled) io.recancel();
}

/// The source's version as its qid and its mark carry it: Core's rule, given its time in
/// whole seconds, rounded down.
pub fn versionOf(st: Io.File.Stat) u32 {
    return core.files.op.versionOf(@intCast(@divFloor(st.mtime.nanoseconds, std.time.ns_per_s)));
}

/// The plan of the file at `place`, whose facts are `st`; null for a file served
/// as it is. `opened` is the file's handle where the caller has one; with none the file is
/// opened here when its plan is not kept, and one that is no longer the file `st` was of
/// is served as it is.
pub fn plan(self: *Cache, place: Place, st: Io.File.Stat, opened: ?Io.File) error{OutOfMemory}!?Plan {
    const key: Key = .of(st);
    var buffer: [Place.name_most]u8 = undefined;
    const named = place.name(&buffer);
    {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.plans.get(named)) |kept| if (kept.key.eql(key)) return kept.plan;
    }
    const made = made: {
        // a read that failed says nothing of the file: nothing is kept, and it is asked again
        if (opened) |file| break :made self.planOf(file, st) catch |e| return if (e == error.ReadFailed) null else error.OutOfMemory;
        const file = place.dir.openFile(self.io, place.rel, .{}) catch |e| {
            keepCancel(self.io, e);
            return null;
        };
        defer file.close(self.io);
        const now = file.stat(self.io) catch |e| {
            keepCancel(self.io, e);
            return null;
        };
        if (now.kind != .file or !Key.of(now).eql(key)) return null;
        break :made self.planOf(file, st) catch |e| return if (e == error.ReadFailed) null else error.OutOfMemory;
    };
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    if (self.plans.count() >= plans_most) self.forgetPlans();
    const entry = try self.plans.getOrPut(self.gpa, named);
    if (!entry.found_existing) entry.key_ptr.* = self.gpa.dupe(u8, named) catch |e| {
        self.plans.removeByPtr(entry.key_ptr);
        return e;
    };
    entry.value_ptr.* = .{ .key = key, .plan = made };
    return made;
}

/// With the lock held: the size kept for a place is read again when next asked.
fn forgetPlan(self: *Cache, named: []const u8) void {
    if (self.plans.fetchRemove(named)) |kv| self.gpa.free(kv.key);
}

fn forgetPlans(self: *Cache) void {
    var keys = self.plans.keyIterator();
    while (keys.next()) |k| self.gpa.free(k.*);
    self.plans.clearRetainingCapacity();
}

/// A root is no longer served and no fid holds a file of it: what was kept and held of its
/// files goes.
pub fn forget(self: *Cache, root: core.ids.Uid) void {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    const text = root.text();
    var keys = self.plans.keyIterator();
    while (keys.next()) |key| if (std.mem.startsWith(u8, key.*, &text)) {
        const freed = key.*;
        self.plans.removeByPtr(key);
        self.gpa.free(freed);
    };
    var i = self.tracks.items.len;
    // from the end: one let go is replaced by the last, which was looked at. A failed one is its
    // conversion's still, which takes it out when it ends
    while (i != 0) {
        i -= 1;
        const t = self.tracks.items[i];
        if (t.opens == 0 and t.state != .failed and std.mem.startsWith(u8, t.name, &text)) self.letGo(t);
    }
}

/// A file's plan from its bytes, its header, tags and pictures read once: core's. None for
/// a file served as it is: one in the page form already, or one core does not convert.
fn planOf(self: *Cache, file: Io.File, st: Io.File.Stat) error{ OutOfMemory, ReadFailed }!?Plan {
    const room = try self.gpa.create(form_file.Room);
    defer self.gpa.destroy(room);
    const source: Source = .{ .io = self.io, .file = file };
    return switch (try form_file.planOf(source, st.size, versionOf(st), room)) {
        .convert => |made| made,
        .in_form, .as_it_is => null,
    };
}

/// One converted file, whole or being made.
pub const Track = struct {
    cache: *Cache,
    /// Its place (`Place.name`), and the source's facts it was made of.
    name: []u8,
    key: Key,
    facts: Io.File.Stat,
    plan: Plan,
    /// The file's bytes, all of its size: made from the front, `made` of them so far.
    bytes: []u8,
    made: u64 = 0,
    state: enum { making, whole, failed } = .making,
    /// Fids that hold it open.
    opens: u32,
    used: u64,
    /// The source, until the conversion ends.
    file: ?Io.File,

    /// The source's facts at the open that made it: a stat of the open file gives these.
    pub fn stat(self: *const Track) Io.File.Stat {
        return self.facts;
    }

    pub fn size(self: *const Track) u64 {
        return self.bytes.len;
    }

    /// The file's bytes at `offset` into `into`, as many as it has there up to `into`'s
    /// room, waited for until they are made. None at or past its end; null when the
    /// conversion failed, whatever it had made, the wait was canceled, or whoever asked gave
    /// it up (`giveUp` of `given_up`).
    pub fn read(self: *Track, offset: u64, into: []u8, given_up: *const bool) ?usize {
        if (offset >= self.bytes.len) return 0;
        const n: usize = @intCast(@min(into.len, self.bytes.len - offset));
        const c = self.cache;
        {
            c.mutex.lockUncancelable(c.io);
            defer c.mutex.unlock(c.io);
            while (true) {
                if (self.state == .failed) return null;
                if (self.made >= offset + n) break;
                if (given_up.*) return null;
                c.changed.wait(c.io, &c.mutex) catch return null;
            }
        }
        // what is made is never written again
        @memcpy(into[0..n], self.bytes[@intCast(offset)..][0..n]);
        return n;
    }
};

/// The track of the file at `place`, opened: the one held when it is of the same state of
/// the source, else one begun now. `file` is the source's handle, the cache's from here.
/// Null when no memory or no task could be had.
pub fn open(self: *Cache, place: Place, st: Io.File.Stat, planned: Plan, file: Io.File) ?*Track {
    const key: Key = .of(st);
    var buffer: [Place.name_most]u8 = undefined;
    const named = place.name(&buffer);
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    self.tick += 1;
    var i: usize = 0;
    while (i < self.tracks.items.len) {
        const t = self.tracks.items[i];
        i += 1;
        if (t.state == .failed or !std.mem.eql(u8, t.name, named)) continue;
        if (t.key.eql(key)) {
            t.opens += 1;
            t.used = self.tick;
            file.close(self.io);
            return t;
        }
        // of the source as it was: no open can ask for it again
        if (t.opens == 0) {
            self.letGo(t);
            i = 0;
        }
    }
    const size: usize = std.math.cast(usize, planned.size()) orelse return self.refused(file);
    self.makeRoom(size);
    const track = self.gpa.create(Track) catch return self.refused(file);
    const name = self.gpa.dupe(u8, named) catch {
        self.gpa.destroy(track);
        return self.refused(file);
    };
    const bytes = self.gpa.alloc(u8, size) catch {
        self.gpa.free(name);
        self.gpa.destroy(track);
        return self.refused(file);
    };
    track.* = .{ .cache = self, .name = name, .key = key, .facts = st, .plan = planned, .bytes = bytes, .opens = 1, .used = self.tick, .file = file };
    self.tracks.append(self.gpa, track) catch {
        self.free(track);
        return null;
    };
    self.held += size;
    self.workers.concurrent(self.io, convert, .{track}) catch {
        _ = self.tracks.pop();
        self.held -= size;
        self.free(track);
        return null;
    };
    return track;
}

fn refused(self: *Cache, file: Io.File) ?*Track {
    file.close(self.io);
    return null;
}

/// A fid let the track go. A track that failed is not kept past its last, and what is
/// held past the limit goes as soon as nobody has it open.
pub fn close(self: *Cache, track: *Track) void {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    track.opens -= 1;
    if (track.opens == 0 and track.state == .failed) self.drop(track);
    self.makeRoom(0);
}

/// With the lock held: tracks nobody has open are let go, the least recently opened
/// first, until `more` bytes fit under the limit or none is left to go.
fn makeRoom(self: *Cache, more: u64) void {
    // what a stopped conversion still holds is counted as gone: it goes within a chunk
    var going: u64 = 0;
    for (self.tracks.items) |t| {
        if (t.opens == 0 and t.state == .failed) going += t.bytes.len;
    }
    while (self.held - going + more > self.limit) {
        var oldest: ?*Track = null;
        for (self.tracks.items) |t| {
            if (t.opens != 0 or t.state == .failed) continue;
            if (oldest == null or t.used < oldest.?.used) oldest = t;
        }
        const t = oldest orelse return;
        if (t.state == .making) going += t.bytes.len;
        self.letGo(t);
    }
}

/// With the lock held: a track no fid holds, out of the cache now when it is whole. One
/// still being made is marked failed, which its task sees at the next piece it makes, or
/// at its end: the task then takes it out.
fn letGo(self: *Cache, track: *Track) void {
    if (track.state == .making) track.state = .failed else self.drop(track);
}

/// With the lock held: a track no fid holds and no task makes, out of the cache.
fn drop(self: *Cache, track: *Track) void {
    const at = std.mem.indexOfScalar(*Track, self.tracks.items, track).?;
    _ = self.tracks.swapRemove(at);
    self.held -= track.bytes.len;
    self.free(track);
}

fn free(self: *Cache, track: *Track) void {
    if (track.file) |f| f.close(self.io);
    self.gpa.free(track.bytes);
    self.gpa.free(track.name);
    self.gpa.destroy(track);
}

/// A read nobody waits for any more: its wait ends now, not when its bytes are made.
pub fn giveUp(self: *Cache, given_up: *bool) void {
    self.mutex.lockUncancelable(self.io);
    given_up.* = true;
    self.mutex.unlock(self.io);
    self.changed.broadcast(self.io);
}

/// The most held from now on; tracks past it go as `open` needs room.
pub fn setLimit(self: *Cache, bytes: u64) void {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    self.limit = bytes;
    self.makeRoom(0);
}

/// The bytes held now.
pub fn heldBytes(self: *Cache) u64 {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    return self.held;
}

/// Every conversion ended and waited for, every track and size let go. No fid holds a
/// track: whoever serves has stopped.
pub fn clear(self: *Cache) void {
    self.workers.cancel(self.io);
    self.workers = .init;
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    for (self.tracks.items) |t| {
        std.debug.assert(t.opens == 0);
        self.free(t);
    }
    self.tracks.clearAndFree(self.gpa);
    self.held = 0;
    self.forgetPlans();
    self.plans.clearAndFree(self.gpa);
}

/// A track's task: the file made front to back, each part where the plan's layout says.
fn convert(track: *Track) void {
    const self = track.cache;
    const ok = self.make(track);
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    if (track.file) |f| f.close(self.io);
    track.file = null;
    // a failure may be a size kept that is no longer true, so the size is read again; a
    // conversion told to stop (`letGo`) may have failed too
    if (ok and track.state == .making) {
        track.made = track.bytes.len;
        track.state = .whole;
    } else {
        track.state = .failed;
        self.forgetPlan(track.name);
    }
    self.changed.broadcast(self.io);
    // nobody waited for it to fail: a failed track is kept only while a fid holds it
    if (track.state == .failed and track.opens == 0) self.drop(track);
}

/// More of the track is made. False when the conversion was told to stop.
fn publish(self: *Cache, track: *Track, made: u64) bool {
    self.mutex.lockUncancelable(self.io);
    const going = track.state == .making;
    if (going) track.made = made;
    self.mutex.unlock(self.io);
    self.changed.broadcast(self.io);
    return going;
}

/// The file written into the track's bytes, a piece at a time. False when the source is no
/// longer the file the plan was of (by its header, its tags, its pictures, or its size and
/// time at the end), its bytes fail, or the conversion is canceled or told to stop.
fn make(self: *Cache, track: *Track) bool {
    const io = self.io;
    const file = track.file.?;
    const source: Source = .{ .io = io, .file = file };
    // too large for a stack
    const writing = self.gpa.create(form_file.Writing(Mp3)) catch return false;
    defer self.gpa.destroy(writing);
    const rows = self.gpa.alloc(Column, track.plan.rows()) catch return false;
    defer self.gpa.free(rows);
    writing.begin(track.plan, rows);
    // what is after the audio is read once the source is known to be the one opened: a
    // read of the file's end never answers for a conversion that fails
    const audio_end = track.plan.layout.waveformAt();
    while (true) {
        io.checkCancel() catch return false;
        switch (writing.step(source)) {
            .piece => |piece| {
                @memcpy(track.bytes[@intCast(piece.at)..][0..piece.bytes.len], piece.bytes);
                if (!self.publish(track, @min(piece.at + piece.bytes.len, audio_end))) return false;
            },
            .done => break,
            .failed => return false,
        }
    }
    // a source written in place while it was read is part one file, part another
    const after = file.stat(io) catch return false;
    return Key.of(after).eql(track.key);
}
