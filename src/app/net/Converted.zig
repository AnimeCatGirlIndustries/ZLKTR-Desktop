//! The shared folder's audio as a deck's page form: which files are served converted, how
//! large each is before a sample is made, and the converted tracks held in memory
//! (docs/spec/net.md, "Converted files"; core's docs/spec/audio-form.md).
//!
//! A file is served converted when core reads its header, its rate is one a deck takes and
//! core's conversion takes its length; any other file is served as it is. A converted
//! file's size is known from its header, its tags and its pictures alone (`plan`), and is
//! kept by its path and the file's own facts, so a listing reads each file once. A track
//! is converted when it is opened: one task a track, front to back, into memory of the
//! file's whole size; a read waits for the bytes it asks until they are made. What is held
//! is bounded by `limit`: past it the track least recently opened goes first, never one
//! that is open. A track still being made that nobody has open goes like any other: its
//! conversion is told to stop.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const Mp3 = @import("zlktr_mp3").Decoder;

const audio = core.audio;
const form = audio.form;
const form_tags = audio.form_tags;
const converting = audio.converting;
const Converting = converting.Converting(Mp3);
const Column = core.model.waveform.Column;

const Cache = @This();

/// The most held when nothing sets it: about twelve tracks of ten minutes.
pub const limit_default: u64 = 2 * 1024 * 1024 * 1024;
/// Sizes kept, by path; past it all are let go and read again when asked.
const plans_most = 16 * 1024;
/// The bytes of a source held while it is converted: far more than a chunk needs of any
/// file core converts, so a conversion that still waits with this much held has failed.
const window_bytes = 4 * 1024 * 1024;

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

/// A converted file before it is made: where its parts lie, and what its mark says of
/// its source.
pub const Plan = struct {
    layout: form.Layout,
    source: form.Layout.Source,

    pub fn size(self: Plan) u64 {
        return self.layout.size();
    }
};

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

/// The source's version as its qid and its mark carry it: its time in seconds.
pub fn versionOf(st: Io.File.Stat) u32 {
    const s = @divFloor(st.mtime.nanoseconds, std.time.ns_per_s);
    return @intCast(std.math.clamp(s, 0, std.math.maxInt(u32)));
}

