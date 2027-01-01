//! What the application keeps between runs, in one text file in the directory its host
//! gives: this computer's uid, its name, the port, the folders served, the interface
//! announced and the memory converted tracks may take (docs/spec/app.md, What is kept
//! between runs). The file's form is Core's (`config_file.Lines`): one `key = value` a line,
//! `#` at a line's start a comment. A pairing key is never kept.
const std = @import("std");
const Io = std.Io;
const core = @import("zlktr_core");
const State = @import("State.zig");
const value = @import("value.zig");
const roots = @import("roots.zig");

pub const file_name = "desktop.conf";
const new_name = file_name ++ ".new";
/// The form's most (Core's `config_file`).
const bytes_most = core.config_file.max_bytes;

pub const default_name = "zlktr desktop";
pub const default_port: u16 = core.constants.ninep.port;
/// The most memory converted tracks are held in, in MiB (docs/spec/net.md, Converted files).
pub const default_converted_mib: u32 = @import("net/Converted.zig").limit_default / (1024 * 1024);

/// A folder a person added.
pub const Root = struct {
    /// Drawn when it was added, and its own for good.
    uid: core.ids.Uid,
    path: State.Path,
    /// What it is served as, which no other root is: kept, so a deck finds a track where it
    /// was, whatever is added or removed beside it.
    name: State.RootName,
};

pub const Kept = struct {
    /// Drawn once, at the first run.
    uid: ?core.ids.Uid = null,
    /// This computer's one library, drawn once: the library's own, which is not the computer's.
    library: ?core.ids.Uid = null,
    name: State.Name = State.Name.of(default_name).?,
    port: u16 = default_port,
    /// The first `roots_len`.
    roots: [State.roots_most]Root = @splat(.{ .uid = .from(0), .path = .{}, .name = .{} }),
    roots_len: usize = 0,
    /// Where discovery runs; none when it is off.
    interface: ?State.Interface = null,
    /// A person, or the first run, has said where discovery runs or that it does not, or a
    /// wrong line may have: until then the application may choose.
    interface_chosen: bool = false,
    /// The most memory converted tracks are held in, in MiB. Written to the file only when
    /// it is not the default.
    converted_mib: u32 = default_converted_mib,
    /// The file's comments and its wrong lines, each a comment, as a save writes them after the
    /// settings: what a person wrote there is theirs to read and correct.
    aside: Aside = .{},

    /// A wrong line grows by the two bytes of its mark, and with its line's end is two bytes or
    /// more; the last may have no line end, and is given one. So a whole file of them fits in
    /// twice its size and a byte.
    const Aside = struct {
        len: usize = 0,
        bytes: [2 * bytes_most + 1]u8 = @splat(0),

        /// A comment as it stands, or a wrong line made one.
        fn take(self: *Aside, line: []const u8) void {
            const mark: []const u8 = if (line[0] == '#') "" else "# ";
            self.len += (std.fmt.bufPrint(self.bytes[self.len..], "{s}{s}\n", .{ mark, line }) catch unreachable).len;
        }
    };

    pub fn list(self: *const Kept) []const Root {
        return self.roots[0..self.roots_len];
    }

    /// A folder as a root of the uid given, called by its folder's name. False when there is
    /// no room, for one more or for its line: nothing is then changed.
    pub fn add(self: *Kept, uid: core.ids.Uid, path: State.Path) bool {
        if (self.roots_len == self.roots.len) return false;
        self.roots[self.roots_len] = .{ .uid = uid, .path = path, .name = self.nameFor(path.slice()) };
        self.roots_len += 1;
        // with every other setting at its longest, so that none set later is one too many
        var fullest = self.*;
        fullest.uid = uid;
        fullest.library = uid;
        fullest.name = .{ .len = State.Name.max, .bytes = @splat('n') };
        fullest.port = std.math.maxInt(u16);
        fullest.interface = .{ .len = State.Interface.max, .bytes = @splat('i') };
        fullest.interface_chosen = true;
        fullest.converted_mib = std.math.maxInt(u32);
        var buffer: [bytes_most]u8 = undefined;
        if (format(&fullest, &buffer) != null) return true;
        self.remove(self.roots_len - 1);
        return false;
    }

    pub fn remove(self: *Kept, at: usize) void {
        std.mem.copyForwards(Root, self.roots[at .. self.roots_len - 1], self.roots[at + 1 .. self.roots_len]);
        self.roots_len -= 1;
        self.roots[self.roots_len] = (Kept{}).roots[0];
    }

    fn nameFor(self: *const Kept, path: []const u8) State.RootName {
        var taken: [State.roots_most]State.RootName = undefined;
        for (self.list(), taken[0..self.roots_len]) |*root, *into| into.* = root.name;
        return roots.nameFor(path, taken[0..self.roots_len]);
    }

    fn find(self: *Kept, uid: core.ids.Uid) ?*Root {
        for (self.roots[0..self.roots_len]) |*root| if (root.uid == uid) return root;
        return null;
    }
};

