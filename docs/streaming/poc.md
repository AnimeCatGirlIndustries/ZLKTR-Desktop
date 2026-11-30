# Proof of concept: the desktop speaks 9P to a controller

Started 2026-11-22 at Colin's request: the first code in this repository, and the first run
of zlktr-core's 9P server machine against a client over TCP. It was unsealed until
zlktr-core's seal (O42, H3) landed; every connection is now sealed from `Tattach` on, and
there is no unsealed mode (Colin, K5).

## What exists

| Piece | File | Does |
|---|---|---|
| Build | `build.zig`, `build/core.zig` | finds zlktr-core by `-Dzlktr-core=PATH`, then `ZLKTR_CORE`, then beside the main checkout. One module instance per build |
| Wire | `src/app/net/Wire.zig` | a TCP stream's bytes for one of core's links: some received, all sent |
| Remote | `src/app/net/Remote.zig` | a device reached as a client: core's client link (its opening, then its requests, several outstanding) driven by the calling task |
| Server | `src/app/net/Server.zig` | one accepted connection: core's server link, a task a connection, a host's later answers through `complete` |
| Serve | `src/app/net/Serve.zig` | the folder served: each connection its own nodes; a walk's stats, a stat, an open and a file's read each a task, answered when it finishes; a file read at the offset asked through its handle |
| Fake deck | `src/app/net/FakeDeck.zig` | core's server link with a stand-in host: `/device` as text and an empty `/lib/`, a code printed at start; msize 64 KiB, 32 fids |
| CLI | `src/cli/main.zig` | `zlktr fake-deck`, `probe`, `ls`, `cat` |
| Test | `src/app/net/test.zig` | rung 2: the client against the fake deck over loopback. A wrong code is refused `not_paired`; then the right one pairs, attaches, lists `/`, and reads `device` |

The tests run over loopback on any free port, and take about a second.

## Run it on the host

```sh
zig build
./zig-out/bin/zlktr fake-deck --port 5640            # prints its pairing code
./zig-out/bin/zlktr probe 127.0.0.1:5640 --code NNNNNN
zig build test
```

Output of `probe`, 2026-11-22:

```
zlktr: connected to 127.0.0.1:5640, msize 65536, sealed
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

Since 2026-11-30 `/device` is zlktr-core's `Device` record (docs/spec/tree.md), as the
deck's own is, and `probe` decodes it: the fake deck says `kind xdj_xz`, and `serve` says
`kind desktop` with the connections it would take now (`connections free`).

A code is spent once accepted and the key lives in memory only, so each `zlktr` invocation
needs a fresh code. That is the design (D4). A long-running desktop will hold the key and
resume.

## Streaming to the deck from the desktop: `zlktr serve`

Colin set the proof of concept as "streaming on the device from the desktop app" (relayed by
xzii 9P Streaming, 2026-11-22). The deck plays a track it reads over 9P from the desktop, so
the desktop serves and the deck is the client.

```sh
zig build
./zig-out/bin/zlktr serve --root <folder of audio> --port 5640
```

| Topic | |
|---|---|
| Tree | `/device`; `/lib/<uid>/audio/<path>`, the folder's files and folders, read-only, with directory listings |
| Library uid | stable for a folder (XxHash64 of its real path), printed at start as `library <16 hex>` |
| Pairing | a code issued at a `Tauth` that finds none live, printed to stdout as `pairing code NNNNNN` |
| Reads | a file is read whole into memory at `Topen`, so every `Tread` is answered from RAM, inside the deck's 500 ms |
| Not served | names that begin with a dot; symbolic links; anything outside the folder. Writes, creates, removes and `Twstat` are refused `read_only` |
| Listening | 127.0.0.1 by default. The emulator's QEMU runs natively, so the guest reaches it as 10.0.2.2. `--listen-any` listens on every interface. There is no unsealed flag |
| A code known in advance | `--code NNNNNN` fixes every code serve issues to those six digits, so a test (the deck's peer volume) can be given it before it connects; core's opening needs the code when it starts. A code is still issued only at a `Tauth` that finds none live, and again after one lapses. Development only: a known code is no secret |
| Connections | one at a time; a drop returns to accept |
| Messages | up to 1 MiB offered; a deck's 64 KiB ask is what is agreed |

Shown on the host, 2026-11-22: a 16-bit 44.1 kHz stereo WAV (6.8 s, 1,209,264 bytes, made
with `say` and `afconvert`) listed and read back over 9P at msize 65536, byte-identical:

```sh
./zig-out/bin/zlktr serve --root music --port 5640 > serve.out &
LIB=$(awk '/^library/{print $2}' serve.out)
./zig-out/bin/zlktr cat 127.0.0.1:5640 lib/$LIB/audio/speech.wav --msize 65536 \
  --code-command "grep -o 'pairing code [0-9]*' serve.out | tail -1" > got.wav
cmp got.wav music/speech.wav
```

The deck's side is a 9P client with a remote file in its disk thread, `--play=9p:<path>`
behind `--remote-from=<host:port>` and a code file. It is 9P Streaming's.

### Run in the emulator, 2026-11-22: the deck played a track streamed from the desktop

| | |
|---|---|
| Desktop | `zlktr serve` (desktop 3181034) on 127.0.0.1:5640, serving `tone.wav`: 8 s, 16-bit, 44.1 kHz, stereo, 440 Hz left and 660 Hz right, 1,411,244 bytes. Library `7f0e40dc0a2c9dba` |
| Deck | the emulated XDJ-XZ, xzii `ninep-poc` 8ac04476: `--remote-from=10.0.2.2:5640 --play=9p:/lib/7f0e40dc0a2c9dba/audio/tone.wav` |
| Pairing | the deck's `Tauth` made `serve` issue `pairing code 869431`. It was written to the deck's code file, and the deck logged "remote: paired and attached to the serving device" |
| Playing | the deck logged "playing 9p:/lib/7f0e40dc0a2c9dba/audio/tone.wav on deck 1, lane 1: 352800 frames at 16 bits" |
| Deck counters | `disk.pages` 58 (the whole file), `disk.failed_reads` 0, `engine.starved` 0, `disk.refused` 0 |
| `serve`'s trace | the deck's connection: `Tversion`, `Tauth`, the challenge read, the response written, the confirmation read, `Tattach`, `Twalk`, `Topen`, then reads of 64 KiB pages; no `Rerror`. Across both connections (a byte-identical check with `zlktr cat` first, then the deck): 106 `Tread`, 106 `Rread` |
| Not checked | the audio at the deck's link (no capture taken). There were 12 audio underruns, the emulator's usual on a loaded host (load 17 to 24), with no page late |

Reported by xzii 9P Streaming; the desktop's side is from `serve`'s own output and trace.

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

Required of `serve` before anything beyond the proof of concept, from the other desktop
session's review (2026-11-22):

| | Now | Then |
|---|---|---|
| Symlinks at open | each walk step stats without following links, but `Topen` reads by path from the root, so a file swapped for a link between walk and open would be followed (it needs a local writer to the folder) | each step opened relative to the previous directory's handle, without following links |
| Memory | a file is read whole at `Topen`, up to 512 MiB, once per open | positional reads with a bounded read-ahead (design.md, `ReadAhead`) |
| Exposure | sealed from `Tattach` on since core's H3; `Tversion` and the pairing exchange cross in the clear, as the spec has it | done |
| Connections | one at a time | one task per connection |

Also not in it: the seal; resume; several requests outstanding; `ctl`, `events`, push, backup; mDNS; a
directory-stat decoder in core (the client parses stats itself for now).
