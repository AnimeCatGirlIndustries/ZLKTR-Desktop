# Architecture

Built: the application's owner with its commands, published state and events
([spec/app.md](spec/app.md)), the network ([spec/net.md](spec/net.md)), and two shells
([spec/shell.md](spec/shell.md)): the macOS window and the headless one. **Proposed**: the
library and playback. What is built and what is next is [plan.md](plan.md)'s to say.

## What the application is for

| Aim | State |
|---|---|
| A controller on the local network pairs with this computer, browses what it serves and plays from it | built, as the folders served, and run on the unit: paired, and files read from this computer |
| The DJ's library lives on this computer: files found, read, kept in one database, browsed | proposed; Core supplies SQLite creation and opening. Query and reconciliation services remain open |
| A drive is prepared here and opened by a controller with no further work | proposed |
| Changes and plays made at a controller come back and merge | proposed |
| A track is sent to a drive that is in a controller; a track is loaded onto a deck from here | proposed |
| The computer plays: a track is auditioned, and later a deck runs here as it runs on the controller | proposed |

## Where code goes

One question decides it, asked in this order.

| The code | Goes in | Because |
|---|---|---|
| is pure (bytes in, values out), or a controller could run it | `../zlktr-core` | the controller and the desktop then run one code, and a third program gets it free |
| waits on a socket, a disk or a clock, schedules work, or holds the application's state, and names no operating system and no toolkit | `src/app` | it builds for every target from any host, and every shell gets it |
| is run by the audio device's callback | `src/render`, when it exists | it may import core alone, so the build itself keeps the library and `std.Io` out of it |
| names an operating system's interface or a user-interface toolkit | `platforms/<name>` | the only place a platform's name appears |

A second platform therefore costs one directory under `platforms/`: a shell that draws
and a `Host` that answers the few questions `std.Io` cannot. Nothing under `src/` is
written again. Where a platform has its own way of making a program, as macOS has Xcode,
the program is made that way and links the application as a library
([spec/shell.md](spec/shell.md), The macOS shell).

## Layers

```
platforms/macos        the Xcode project: the Swift program, and the library it links
platforms/headless     no window: commands read as lines, state written as lines
platforms/posix        socket options and interface facts std.Io does not carry
────────────────────── shell contract: post a command, be woken, read a section
src/main.zig           the headless program's entry: std.Io, the allocator, the App, the shell
src/app                the application: the owner, the network; the library's jobs (with the library)
src/render             the audio callback's code (with playback)
────────────────────── core's modules, by path
zlktr_library          the library's database (with the library; nothing here imports it yet)
zlktr_core             types, codecs and machines: no I/O, no clock, no allocation of its own
```

| Layer | May import | Knows the platform |
|---|---|---|
| `zlktr_core`; `zlktr_library` (with the library) | `std`; the second links SQLite | no |
| `src/app` | core's modules, `std` | no: through `std.Io` and `Host` only |
| `src/render` | `zlktr_core` | no, and no `std.Io` |
| `src/main.zig` | `app`, the headless shell | no |
| `platforms/<name>` | everything | yes |

## What each side holds

| Concern | Core holds | The desktop holds |
|---|---|---|
| 9P | the codec, pairing, the client and server machines, the link and its seal, the pairs table | sockets, a task a connection, the tree's nodes over this computer's files |
| Discovery | the mDNS codec, the records, the machine that announces, answers and keeps the devices heard | the socket and its join, the interface's facts, retry |
| A file's audio | the header readers, a track's text from its tags, Serato's data, the audio key, the decoders | opening the file and handing bytes over |
| The library (proposed; of core's part, open and create are built) | the tables, open and create, the statements, the browse, the write batch, the service; import's mapping from a file's facts to its rows; the scan's reconciliation; the container | the walk of a root, which thread turns each library's service, the jobs and their progress, drives appearing and leaving |
| Sorting text | the sort key | |
| Playback | the resampler, the decoders, the conversion to the engine's rate, the waveforms, the jog's tracker and platter, what a deck's controls mean, the deck's step, state and commands; the deck's block when it moves | the audio device, the thread it calls on, the loader's reads |
| The deck's screen | drawing as a list of commands (`draw`) and the screen as data (`scene`) | a display for it, when a deck runs here |
| What a person sees | | every window |

Core's state for each row is in `../zlktr-core/docs/plan.md`; what the desktop waits on is
in [plan.md](plan.md). The desktop builds core as a Zig package through
core's own `build.zig`, as the controller's program does. `build.zig.zon` names the core
commit and its hash.

## Threads

| Thread | Runs | Waits on | Reaches the others by |
|---|---|---|---|
| main | the shell's run loop | the platform's events, never the application | posting commands; reading a section when woken |
| owner | `App.run`: the one writer of the application's state | its mailbox | a queue in; published sections and a wake out |
| tasks (`std.Io`) | a connection each; discovery. Proposed: a scan's walk; a transfer | sockets and the disk | events to the owner's mailbox |
| library, one a library open (proposed) | core's library service | SQLite's file calls, there and nowhere else | ops handed over, results taken later |
| audio (with playback) | the device's callback, in `src/render` | nothing | core's ring in, core's published value out |
| loader (with playback) | decoding and filling pages for the player | the disk | the owner's commands; pages the callback reads only when resident |

| Rule | Because |
|---|---|
| The main thread never waits for the application | a table of forty thousand rows is to scroll while a scan runs |
| Only the owner changes application state; a task tells the owner what happened | no state is guarded by a lock a shell could hold |
| A call that waits in SQLite is made on that library's thread only (with the library) | a blocking call on a shared task pool stalls the tasks behind it |
| The audio callback allocates nothing, takes no lock, makes no system call and never waits for a page | a missing page is silence and counted |
| The library and playback, both proposed, meet at two points only: a request to load a named file, and the player's published state | a scan, a sync or a slow drive can never be on the callback's path |
| A cancelled task says so; `error.Canceled` is passed on, never swallowed | a swallowed cancellation leaves a task waiting for a second one |

## How a change reaches the window

```
person clicks ─► shell posts Command ─► owner's mailbox ─► owner changes state
                                                              │ publishes the section
                                              Host.wake() ◄───┘
shell, on its main thread ─► reads the sections whose generation moved ─► redraws those views
```

Proposed with the library: a list too long to copy whole (the tracks) is read as a window.
The shell says which rows are on screen, the owner publishes that slice, and the shell draws it. No call from a
shell into the application waits on a disk or a socket.

## Open

| |
|---|
| Everything headed Proposed, in the order [plan.md](plan.md) gives |
| Whether the deck's block and arena move to core, on which playing here with the controller's own sound path depends: `zlktr-xz`'s and core's to decide |
| A second shell with windows (Linux, Windows): the contract is written so that one fits; none is planned |