pub const LoadError = Io.Dir.ReadFileError || error{
    /// The file is longer than the form's most.
    TooLong,
    /// The file is a link, and what it names is not there now.
    TargetMissing,
    /// The file has no `uid` line, or one that is no uid: whose it is cannot be said.
    NoUid,
};

pub const Loaded = struct {
    kept: Kept = .{},
    /// The first of the lines that are wrong, in order, and how many there are in all. What
    /// the others set is in `kept`, and so is their text.
    wrong: [named_most]Wrong = undefined,
    wrong_len: usize = 0,
    /// A line was wrong and none was `interface`: where discovery runs is not known, so it is off.
    discovery_off: bool = false,

    pub const named_most = 8;

    pub fn named(self: *const Loaded) []const Wrong {
        return self.wrong[0..@min(self.wrong_len, named_most)];
    }
};

pub const Wrong = struct {
    /// Counted from 1.
    line: usize,
    why: Why,

    pub const Why = enum {
        not_a_setting,
        unknown,
        wrong_value,
        given_twice,

        pub fn words(self: Why) []const u8 {
            return switch (self) {
                .not_a_setting => "is no setting",
                .unknown => "names a setting this program does not have",
                .wrong_value => "has a value its setting does not take",
                .given_twice => "gives a setting a second time",
            };
        }
    };
};

/// What the file holds. No file is a first run: every value at its default, and no uid. A
/// file that is there and cannot be read whole, or does not say whose it is, is an error,
/// never defaults: what it holds is still this computer's, and whoever saved over it would
/// lose it. A file with wrong lines gives what its other lines set, names those, and has their
/// text for the next save to keep.
pub fn load(io: Io, dir: Io.Dir) LoadError!Loaded {
    var buffer: [bytes_most + 1]u8 = undefined;
    const bytes = dir.readFile(io, file_name, &buffer) catch |e| {
        if (e != error.FileNotFound) return e;
        // a link whose target is away reads as no file, and a save would replace the link
        _ = dir.statFile(io, file_name, .{ .follow_symlinks = false }) catch |s| return if (s == error.FileNotFound) .{} else error.TargetMissing;
        return error.TargetMissing;
    };
    if (bytes.len > bytes_most) return error.TooLong;
    const loaded = parse(bytes);
    return if (loaded.kept.uid == null) error.NoUid else loaded;
}

const Key = enum { uid, library, name, port, interface, converted_mib };

/// The settings a file has given so far.
const Given = struct {
    keys: std.EnumSet(Key) = .empty,
    /// The roots whose name a line gave, in the kept roots' order.
    names: [State.roots_most]bool = @splat(false),
};

