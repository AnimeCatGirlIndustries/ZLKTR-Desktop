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
loopback test **fails** with that reason, so a green run never hides that nothing was
proven. `-Dwithout-server-machine` skips it knowingly. Until core merges the machine,
build and test with `-Dzlktr-core=/Volumes/PMD/Projects/zlktr-core.worktrees/ninep-machine`.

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

The deck side is xzii 9P Streaming's branch `ninep-poc`: `deck-remote`, only with
`--remote`, listening on 564, with the same stand-in tree. For development, a `Tauth` that
finds no live code makes the deck issue one and write it to the kernel log as
`remote: pairing code NNNNNN`. So the code exists only after the client's `Tauth`, and
`zlktr` asks for it then.

1. Keep an emulated machine (`check.py --only dma --keep`, under the emulator lease), which
   prints its SSH port.
2. Over SSH, write `--remote` to `/run/deck.args` and restart the program. The supervisor
   starts it again with that argument.
3. Forward a host port to the guest's 564: `ssh -p <port> -L 5640:127.0.0.1:564 root@127.0.0.1 -N`
4. Probe, taking the code from the guest's log after `Tauth`:

```sh
./zig-out/bin/zlktr probe 127.0.0.1:5640 \
  --code-command "ssh -p <port> root@127.0.0.1 dmesg | grep -o 'remote: pairing code [0-9]*' | tail -1"
```

`--code-command` runs once before `Tauth` and is polled for up to 2 s after it until it
prints a different code, so a spent code from an earlier probe is not taken. Without
`--code` or `--code-command`, `zlktr` asks on standard input after `Tauth`. The fake deck
issues codes the same way, so the same flow is tested on the host:

```sh
./zig-out/bin/zlktr fake-deck --port 5640 > fake.log 2>&1 &
./zig-out/bin/zlktr probe 127.0.0.1:5640 --code-command "grep -o 'pairing code [0-9]*' fake.log | tail -1"
```

## Not in the proof of concept

The seal; resume; several requests outstanding; `ctl`, `events`, push, backup; mDNS; a
directory-stat decoder in core (the client parses stats itself for now).
