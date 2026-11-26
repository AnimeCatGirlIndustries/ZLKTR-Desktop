# Design: the desktop's side

**Proposed.** How the desktop meets [requirements.md](requirements.md) against the
controller described in [controller.md](controller.md). Layering follows the desktop's
`platform.md`: core holds pure code, `src/app` holds the engine with no OS, and
`platforms/` holds the shells.

## Where each piece lives

| Piece | Where | State |
|---|---|---|
| 9P2000 codec, header-only encode and decode | `zlktr-core` `src/ninep/` | built |
| Pairing (CPace) | `zlktr-core` `src/ninep/pairing.zig` | built |
| The seal | `zlktr-core`, beside the codec | planned (xzii N10), not started |
| Records: the batches, events, `device`, `LibraryState` | `zlktr-core` step 5 | not started; the desktop supplies fields ([records.md](records.md)) |
| The tree as data: names, kinds, the request grammar, `ctl` verbs | `zlktr-core` step 11 | not started |
| A connection's machinery: the fid table, tags in flight, the auth state, version and msize, and walk/open/read/write/clunk/stat over a node interface chosen at compile time that answers bytes, a refusal, or *pending* (completed later by token) | `zlktr-core` `src/ninep/server.zig`, then the client's mirror. Written by 9P Streaming; xzii's `deck/remote/server.zig` is deleted when xzii adopts it | agreed (G4); the interface comes first, before the bodies |
| Transport: sockets, deadlines, reconnects, on `std.Io` | desktop `src/app/net/` | |
| Client and server roles, the tree's nodes over the local library | desktop `src/app/net/` | |
| Jobs: push, backup, sync | desktop `src/app/jobs/`, `src/app/sync/` | |
| Peers: known devices, their libraries and revs, session keys in memory | desktop `src/app/net/Peers.zig` | |
| Pairing dialogs, discovery, Local Network permission | `platforms/macos/` through `Host` | |

```
src/app/net/
  Wire.zig         a TCP stream's bytes for one of core's links (the seal, when it exists,
                   is the link's). std.Io only
  Remote.zig       a connection to a device: core's client link, its opening (pair or resume)
                   and its requests, several outstanding; built
  Server.zig       one task per connection over core's server link; a host answers later
                   through it; built
  Serve.zig        the folder served, each connection its own nodes, the disk asked by tasks;
                   built. The tree below replaces its nodes when the library is served
  Tree.zig         the desktop's own tree: nodes over the local library (read-only to guests)
  Peers.zig        devices known this run: address, uid, kind, name, session key, libraries
  Snapshot.zig     the portable library.db served to guests, remade when the library changes
  ReadAhead.zig    audio a guest has loaded, held ahead so that every Tread is answered < 500 ms
src/app/jobs/
  Push.zig         files to a library on a device, then their rows
  Backup.zig       a library on a device to this computer
src/app/sync/      changes and apply between two libraries (sync.md)
src/cli/           zlktr devices | pair | ls | push | backup | sync | serve | load | eject
```

## A connection's life

```
 resolve ─► TCP connect ─► Tversion(1 MiB) ─► Rversion(64 KiB) ─► Tauth(afid, uname=our uid)
                                                                      │
                     ┌──────────── have a session key for this uid? ──┤
                     ▼ yes                                            ▼ no
            resume: Response kind 3                   ask the person for the code on the device
                     │                                pair: Response kind 2 (Yb, Tb)
                     ▼                                                │
            read Confirmation, check it ◄─────────────────────────────┘
                     │  (a failed check: drop and forget the key)
                     ▼
               seal on (once built) ─► Tattach(afid) ─► read device ─► read state
                     │
                     ▼
     steady: one Tread on events always outstanding; requests as jobs need them
                     │
     dropped ──► reconnect with backoff (1, 2, 4 … 30 s), resume with the key
     not_paired on resume ──► the device restarted: forget the key, ask for a new code
```