fn parse(bytes: []const u8) Loaded {
    var loaded: Loaded = .{};
    var given: Given = .{};
    var lines: core.config_file.Lines = .init(bytes);
    // the same lines as they are written, comments among them
    var texts = std.mem.splitScalar(u8, bytes, '\n');
    var read: usize = 0;
    while (lines.next()) |line| {
        comments(&loaded.kept, &texts, lines.number - 1 - read);
        const text = texts.next().?;
        read = lines.number;
        const why = set(&loaded.kept, &given, line) orelse continue;
        loaded.kept.aside.take(std.mem.trim(u8, text, " \t\r"));
        if (loaded.wrong_len < Loaded.named_most) loaded.wrong[loaded.wrong_len] = .{ .line = lines.number, .why = why };
        loaded.wrong_len += 1;
    }
    comments(&loaded.kept, &texts, std.math.maxInt(usize));
    // a wrong line may have been where discovery runs, or that it does not: it is off, and
    // kept so, until a person says
    loaded.discovery_off = loaded.wrong_len != 0 and !loaded.kept.interface_chosen;
    if (loaded.discovery_off) loaded.kept.interface_chosen = true;
    return loaded;
}

/// The next `most` lines, which are comments or blank.
fn comments(kept: *Kept, texts: *std.mem.SplitIterator(u8, .scalar), most: usize) void {
    for (0..most) |_| {
        const text = std.mem.trim(u8, texts.next() orelse return, " \t\r");
        if (text.len != 0) kept.aside.take(text);
    }
}

/// One line's value into `kept`, or why the line is wrong: it then changes nothing.
fn set(kept: *Kept, given: *Given, line: core.config_file.Lines.Line) ?Wrong.Why {
    const setting = switch (line) {
        .setting => |s| s,
        .not_a_setting => return .not_a_setting,
    };
    inline for (.{ "root.", "name." }, .{ setRoot, setRootName }) |kind, take| {
        if (std.mem.startsWith(u8, setting.key, kind)) return take(kept, given, core.ids.Uid.parse(setting.key[kind.len..]) orelse return .unknown, setting.value);
    }
    const key = std.meta.stringToEnum(Key, setting.key) orelse return .unknown;
    if (given.keys.contains(key)) return .given_twice;
    const text = setting.value;
    switch (key) {
        .uid => kept.uid = core.ids.Uid.parse(text) orelse return .wrong_value,
        .library => kept.library = core.ids.Uid.parse(text) orelse return .wrong_value,
        .name => kept.name = value.name(text) orelse return .wrong_value,
        .port => kept.port = value.port(text) orelse return .wrong_value,
        // the key alone says discovery was chosen off
        .interface => {
            kept.interface = if (text.len == 0) null else value.interface(text) orelse return .wrong_value;
            kept.interface_chosen = true;
        },
        .converted_mib => kept.converted_mib = value.number(u32, text) orelse return .wrong_value,
    }
    given.keys.insert(key);
    return null;
}

/// `root.UID = PATH`: a folder, called as if it were added now until its name's line. Roots do
/// not nest here either.
fn setRoot(kept: *Kept, _: *Given, uid: core.ids.Uid, text: []const u8) ?Wrong.Why {
    if (kept.find(uid) != null) return .given_twice;
    if (text.len == 0 or kept.roots_len == kept.roots.len) return .wrong_value;
    const path = value.folder(text) catch return .wrong_value;
    for (kept.list()) |*root| if (roots.nested(root.path.slice(), path.slice())) return .wrong_value;
    kept.roots[kept.roots_len] = .{ .uid = uid, .path = path, .name = kept.nameFor(path.slice()) };
    kept.roots_len += 1;
    return null;
}

/// `name.UID = NAME`, after the root's own line: what it is served as. It is taken as it stands,
/// even one a person would read as another root's; only the same bytes as another's are refused.
fn setRootName(kept: *Kept, given: *Given, uid: core.ids.Uid, text: []const u8) ?Wrong.Why {
    const root = kept.find(uid) orelse return .unknown;
    const named = &given.names[root - &kept.roots[0]];
    if (named.*) return .given_twice;
    if (!roots.isName(text)) return .wrong_value;
    for (kept.list()) |*other| if (other != root and std.mem.eql(u8, other.name.slice(), text)) return .wrong_value;
    root.name = State.RootName.of(text).?;
    named.* = true;
    return null;
}

