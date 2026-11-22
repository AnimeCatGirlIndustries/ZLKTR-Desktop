# The model: every struct and enum, in one place

**The types are now `../zlktr-core`'s** (its `docs/spec/model.md`, `units.md`,
`device-state.md`), built from this document and from xzii's owners' answers. Where the two
differ, core's is right; this stays as the desktop's statement of what it needs until the
specs move there. Known differences, all accepted: tempo is micro-BPM (taken here);
`Colour` is `0x00RRGGBB` in a `u32`; `Play` has `heard_basis` (taken here); a deck's
transport, the timing state and the mixer's channels are shaped by their owners in xzii,
not as [below](#controller-state-as-sent); refusals are one numbered set.

Also stale here (2026-11-22), each settled core's way: `Colour` below still reads `u24`;
`heard_basis` is not optional (`OnAirBasis.none`); `StickRefusal`'s cases are core
`Refusal`'s 129 and 131 to 133, not 0 to 3; the device state below (`Transport`,
`TimingState`, `settings_gen`, `tempo_x1e6`, `[max_stems]StemState`, no stem `waiting`,
`since_ms`) is replaced by core's `spec/device-state.md` (O15, O16, O21); settings have a
class (O25); the analysis file's codec is held (O10), not core's yet; `DeviceKind.server`
describes nothing, since the server is not a device; the filter grammar moves to core with
the schema (O14). Read core's model; this document is history.

Draft 1, proposed. It says which types the desktop and the deck share, where they live,
and what each is. The inventory of what exists in xzii today is in
[findings](../findings.md#what-xzii-has-today); file and line references there were read
from xzii's `main` on 2026-11-21.

## The one location

A shared Zig package, here called `model`, that both programs import. It holds types and
pure functions over them and nothing else.

| Rule | Because |
|---|---|
| No OS, no threads, no I/O, no allocation it does not take as an argument | it compiles for the deck (arm-linux-musl), macOS, Windows, Linux and the host's tests unchanged |
| No number from `deck/config.zig` or `deck/board.zig` | xzii's types take their array sizes from the board at compile time (lanes a deck, decks, pages). A shared type cannot: the desktop has no board. Sizes that are facts of the format (26 points, 8 stems, 256 grid anchors) are constants of `model`; sizes that are facts of a machine stay in that machine's program |
| An enum that is stored or sent has explicit numbers, and a case is never renumbered or reused | the database and the wire outlive a build |
| A type is defined once; the SQL column, the record's field and the Zig field have the same name | one fact, one place |
| Every `switch` over a model union names every case | xzii's design guide, "Cases" |

Decided by Colin (2026-11-21): the package is its own repository, `../zlktr-core`, the
library shared across the projects. xzii is to migrate to `../zlktr-xz` (not yet created),
which will import it as this project does.

## What goes in, what stays out

| In `model` (shared) | Stays in xzii | Stays in the desktop |
|---|---|---|
| Library data: `Library`, `Root`, `File`, `Track`, `Point`, `List`, `Tag`, `Session`, `Play`, `Note`, `Device` | the arena, reader, schedule, reservation | windows, views, selection |
| `Points`, `Grid`, `Anchor` (today `deck/model/points.zig`, `grid.zig`) | lanes, the state machine, `control.Record` | the scanner's walk of folders |
| The settings table and `deck.conf` codec (today `deck/model/settings.zig`, `deck/library/config_file.zig`) | mailboxes between threads | host file references |
| Tag readers, the audio key, Serato's grid and markers (today `deck/library/`) | panel, MCU links, touch, LEDs | |
| The analysis file's codec; `waveform.Column` | timing's internals (`Timeline`, `Coordinator`) | |
| The schema, its migrations, the browser's queries, the filter grammar | | |
| Device state as sent: `DeviceState`, `DeckState`, `LibraryState` (below) | `control.Snapshot`, which the wire form is made *from* | |
| The API's requests and answers; the 9P codec | | |

So the deck's `deck/library/` and most of `deck/model/` move into `model`, and xzii
imports them back. Library/Disk's view, which is sound: begin the package with what is the
library's and stable (the schema's enums, the item kinds, the audio key, the tag readers,
the `deck.conf` parser), and leave `points.zig` and `grid.zig` (read by the deck threads
every block, and Audio/Deck's and Timing's to change) and `settings.zig` (gaining rows
from three positions most days) in xzii until they stop moving. `tools/library/`, the host tool xzii's plan proposed, is this
application.

