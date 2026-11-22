# The library database

> **Moving to `zlktr-core`** (Colin, O14, 2026-11-22). Core imports this file, `schema.sql`
> and `sync.md` from 274ecdf and reconciles them with its model; once that lands, these
> copies become links, and a schema change is sent to core, not made here. Where this text
> and core's differ, **core's is right**. Known stale here, settled core's way:
> columns are named for what they hold (`root`, `parent`, `device`, `session`, `track`,
> `target`), not `*_id`/`*_uid`; `play.heard_basis` is not null, `OnAirBasis.none` for no
> basis; a path is bytes, never normalised, until O26's test on the unit; sort keys are
> `*_key` columns per core's "Sorting text", not `NOCASE`; SQLite is 3.54.1, not 3.51; a
> counted play on a drive writes the play row alone, counts worked out later (xzii's
> database position), not in the same transaction; colours are `0x00RRGGBB` in a `u32`;
> the signing key's cap is a constant core will add; the private half of a library's key
> is kept by the desktop that prepared the drive, and a key is a stick's (Colin, server
> spec/devices.md); the server holds objects it never opens and speaks no 9P (O12
> superseded), so the "remote library" below describes nothing; the audio key is core's
> spec/audio-key.md, built with vectors.

Draft 1, proposed. Nothing reads or writes it yet, on the desktop or on the deck. The
definition is [schema.sql](schema.sql), which loads cleanly into SQLite 3.51 and whose
browser queries were checked to run along their indexes; this document says what the tables
mean and why they have this shape. The types the columns hold are in [model.md](model.md).

Reviewed once by xzii's Library/Disk position (2026-11-21), whose corrections for the deck
are in it: no wall clock on the deck, filters materialised for it, the audio key pinned,
two colours a point, and which writes the deck makes while a set plays.

It starts from the tables xzii's Library/Disk position proposed
(`xzii/docs/components/deck/notes/library-plan.md`, "The database") and keeps their rules.
What it adds is marked **new**; what it changes is marked **changed**.

## One file a library

| Term | Is |
|---|---|
| Library | one set of audio files and the one database that describes them. Either a **drive** (a stick or disk, carried between computers and decks) or the **local** library of one computer |
| A drive's database | `XZII/library.db` on the drive, beside `XZII/analysis/`. One root: the drive |
| The local database | in the application's data directory (macOS: `~/Library/Application Support/zlktr/library.db`). Several roots: the folders the DJ added, on any volume |
| Same schema | both are this schema at the same `user_version`. The desktop opens a drive's file with the deck's rules, not its own |