/// Null when it is more than the file may hold, which the roots, the comments and the wrong
/// lines can make it.
fn format(kept: *const Kept, buffer: *[bytes_most]u8) ?[]const u8 {
    var w: Io.Writer = .fixed(buffer);
    write(kept, &w) catch return null;
    return w.buffered();
}

fn write(kept: *const Kept, w: *Io.Writer) Io.Writer.Error!void {
    if (kept.uid) |uid| try w.print("uid = {s}\n", .{&uid.text()});
    if (kept.library) |library| try w.print("library = {s}\n", .{&library.text()});
    try w.print("name = {s}\nport = {d}\n", .{ kept.name.slice(), kept.port });
    if (kept.interface_chosen) try w.print("interface = {s}\n", .{if (kept.interface) |interface| interface.slice() else ""});
    if (kept.converted_mib != default_converted_mib) try w.print("converted_mib = {d}\n", .{kept.converted_mib});
    for (kept.list()) |*root| {
        const uid = root.uid.text();
        try w.print("root.{s} = {s}\nname.{s} = {s}\n", .{ &uid, root.path.slice(), &uid, root.name.slice() });
    }
    try w.writeAll(kept.aside.bytes[0..kept.aside.len]);
}

/// The file written whole beside itself, then put in its place: a reader finds the old
/// file or the new, never half of one. Its bytes are asked onto the disk first, which
/// makes it less likely that a power cut leaves an empty file in the place of the old; the
/// drive's own cache is not asked.
pub fn save(io: Io, dir: Io.Dir, kept: *const Kept) !void {
    var buffer: [bytes_most]u8 = undefined;
    const bytes = format(kept, &buffer) orelse return error.TooLong;
    {
        const file = try dir.createFile(io, new_name, .{});
        defer file.close(io);
        try file.writeStreamingAll(io, bytes);
        try file.sync(io);
    }
    try dir.rename(new_name, dir, file_name, io);
}

test "what is saved is what is loaded" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    // nothing there: the defaults, and no uid
    const fresh = (try load(t.io, tmp.dir)).kept;
    try t.expect(fresh.uid == null and fresh.roots_len == 0 and fresh.interface == null and !fresh.interface_chosen);
    try t.expectEqualStrings(default_name, fresh.name.slice());
    try t.expectEqual(default_port, fresh.port);
    try t.expectEqual(@as(u32, 2048), fresh.converted_mib);

    var kept: Kept = .{
        .uid = .from(0x0123_4567_89ab_cdef),
        .library = .from(0x11B),
        .name = State.Name.of("Studio Mac").?,
        .port = 5700,
        .interface = State.Interface.of("en0").?,
        .interface_chosen = true,
        .converted_mib = 512,
    };
    // two folders of one name; and the first of them removed leaves the second's as it was
    for ([_][]const u8{ "/Old", "/Music/C# = 2026", "/More/C# = 2026", "/Música/Ångström 音楽", "/a\rb", "/#", "/=" }, 1..) |path, uid| try t.expect(kept.add(.from(uid), State.Path.of(path).?));
    kept.remove(0);
    try save(t.io, tmp.dir, &kept);
    const loaded = try load(t.io, tmp.dir);
    try t.expectEqual(0, loaded.wrong_len);
    const again = loaded.kept;
    try t.expectEqual(kept.uid, again.uid);
    try t.expectEqualStrings("Studio Mac", again.name.slice());
    try t.expectEqual(@as(u16, 5700), again.port);
    // a value may hold a number sign and an equals sign: the first equals sign divides
    try t.expectEqualStrings("/Music/C# = 2026", again.list()[0].path.slice());
    try t.expectEqualStrings("C# = 2026 2", again.list()[1].name.slice());
    try t.expectEqualDeep(kept, again);
    var later = kept;
    later.remove(0);
    try save(t.io, tmp.dir, &later);
    try t.expectEqualDeep(later, (try load(t.io, tmp.dir)).kept);
    try t.expectEqualStrings("en0", again.interface.?.slice());
    try t.expectEqual(@as(u32, 512), again.converted_mib);

    // discovery chosen off is kept as chosen: the application does not choose again
    var off = kept;
    off.interface = null;
    try save(t.io, tmp.dir, &off);
    const quiet = (try load(t.io, tmp.dir)).kept;
    try t.expect(quiet.interface == null and quiet.interface_chosen);
}