## Units and identities

```zig
pub const Uid = enum(u64) { _ };        // random; the same row in every library
pub const AudioKey = enum(u64) { _ };   // identity of a file's audio
pub const Frames = u64;                 // of the file's own audio, at its own rate
pub const TimeMs = i64;                 // Unix epoch, UTC. Optional wherever the deck writes: it has no clock
pub const AtMs = u32;                   // since the row's session began, monotonic
pub const MicroBpm = u32;                // 128_000_000 is 128 beats a minute
pub const Colour = u24;                 // 0xRRGGBB
pub const Rev = u64;                    // a library's change counter
```

## Library data

Each mirrors its table in [schema.sql](schema.sql); a field is the column of the same name.

```zig
pub const LibraryKind = enum(u8) { local = 0, drive = 1, remote = 2 };  // remote: rows and checksums, no audio
pub const ItemKind    = enum(u8) { stem_set = 0, deck_program = 1 };
pub const Container   = enum(u8) { wav = 0, aiff = 1, flac = 2, mp3 = 3, m4a = 4 };
pub const Encoding    = enum(u8) { pcm = 0, flac = 1, mp3 = 2, aac = 3, alac = 4 };
pub const Analysis    = enum(u8) { none = 0, partial = 1, complete = 2 };
pub const PointKind   = enum(u8) { cue = 0, hot_cue = 1, loop = 2 };
pub const ListKind    = enum(u8) { folder = 0, playlist = 1, filter = 2 };
pub const NoteTarget  = enum(u8) { track = 0, session = 1, play = 2, list = 3 };
pub const DeviceKind  = enum(u8) { desktop = 0, xdj_xz = 1, server = 2 };  // grows: a port to another player (a CDJ-2000 was named) is a case
pub const Content     = enum(u8) { unknown = 0, clean = 1, explicit = 2 };
pub const VariationKind = enum(u8) { original = 0, remix = 1, edit = 2, instrumental = 3,
                                     acapella = 4, stems = 5, other = 6 };
pub const Rating      = enum(u8) { unrated = 0, one = 1, two = 2, three = 3, four = 4, five = 5 };
pub const Rotation    = enum(u8) { cold = 0, one = 1, two = 2, three = 3 };  // flames
pub const Key         = enum(u8) { c = 0, c_minor = 1, /* ... 24 cases, in semitone order */ _ };
pub const SortColumn  = enum(u8) { title = 0, artist = 1, album = 2, genre = 3, tempo = 4, key = 5,
                                   rating = 6, added = 7, play_count = 8, last_played = 9 };

pub const Library = struct { uid: Uid, kind: LibraryKind, name: []const u8, colour: ?Colour, rev: Rev };
pub const Root    = struct { uid: Uid, volume: ?[]const u8, path: []const u8, label: ?[]const u8, scanned_ms: ?TimeMs };

pub const File = struct {
    audio_key: AudioKey, root: Uid, path: []const u8,
    size_bytes: u64, mtime_ms: TimeMs,
    container: Container, encoding: Encoding,
    rate_hz: u32, channels: u8, depth_bits: u8, bitrate_kbps: ?u16, frames: Frames,
    analysis: Analysis, missing: bool,
};

pub const Track = struct {
    uid: Uid, kind: ItemKind,
    title: []const u8, artist: []const u8, album: []const u8, genre: []const u8,
    label: []const u8, remixer: []const u8, comment: []const u8,
    year: ?u16, tempo_micro_bpm: ?MicroBpm, key: ?Key, gain_mdb: ?i32,
    frames: ?Frames, rate_hz: ?u32, colour: ?Colour,
    rating: Rating, added_ms: ?TimeMs,
    content: Content, quality: u32,
    variation_group: ?Uid, variation_kind: VariationKind, variation_label: ?[]const u8,
    variation_rank: u16, variation_pinned: bool,
    play_count: u32, last_played_rev: ?Rev, last_played_ms: ?TimeMs,
    rotation: Rotation,                 // as last worked out by a device with a clock
};
pub const max_stems = 8;
pub const Stem = struct { stem: u3, file: AudioKey, name: ?[]const u8 };

pub const Point = struct { kind: PointKind, slot: u8, frame: Frames, end_frame: ?Frames,
                           swatch: ?u8, colour: ?Colour, name: ?[]const u8 };

pub const List = struct { uid: Uid, parent: ?Uid, kind: ListKind, name: []const u8, position: u32,
                          filter: ?[]const u8, materialised_rev: ?Rev, sort: ?SortColumn, descending: bool };
pub const Tag  = struct { uid: Uid, name: []const u8, colour: ?Colour };

pub const Session = struct { uid: Uid, device: ?Uid, name: []const u8, started_ms: ?TimeMs, length_ms: ?u32 };
pub const Play = struct {
    uid: Uid, session: Uid, track: Uid, deck: u8,
    loaded_at_ms: AtMs, started_at_ms: ?AtMs, ended_at_ms: ?AtMs,
    played_ms: u32, heard_ms: ?u32, heard_basis: ?u8,   // OnAirBasis, core's
    from_frame: ?Frames, to_frame: ?Frames,
    tempo_micro_bpm: ?MicroBpm, key_shift: i8, counted: bool,
};
pub const Note = struct { uid: Uid, target_kind: NoteTarget, target: Uid, frame: ?Frames,
                          body: []const u8, created_ms: ?TimeMs, edited_ms: ?TimeMs };
```