| Rule | Because |
|---|---|
| One **control** connection per device: `events`, `state`, `ctl`, `query`, `changes`, `apply` | the deck allows 4 in total, and other decks may need theirs |
| A second **bulk** connection only while a push or backup moves files, closed when the job ends | so that a 64 KiB `Twrite` waiting seconds for a lull never delays an `events` read or a `ctl` |
| At most two requests outstanding on a bulk connection, and at most three on a control connection (`events`, one request, one `flush`) | the deck's disk thread takes one unit at a time. More only fills the deck's eight message buffers |
| Deadlines by kind: `Tread` of a value 5 s; backup reads 30 s. **None** on `events`, on a pushed `Twrite`, on `commit` or on `apply`: these wait under the write rule, possibly for the whole set | Library/Disk: a reply is sent only once the write has happened, and a pull answers with an error |
| Liveness comes from TCP keepalive (idle 10 s, interval 5 s, 3 probes) on every connection, not from request deadlines | the deck's kernel answers keepalives whatever the program is waiting on. A power cut or a pulled cable, which sends no reset, is noticed within about 25 s |
| A missed deadline or a failed keepalive drops the connection. A `Tflush` is not used to keep it | the deck's own rule ("dropping is the rule already built"), and simpler than tracking late replies |

## Push: files and rows to a stick in a controller

```
plan     query match <audio keys>  → which of the chosen tracks the stick already holds
         check each file against the deck's refusals (rate, format, length)   [T7]
for each file not there:
         Twalk lib/<uid>/incoming ; Tcreate <name>
         loop: read the file locally → hash.update → Twrite(offset, ≤ maxWrite(msize))
               (≤ 2 outstanding; each answered when the disk thread takes it)
         Tclunk
         ctl: commit <library> <name> <hash>          → ok | hash_mismatch | read_only | …
               (answered only once renamed and synced: the only durable answer; no deadline)
         assets: create+write lib/<uid>/asset/<kind>/<key> for each, then one commit for all
               of them (one assets.db transaction; waits on O10)
then     apply: track, file, track_file, point, grid, list, list_track rows, ≤ batch_rows a batch
         each row with the rev its writer last saw                              [R3]
finally  offer eject
```

### How fast

These are estimates from the link and the stick, and **none is measured**. A
`Twrite` carries 65,513 bytes at msize 64 KiB.

| Case | Bound | Expect |
|---|---|---|
| Lull, stick idle | the link (11.9 MiB/s), or the stick's sustained write rate (unmeasured), or core 2 at nice 10 sealing and hashing (unmeasured) | 6 to 10 MiB/s: a 10 MB track in about 1 to 2 s; 1,000 tracks (10 GB) in 17 to 28 min |
| Decks playing, 2 s ahead (main today) | the write rule | **nothing is written** until a lull. The desktop shows "waiting for the decks" |
| Decks playing, 8 s ahead (`stream-ahead-8s`) | the write rule and the stalls | bursts between stalls of 1 to 6 s. Throughput unknown; measure it |
| Stalls | 1 to 6 s every 25 to 30 commits | a `Twrite` answered after up to about 6 s, which is normal |

So a drive is prepared in the computer ([requirements.md](requirements.md) T9), and the
network carries top-ups.

## Backup: a stick in a controller to this computer

```
1  read lib/<uid>/info                      → the library's uid, rev, schema version
2  write "since <rev we hold>" to changes   → rows by table, with deletes; the library's rev now
   merge them into the local library (sync.md rules: plays and sessions union, …)
   record the peer's rev we hold up to
3  read lib/<uid>/library.db whole          → into backups/<library uid>/<n>/library.db
   check SQLite's change counter (header bytes 24–27) before and after; on a change, start again
4  read settings                            → deck.conf text beside it
5  query: files the local library lacks     → listed for the DJ; pulled from audio/<path> if chosen
```

