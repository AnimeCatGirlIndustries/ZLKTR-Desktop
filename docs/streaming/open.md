# Open: gaps, contradictions, risks, decisions

Found 2026-11-22. An item leaves this list when it is settled, and the document it touches
then gives the answer.

## For Colin

Nothing waits on him from this set. His answers of 2026-12-03 are below.

## Issues found

| | Issue | Why it matters | Proposed |
|---|---|---|---|
| G5 | **Assets onto a stick in a controller.** The shape is agreed with Library/Disk: a writable `lib/<uid>/asset/<kind>/<key>` node. The disk thread hands rows to Library Database's transaction into `assets.db`, under the write rule, answered when synced. One `commit` carries every asset written since the last, up to a cap. Assets go after the file's commit and before the track's rows | it waits on the container decision (O10). Until then a pushed track plays with a waveform the deck fills in as it reads | the event words and the node's place in the tree are 9P Streaming's and this tree's to write once O10 settles |
| G8 | `batch_rows` and a cap on `changes` have no values | the desktop cannot size batches | Library Database sets them from K1. The deck publishes them in `device` |
| G14 | Mid-set top-ups are blocked on main | lanes keep 2 s ahead and the write rule needs 6 s, so nothing is written while a stick's lanes play | lands with `stream-ahead-8s` (8 s ahead). Even then the rate is unmeasured. The desktop shows "waiting for the decks" |
| G15 | Seal plus hash plus parse on core 2 at nice 10 | the CPU cost per byte on a Cortex-A9 is unmeasured. A busy UI starves the transfer, which is the right way round but may make it slow | measure ChaCha20-Poly1305 and the hash per 64 KiB on the unit (N10) before choosing G6 |
| G16 | Playing from the desktop: PCM only at first | a remote FLAC is refused until the FLAC fill is resumable. MP3 is not read by the deck yet, and libraries are more than half MP3 | the desktop's deck view could mark what the deck can play from it. Long term this is xzii's |
| G17 | The desktop's `std.Io` at Zig 0.17.1: its networking is unexercised here | the whole transport rests on it | step 1a proves it first, on loopback |
| G18 | macOS Local Network privacy and the firewall | without `NSLocalNetworkUsageDescription` and `NSBonjourServices`, connections to the deck fail silently on recent macOS. Incoming connections prompt the firewall | X2. The command-line program needs the same check |
| G19 | What `state` and `events` say for a desktop, which has no decks | `DeviceState` waits on xzii's deck kinds (O3) | the library, job and fault events first; the deck record later |

## Decided by Colin (2026-12-03)

His words, then what each means for this set.

| | Was | Colin | So |
|---|---|---|---|
| G3 | Pairing at every gig: a controller keeps no key across a restart | "Yes, pairing is fine for now. I want to focus on just that as a dedicated session. Not now though." | A code each time a controller restarts, for now. Stored pairing, a library's key in place of a code, and the venue's desktop are a dedicated session's, later. Nothing here changes |
| G11 | A desktop library too large for a controller to browse (a remote `library.db` held in 64 MiB, about 30,000 tracks) | "yes, I was also thinking a columnar data store a la polars. Then the playlists just have the references to the tracks. The library data like playlists, history, filters, etc could be in sqlite. Then stream of whatever the columnar store is for the track itself." | The desktop serves a **deck view**, the playlists marked for decks, not the whole library. And a direction for the library's form: **library data** (playlists, history, filters, sessions) in SQLite; **track data** in a columnar store, which playlists reference by track and which is streamed over 9P like any file. That is a design to write (C1, below). It meets the container question (core O10) |
| B1 | What a backup holds | "yes, the optional ones I'm on the fence about. Call it something like snapshot then." | A **snapshot** holds the stick's plays and sessions as rows merged into the local library, a consistent copy of its `library.db`, its `deck.conf`, and a listing of audio the local library lacks. The optional parts (`/run/deck.exit`, `/run/deck.stats`) are not in it. The word "snapshot" is also core's for a library's portable copy (server.md, and S2 here), so the two are to be named apart, or made one (C3) |
| T9 | Preparing whole drives over the network | "both. idea is the sync say a playlist and it would just copy over those tracks. Though yes, the drive in the computer is _many_ times faster, and syncing this way should obviously be supported in exactly the same way." | One sync, two paths: syncing a playlist copies its tracks, whether the drive is mounted on the computer or sits in a controller on the network. **Same operation, same rules, same result**; only the transport differs. The computer path is many times faster |
| D5 | May the desktop load a track onto a deck with nobody at the deck | "Yes, agreed on the shape of it too. We should have a /dev like 9p tree that exposes the api." | Yes: for a paired device, refused on a locked or heard deck, and a setting turns it off. And the API is a **`/dev`-like 9P tree**: a controller's decks and controls as files, as Plan 9's `/dev` is. That reshapes the tree's `ctl` and `state` (C2) |