test "a file that is there and cannot be read whole is an error, not a first run" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    // the most that is read, and a byte more
    const uid = "uid = 00000000000000a7\n";
    const most = uid ++ @as([bytes_most + 1 - uid.len]u8, @splat('#'));
    try tmp.dir.writeFile(t.io, .{ .sub_path = file_name, .data = most[0..bytes_most] });
    try t.expectEqual(core.ids.Uid.from(0xa7), (try load(t.io, tmp.dir)).kept.uid.?);
    try tmp.dir.writeFile(t.io, .{ .sub_path = file_name, .data = most });
    try t.expectError(error.TooLong, load(t.io, tmp.dir));
    // one that does not say whose it is, an empty one that a power cut left among them. A uid
    // is sixteen hexadecimal digits and nothing else (core.ids.Uid.parse)
    for ([_][]const u8{ "", "port = 0\n", "uid =\n", "uid = a7\n", "uid = +0000000000000a7\n", "uid = 0000000_000000a7\n", "uid = 000000000000000a7\n", "#" ++ uid }) |text| {
        try tmp.dir.writeFile(t.io, .{ .sub_path = file_name, .data = text });
        try t.expectError(error.NoUid, load(t.io, tmp.dir));
    }
    // a read the system refuses
    try tmp.dir.deleteFile(t.io, file_name);
    try tmp.dir.createDir(t.io, file_name, .default_dir);
    try t.expectError(error.IsDir, load(t.io, tmp.dir));
    // a link to a file that is not there now, on a volume not mounted for one
    try tmp.dir.deleteDir(t.io, file_name);
    try tmp.dir.symLink(t.io, "elsewhere.conf", file_name, .{});
    try t.expectError(error.TargetMissing, load(t.io, tmp.dir));
}

