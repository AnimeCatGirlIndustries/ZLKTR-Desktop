# Open: gaps, contradictions, risks, decisions

Found 2026-11-22. An item leaves this list when it is settled, and the document it touches
then gives the answer.

## For Colin

| | Question | What is known | Recommended |
|---|---|---|---|
| G1 | **What are "the extensions in zlktr-core"?** | **None exist on any branch, and nobody is writing any** (zlktr-core, 9P Streaming). Core's `wire.md` says "all of 9P2000 and nothing added". What rides on 9P is: pairing (built, inside `Tauth`); the seal (decided, not built); and the tree (files, `ctl` verbs, records; specified in the desktop's `api.md`, with core's steps 5 and 11 not started). zlktr-core has asked you the same question | Read it as the tree plus the seal, all over unmodified 9P2000. That is how "either end can request" already works: each device serves the tree and each may attach to the other. If you meant new 9P message types, that reverses `wire.md` and needs saying |
| G3 | **Pairing at every gig.** A controller keeps nothing across a restart or power cycle, so the DJ types a code every time the deck is switched on before the desktop can push or back up | by design: the unit has nowhere it stores a peer's secret. 9P Streaming's lock section already lists, as open, a library's signing key standing in for the code (the desktop that prepared a stick holds its private half) | Accept the code for the first build. Plan the signing-key proof next, so a DJ's own desktop reaches a deck holding their own stick with no code. **The venue's desktop, an unattended machine that locks controllers, puts the same pressure on D4; you have not settled whether pairing may be stored** (zlktr-desktop) |
| G11 | **A desktop library is too large for the controller to browse** | the deck holds a remote `library.db` in 64 MiB, about 30,000 tracks; libraries are sized for 43,669 (container-plan.md) | The desktop serves a **deck view**: a snapshot of the playlists the DJ marks for decks, not the whole library. The snapshot is the desktop's to make, so this costs the deck nothing |
| B1 | What a backup holds | Library/Disk's view: the stick's plays and sessions as rows, merged; a consistent `library.db`; `deck.conf`. The deck keeps no logs on a stick | Those three, plus a listing of audio on the stick the local library lacks, for the DJ to pull. Optionally also `/run/deck.exit` and `/run/deck.stats` for diagnostics, if the deck serves them |
| T9 | Is the network meant for preparing whole drives? | 11.9 MiB/s at best; 1,000 tracks is about 20 to 30 min in a lull and **nothing during play on main**. A stick in the computer is many times faster | Prepare drives in the computer; the network carries top-ups and backups |
| D5 | May the desktop load a track onto a deck with nobody at the deck? | the desktop's findings, unchanged | yes, for a paired device; refused on a locked or heard deck; a setting turns it off |

## Contradictions between sessions

| | About | One says | The other says | Asked of |
|---|---|---|---|---|
| G13 | Where the tree's spec lives | the desktop's `api.md` and `sync.md` (untracked in the desktop's main checkout) | core O14: move them to core when the schema module starts. Undecided | Colin, O14. Meanwhile this set lives in the desktop and links to them |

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

## Settled between sessions (2026-11-22)

| | Was open | Answer | From |
|---|---|---|---|
| G7 | When `commit` and `apply` are answered | only when the last call has completed: for `commit`, the rename and the directory's sync; for `apply`, Library Database's transaction committed. Until then nothing is acknowledged. The wait can last the whole set, so the desktop sets no deadline on these replies. A `Twrite` is answered when its chunk is in the part file, unsynced, so only `commit` is durable | Library/Disk |
| T3 | `Twrite`s outstanding | two: one taken by the disk thread, one in `deck-remote`'s buffer. A `config.remote` constant | Library/Disk; 9P Streaming to fix |
| G4 | Who writes the connection machine | 9P Streaming writes it in core (`src/ninep/server.zig`, then the client's mirror), generic over capacities and a compile-time node interface. xzii's copy is deleted on adoption. The interface is sent first; the desktop writes against it | 9P Streaming, proposing to zlktr-core |
| G9 | Ports | a controller serves on 564 (it runs as root); its client takes `host:port`. The desktop serves on a high port, found by mDNS or typed | 9P Streaming |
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
