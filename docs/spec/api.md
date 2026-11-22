# The protocol: one 9P tree a device

> **Moving to `zlktr-core`** (Colin, O14, 2026-11-22): the tree, `ctl`, `query` and
> `events`, and `incoming/` + `commit` go to core, whose version is right where they differ;
> this copy becomes a link. Known stale here: the server is not a device and serves no tree
> (it speaks HTTPS and WebSocket to browsers and desktops only; 9P is between devices, and
> between two desktops inside a tunnel it passes unread), so "who serves" and `DeviceKind`'s
> server case are wrong; every connection is sealed from `Tattach` on, LAN included (core
> O30); `preview` plays on the deck's **utility** lane; the tree gains
> `lib/<uid>/library.db` (read whole, consistent); `events` gains `library_rev` and a
> `waiting` job state; refusals gain `batch_too_large` and `file_not_in_place`; the desktop
> serves on a high port, controllers on 564. Details: [../streaming/open.md](../streaming/open.md).

Draft 2, proposed; no code exists on either side. Decided by Colin (2026-11-21): 9P for
everything, and the API and protocol small and basic. There is no HTTP and no JSON. Draft 1
of this document was an HTTP API; it is replaced whole.

A device (a deck, a computer) serves one small file tree. Everything another device can
learn or ask is a file in it. Library management, syncing and loading first; editing is the
next pass and adds no new mechanism. Types named here are in [model.md](model.md); how
audio reads sit on the deck's disk thread is in [sync.md](sync.md#the-file-protocol-9p).

## The protocol

| Topic | Proposed |
|---|---|
| Dialect | 9P2000, the original: `version`, `auth`, `attach`, `flush`, `walk`, `open`, `create`, `read`, `write`, `clunk`, `remove`, `stat`, `wstat`, and `error`. Thirteen requests |
| Why not 9P2000.L | `.L` exists for the Linux kernel's client, which is not used. The original is smaller, and its error is a string, so a refusal travels by name (`out_of_memory`, `locked`) and not as an errno |
| Pairing | decided ([findings](../findings.md#decided), D4): the serving device shows a code, typed on the device that wants access; `auth` carries a password-authenticated key exchange (CPace over ristretto255), confirmed both ways; the code lasts a minute and three tries; the key lives in memory only. An attach that is not paired fails with `not_paired` |
| Not used | `remove` outside `incoming/`; links, modes and owners mean nothing and are fixed |
| Transport | TCP. `msize` 1 MiB asked for, never accepted below 32 KiB |
| Who serves | every device, the same tree. The desktop is a client of a deck; a deck may be a client of another deck or of a computer (planned, not built) |
| One implementation | the codec, the client and the server are the shared core's (`zlktr-core`): functions over whole messages with no I/O of their own, driven by the deck's ring and by `std.Io` on the desktop |
| Discovery | mDNS/DNS-SD, service `_zlktr._tcp`, the device's `uid`, kind and name in its TXT record; and an address typed by hand |
| Version | `version` negotiates `9P2000`; the `device` file gives the tree's version and the schema's. A client refuses a device it cannot speak to, by name |

## Three kinds of file

That is the whole mechanism. Every file in the tree is one of these.

| Kind | Is used by | Example |
|---|---|---|
| **Value** | read it: the current value, whole, from offset 0 | `device`, `state` |
| **Request** | open it, write one request, read the answer on the same fid, clunk. Each open is its own conversation | `query`, `changes`, `apply` |
| **Bytes** | read at an offset, write at an offset: an ordinary file | `audio/...`, `analysis/...` |

Two files are neither and are named below: `ctl` (write a command a line) and `events` (a
read waits until there is something to return).

What a value or an answer holds is **records**, not text: the model's types in a fixed
little-endian layout with length-prefixed strings, the encoding 9P itself uses, written by
one codec in `zlktr-core`. A record begins with its length, so a reader skips what it does
not know. Commands and settings are text, one a line.

An error is 9P's own: an `error` reply whose string is a lower-case word from one enum in
the model, the same word the deck logs. A load refused is refused in the deck's existing
names (`no_stick`, `absolute_path`, `unsupported_rate`, ...), so the two ends say one thing.

## On the deck

Checked with xzii's Library/Disk position, which owns the disk thread.

| Rule | Because |
|---|---|
| The server is a thread of its own, not the disk thread: it accepts connections, parses messages, reads the published tables for `state` and `events`, and hands the disk thread requests (a chunk to write, a query, a file to read) | the disk thread stays the one thing that touches a stick and the database |
| `ctl`'s `load`, `unload` and `eject` go where the same act from the screen goes (the UI's path to the decks, then the disk thread), never straight to the disk thread | two askers would race for a lane |
| `query` and `changes` run on the disk thread under the browser's own bound: one screen along an index a request, and a cap on rows examined | a query with much hidden must not hold the thread |
| A screen may come back short, with the cursor to continue from | the cap above; the cap's number is the deck's, **to measure** |
| Rows written to `apply` go in batches of at most the deck's `batch_rows`, each one commit the disk thread schedules; a larger batch fails by name and the sender splits it. The cap comes from the deck's measure (K1) and is read from `device` | a commit is one stretch the disk thread cannot break off |
| `clock` sets no system clock: the deck keeps the offset from its monotonic clock and dates the running session's anchor once | |

Which position in xzii owns the server's thread is not settled (the Ethernet's other users
are Link and MIDI); Library/Disk is raising it with the Orchestrator.