/// The plan of the file at `rel` under `root`, whose facts are `st`; null for a file served
/// as it is. `opened` is the file's handle where the caller has one; with none the file is
/// opened here when its plan is not kept, and one that is no longer the file `st` was of
/// is served as it is.
pub fn plan(self: *Cache, root: Io.Dir, rel: []const u8, st: Io.File.Stat, opened: ?Io.File) error{OutOfMemory}!?Plan {
    const key: Key = .of(st);
    {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.plans.get(rel)) |kept| if (kept.key.eql(key)) return kept.plan;
    }
    const made = made: {
        // a read that failed says nothing of the file: nothing is kept, and it is asked again
        if (opened) |file| break :made self.planOf(file, st) catch |e| return if (e == error.ReadFailed) null else error.OutOfMemory;
        const file = root.openFile(self.io, rel, .{}) catch |e| {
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
    const entry = try self.plans.getOrPut(self.gpa, rel);
    if (!entry.found_existing) entry.key_ptr.* = self.gpa.dupe(u8, rel) catch |e| {
        self.plans.removeByPtr(entry.key_ptr);
        return e;
    };
    entry.value_ptr.* = .{ .key = key, .plan = made };
    return made;
}

/// With the lock held: the size kept for `rel` is read again when next asked.
fn forgetPlan(self: *Cache, rel: []const u8) void {
    if (self.plans.fetchRemove(rel)) |kv| self.gpa.free(kv.key);
}

fn forgetPlans(self: *Cache) void {
    var keys = self.plans.keyIterator();
    while (keys.next()) |k| self.gpa.free(k.*);
    self.plans.clearRetainingCapacity();
}

/// The fewest bytes a second of MP3 takes: 8 kbit/s, the lowest rate a frame's header names.
const mp3_second_bytes = 1000;

/// A file's plan from its bytes: its header, its tags and its pictures read once. None for
/// a file whose header counts more audio than the file can hold: a deck refuses it, and
/// memory is never taken on a header's word alone.
fn planOf(self: *Cache, file: Io.File, st: Io.File.Stat) error{ OutOfMemory, ReadFailed }!?Plan {
    const source: Source = .{ .io = self.io, .file = file };
    const header = audio.parse(source) catch |e| return if (e == error.ReadFailed) error.ReadFailed else null;
    if (std.mem.indexOfScalar(u32, &core.constants.audio.file_rates_hz, header.rate()) == null) return null;
    switch (header) {
        .pcm => |info| if (info.audio_bytes > st.size -| info.audio_offset) return null,
        .mp3 => |info| if (info.frames / info.rate > (st.size -| info.audio_offset) / mp3_second_bytes) return null,
        // a FLAC's frames have no least size to hold its count to
        .flac => {},
    }
    const frames = converting.framesOf(header) orelse return null;
    const room = try self.gpa.alloc(u8, form_tags.texts_bytes + form_tags.bytes_most);
    defer self.gpa.free(room);
    const tag = try form_tags.write(source, st.size, room[0..form_tags.texts_bytes], room[form_tags.texts_bytes..]);
    var pictures: form_tags.Pictures = .{};
    while (try pictures.next(source, st.size)) |_| {}
    const layout: form.Layout = .{ .frames = frames, .tags = @intCast(tag.len), .pictures = pictures.chunkBytes() };
    if (!layout.fits()) return null;
    return .{
        .layout = layout,
        .source = .{ .converter = core.constants.audio_form.converter_version, .version = versionOf(st), .rate = header.rate(), .frames = header.frames() },
    };
}

/// One converted file, whole or being made.
pub const Track = struct {
    cache: *Cache,
    /// Its path under the folder, and the source's facts it was made of.
    path: []u8,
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
    /// conversion failed, whatever it had made, or the wait was canceled.
    pub fn read(self: *Track, offset: u64, into: []u8) ?usize {
        if (offset >= self.bytes.len) return 0;
        const n: usize = @intCast(@min(into.len, self.bytes.len - offset));
        const c = self.cache;
        {
            c.mutex.lockUncancelable(c.io);
            defer c.mutex.unlock(c.io);
            while (true) {
                if (self.state == .failed) return null;
                if (self.made >= offset + n) break;
                c.changed.wait(c.io, &c.mutex) catch return null;
            }
        }
        // what is made is never written again
        @memcpy(into[0..n], self.bytes[@intCast(offset)..][0..n]);
        return n;
    }
};

/// The track of the file at `rel`, opened: the one held when it is of the same state of
/// the source, else one begun now. `file` is the source's handle, the cache's from here.
/// Null when no memory or no task could be had.
pub fn open(self: *Cache, rel: []const u8, st: Io.File.Stat, planned: Plan, file: Io.File) ?*Track {
    const key: Key = .of(st);
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    self.tick += 1;
    var i: usize = 0;
    while (i < self.tracks.items.len) {
        const t = self.tracks.items[i];
        i += 1;
        if (t.state == .failed or !std.mem.eql(u8, t.path, rel)) continue;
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
    const path = self.gpa.dupe(u8, rel) catch {
        self.gpa.destroy(track);
        return self.refused(file);
    };
    const bytes = self.gpa.alloc(u8, size) catch {
        self.gpa.free(path);
        self.gpa.destroy(track);
        return self.refused(file);
    };
    track.* = .{ .cache = self, .path = path, .key = key, .facts = st, .plan = planned, .bytes = bytes, .opens = 1, .used = self.tick, .file = file };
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
/// still being made is marked failed, which its task sees when it next makes audio, or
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
    self.gpa.free(track.path);
    self.gpa.destroy(track);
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

/// What a conversion works in, too large for a stack.
const Work = struct {
    converting: Converting = .{},
    window: [window_bytes]u8 = undefined,
    chunk: [converting.chunk_bytes]u8 = undefined,
    rows: [converting.chunk_rows]Column = undefined,
    texts: [form_tags.texts_bytes]u8 = undefined,
    tag: [form_tags.bytes_most]u8 = undefined,
};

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
        self.forgetPlan(track.path);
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

/// False when the source is no longer the file the plan was of (by its header, its tags,
/// its pictures, or its size and time at the end), its bytes fail, or the conversion is
/// canceled or told to stop.
fn make(self: *Cache, track: *Track) bool {
    const io = self.io;
    const file = track.file.?;
    const layout = track.plan.layout;
    const bytes = track.bytes;
    const source: Source = .{ .io = io, .file = file };
    const file_bytes = track.facts.size;
    const work = self.gpa.create(Work) catch return false;
    defer self.gpa.destroy(work);

    // the file's head, its tags and `data`'s head: all before the first sample
    const header = audio.parse(source) catch return false;
    if (converting.framesOf(header) != layout.frames) return false;
    const audio_at: usize = @intCast(layout.audioOffset());
    @memset(bytes[0..audio_at], 0);
    bytes[0..form.head_bytes].* = layout.head(track.plan.source);
    if (layout.tags != 0) {
        const tag = form_tags.write(source, file_bytes, &work.texts, &work.tag) catch return false;
        if (tag.len != layout.tags) return false;
        const at: usize = @intCast(layout.tagsAt());
        bytes[at..][0..8].* = layout.tagsHead();
        @memcpy(bytes[at + 8 ..][0..tag.len], tag);
    }
    bytes[audio_at - 8 ..][0..8].* = layout.dataHead();
    if (!self.publish(track, audio_at)) return false;

    // the audio, a chunk a step, and the waveform's rows as they are finished
    const waveform_at: usize = @intCast(layout.waveformAt());
    const rows_at = waveform_at + form.Wave.lead_bytes + form.Wave.overview_bytes;
    var at = audio_at;
    var row: usize = 0;
    var base: u64 = 0;
    var held: usize = 0;
    var read_end = false;
    work.converting.begin(header);
    while (true) {
        io.checkCancel() catch return false;
        const window: audio.decoding.Window = .{ .bytes = work.window[0..held], .base = base, .file_bytes = file_bytes, .read_end = read_end };
        switch (work.converting.step(window, &work.chunk, &work.rows)) {
            .made => |made| {
                const n = made.frames * form.frame_bytes;
                @memcpy(bytes[at..][0..n], work.chunk[0..n]);
                at += n;
                @memcpy(bytes[rows_at + row * @sizeOf(Column) ..][0 .. made.rows * @sizeOf(Column)], std.mem.sliceAsBytes(work.rows[0..made.rows]));
                row += made.rows;
                if (!self.publish(track, at)) return false;
            },
            .wait => {
                // what the chunks still to make do not want is let go, and more is read
                const keep = work.converting.keepFrom();
                if (keep >= base + held) {
                    base = @max(base, keep);
                    held = 0;
                } else if (keep > base) {
                    const gone: usize = @intCast(keep - base);
                    std.mem.copyForwards(u8, work.window[0 .. held - gone], work.window[gone..held]);
                    base = keep;
                    held -= gone;
                }
                if (held == work.window.len) return false;
                const got = file.readPositionalAll(io, work.window[held..], base + held) catch return false;
                read_end = got < work.window.len - held;
                held += got;
            },
            .lost => return false,
            .done => break,
        }
    }
    if (at != waveform_at or row != form.Wave.rows(layout.frames)) return false;

    // after the audio: the waveform's head and overview, then the pictures
    bytes[waveform_at..][0..form.Wave.lead_bytes].* = layout.waveformHead();
    @memcpy(bytes[waveform_at + form.Wave.lead_bytes ..][0..form.Wave.overview_bytes], std.mem.sliceAsBytes(&work.converting.overview.columns));
    if (layout.pictures != 0) {
        var to: usize = @intCast(layout.picturesAt());
        const end = to + 8 + @as(usize, @intCast(layout.pictures));
        bytes[to..][0..8].* = layout.picturesHead();
        to += 8;
        var walk: form_tags.Pictures = .{};
        var head: [form_tags.Picture.head_most]u8 = undefined;
        // the tag's head says the frames' length, known when they are walked: left room for
        const tag_head = to;
        to += 10;
        while (walk.next(source, file_bytes) catch return false) |picture| {
            const lead = picture.head(&head);
            const span = picture.bytes();
            if (lead.len + span.len > end - to) return false;
            @memcpy(bytes[to..][0..lead.len], lead);
            to += lead.len;
            const n: usize = @intCast(span.len);
            if ((file.readPositionalAll(io, bytes[to..][0..n], span.offset) catch return false) != n) return false;
            to += n;
        }
        if (to != end) return false;
        bytes[tag_head..][0..10].* = walk.tagHead();
        if (to < bytes.len) bytes[to] = 0;
    }
    // a source written in place while it was read is part one file, part another
    const after = file.stat(io) catch return false;
    return Key.of(after).eql(track.key);
}