test "a wrong line changes nothing and is named with why, the others are used, and a save keeps it as a comment" {
    const t = std.testing;
    const Case = struct { line: []const u8, why: ?Wrong.Why };
    for ([_]Case{
        .{ .line = "# a comment", .why = null },
        .{ .line = "nonsense", .why = .not_a_setting },
        .{ .line = "por#t = 1", .why = .not_a_setting },
        .{ .line = "unknown = 1", .why = .unknown },
        .{ .line = " = 1", .why = .unknown },
        .{ .line = "name = bad\x01name", .why = .wrong_value },
        .{ .line = "name =", .why = .wrong_value },
        .{ .line = "port = many", .why = .wrong_value },
        .{ .line = "port = 5640 # the usual one", .why = .wrong_value },
        .{ .line = "interface = longer than any name", .why = .wrong_value },
        .{ .line = "root.00000000000000b1 = /" ++ @as([State.Path.max]u8, @splat('p')), .why = .wrong_value },
        .{ .line = "converted_mib = lots", .why = .wrong_value },
        .{ .line = "uid = 00000000000000a7", .why = .given_twice },
        .{ .line = "library = a7", .why = .wrong_value },
        .{ .line = "root.a7 = /Music", .why = .unknown },
        .{ .line = "root.00000000000000b1 =", .why = .wrong_value },
        .{ .line = "root.00000000000000b0 = /Other", .why = .given_twice },
        .{ .line = "root.00000000000000b1 = /Old/In", .why = .wrong_value },
        .{ .line = "root.00000000000000b1 = /", .why = .wrong_value },
        .{ .line = "name.00000000000000b1 = One", .why = .unknown },
        .{ .line = "name.00000000000000b0 = .hidden", .why = .wrong_value },
        .{ .line = "name.00000000000000b0 = a/b", .why = .wrong_value },
    }) |case| {
        errdefer std.debug.print("line: {s}\n", .{case.line});
        var buffer: [2048]u8 = undefined;
        const loaded = parse(try std.fmt.bufPrint(&buffer, "uid = 00000000000000A7\nroot.00000000000000b0 = /Old\n{s}\nmore nonsense\nname = Crate\n", .{case.line}));
        const after: Wrong = .{ .line = 4, .why = .not_a_setting };
        try t.expectEqualDeep(if (case.why) |why| &[_]Wrong{ .{ .line = 3, .why = why }, after } else &[_]Wrong{after}, loaded.named());
        // a name after a wrong one is the first that is given; and where discovery runs may have
        // been the wrong line's to say
        var as_it_was: Kept = .{ .uid = .from(0xa7), .name = State.Name.of("Crate").?, .interface_chosen = true };
        try t.expect(as_it_was.add(.from(0xb0), State.Path.of("/Old").?));
        as_it_was.aside = loaded.kept.aside;
        try t.expectEqualDeep(as_it_was, loaded.kept);
        // saved and read again, each line is there to be corrected and none is wrong, however often
        var file: [bytes_most]u8 = undefined;
        var commented: [2048]u8 = undefined;
        const aside = try std.fmt.bufPrint(&commented, "{s}{s}\n# more nonsense\n", .{ if (case.why == null) "" else "# ", std.mem.trim(u8, case.line, " ") });
        for (0..2) |_| {
            const saved = format(&as_it_was, &file).?;
            try t.expect(std.mem.endsWith(u8, saved, aside));
            const again = parse(saved);
            try t.expectEqual(0, again.wrong_len);
            try t.expectEqualDeep(as_it_was, again.kept);
        }
    }
    // a name another root has; one that only reads like it stands
    const two = "uid = 00000000000000a7\nroot.00000000000000b0 = /Old\nroot.00000000000000b1 = /New\nname.00000000000000b1 = ";
    try t.expectEqualDeep(&[_]Wrong{.{ .line = 4, .why = .wrong_value }}, parse(two ++ "Old\n").named());
    const alike = parse(two ++ "old\n");
    try t.expectEqual(0, alike.wrong_len);
    try t.expectEqualStrings("old", alike.kept.list()[1].name.slice());
    // one name a root: the second is not taken, and the first stands
    const renamed = parse(two ++ "One\nname.00000000000000b1 = Two\n");
    try t.expectEqualDeep(&[_]Wrong{.{ .line = 5, .why = .given_twice }}, renamed.named());
    try t.expectEqualStrings("One", renamed.kept.list()[1].name.slice());
    // spaces about a value are none of it
    try t.expectEqualStrings("/Music", parse("root.00000000000000b0 =  /Music \n").kept.list()[0].path.slice());
    // whose the file is, is what its good line says
    const mended = parse("uid = a7\nuid = 00000000000000a7\n");
    try t.expectEqualDeep(&[_]Wrong{.{ .line = 1, .why = .wrong_value }}, mended.named());
    try t.expectEqual(core.ids.Uid.from(0xa7), mended.kept.uid.?);
    // more than are named are counted; and when their comments do not fit, no file is made
    const lines: [(bytes_most - "uid = 00000000000000a7\n".len) / 2][2]u8 = @splat("x\n".*);
    const many = parse("uid = 00000000000000a7\n" ++ @as(*const [2 * lines.len]u8, @ptrCast(&lines)));
    try t.expectEqual(lines.len, many.wrong_len);
    try t.expectEqual(Loaded.named_most, many.named().len);
    var file: [bytes_most]u8 = undefined;
    try t.expectEqual(null, format(&many.kept, &file));
}