## The tree

```
/
  device                 value    Device: uid, kind, name, program, tree version, schema version
  state                  value    DeviceState: libraries, decks, timing, session, faults
  events                 stream   a read returns the events since the last; with none, it waits
  ctl                    command  one command a line (below)
  settings               bytes    the settings in force as deck.conf text; a write stages a configuration
  jobs                   value    one record a job: kind, state, done and to do, first error
  lib/
    <library uid>/
      info               value    LibraryState
      query              request  rows, a track, lists, sessions, plays, matches (below)
      changes            request  write "since <rev>"; read the rows written after it
      apply              request  write a batch of rows; read what conflicted and the rev taken up to
      audio/<path>       bytes    the library's audio files, by their path in it; read only
      analysis/<hh>/<key>.anl  bytes   analysis files
      incoming/<name>    bytes    files being sent to this library (below)
```

Nothing outside a library's roots can be named, and nothing in the tree is the host's own
file system.

### `ctl`

One command a line; the write succeeds or fails with the refusal's word.

| Command | Does |
|---|---|
| `load <deck> <library> <track>` | asks the deck to load the item, as a load from its own screen. `locked`; `no_such_library`; or the disk thread's own refusal (`out_of_memory`, `unsupported_rate`, ...). Succeeds when the load is *opened*; readiness arrives as a `deck` event |
| `unload <deck>` | unloads it |
| `preview <deck> <library> <track> <frame>` | plays it on the deck's preview lane; refused on a deck that is heard |
| `eject <library>` | its decks unloaded, writes flushed, unmounted; succeeds when it may be pulled |
| `scan <library>` | a job: walk the roots, index what is new, mark what is missing |
| `commit <library> <name> <hash>` | a file in `incoming/` is whole: verified, synced, moved into place (below) |
| `cancel <job>` | |
| `clock <ms>` | the wall time now, from a device that has a clock: the deck has none, and dates its running session from this |

Nothing here plays, cues or moves a deck: transport stays in the DJ's hands at the unit.

### `events`

A read returns every event since that fid's last read, as records; with none it waits, so a
client keeps one read outstanding. Each is a tagged union: `library` (appeared, scanning
*n*, ready, read-only, refused, gone), `deck` (a `DeckState`), `play` (begun, ended), `job`
(progress), `fault` (raised, cleared), `settings`. A reader that falls too far behind is
sent `resync` and reads `state` again. Deck state is sent at most once a frame and only
when it changed; position a few times a second while playing.