What a row of the browser carries, beyond `Track`, is computed as the row is read:

```zig
pub const Listing = struct { track: Track, played_this_session: bool,   // core's name; `Row` there is the waveform
                         variations: u16, notes: u16, has_waveform: bool };
```

### Hiding

What the DJ has switched off in the browser. A set of an enum, held as a setting
(`browse.hide`, in `deck.conf`'s table, so it travels with the drive) and sent with a
query; nothing is deleted or changed by it.

```zig
pub const Hide = enum(u8) { played = 0, variations = 1, explicit = 2 };
pub const Hidden = std.EnumSet(Hide);
```

| Case | Hides |
|---|---|
| `played` | tracks with a counted play in the running session |
| `variations` | every member of a variation group but the best-ranked one still showing |
| `explicit` | tracks marked explicit: "clean only". A group whose best member is explicit then shows its best clean one |

### Points and the grid

`Points` (`cue`, eight hot cues, eight loops) and `Grid` (state, why, up to 256 anchors)
are xzii's types as they stand, moved. `Point` above is one row of the same set with the
colour and name the deck reads past today.

### Filter

A filter view's text. One grammar, one parser, in `model`:

```
filter  = term { ("and" | "or") term }
term    = ["not"] ( field op value | field value ".." value | "tag" ":" name | "in" ":" list-name | "(" filter ")" )
field   = title | artist | album | genre | label | bpm | key | rating | year | added | plays | last_played | rotation | kind
op      = "=" | "!=" | "<" | "<=" | ">" | ">=" | "~"          # "~" is contains
```

`bpm 122..128 and rating >= 4 and not tag:warmup` parses to a tree of
`Filter.Node` (a tagged union: `compare`, `range`, `tag`, `in_list`, `not`, `all`, `any`),
which one function turns into a `WHERE` clause with its parameters and the index it can
run along.

## Devices and libraries

What is connected is state in memory, never in the database.

```zig
pub const Device = struct {
    uid: Uid, kind: DeviceKind, name: []const u8,
    program: []const u8,          // the build it runs
    schema: u32,                  // the library schema it reads
    api: u32,                     // the API version it speaks
};
pub const Link = enum(u8) { absent = 0, found = 1, connecting = 2, connected = 3, refused = 4, lost = 5 };

pub const Where = union(enum) {
    here: struct { mount: []const u8 },        // mounted on this computer
    on: struct { device: Uid, slot: u8 },      // in a device on the network; the slot is its USB port
    local,                                     // this computer's own library
};
pub const LibraryPresence = enum(u8) {
    absent = 0, appeared = 1, scanning = 2, ready = 3, read_only = 4, refused = 5, ejecting = 6,
};
pub const LibraryState = struct {
    library: Library, where: Where, presence: LibraryPresence,
    refused: ?StickRefusal,                    // not exFAT, encrypted, a newer schema
    tracks: u32, scanned: u32,
    bytes_free: u64, bytes_total: u64,
};
pub const StickRefusal = enum(u8) { not_exfat = 0, encrypted = 1, unknown_schema = 2, unreadable = 3 };  // cases of core's one Refusal set
```

## Controller state, as sent

The deck's own state is `control.Snapshot` and its neighbours, sized by the board and
published a block. What crosses the network is a smaller value made from them once a
frame at most, with no board constant in it. It is deliberately the shape xzii's
deck-kinds plan describes (a deck has a kind; a track deck plays one item whose lanes are
its stems), not today's lane-per-track shape, which that plan replaces.

```zig
pub const DeviceState = struct {
    device: Device,
    libraries: []const LibraryState,
    decks: []const DeckState,
    timing: TimingState,
    session: ?Uid,
    faults: []const Fault,
    settings_gen: u32,                         // moves when the settings in force change
};

pub const DeckState = struct {
    deck: u8,
    locked: bool,
    kind: union(enum) { track: TrackDeck, program: ProgramDeck },
};
pub const Transport = enum(u8) { empty = 0, loading = 1, stopped = 2, playing = 3, held = 4,
                                 at_start = 5, at_end = 6, reversed = 7, scratched = 8 };
pub const TrackDeck = struct {
    item: ?Loaded,
    transport: Transport,
    position: Frames,
    tempo_x1e6: u32,                           // 1_000_000 is the file's own speed
    tempo_micro_bpm: ?MicroBpm,
    key_shift: i8, key_lock: bool, slip: bool, reverse: bool,
    loop: ?struct { in: Frames, out: Frames },
    stems: [max_stems]StemState,
    follows: ClockSource,
};
pub const Loaded     = struct { library: Uid, track: Uid, frames: Frames, rate_hz: u32, play: ?Uid };
pub const StemState  = struct { present: bool, muted: bool, level_x1000: u16 };
pub const ProgramDeck = struct { item: Loaded, name: []const u8, playing: bool };

pub const ClockSource = enum(u8) { none = 0, global = 1, master = 2, link = 3, midi = 4 };
pub const TimingState = struct { source: ClockSource, tempo_micro_bpm: ?MicroBpm, playing: bool,
                                 link_on: bool, link_peers: u16, quantum: u8 };
pub const Fault = struct { source: []const u8, code: []const u8, since_ms: TimeMs };  // "mcu/jog-l", "ready-timeout"
```

Not in it, on purpose: the mixer. The XDJ-XZ's DSP mixes and the program today reads two
fader-up controls and raw mixer frames; there is no EQ, effect or crossfader type in
xzii to share. `Play.heard_ms` depends on the fader-up control alone.

## What consolidation finds in xzii

The same idea written more than once today; each is one type in `model` or one type in
xzii, to be settled by the owners there.

| Idea | Forms today |
|---|---|
| Transport and lane state | `Snapshot.Transport`, `report.Transport`, `Snapshot.Lane.State`, `Lane.playing`/`waiting`, `Tracks.Core.Lane`, `Snapshot.Stopped` |
| A kind of point or marker | `points.Id`, `place.Kind`, `gfx/symbols.Symbol`, a test-local enum in `settings.zig` |
| A track's shape | `track.Paged`, `pcm.Info`, `flac.Info`, `file.Audio`, the fields of `Answer.ready`, `peaks.Shape` |
| A staged configuration's state | `Disk.Staged.state`, `Controller.Config` |
| Levels | `control.Levels`, `records.Levels` |
| Tempo | an `f64` ratio, `BeatNs`, `BeatFrames`, `Snapshot.Lane.step` |
| A screen point | `Controller.Point`, `touch.Point` |
| Publication by generation | `Published(T)`, `grid.Table`, `Waveform`'s generation, `Mailbox.Latest` |

The first three are what a shared model needs settled; the rest are xzii's own
housekeeping.

## Gaps

| Gap |
|---|
| `Track` and the deck state above are written to the deck-kinds plan, whose seven decisions (D1 to D7 there) wait on Colin. Until they are answered, `TrackDeck` and `Stem` are provisional |
| No type is written in Zig yet; the definitions above are the proposal and have not been compiled |
| The mixer's state: nothing to model until xzii decodes the mixer's frames |
| `Key`'s 24 cases and their order, and how a key is written (Camelot, Open Key, musical) as a setting |
