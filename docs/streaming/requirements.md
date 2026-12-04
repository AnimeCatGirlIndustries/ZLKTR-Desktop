# Requirements

Numbered so that the plan and the tests can cite them. **Source** says who the requirement
came from:

- *Colin*: a decision of his, relayed by the named session or recorded in findings.md.
- *Deck*: imposed by xzii's design or measurements.
- *Core*: imposed by zlktr-core's rules.
- *Proposed*: this document's proposal; review it.

## P: protocol and connection

| | Requirement | Source |
|---|---|---|
| P1 | Application traffic with a controller is 9P2000 over TCP; discovery uses mDNS as in P8. Nothing is added to the 9P protocol: no HTTP, no JSON, no `.L`, no kernel mount | Colin (D9, D11); shared discovery profile |
| P2 | The codec, the pairing exchange, the connection machine (fids, tags, auth state, node dispatch; `src/ninep/server.zig`, then the client's mirror) and (when built) the seal are zlktr-core's. The desktop writes none of them again | Core; 9P Streaming (G4 agreed 2026-11-22) |
| P3 | The desktop is both a **client** of a controller's tree and a **server** of its own tree. The controller attaches to the desktop to browse and play the desktop's library | Colin ("either party can request"); streaming-plan.md |
| P4 | msize: ask for `constants.ninep.msize_asked` (1 MiB) and accept whatever is negotiated down to 32 KiB. Against a controller that is 64 KiB. As a server, offer up to 1 MiB; a controller asks for 64 KiB | Core; Deck |
| P5 | Never more than 4 connections to one controller in total, counting any other desktop. Use **one connection** per controller for control and rows, and at most one more for bulk files. A refusal of `busy` at `Tversion` is shown to the person, not retried in a loop | Deck (4 served); proposed |
| P6 | Never more than 32 fids open on one connection to a controller. Clunk every fid when its use ends | Deck |
| P7 | Errors are `Refusal` words. Every word is shown to the person in plain language; an unknown word is shown as it is | Core |
| P8 | A device is reached by an address typed by hand. mDNS `_zlktr._tcp` browsing and announcing comes when the deck has it. The port is a setting with a default (564, proposed) | Colin (O11 open); 9P Streaming |
| P9 | The desktop refuses, by name, a device whose tree version or schema version (the `device` file) it does not speak | api.md |

## A: pairing, sealing, trust

| | Requirement | Source |
|---|---|---|
| A1 | Attaching to a controller needs a code shown on the controller and typed on the desktop. The exchange is CPace with confirmation both ways (core `pairing.zig`). The desktop checks the controller's confirmation before it sends `Tattach` | Colin (D4) |
| A2 | When the controller attaches to the desktop, the **desktop** shows the code: a dialog that lasts one minute, allows three tries, and appears only when a person asks for it. A request from the network never puts a code on the screen | Colin; core ninep.md |
| A3 | Session keys live in memory only, on both sides. A connection that drops and comes back resumes with the key (kind 3) and needs no code. **A controller that restarted needs a new code**, and the desktop says so plainly instead of failing repeatedly | Colin; Deck |
| A4 | Every connection runs inside the seal from `Tattach` on, LAN included: ChaCha20-Poly1305 under keys from the pairing or the resume. Built (core O42, H3); there is no unsealed mode (Colin, K5) | Colin (recorded in core O30, 2026-11-22) |
| A5 | The desktop never sends a library's private signing key, `root.host_ref`, or a path outside a library's roots over any connection | Core; schema.md |
| A6 | Random bytes for pairing come from the OS (`std.crypto.random`). The same `BadRandom` handling as core | Core |

## T: transfers to a controller (push)

| | Requirement | Source |
|---|---|---|
| T1 | A file reaches a stick in a controller only by `create` in `lib/<uid>/incoming/<name>`, ordered `write`s, then `ctl commit <library> <name> <hash>`, all on one connection. `<name>` is the file's eventual path in the library | Deck (remote-plan.md fixed) |
| T2 | Rows naming a file are sent to `apply` only after that file's `commit` succeeds. Rows go in batches of at most `batch_rows` (read from `device`). A batch refused for size is split and sent again | Deck; api.md |
| T3 | Each `Twrite` carries at most `maxWrite(msize)` bytes. **At most two `Twrite`s are outstanding** on a connection: one in the disk thread's hands and one waiting in `deck-remote`'s buffer. More buys nothing, because only one chunk is written at a time | Library/Disk (2026-11-22); a `config.remote` constant of 2, 9P Streaming's to fix |
| T4 | A pushed `Twrite`, a `commit` and an `apply` are answered only when the write has actually happened, and **under the write rule that can take the whole set**. The desktop sets **no deadline** on these replies. Liveness comes from TCP keepalive instead (design.md). A pulled stick answers them with an error naming it, and nothing was taken. While they wait, the desktop shows "waiting for the decks" with the job's progress, not an error | Library/Disk (2026-11-22) |
| T4a | **Only `commit`'s answer is durable.** A `Twrite` is answered when its chunk is in the part file, unsynced. A pull before the commit leaves a part file the next mount removes. The desktop counts a file as on the stick only after `commit` | Library/Disk |
| T5 | The content hash is XxHash64, seed 0, over the whole file's bytes in order. The sender computes it as it reads the file, and the holder as it writes, never by reading the file back. It catches a truncated or corrupt write; the seal guards transit | core proposal, agreed by the desktop (G6, 2026-11-22) |
| T6 | A transfer resumes by file. A file is whole or absent, so an interrupted push restarts at the first file not committed. Restarting needs no state on the deck beyond what `query match` and the library's rows say | sync.md |
| T7 | A file is never pushed to a stick that will not take it: one with the wrong rate, an unsupported format, or too long (the deck's own refusals). The desktop checks before it sends, using the same core functions the deck uses | proposed |
| T8 | A top-up of N tracks pushes, for each track, its audio file(s) and their `commit`, then its assets, then its rows (track, file, points, grid, list membership), in that order. Assets are written to `lib/<uid>/asset/<kind>/<key>`, and one `commit` carries every asset written since the last, up to Library Database's cap, so a track's assets land in one transaction (G5). Until the asset node exists, a pushed track plays with a waveform the deck fills in as it reads | Library/Disk (2026-11-22); waits on O10 |
| T9 | Syncing a playlist to a drive copies its tracks, and it is **one operation with two paths**: the drive mounted on the computer, or the drive in a controller on the network. Same rules, same result, only the transport differs. The computer path is many times faster (USB 3 against the link's 11.9 MiB/s), and both are supported | Colin, 2026-12-03 |

## R: rows and sync

| | Requirement | Source |
|---|---|---|
| R1 | The desktop drives every sync and does every merge. A controller never merges. It appends what `apply` gives it | Colin; Deck |
| R2 | "What changed" is the `rev` counter, per library, never a timestamp. The desktop keeps, for each peer library, the peer's `rev` it holds up to and its own `rev` the peer holds up to | sync.md |
| R3 | `changes` carries each row's writing device. Every `apply` row carries the `rev` its writer last saw, so a row changed on the deck since then is refused `changed` with the current row returned | Core (server.md, "Events and commands") |
| R4 | When the desktop connects and the controller's running session is undated, the desktop sends `ctl clock <ms>` once | remote-plan.md |
| R5 | The record layouts of `changes`, `apply` and `events` are zlktr-core's. The desktop supplies the fields ([records.md](records.md)) | Core |

## B: backup (pull from a controller)

| | Requirement | Source |
|---|---|---|
| B1 | A **snapshot** (Colin's word for a backup) leaves the desktop holding everything on a stick in a controller that cannot be made again: its plays and sessions as rows, merged into the local library; a consistent copy of its `library.db`; its `deck.conf`; and a listing of audio the local library lacks. `/run/deck.exit` and `/run/deck.stats` are not in it: he is on the fence | Colin, 2026-12-03 |
| B2 | The `library.db` copy is read through `lib/<uid>/library.db` and is consistent: SQLite's change counter is read before and after the copy, and a copy that straddled a commit is started again (at most N tries). The deck does not lock the file for this | Deck (streaming-plan.md "A consistent copy") |
| B3 | Backups are kept per library uid and per backup, with a retention setting. A backup copy is never opened for writing and never merged | proposed |
| B4 | A backup may run while decks play. The deck serves its reads after the lanes' pages and the reads do not stall a stick. The desktop sets no deadline on a backup read shorter than 30 s | Deck |
| B5 | Audio files on the stick that the local library lacks (copied at a gig with the deck's own file manager) are listed after a backup. The DJ chooses whether to pull them. They are read through `lib/<uid>/audio/<path>` | proposed; the drag plan makes such files possible |
| B6 | A backup never writes to the controller, apart from `clock` | proposed |

## S: serving the desktop's tree to a controller

| | Requirement | Source |
|---|---|---|
| S1 | The desktop serves the same tree a controller does, from its local library: `device`, `state`, `events`, `lib/<uid>/{info,query,library.db,audio/…,asset/…}` | api.md; streaming-plan.md |
| S2 | `library.db` is served as one consistent file. It is taken from a read transaction or by SQLite's backup API into a snapshot. Its `qid.version` changes when the snapshot does. **It carries nothing that must not leave the computer** (`root.host_ref`, volume paths), so it is the portable snapshot core's server.md describes, not the raw file | 9P Streaming; Core |
| S3 | **Every `Tread` from a controller is answered within 500 ms, always.** A miss drops the deck's connection and silences its lanes. So a read never waits behind a scan, a sync, a merge, or a disk spinning up: audio a controller has loaded is read ahead into memory by the desktop | Deck (500 ms deadline); proposed |
| S4 | While a controller is loaded from the desktop, the desktop holds off idle sleep and App Nap, and says so in its window | proposed |
| S5 | A served audio path resolves only inside a library's roots. `..`, symlinks out and absolute paths are refused (`absolute_path`). Paths are matched as NFC | api.md; platform.md |
| S6 | A file whose size or `qid.version` no longer matches its row is refused `changed`, so the deck never plays a stale row | streaming-plan.md |
| S7 | The desktop serves at least 4 connections and refuses more with `busy` | proposed, matching the deck |

## C: control and state

| | Requirement | Source |
|---|---|---|
| C1 | The desktop holds one outstanding read on `events` for each controller it is connected to. On `resync` it reads `state` again | api.md |
| C2 | A load from the desktop is allowed only on a paired controller, is refused on a locked or heard deck by the deck's own rules, and can be turned off by a setting. It is made through a `/dev`-like 9P tree that exposes the deck's API as files (open.md, C2), not a single `ctl` | Colin, 2026-12-03 (D5) |
| C3 | `ctl eject` is offered after a push or a backup. It succeeds when the stick may be pulled | api.md |

## F: faults

| | Requirement | Source |
|---|---|---|
| F1 | A dropped connection, a pulled stick, a controller restart and a power cut are normal. Each has one answer: the job stops, says why, and resumes from the first uncommitted file when the device returns | xzii design guide |
| F2 | A file left in `incoming/` is the deck's to remove at the next mount. The desktop never tries to clean it up | Deck |
| F3 | A `Refusal` from `commit` (`hash_mismatch`, `read_only`, `out_of_memory`) stops that file and continues with the next, unless the refusal says the stick is unusable (`read_only`, `no_stick`), in which case the job stops | proposed |

## N: numbers the desktop must meet or report

| | Requirement | Source |
|---|---|---|
| N1 | A push in a lull reaches at least 80% of what the link and the stick allow, and that figure is measured and reported | proposed |
| N2 | A push during play takes nothing from the decks: no lane starves and Link's budget holds. Checked on the unit by Timing's measurement | Deck |
| N3 | The desktop's server answers a controller's `Tread` with 64 KiB in under 50 ms at the 99th percentile on a quiet LAN, which leaves room under the deck's 500 ms | proposed |
| N4 | A backup of a 10,000-track library's `library.db` (about 20 MB) completes in under 5 s in a lull | arithmetic: 1.7 s at the link's rate |

## X: platform

| | Requirement | Source |
|---|---|---|
| X1 | macOS first. All of the above works in the command-line program before any window exists | findings.md |
| X2 | macOS Local Network privacy: the application declares `NSLocalNetworkUsageDescription` and `NSBonjourServices` (`_zlktr._tcp`), and copes with the person refusing | proposed |
| X3 | The desktop serves on a high port (a setting), found by mDNS or typed as `host:port`. A controller listens on 564, and its client takes `host:port`, defaulting to 564 | 9P Streaming (G9 agreed 2026-11-22) |
| X4 | The I/O is `std.Io` (Zig 0.17.1). The core's codec and pairing are driven from it, and no I/O lives in core | platform.md; Core |