### `query`

One request a conversation, as a line of text; the answer is records.

| Request | Answer |
|---|---|
| `rows list=<uid> sort=<column> [desc] [hide=played,variations,explicit] [after=<cursor>] [limit=<n>] [q=<prefix>]` | a screen of `Listing`s (a browser's rows), the last key examined and whether the range ended. Keyset, as the database is read; no offsets, no totals |
| `track <uid>` | the `Track`, its stems and files, points, tags, notes, and the tracks of its variation group |
| `lists` | the tree: folders, playlists, filter views |
| `waveforms <uid>...` | the row waveform of each, 1 KiB |
| `sessions [after=<cursor>]` | sessions, newest first |
| `plays session=<uid>` or `plays track=<uid>` | plays in order, each with its timing |
| `match <audio key>...` | which of these the library holds, and under which `uid` |

`hide` is what the DJ has switched off in the browser ([model.md](model.md#hiding)). On a
deck, a query is one request to the disk thread, bounded as every query there is; one that
would starve a playing deck fails with `busy`.

## Sending files to a library

The sender writes; the device that holds the drive stores. One connection, one direction,
and on a deck the bytes still reach the stick only through its disk thread.

| Step | |
|---|---|
| 1 | `create` `lib/<library>/incoming/<name>` and `write` it in order. The holder writes it on the drive under `XZII/incoming/`, so the rename to come never crosses file systems |
| | A `write` is answered only when the disk thread has taken the chunk: the sender is paced by the stick and nothing queues without bound. A chunk is no larger than `msize`, one is in the disk thread's hands at a time, and it is taken between page reads, so playing lanes come first |
| | The hash is computed as the bytes are written, never by reading the file back (a 40 MB file read back is two seconds of the stick for nothing) |
| 2 | `ctl`: `commit <library> <name> <hash>`, on the connection that wrote the file. The holder compares the hash, syncs, and renames the file into place; a mismatch fails with `hash_mismatch` and the file is gone |
| | A file left in `incoming/` by a dropped connection or a pulled stick is removed at the next mount |
| 3 | The file's rows (`file`, `track`, its points) go in a batch to `apply` after the files they name are in place |

A sync interrupted restarts at the first file not committed: a file is whole or absent.
`<name>` is the path the file will have in the library, so a transfer and what it produces
are named alike. Progress is a `job` event from the holder.

## Sync

Between two libraries ([sync.md](sync.md)). The desktop drives it, and merges; a deck never
starts one and never merges.

| File | |
|---|---|
| `changes` | write `since <rev>`; read the rows written after it, grouped by table, with deletes, and the library's `rev` now |
| `apply` | write a batch already merged by the desktop; read the `rev` it was taken up to. On a deck this is appended, not merged |
| `query`: `match` | joins tracks the two libraries scanned independently |

## Editing: next pass

No new files. An edit is rows written to `apply`: a track's fields, its points, a list and
its tracks, a note, a tag. Each carries the `rev` the client last saw for the row; a row
changed since fails with `changed` and the answer carries the row as it is.

## Gaps

| Gap |
|---|
| Nothing is built or measured: a 9P server on the deck's ring, what a `rows` query costs behind a playing deck, a file written to a stick over the network while decks play |
| The record layout of each type: defined with the codec and its test vectors, not here |
| Whether a load from the network needs consent at the deck (D5) |
| If xzii's container plan is accepted, `analysis/` is replaced by `asset/<kind>/<key>`, a bytes file backed by a row, read at an offset as a file is; a large asset never rides in an `apply` batch |
| The port (564 is proposed by xzii's 9P position) and discovery (an address typed by hand first, then mDNS) |
| A device reading audio from another device to play it is planned, not designed past [sync.md](sync.md#planned-for-now-built-later-playing-across-the-network) |
| Ableton Live: no specification was found in xzii or beside it (xzii has Ableton *Link* only, as types). Nothing here covers it |