| Rule | Because |
|---|---|
| Steps 2 and 3 are both done. Rows merge history; the file is a copy to restore from | a copy alone does not add the gig's plays to the local library (Library/Disk) |
| The copy's reads are 64 KiB `Tread`s, two outstanding | at about 2 KB a track, a 10,000-track library is about 20 MB, which takes 1.7 s at the link's rate |
| Nothing is written to the controller except `clock` | B6 |

## Serving: a controller reads the desktop

The controller attaches to the desktop to browse its library and to play from it
(streaming-plan.md N5 to N8).

| Node | Served from |
|---|---|
| `device`, `state`, `events` | the App's published state |
| `lib/<uid>/info` | the local library's row |
| `lib/<uid>/library.db` | `Snapshot`: SQLite's backup API copies the library into a file, then `root.host_ref` and every local path the snapshot must not carry are cleared, and the file is read-only. `qid.version` is the snapshot's number, remade when the library's `rev` moves and no guest is mid-copy. **It must open read-only on the deck at the schema version the deck knows, with 4 KiB pages, in rollback-journal mode (not WAL), and within the deck's 64 MiB** |
| `lib/<uid>/audio/<path>` | the file under its root, through `ReadAhead` |
| `lib/<uid>/asset/<kind>/<key>` | `assets.db` row, if the two-file container is chosen (G5) |
| `lib/<uid>/query` | the browser's keyset queries, the same text grammar the deck serves |

`ReadAhead` exists because of S3. The deck drops a connection on a 500 ms miss. Once a guest
opens an audio file, the desktop reads it ahead into memory, the whole file where it fits
(a 6-minute 16-bit track is 63.5 MB), and answers `Tread`s from there. Disk reads never sit
on a guest's critical path. A file on a disk that has spun down or a network volume is read
in full before the open is answered. The open may take seconds, and the deck's load already
allows for that.

Concurrency: one `std.Io` task per connection. Library reads use their own read-only SQLite
connection, so a scan or merge never blocks a guest. The App's single owner is never on a
guest's path.

## Pairing on the desktop

| Desktop is | Person does | Desktop shows |
|---|---|---|
| client (push, backup) | asks the controller to show a code (its screen), then types the six digits into the desktop | a field, the device's name, and tries left. On `spent`: "ask the deck for a new code" |
| server (a deck browses the desktop) | clicks "Let a deck connect" | a six-digit code for one minute, and who is trying |
| reconnecting | nothing | a resume with the key in memory. On `not_paired`: "the deck restarted; pair again" |

## Gaps

| Gap |
|---|
| The asset node's shape is agreed (G5) and waits on O10 |
| The seal's API, its record framing over `std.Io`, and its cost (G2, N10) |
| The connection machine's interface (core branch `ninep-machine`) is agreed after review (2026-11-22). `open` returns a per-open Node; a clone reaches the host through `walk`; Host has `create`, `remove` and `wstat`; a pending request's `in` is kept until `complete`, so a `Twrite` payload goes on with no copy; `..` stops at the fid's attach root. **The tree's rules:** `Twstat` is refused (commit is `ctl commit` only); a create of an existing name in `incoming/` truncates it, and a create anywhere else is refused `read_only`. Written: core `ninep-machine` 2ac0f08, `src/ninep/server.zig`, 87 host tests, under zlktr-core's review. A slot is held only while a request to the tree is pending; a `Tflush` takes none. The deck sets `Capacity.pending` to 3 (control: a held `events` read and a request; bulk: two held `Twrite`s and one more), costing 512 KiB a connection (receive and reply buffers), 2 MiB for 4, for Runtime/Supervisor's memory table. The desktop's server offers the same |
| `ReadAhead`'s memory bound with several guests and stem sets of up to 8 files |
| What `state` and `events` hold for a desktop (DeviceKind `desktop` has no decks): device-state.md, which waits on O3 |
