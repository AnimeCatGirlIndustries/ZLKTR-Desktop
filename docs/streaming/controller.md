# The controller as a peer

What the desktop has to design around. Each figure names its source. A figure marked
**measured** was taken on the unit. A figure marked **proposed** is a constant someone
chose and may change. Anything else is unknown.

## The machine

| Part | Fact | Source |
|---|---|---|
| SoC | i.MX6 Quad: four Cortex-A9 cores at 996 MHz. About a fourteenth of an M1 | xzii `docs/design/system.md`; Orchestrator |
| RAM | 1 GB; `MemTotal` 1,021,072 kB | **measured**, runtime.md "The machine's memory" |
| Clock | **No RTC and no wall clock.** There is no coin cell and the clock reads 1970 at every start. The deck dates nothing itself: a connected device sends `clock` | hardware.md; remote-plan.md |
| Kernel | upstream Linux 7.3.4 with xzii's patches (`../xz-linux`, `kernel.lock`). `io_uring` is required, and its socket operations are all present | Runtime/Supervisor |
| Ethernet | the SoC's FEC through the board's switch chip: **100 Mbit full duplex, about 11.9 MiB/s at best**. Offloads under this driver configuration are unknown | Runtime/Supervisor; remote-plan.md |
| Storage for music | USB sticks, **exFAT only**. Anything else is refused by name (`not_exfat`, `encrypted`) | storage.md "The stick" |
| NAND | 256 MiB. The program writes only its settings volume. **Nothing a peer sends is stored on the unit**, so a pairing key does not survive a restart | system.md; streaming-plan.md |
| Network services | DHCP and link-local addresses, and SSH in the image. No firewall | remote-plan.md |

## The program

One process, restarted by the supervisor on any exit: 500 ms after a clean stop, and with a
doubling delay after a failure. Every socket goes with the process. **Nothing of a 9P session
survives a restart**: fids, pairing keys and half-sent files are all lost (Runtime/Supervisor;
supervisor spec "Behaviour").

| Thread | Core and class | Bears on the desktop because |
|---|---|---|
| `deck-1`, `deck-2` | core 3, isolated, `SCHED_FIFO` 80 | they are why everything else yields |
| `deck-io` (UI, display) | core 2, normal | `ctl`'s `load`, `unload` and `eject` go through it, as a touch does |
| `deck-disk` | core 2, normal | **the only thread that touches a stick or its database.** Every push, query, `apply` and backup read is a request in its mailbox, served after the lanes' pages |
| `deck-timing` | core 2, `SCHED_FIFO` 70; the Link SDK's two threads beside it | while a transfer runs, Link's budget from the network stack to its thread (100 µs p99, 250 µs worst) must hold |
| `deck-remote` (9P), **proposed** | core 2, `SCHED_OTHER` nice 10, below all the above. Started last; ends within 50 ms of a stop | it serves the desktop and is the client when the deck reads from the desktop. It shares nothing with timing and never touches a stick |
| kernel network interrupt | core 0, FIFO 50 today; may move after Timing's measurement | |

Placement is from Runtime/Supervisor and runtime.md "Threads". The program's cgroup has
cores 2 and 3 only. **Implication: sealing, hashing and parsing for a transfer all run on
core 2 at nice 10, behind the UI, the disk thread and timing.** A transfer is starved
before the instrument is.

## Memory

All of it is reserved and locked at start, and nothing grows afterwards (runtime.md).

| Takes | Size |
|---|---|
| Audio arena | 512 MiB |
| SQLite's heap | 16 MiB (a first guess, to be sized by K1) |
| The remote library: another device's `library.db` held whole, read-only | 64 MiB, **proposed**: about 30,000 tracks at 2 KB a track |
| 9P buffers | not in the table yet: 3 pending slots a connection, receive and reply buffers at 64 KiB, 512 KiB a connection, 2 MiB for 4 (9P Streaming, 2026-11-22) |
| Free at ready with all of the above | about 235 MiB |

**Implication:** a desktop library over about 30,000 tracks (64 MiB of `library.db`) cannot
be browsed from a controller as a remote library. It is refused `out_of_memory` before
anything is read.

## The stick