## Open design, from those answers

| | Question | Where it is decided |
|---|---|---|
| C1 | The columnar track store: the format (Arrow IPC, Parquet, or columns of our own), what a track's columns are (waveforms, beat grid, analysis, cue points?), one file a track or one a library, and how a deck reads a column at an offset with no decoder it cannot afford on the A9 | zlktr-core with the desktop and zlktr-xz; it replaces or reshapes O10's `assets.db` |
| C2 | The `/dev`-like tree: which files a deck exposes (for example `dev/deck/<n>/load`, `dev/deck/<n>/position`, `dev/deck/<n>/events`) in place of one `ctl` and one `state`, and whether the desktop serves the same shape | zlktr-core's `tree.md`, with zlktr-xz |
| C3 | One name for "snapshot": the backup of a stick, and the portable `library.db` a device serves | zlktr-core's `sync.md` and `tree.md` |

## Settled between sessions (2026-11-22)

| | Was open | Answer | From |
|---|---|---|---|
| G7 | When `commit` and `apply` are answered | only when the last call has completed: for `commit`, the rename and the directory's sync; for `apply`, Library Database's transaction committed. Until then nothing is acknowledged. The wait can last the whole set, so the desktop sets no deadline on these replies. A `Twrite` is answered when its chunk is in the part file, unsynced, so only `commit` is durable | Library/Disk |
| T3 | `Twrite`s outstanding | two: one taken by the disk thread, one in `deck-remote`'s buffer. A `config.remote` constant | Library/Disk; 9P Streaming to fix |
| G4 | Who writes the connection machine | 9P Streaming writes it in core (`src/ninep/server.zig`, then the client's mirror), generic over capacities and a compile-time node interface. xzii's copy is deleted on adoption. The interface is sent first; the desktop writes against it | 9P Streaming, proposing to zlktr-core |
| G9 | Ports | a controller serves on 564 (it runs as root); its client takes `host:port`. The desktop serves on a high port, found by mDNS or typed | 9P Streaming |
| G1 | What "the extensions in zlktr-core" are | the device tree plus encryption, over unmodified 9P2000. No new 9P messages, as `wire.md` says | Colin, relayed by zlktr-core |
| G13 | Where the shared specs live (core O14) | in zlktr-core, held jointly with zlktr-xz for the shared APIs. The desktop's specs are moved into core on a verified branch (`docs/spec/tables.md`, `schema.sql`, `sync.md`, `tree.md`), reaching core's main on Colin's word. This set's links to `../spec/` move with them | Colin, relayed by zlktr-core |
| G2 | Is every connection sealed | yes: from `Tattach` on, ChaCha20-Poly1305 under keys from pairing or resume, on a LAN and in the relay alike. Core's O30 now says so; the sealed record is core's plan step 15, written by 9P Streaming | zlktr-core |
| G6 | The content hash | XxHash64, seed 0, over the whole file in order, as the holder writes it. Its cost on the A9 is measured with the seal's | zlktr-core, agreed by the desktop |
| | The fake deck | wanted as the N8 host peer and for the desktop's CI, with a flag to stall one chosen read | 9P Streaming |

## Stale in the desktop's own specs

These are not this set's to edit. They are for the session that owns `docs/spec`.

| Document | Says | Should say |
|---|---|---|
| `api.md` "The protocol" | pairing "No TLS"; nothing on the seal | every connection sealed after pairing (G2) |
| `api.md` "The tree" | no `library.db` node; `analysis/` | `lib/<uid>/library.db` (read whole, consistent); `asset/<kind>/<key>` if O10 goes that way |
| `api.md` "On the deck" | "which position owns the server's thread is not settled" | `deck-remote`, core 2, nice 10, settled (remote-plan.md) |
| `api.md` `events` | no `waiting` job state, no `library_rev` | [records.md](records.md) |
| `sync.md` "Choices" | "`auth` when pairing is decided" | decided and built |
| `api.md`, `sync.md`, everything about the server | the server is one more device with a `remote` library, speaking 9P | the server speaks no 9P: HTTPS and WebSocket to browsers and desktops only. Device-to-device sync is unchanged (zlktr-desktop, from zlktr-server) |
| `sync.md` "Choices" | `wstat` (a rename, and a sync) for `incoming/` | dropped: a file is committed only by `ctl commit <library> <name> <hash>`, which carries the hash and answers with a refusal word. `Twstat` is refused (zlktr-core, agreed by this set, 2026-11-22) |

## Deferred: venues

These are not designed here. They are listed so that nothing above closes them off.

- The server's relay between two desktops. One sealed record goes in one WebSocket frame (streaming-plan.md).
- A venue's desktop reading ahead from a visitor's computer and serving the deck from what it holds (server open S4).
- Locks, and the gate in `deck-remote` that allows or refuses each act.
- A visitor's library key, and how a visit begins.