test "a wrong line has the number a person's editor gives it, among comments, blank lines and either line's end; past eight they are counted" {
    const t = std.testing;
    const loaded = parse("# one\r\n\r\nuid = 00000000000000a7\r\n\n  # two\r\nnonsense\r\n\nport = 1\n#\nname =");
    try t.expectEqualDeep(&[_]Wrong{ .{ .line = 6, .why = .not_a_setting }, .{ .line = 10, .why = .wrong_value } }, loaded.named());
    try t.expectEqualStrings("# one\n# two\n# nonsense\n#\n# name =\n", loaded.kept.aside.bytes[0..loaded.kept.aside.len]);
    try t.expectEqual(1, loaded.kept.port);

    const many = parse("x\n\nx\nx\nx\nx\nx\nx\nx\nx\nx");
    try t.expectEqual(10, many.wrong_len);
    try t.expectEqual(Loaded.named_most, many.named().len);
    try t.expectEqual(9, many.named()[7].line);

    // the most that are kept aside: a whole file of the shortest, the last with no line end
    var pairs: [bytes_most / 2][2]u8 = @splat("x\n".*);
    pairs[pairs.len - 1] = "xx".*;
    const most = parse(std.mem.sliceAsBytes(&pairs));
    try t.expectEqual(most.kept.aside.bytes.len, most.kept.aside.len);
    try t.expectEqual(pairs.len, most.wrong_len);
}

test "folders are kept as long as they fit the file, and one that does not is not taken" {
    const t = std.testing;
    var buffer: [bytes_most]u8 = undefined;
    var kept: Kept = .{ .uid = .from(1), .library = .from(2), .name = State.Name.of("n").?, .port = 0 };
    // the longest paths, with a long name each
    var long = ("/" ++ @as([State.Path.max - 257]u8, @splat('p')) ++ "/" ++ @as([255]u8, @splat('n'))).*;
    var uid: u64 = 1;
    while (true) : (uid += 1) {
        long[1] = 'a' + @as(u8, @intCast(uid));
        if (!kept.add(.from(uid), State.Path.of(&long).?)) break;
    }
    try t.expect(kept.roots_len > 10 and kept.roots_len < State.roots_most);
    // the refused one changed nothing, and shorter ones are taken still, down to the last byte
    try t.expectEqualDeep(kept, parse(format(&kept, &buffer).?).kept);
    var room: usize = long.len;
    while (room > 1) : (room -= 1) {
        long[1] = 'z';
        if (kept.add(.from(99), State.Path.of(long[0..room]).?)) break;
    }
    try t.expectEqual(99, kept.list()[kept.roots_len - 1].uid.value());
    // whatever is set afterwards, at its longest, fits beside them
    kept.uid = .from(std.math.maxInt(u64));
    kept.library = .from(std.math.maxInt(u64));
    kept.name = State.Name.of(&@as([State.Name.max]u8, @splat('n'))).?;
    kept.port = std.math.maxInt(u16);
    kept.interface = State.Interface.of(&@as([State.Interface.max]u8, @splat('i'))).?;
    kept.interface_chosen = true;
    kept.converted_mib = std.math.maxInt(u32);
    const loaded = parse(format(&kept, &buffer).?);
    try t.expectEqual(0, loaded.wrong_len);
    try t.expectEqualDeep(kept, loaded.kept);

    // short ones are taken up to the most that are served, and no more are read
    var many: Kept = .{ .uid = .from(1) };
    for (0..State.roots_most) |i| {
        var path: [16]u8 = undefined;
        try t.expect(many.add(.from(i), State.Path.of(try std.fmt.bufPrint(&path, "/{d}/Music", .{i})).?));
    }
    try t.expect(!many.add(.from(99), State.Path.of("/99/Music").?));
    const text = format(&many, &buffer).?;
    try t.expectEqualDeep(many, parse(text).kept);
    const one_more = "root.00000000000000ff = /More\n";
    @memcpy(buffer[text.len..][0..one_more.len], one_more);
    try t.expectEqual(Wrong.Why.wrong_value, parse(buffer[0 .. text.len + one_more.len]).named()[0].why);
}
