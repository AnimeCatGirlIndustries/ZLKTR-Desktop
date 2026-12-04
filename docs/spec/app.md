# The application

**Proposed.** `src/app` today holds the network only ([net.md](net.md)); its state is
inside one call, `Serve.serve`, started by the command-line program. This is the module
as [plan](../plan.md) step 2 makes it.

## Purpose

Everything the desktop does that is not drawing and not a platform's interface, as one
module with one way in and one way out: a shell posts **commands** and reads **published
state**. A test drives it exactly as a shell does.

## Parts

```
src/main.zig        the entry for every target: makes std.Io, the allocator and the Host,
                    starts the owner, runs the shell, stops the owner when the shell returns
src/app/
  root.zig          the map
  App.zig           the owner: its mailbox, its state, what it starts and stops
  Command.zig       what a shell may ask
  State.zig         the sections a shell may read
  Host.zig          what the application asks of its platform
  Store.zig         the application's own small file: identity and what is shared
  net/              the network (net.md)
  library/          roots, the scan, the jobs (library.md)
```

## The owner

`App.run` is one task. It takes one message at a time from its mailbox (a `std.Io.Queue`),
changes the application's state, publishes the sections that changed, and calls
`Host.wake`. Nothing else writes that state.

| Message | From |
|---|---|
| a `Command` | a shell, by `App.post` |
| an event: a connection opened or closed, a device heard or gone, pairing's outcome, an interface changed, a job's progress or end | the tasks the owner started |

| Rule | |
|---|---|
| `App.post` copies the command and returns | a path or a name in it is the application's from then on |
| A full mailbox refuses the command, and the shell is told | a command is never dropped unseen |
| The owner never waits on a socket, a disk or SQLite | it starts a task, or hands an op to a library's service, and takes the result as a message |
| What the owner starts it stops | closing the application cancels every task and waits for each |

## Commands

The set grows with the plan; each is added with the code that carries it out, never
before. Step 2's:

| Command | Carries | Does |
|---|---|---|
| `name` | text of 1 to 32 bytes | the name this computer announces and its `device` record gives |
| `share` | a folder's path, or none | the folder served at `lib/<library>/audio`; none stops serving it |
| `announce` | an interface's name, or none | the interface discovery runs on; none stops announcing |
| `pair` | a device heard, by its uid, or an address and port; the six digits it shows | pairs with that device as its client and keeps the key, under its uid, for its connection back |
| `show_code` | | issues this computer's own code, for a device that asks to attach: a minute, three tries |
| `hide_code` | | withdraws it |
| `forget` | a device's uid | lets its key go |
| `list` | a device; a path in its tree | opens a session to it (by the key held) and publishes that directory's entries |
| `fetch` | a device; a file's path | reads the file whole and publishes its length and core's content hash of it |
| `trace` | on or off | each 9P message's type and size is added to the events |

`list` and `fetch` are the application's client side, which browsing a controller's drive
is built on later; at step 2 they prove a server, this computer's own or a controller's,
before another device meets it.

Later steps add, each in its own spec: roots and the scan ([library.md](library.md)), a
view's sort and window, edits, drives, syncing a list, a snapshot, loading onto a
controller's deck ([net.md](net.md)), the player ([audio.md](audio.md)).

## Published state

Each section is a value with a generation. Sections of fixed size are core's
`rt.Published` and `rt.PublishedList`: one writer, a reader that copies in one attempt and
tries again on its next turn if it met a write.

| Section | Holds |
|---|---|
| `self` | uid, name, the port listened on, the interface and address announced, and discovery's standing: announced, or retrying with the stage and the error |
| `share` | the folder, its library's name in the tree, connections being served |
| `devices` | each device heard or paired: uid, kind, name, address and port, whether it is heard now, whether a key is held, whether it is connected, the last refusal as core's word |
| `pairing` | this computer's code while one is shown, with its seconds and tries left; an outward pairing's standing: idle, connecting, waiting, done, or failed with why |
| `listing` | the directory last listed, or the file last fetched, and of which device |
| `events` | the last things that happened, numbered in order: the address and port listened on; a connection accepted; a device paired or resumed, by its uid; a connection sealed; a session's end and why, as core's link says it: as a client, the opening's failure or the session's end (closed, malformed, an unknown tag, late, a short buffer); as a server, that the connection was dropped; a code issued, spent or lapsed. No address of another device is in an event |
| `said` | the last command refused and why, as a word a shell shows |

A refusal is always one of core's `Refusal` words or a word of the application's own
listed in `State.zig`; a shell shows it in plain language and shows an unknown word as it
is.

## What is kept between runs

`Store.zig` reads and writes one text file in the directory `Host` gives, a `key = value`
line each: this computer's uid, its name, the folder shared, the interface announced.

| Kept | Not kept |
|---|---|
| The uid, drawn once | a pairing key: held in memory only, so a restart of either device is paired again (core's `docs/spec/ninep.md`) |
| The name, the share, the interface | a code |

When the local library exists its roots are rows of its `root` table, and the store keeps
only what is this installation's and not the library's.

## Tests

`zig build test` drives the module in one process: an `App` over a `Host` whose `wake`
counts, commands posted, sections read. A controller is stood in for by core's server and
client machines over loopback (the tests' own `Controller`, which replaces
`src/app/net/FakeDeck.zig` and is imported by tests alone).

## Open

| |
|---|
| The module as described; today's is `net` alone |
| The mailbox's size, and whether a job's progress shares it or has a published section of its own |
| The form of a long list's window: fixed with core's browse op and its capped copy ([library.md](library.md)) |
| Why a served connection was dropped: core's server link gives no reason today, so an event can say only that it was |
