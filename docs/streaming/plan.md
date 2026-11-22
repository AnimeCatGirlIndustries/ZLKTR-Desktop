# Plan

The order of work for streaming on the desktop. Each step names what it delivers, how it is
shown to work, and what it waits on outside this project. Steps marked with the same letter
can run in parallel. The desktop's repository holds only `zig init` output today, so step 0
is shared with the desktop's other work.

## Test ladder

Every step climbs these rungs, as far as its dependencies allow:

| Rung | What | Catches |
|---|---|---|
| 1. Vectors | core's plan9port recordings and CPace vectors, run through the desktop's transport | framing and codec misuse |
| 2. Loopback | the desktop's client against the desktop's server, in one test binary | protocol logic, deadlines, reconnects |
| 3. Reference | plan9port's `9p` client against the desktop's server, and the desktop's client against plan9port's `ramfs` (unsealed, no auth) | two implementations agreeing with each other but not with 9P |
| 4. **Fake deck** | `zlktr fake-deck`: the desktop's server configured with the controller's terms. msize 64 KiB, 4 connections, 32 fids, 2 `Twrite`s taken, a 500 ms deadline on its own reads, and a simulated write rule: writes held for a "lull" (possibly indefinitely), random 1–6 s stalls, and a flag to stall one chosen read (asked for by 9P Streaming). It is also xzii N8's host peer on the unit | the desktop's handling of a slow, bounded peer, in CI, with no emulator |
| 5. Emulator | the desktop against xzii's emulated deck, through QEMU user networking with `hostfwd` to 564 | the real deck's server and disk thread |
| 6. Unit | the desktop against an XDJ-XZ on the bench, under the unit's lease | real numbers: N1–N4, Timing's measurement |

## Steps

| | Step | Shown by | Waits on |
|---|---|---|---|
| 0 | The desktop's skeleton per `platform.md`: `build.zig` with `zlktr-core` as a path dependency, `src/app`, `src/cli`, `zig build test`; the command-line program `zlktr` | `zig build test` on macOS arm64 | agreement with the other desktop session on who lays it out |
| 1a | `Transport` and `Client` over `std.Io`: connect, version, attach (no auth), walk/open/read/write/clunk/stat, tags, deadlines, reconnect | rungs 1–3 | — |
| 1b | Core's connection machine (G4, agreed): 9P Streaming sends the interface, then writes `src/ninep/server.zig` in core. The desktop co-reviews and writes its half against the interface | the desktop's server and the deck's both run it | 9P Streaming (after `ninep-server` reaches xzii main); zlktr-core's merge |
| 2 | `Server` and `Tree` with nodes in memory; `zlktr serve --mem` | rungs 2–3 | 1a; 1b (whose machinery) |
| 3 | Pairing both ways: client pair and resume, server shows a code; `zlktr pair` | rung 2 with core's vectors; a resume after a dropped socket; `not_paired` after a server restart | 2 |
| 4 | The fake deck (rung 4), and the job framework: push and backup as cancellable jobs that report progress | the desktop's jobs survive held writes, stalls, drops and `busy` | 2 |
| 5 | Serving the local library: `Snapshot` (portable `library.db`), audio through `ReadAhead`, `query`; `zlktr serve` | a harness client asserts every `Tread` is answered under 500 ms while a scan runs and with a cold disk; **then xzii N8 uses it as the deck's host peer** | 3; the schema module (core step 9) for real rows |
| 6 | Push: `incoming/`, `commit`, then `apply`; `zlktr push <device> <library> <playlist…>` | rung 4, then rung 5 sending a track that the emulated deck then plays | 4; deck R5/R6 (Library/Disk, 9P Streaming); content hash (G6); records (core step 5); `batch_rows` |
| 7 | Rows: `changes` and `apply` driving sync.md's merge; `zlktr sync` | two libraries edited apart converge; plays from the deck add up | records (core step 5); schema module (core step 9) |
| 8 | Backup: changes merged, `library.db` copied consistently, `settings`, unknown files listed; `zlktr backup` | rung 4 with commits during the copy forcing a restart; rung 5 | 7; the deck's `library.db` node (N7) |
| 9 | `ctl` and `events`: `load`, `eject`, `clock`, `job waiting`; `zlktr load`, `zlktr eject` | rung 5: a track loaded from the desktop; `clock` dating a session | the deck's R5; D5 (Colin) |
| 10 | The seal, wired into `Transport` | core's tests; rung 2 sealed; rung 5 sealed | core's seal (xzii N10), after its cost on the A9 is measured |
| 11 | mDNS browse and announce; macOS Local Network permission | finds the emulated deck by name | xzii N9; Timing's multicast result |
| 12 | Measurements on the unit: push in a lull and during play, backup, serving | the numbers in requirements.md N1–N4, written into controller.md | the unit's lease; `stream-ahead-8s` landed |
| 13 | The window's views of the above | | D3 (toolkit) |

## The critical path

```
0 ─► 1a ─► 2 ─► 3 ─► 5 ───────────────► (xzii N8 needs this)
          │     └─► 4 ─► 6 ─► 8
          1b ─┘          ▲    ▲
core step 5 (records) ───┴─ 7─┘          deck R5/R6 ─► 6, 9
core step 9 (schema) ─────► 5, 7          core seal ─► 10
```

The desktop can build and test steps 0 to 5 without waiting on anyone, except for the
decision in 1b. Steps 6 to 9 wait on the deck's server (R5 and R6, not started) and on
core's records and schema module (not started). **Core's step 5, the record codec, is the
single largest dependency.** Core has it next after the sort key.

## Asked of others (sent or to send)

| Of | What | State |
|---|---|---|
| zlktr-core | own [records.md](records.md)'s fields (pasted to it); the seal as plan step 15 and the connection machine as step 16 | G2, G4, G6 settled; records under review |
| xzii 9P Streaming | the connection machine's interface (G4); the seal's API before it is built; the `job waiting` words in the tree | G4, T3 and G9 agreed; interface to come |
| xzii Library/Disk | G7, G5, T3 | answered (open.md, Settled) |
| xzii Library Database | `batch_rows`, `changes_rows` | send |
| emu | `hostfwd` for 564 on the emulated deck (9P Streaming has asked too) | 9P Streaming asked |
| linux | the FEC's offloads | send |