| Fact | Value | Source |
|---|---|---|
| Sequential read | about 20 MiB/s | **measured**, storage.md |
| Queue | one request at a time, up to 120 kB | **measured** |
| A 4 KiB write and sync | 3.6 to 4.2 ms typical; **up to 5.9 s** | **measured**, database-plan.md |
| Stalls | **1 to 6 s every 25 to 30 commits** or after a large write, whoever writes. A read waits behind a stall. Reads alone never stalled (the worst cold read was under 36 ms) | **measured** |
| A commit of 8 plays and counts | 181 ms typical, 209 ms at the 90th percentile, 1,959 ms worst | **measured** |
| Sustained write rate for a bulk file | **not measured** | |
| `batch_rows`, the most rows one `apply` batch may carry | **no value yet**; Library Database sets it from K1 | |
| A cold walk of a directory | about 65 ms. This is why the deck never walks a drive unasked | library-plan.md |

### The write rule (Colin's)

A stick is written only:

- in a lull: no lane loaded from it, or none of them playing;
- at eject or at the stop;
- or while **every** lane loaded from it has `write_ahead_ms` (6,000 ms) of audio resident
  ahead of its playhead.

The rule is checked before each write call: one chunk's write, one sync, one rename. A write
that has to wait, waits in memory, and a pull before it is made loses it. The source is
storage.md "The stick"; Library/Disk.

**Lanes keep 2 s guaranteed ahead on main.** A branch about to land
(`stream-ahead-8s`, Audio/Deck) raises it to 8 s. **Until that lands, a stick whose lanes
are playing is effectively never written**: a top-up mid-set waits for a lull. After it
lands, writes proceed between the playheads' needs, interrupted by the stick's stalls.

### What the write path does with a pushed file

`deck/stream/write.zig` (on main, used today only for `deck.conf`) writes a file whole:

1. A part file, synced.
2. A rename to a staged name, then the directory synced.
3. A rename over the target, then the directory synced.

A mount finishes or removes whatever an interrupted write left. A pushed file goes to
`XZII/incoming/<name>` in chunks of one 9P message, and the hash is computed as the bytes
arrive. `commit` checks the hash and moves the file into place. Anything in `incoming/` with
no commit is removed at the next mount. **A restart or a power cut therefore leaves the old
file or no file, never a partial one** (remote-plan.md "A file arriving"; R6, not built).

## 9P on the controller

| Thing | Value | State |
|---|---|---|
| Dialect | 9P2000, all of it and nothing added. Our own code, not the kernel's mount | decided |
| msize | 64 KiB offered and asked. A desktop that asks for 1 MiB gets 64 KiB | **proposed**, on branch `ninep-server` |
| Connections | 4 served (a fifth is refused `busy` at `Tversion`), 2 as a client | **proposed** |
| Fids a connection | 32 | **proposed** |
| Treads in flight | one per connection when the deck is the client | **proposed** |
| Read deadline, deck as client | 500 ms. A miss drops the connection, and the lanes treat that as a pulled stick | **proposed**, to measure |
| `Twrite` to the deck | answered only when the disk thread has taken the chunk, so the sender is paced by the stick. **The answer can take seconds** (the write rule, stalls) | **proposed** |
| Pairing | CPace over `Tauth`: a six-digit code, valid for one minute and three tries, shown on the serving device. The key is held in memory until the program stops | built in core (`src/ninep/pairing.zig`); not wired on the deck |
| Seal | ChaCha20-Poly1305 on every connection once pairing checks, LAN included | decided (Orchestrator, 9P Streaming); **not built**; its cost on the A9 is unmeasured |
| Port, discovery | 564; an address typed by hand, then mDNS `_zlktr._tcp` | **proposed**, open (core O11). mDNS waits on Timing's multicast measurement |
| Built today | `deck/remote/server.zig` on `ninep-server`: version and msize; every attach refused `not_paired`. No thread, socket, fid table or tree | branch, in check |

## What the controller never does

Each of these is fixed in remote-plan.md and streaming-plan.md.

- It never merges, migrates or walks a drive unasked. It appends rows already merged by the desktop.
- It never pulls a file onto its own stick. Files reach a stick only by a push and a `commit`.
- It never reaches the internet, holds a credential or speaks TLS.
- It never decodes audio for a guest. A FLAC page costs the serving deck about 4 ms of disk thread time.
- It never judges a library's signing key. It reads the key and passes it on.

## Gaps

| Gap |
|---|
| The stick's sustained write rate, and so a top-up's real speed: **not measured** |
| `batch_rows`: no value yet |
| A round trip, 9P throughput, the CPace scalar multiplication, and ChaCha20-Poly1305 per page on the A9: none measured |
| What the FEC offloads (checksum, scatter-gather) under xzii's kernel configuration: ask the `linux` session |
| Where the 9P buffers and the remote library's 64 MiB sit in the memory table: Runtime/Supervisor and the Orchestrator |