A third kind, from Colin by way of `zlktr-core` (2026-11-21): a **remote** library, held
by a server that is a link between devices. It syncs playlists and starts and ends
sessions, and holds no files besides checksums: its `file` rows describe audio it does not
have, with no reachable root. So a `file` row is a description and never a promise of
bytes, anywhere. What the server speaks, which checksums it keeps, whether it merges and
whether it dates sessions are open with Colin (core's O12).

A library is written by whoever holds its drive. A drive is in a computer or in a deck,
never both, so a drive's database has one writer at a time by construction and needs no
merging with itself. Changes cross *between* libraries (the local one and a drive) by
[sync](sync.md).

A library reached over the network (a drive in a deck, seen from the desktop) is never
opened as a file: it is read and written through the device that holds it
([api.md](api.md)).

## Opening a library

| | A drive | The local library |
|---|---|---|
| Journal | `journal_mode=PERSIST` with a size limit; never WAL | `WAL` |
| Synchronous | `FULL` | `NORMAL` |
| Growth | in large fixed steps, so a transaction overwrites blocks already allocated | SQLite's own |
| Why | exFAT has no journal and a drive can be pulled at any moment; WAL needs shared memory and two more files (xzii `library-plan.md`, "A stick's coming and going") | an internal disk on a journalled file system |
| Who writes | on the deck, the disk thread only, in small batches every few seconds and at eject. On the desktop, one writer connection | one writer connection |
| Never while a set plays | a schema change, `VACUUM`, an index build | |

The deck never migrates. A `user_version` it does not know, newer or older, is refused by
name and the stick plays from its files with no library. Migrating a drive is the
desktop's, as building one is (the unit's processor is about a fourteenth of an M1's). The
desktop refuses a newer version and migrates an older one.

### What the deck writes while a set plays

These transactions and no others, each small and batched every few seconds:

| Write | Touches |
|---|---|
| A play begun or ended | one `play` row; the `session` row at its first play |
| A counted play | its track's `play_count`, `last_played_rev` |
| A point set or cleared | `point` rows of one track |
| A grid edit | the analysis file, not the database |

Everything else (tracks added, lists, tags, filters worked out, rotation, a scan) is
written by the desktop, or by the deck only when nothing plays.

A transaction made while playing must overwrite blocks already allocated. An index page
that splits allocates, so the file is grown ahead in fixed steps
(`SQLITE_FCNTL_CHUNK_SIZE`) with free pages kept inside it, and the two indexes a counted
play moves a row in, `track_play_count` and `track_last_played`, are the first to measure
on a stick. If they cost too much there, they are dropped from a drive's file and those
two sorts are the desktop's alone.

## The tables

| Table | A row is | Notes |
|---|---|---|
| `meta` | one value | |
| `library` | this library (`is_self`), and each library it has synced with | **new**. A peer's row holds how far each side has the other's changes. The self row carries the library's public signing key (`sign_alg`, `sign_key`): relayed as Colin's decision of 2026-11-22 by the server's session through Library/Disk, who placed it here because it is part of the library's identity and cannot be made again. Written by the desktop that prepares the drive and never by the deck, read at mount, replaced or cleared at any time. `sign_key` is at most 64 bytes, so the deck reads it into a fixed field, and `sign_alg` is a closed set numbered by the shared library; a key the deck cannot use (too long, an algorithm it does not know) comes back from the open as no usable key, with its reason. A library with no usable key plays and browses as any other; what needs the key is refused by name |
| `root` | a place this library's files are | **new**. `host_ref` is whatever the host needs to reopen the folder (a security-scoped bookmark on macOS) and never leaves the computer |
| `file` | one audio file | as proposed, plus `root_id`, `missing`, `content_hash` |
| `track` | what a deck loads and a row shows | **changed**: `kind` says stem set or deck program (xzii's deck-kinds plan); ratings, variations and the play columns below |
| `track_file` | stem *n* of a track | **changed** from "a sample of a track": a plain file is stem 0 alone; a stem set has up to eight |
| `point` | the cue, a hot cue, a loop | as proposed; at most the 26 of `deck/model/points.zig`. Two colours, per xzii's point-colours plan: `swatch`, an index into the palette, and `colour`, what the source gave, which a palette change re-maps from |
| `row_waveform` | the browser's 256-column waveform | as proposed |
| `list`, `list_track` | the side bar's tree; a playlist's tracks | **changed**: `kind` is folder, playlist or filter. A filter view is a `list` with an expression, and its matches as last worked out in `list_track` |
| `tag`, `track_tag` | a DJ's own label on tracks | **new, beyond what was asked**; see [findings](../findings.md#suggestions) |
| `device` | a controller or computer this library has met | **new** |
| `session` | one sitting at the decks | **new** |
| `play` | a track played in a session, and how | **changed** from `history` |
| `note` | a note on a track, session, play or list | **new** |

Not in the database: settings (`deck.conf` at a drive's root, xzii's one settings system),
analysis (`XZII/analysis/<hh>/<audio key>.anl`), and whether a device or a library is
connected right now, which is state held in memory ([model.md](model.md#devices-and-libraries)).

## What identifies what

| Thing | Identity | Why |
|---|---|---|
| A file's audio | `audio_key` | survives a move, a rename and a retag; names the analysis file |
| A track, list, tag, session, play, note, device, library | `uid`, 64 random bits | the same row in every library it is copied to; at a million rows the chance of two alike is about 3 in 10^8 |
| A row inside one file | `id` | joins and keyset paging; never sent anywhere |

**The audio key**, changed from xzii's plan and agreed with Library/Disk. The plan had a
hash of the audio's length and its first 64 KiB. Two different files of the same length
that both begin with 64 KiB of silence get the same key, and the stems of one set are
exactly that: equal length by definition, and a vocal or a break stem is usually silent at
its start. So:

| Part | Is |
|---|---|
| Input | the audio region's length in bytes, then three windows of 64 KiB of it: at its start, its middle and its end (the whole region when it is shorter than three windows) |
| The audio region | the file's bytes as they lie in the file, never decoded audio: a WAV's data chunk, an AIFF's sound data, a FLAC's frames, an MP3 between its leading and trailing tags. The deck must not decode to identify a file |
| Hash | XxHash64, seed 0 (`std.hash.XxHash64`): stable across Zig versions, which Wyhash is not |
| Cost | three short reads |

The exact byte offsets of "middle" and "end", and the order the fields are fed, are
written with the first implementation and its test vectors.

That a stem set's stems are one length is the writer's rule and not a `CHECK`; the deck
refuses a set that breaks it.

A track that two libraries scanned independently has two `uid`s and one `audio_key`. Sync
joins them on the key of stem 0 and the copy adopts the source's `uid`
([sync.md](sync.md#matching)).

## Tracks, variations, ratings, rotation

| Column | Holds |
|---|---|
| `rating` | 0 unrated, 1 to 5 stars |
| `play_count`, `last_played_rev`, `last_played_ms` | kept from `play` by whoever writes a play, in the same transaction: the count of this track's rows with `counted = 1`, the `rev` of the latest, and its wall time where one is known. They exist so the browser sorts on them along an index; "last played" sorts by `last_played_rev`, which needs no clock. A sync that brings plays in recomputes them |
| `rotation` | flames, 0 to 3, as last worked out by a device with a clock (below) |
| `content` | unknown, clean or explicit |
| `quality` | how good the audio's encoding is, higher is better: a lossless file (PCM, FLAC, ALAC) is 1,000,000 plus its depth in bits times 1,000 plus its rate in kHz; a lossy one is its bit rate in kbit/s. Worked out at scan from stem 0's `file` row |
| `variation_*` | below |

### Variations

Decided by Colin (2026-11-21): a variation is another form of one piece: a remix, a set
with stems, a clean or an explicit version, an instrumental, the same recording in a
better or worse encoding. Each is a track of its own, with its own files, points, rating
and plays.

The forms of one piece share a `variation_group`. There is no parent: the members are
peers, so it does not matter which was imported first.

| Column | Holds |
|---|---|
| `variation_group` | the group's uid; NULL for a track with no variations |
| `variation_kind` | original, remix, edit, instrumental, acapella, stems, other. Clean and explicit are not kinds: they are `content`, and two members may differ in that alone |
| `variation_label` | what the DJ calls it: "Club Mix", "Radio Edit" |
| `variation_rank` | its place in its group, 0 first. The member a row of the browser stands for when variations are hidden |
| `variation_pinned` | the DJ chose this member to lead, whatever the rule says |

**The poorly encoded copy never leads.** Rank is written by the desktop whenever a group
or a file in it changes, in this order: a pinned member; then by kind, in the enum's
order, so an original comes before a remix; then by `quality`, best first; then the older
`added_ms`. So a 128 kbit/s MP3 of a track that is also there as FLAC sorts behind it and,
with variations hidden, is not shown at all.

Hiding is the browser's, not the data's ([model.md](model.md#hiding)), and each is a
predicate along the sort's index:

| Hidden | Predicate |
|---|---|
| Variations | `variation_rank = 0` |
| Explicit ("clean only") | `content <> explicit` |
| Both | not explicit, and no member of its group that is not explicit has a lower rank: one short range of `track_variation` a row. Checked here: a group of an explicit FLAC, a clean 320 and an explicit 128 shows the clean 320 |
| Played | no counted play in the running session; on the deck, a set held in memory for the session |

Grouping is the DJ's act, on the desktop. The desktop may propose groups (the same title
and artist, lengths within a second or so); it never groups by itself.

**Rotation** (one to three flames) is how often a track has been played lately: the number
of counted plays in a window ending now, against three thresholds. Both are settings
(`rotation.window_days`, `rotation.flames`, in `deck.conf`'s table). "Now" needs a clock,
and the deck has none, so the desktop works rotation out from `play` and writes it to
`track.rotation` whenever it writes a drive; the desktop's own browser computes it live.
The deck shows the column as it finds it. Plays made at the deck raise a track's flames at
the next sync, not during the set.

**Played shading** is the same kind of thing: a row is shaded when the running session has
a counted play of it. The shade is a palette role and a setting, not data.

What makes a play count is one rule in one place, a setting (`play.counts_after_s`,
proposed 30 s of `heard_ms`, or of `played_ms` when the mixer was not read).

## Sessions and plays

**The deck has no wall clock**: no battery clock, and nothing sets its time (xzii's
`timing.md`; told by Library/Disk). It has monotonic time since it started, and an order.
So a session has one wall-time anchor, `started_ms`, which is NULL when the deck wrote the
session, and every time inside it is `*_at_ms`: milliseconds since the session began. The
anchor is filled in when a clock is known: by the desktop, at connect while the session
still runs (its own time less the session's age), or left NULL for a session that ended
before any computer saw it. Such a session still has its order (by `rev`), its length and
every play's place in it; only its date is unknown, and the desktop asks the DJ for it or
shows it undated.

A session begins at the first load after the deck starts or after a session is ended, and
ends when the DJ ends it or at eject of its last drive. One left open by a power cut has
no `length_ms`; its end is its last play's.

A play row is written when a track is loaded and completed when it is unloaded:

| Column | Says |
|---|---|
| `loaded_at_ms`, `started_at_ms`, `ended_at_ms` | when, from the session's beginning |
| `played_ms`, `heard_ms`, `heard_basis` | for how long it moved, for how long it was heard, and what "heard" was judged by: today only that its channel fader was off the bottom (xzii's Mixer position), so the basis is stored with the number |
| `from_frame`, `to_frame` | which part of it |
| `tempo_micro_bpm`, `key_shift` | at what tempo and key |
| `counted` | whether it met the rule |
| `deck` | on which |

**Two drives, one session.** A deck holds two sticks, each its own library, and a set
draws on both. A play is written to the library its track is in; the `session` row, with
the same `uid`, is written to each library that gets a play. The desktop's local library
is where they meet again: sync unions plays by `uid` under one session. So a drive carries
the history of its own tracks and nothing dangles when the other drive is absent.

## Lists and filter views

`list.kind`: a folder holds lists; a playlist holds `list_track` rows in an order the DJ
set; a filter view holds an expression and shows whatever matches now.

`list_track.position` values are spaced (1,024 apart on insert) so moving a row writes one
row; a list is renumbered only when a gap runs out, in one transaction.

A filter's expression is text in one small grammar ([model.md](model.md#filter)), parsed by
the shared code into a predicate over indexed columns. The desktop evaluates it live. For
a drive, the desktop works the matches out when it writes the drive and stores them as
`list_track` rows, with the library's `rev` at that moment in `list.materialised_rev`: the
deck shows a filter view as a playlist, read along an index, and evaluates nothing against
40,000 rows while decks play. A view on the deck is therefore as fresh as the drive's last
sync, and says so when `materialised_rev` is behind the library's `rev`. Evaluating on the
deck is a later, optional thing.

Text search follows the same caution: until measured, the deck searches by prefix along
the title and artist indexes, not by scan.

## Limits

| Quantity | Value | Source |
|---|---|---|
| The library this is sized for | 43,669 tracks | xzii `library-plan.md` |
| SQLite's memory on the deck | one fixed buffer, 16 MiB as a first guess | the same |
| A browser query | one screen of rows from a key along one index; never a sort | the same; checked here with `EXPLAIN QUERY PLAN` on `track_title` and `track_tempo` |
| Row waveforms | 1 KiB a track: 45 MB at that size | the same |
| Indexes on `track` | twelve | **to measure**: the file's size and a batch write's cost on the unit with all of them |

## Gaps

| Gap |
|---|
| Not measured: the database's size at 43,669 tracks, the time to open it on the unit, the cost of a batched write with twelve indexes on `track` |
| Search by text. FTS5 is the desktop's obvious choice; whether the deck's 16 MiB carries it is unmeasured. Until then the deck searches by prefix on title and artist |
| `file.path` must be byte for byte what the deck's kernel returns for that name on exFAT, or the open fails. NFC is this draft's guess; the rule is fixed by one test: names with accents and Japanese written by the desktop on macOS, opened on the unit |
| The deck's SQLite needs a C toolchain in xzii's build, which does not exist yet (xzii task `deck.c-toolchain`) |
| Sorting text is `NOCASE`, which folds ASCII only. Agreed with xzii's Library Database position (its `database-plan.md`, "Agreed with the desktop project", branch `library-database`, 2c88dc44) and sent to `zlktr-core` to record: a sort-key column a sorted text column (`title_key`, ...), filled by one versioned function in core, with a plain binary index that replaces the `NOCASE` one. Recorded in core's `docs/spec/schema.md`; the fold is core's `sort-key.md`, drafted from the desktop's cases (a file's sort tags win; accents, width and kana folded; English "the" alone ignored by default, other articles a list kept in the file's `meta`; digits compared as numbers; empty text last). The key columns go into `schema.sql` when the specs move to core |
| SQLite's build: one amalgamation version (3.54.1 proposed by the deck's side) and identical options wherever they change SQL's meaning or a file's bytes; threading, allocator and WAL are each program's own. A drive's file holds no virtual table, no trigger and no `sqlite_stat` table, and is created and opened for writing by functions in core. The deck's open rolls back a hot journal at mount, and refuses by name on a stick that cannot be written. Agreed, as above |
| Artwork: xzii puts the jog display's 240x240 JPEG in the analysis file. Larger art for the desktop is not placed |
| The container Colin raised with Library/Disk has a plan, proposed and awaiting his word: xzii branch `container-plan` (ed99789f), `docs/components/deck/notes/container-plan.md`. Two files by one rule: `library.db` holds what cannot be made again, `assets.db` what can (waveforms, detail waveform by chunk, sample index, artwork keyed by its own hash, glyph blocks), and `XZII/analysis/` goes. The beat grid becomes a row of `library.db` with a `rev`. This draft has none of those tables yet; they are placed when Colin has answered the plan's questions. Page size is settled by the plan's measure on the unit, before any drive exists |
| How the desktop proposes variation groups, and whether a file's tags can say clean or explicit (iTunes' advisory tag does for M4A; ID3 has no standard) |
| Hidden rows are skipped along the sort's index, so a screen costs more rows read the more is hidden; unmeasured on the unit |
| The signing key's cap of 64 bytes holds Ed25519 (32) and nothing post-quantum (over a thousand); a larger algorithm is a schema version. A stick cannot show that its key was invalidated, so a deck with no network honours it until a desktop rewrites the stick (Library/Disk's point, put to the server's session) |
| The signing key: what it signs, who holds the private half, what replacing it does to what was signed before, and whether a peer's row keeps the peer's key are not known here; the decision reached this project third-hand |
| `device` holds no address and no serial number by design. Pairing keys are never stored (the key lives in memory only) |
