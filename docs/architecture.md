# Architecture

The program keeps the folders a person added, finds the audio in them, and serves it to players on the
local network. What is built, part by part, is in the [contracts](README.md#contracts), and what comes
next in the [plan](plan.md).

## What the application is for

| Aim | |
|---|---|
| A player on the local network pairs with this computer, lists what it serves and plays from it | built, as the folders served |
| The DJ's library lives on this computer: files found, read, kept in one database, browsed | found, read and listed from memory. The database is proposed |
| A drive is prepared here and opened by a player with no further work | proposed |
| Changes and plays made at a player come back and merge | plays are kept in a log. The rest is proposed |
| A track is sent to a drive that is in a player; a track is loaded onto a deck from here | proposed |
| The computer plays: a track is auditioned, and later a deck runs here as it runs on the player | proposed |

## Where code goes

One question decides it, asked in this order.

| The code | Goes in | Because |
|---|---|---|
| is pure (bytes in, values out), or a player could run it | `../zlktr-core` | the player and the desktop then run one code, and a third program gets it free |
| waits on a socket, a disk or a clock, schedules work, or holds the application's state, and names no operating system and no toolkit | `src/app` | every platform and every shell gets it |
| names an operating system's interface or a user-interface toolkit | `platforms/<name>` | the only place a platform's name appears |

A second platform therefore costs one directory under `platforms/`: a shell that draws and a `Host`
that answers the few questions `std.Io` cannot. Nothing under `src/` is written again. Where a
platform has its own way of making a program, as macOS has Xcode, the program is made that way and
links the application as a library ([shells](contracts/shells.md#the-macos-shell)).

## Layers

```
platforms/macos        the Xcode project: the Swift program, and the library it links
platforms/headless     no window: commands read as lines, state written as lines
platforms/posix        socket options and interface facts std.Io does not carry
────────────────────── shell contract: post a command, be woken, read a section
src/main.zig           the headless program's entry: std.Io, the allocator, the App, the shell
src/app                the application: its writer, the network, the scan and the files table
────────────────────── core's package, by commit and hash
zlktr_core             types, codecs and machines: no I/O, no clock, no allocation of its own
```

| Layer | May import | Knows the platform |
|---|---|---|
| `zlktr_core` | `std` | no |
| `src/app` | core's modules, `std` | no: through `std.Io` and `Host` only |
| `src/main.zig` | `app`, the headless shell | no |
| `platforms/<name>` | everything | yes |

Which shell a target gets is by `target.result.os.tag`, never by the computer that builds, and the
build refuses any other target.

| Target | Shell | Made |
|---|---|---|
| macOS | `platforms/macos` | `zig-out/ZLKTR.app`, by Xcode, on macOS alone |
| macOS, with `-Dshell=headless` | `platforms/headless` | `zig-out/bin/zlktr` |
| Linux | `platforms/headless` | `zig-out/bin/zlktr` |

## What each side holds

| Concern | Core holds | The desktop holds |
|---|---|---|
| 9P | the codec, pairing, the client and server machines, the link and its seal, the table of kept keys | sockets, a task a connection, the tree's nodes over this computer's files |
| Discovery | the mDNS codec, the records, the machine that announces, answers and keeps the machines heard | the socket and its join, the interface's facts, trying again |
| A file's audio | the header readers, a track's text from its tags, Serato's data, its fingerprint but for an MP3's, the decoders, the converted form | opening the file and handing bytes over; the converted tracks held |
| The library | a file's facts read for a list; the rest is proposed | the scan and the files table; drives appearing and leaving, proposed |
| Sorting text | the sort key | |
| Playback | the resampler, the conversion to the engine's rate, the waveforms, the jog's tracker and platter, what a deck's controls mean, the deck's step, state and commands. The rest is core's to specify, for every program | nothing yet |
| A deck's screen | drawing as a list of commands (`draw`), and the screen as data (`scene`) | nothing yet |
| What a person sees | | every window |

The desktop builds core as a Zig package through core's own `build.zig`, as the player's program does.
`build.zig.zon` names the core commit and its hash.

## Where things are

| Path | Is |
|---|---|
| `src/main.zig` | the headless program's entry: `std.Io` and the allocator from the process, the writer started, the shell run on this thread, the writer stopped. `platforms/macos/Bridge.zig` does the same for the macOS program |
| `src/app/root.zig` | the map: what a shell may name |
| `src/app/App.zig`, `Command.zig`, `State.zig`, `value.zig` | the [application](contracts/application.md): its writer; what a shell may ask; what it may read; what each value a person sets may be, one rule a value for its command and for its line in the settings |
| `src/app/Host.zig` | what the application asks of its [platform](contracts/shells.md#the-contract) |
| `src/app/Store.zig` | the [settings](contracts/kept-files.md) |
| `src/app/roots.zig`, `Scan.zig`, `Files.zig` | the [folders, the scan and the table](contracts/folders-and-scan.md) |
| `src/app/net/Serve.zig`, `Server.zig` | what is [served](contracts/serving.md), and one accepted connection |
| `src/app/net/Wire.zig` | a TCP stream's bytes for one of core's links: some bytes received, a link's bytes sent whole. It knows no 9P |
| `src/app/net/Converted.zig` | the [converted files](contracts/converted-files.md) |
| `src/app/net/Plays.zig` | the [plays kept](contracts/plays-kept.md) |
| `src/app/net/Outward.zig`, `Remote.zig` | [pairing](contracts/pairing.md), and a player reached as a client |
| `src/app/net/Discovery.zig` | [discovery](contracts/discovery.md) |
| `src/app/net/Report.zig` | what the network's tasks tell whoever started them |
| `src/app/net/Log.zig` | whole lines from concurrent tasks: the trace |
| `src/app/net/testing.zig` | the tests' own: a player's side of a pairing, a sink that keeps every report, and a client that asks for files |
| `platforms/posix/Network.zig`, `Interfaces.zig` | what `std.Io` does not carry: the multicast socket's options, a datagram's interface and destination, an accepted socket's keep-alive, signals; and a snapshot of the local interfaces |
| `build/` | the build, one file a concern ([development](development.md)) |

## Threads

| Thread | Runs | Waits on | Reaches the others by |
|---|---|---|---|
| main | the shell's run loop | the platform's events, never the application | posting commands; reading a section when woken |
| the writer | `App.run`, the one that changes the application's state. The source calls it the owner | its mailbox | a queue in; published sections and a wake out |
| tasks (`std.Io`) | a connection each; discovery; a scan's walk | sockets and the disk | messages to the writer's mailbox |

| Rule | Because |
|---|---|
| The main thread never waits for the application | a table of forty thousand rows is to scroll while a scan runs |
| Only the writer changes application state; a task tells the writer what happened | no state is guarded by a lock a shell could hold |
| A cancelled task says so; `error.Canceled` is passed on, never swallowed | a swallowed cancellation leaves a task waiting for a second one |

## How a change reaches the window

```
person clicks ─► shell posts Command ─► writer's mailbox ─► writer changes state
                                                               │ publishes the section
                                               Host.wake() ◄───┘
shell, on its main thread ─► reads the sections whose generation moved ─► redraws those views
```

A list too long to copy whole (the tracks) is read as a window: the rows on screen, by their place in
the list. No call from a shell into the application waits on a disk or a socket.
