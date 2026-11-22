# Proof of concept: the desktop speaks 9P to a controller

Started 2026-11-22 at Colin's request: the first code in this repository, and the first run
of zlktr-core's 9P server machine against a client over TCP. **Unsealed and for development
only**, because the seal (core plan step 15) does not exist yet.

## What exists

| Piece | File | Does |
|---|---|---|
| Build | `build.zig`, `build/core.zig` | finds zlktr-core by `-Dzlktr-core=PATH`, then `ZLKTR_CORE`, then beside the main checkout. One module instance per build |
| Transport | `src/app/net/Transport.zig` | one TCP connection carrying whole 9P messages over `std.Io` |
| Client | `src/app/net/Client.zig` | version; pairing through `Tauth` (CPace, core's); attach, walk, open, read, clunk. One request at a time |
| Fake deck | `src/app/net/FakeDeck.zig` | core's server machine with a stand-in host: `/device` as text and an empty `/lib/`, a code printed at start; msize 64 KiB, 32 fids, 3 pending slots |
| CLI | `src/cli/main.zig` | `zlktr fake-deck`, `probe`, `ls`, `cat` |
| Test | `src/app/net/test.zig` | rung 2: the client against the fake deck over loopback. A wrong code is refused `not_paired`; then the right one pairs, attaches, lists `/`, and reads `device` |

The server machine is on zlktr-core's `ninep-machine` branch until core merges it. Built
against core's `main`, everything compiles, `fake-deck` says the machine is missing, and the
loopback test is skipped.

## Run it on the host

```sh
zig build -Dzlktr-core=/Volumes/PMD/Projects/zlktr-core.worktrees/ninep-machine
./zig-out/bin/zlktr fake-deck --port 5640            # prints its pairing code
./zig-out/bin/zlktr probe 127.0.0.1:5640 --code NNNNNN
zig build test -Dzlktr-core=/Volumes/PMD/Projects/zlktr-core.worktrees/ninep-machine
```

Output of `probe`, 2026-11-22:

```
zlktr: connected to 127.0.0.1:5640, msize 65536, UNSEALED (development only)
zlktr: paired and attached as 1632eea8c9177064
== /
device	83
lib/	0
== /device
uid 7a6637770c5b1f5b
kind controller
name fake-deck
program zlktr fake-deck
tree 0
== /lib
```

A code is spent once accepted and the key lives in memory only, so each `zlktr` invocation
needs a fresh code. That is the design (D4). A long-running desktop will hold the key and
resume.

## Run it against the emulated deck

This is the deck side, xzii 9P Streaming's `--remote` branch, and it is in progress. The
steps:

1. Start the emulated deck with the program's `--remote` argument. It prints a pairing code
   to the program's log.
2. Forward a host port to the guest's 564 over the emulator's SSH:
   `ssh -p <its ssh port> -L 5640:127.0.0.1:564 root@127.0.0.1 -N`
3. `./zig-out/bin/zlktr probe 127.0.0.1:5640 --code <the code from the log>`

9P Streaming will send the exact start command and the place the code appears. They will be
added here after the first run.

## Not in the proof of concept

The seal; resume; several requests outstanding; `ctl`, `events`, push, backup; mDNS; a
directory-stat decoder in core (the client parses stats itself for now).
