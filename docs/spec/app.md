# The application

Everything the desktop does that is not drawing and not a platform's interface, as one
module with one way in and one way out: a shell posts **commands** and reads **published
state** and **events**. A test drives it exactly as a shell does.

Source: `src/main.zig`, `src/app/`.

## Parts

| File | Is |
|---|---|
| `src/main.zig` | the headless program's entry: `std.Io` and the allocator from the process, the owner started, the shell run on this thread, the owner stopped. The macOS program does the same through `platforms/macos/Bridge.zig` |
| `src/app/root.zig` | the map: what a shell may name |
| `App.zig` | the owner: its mailbox, its state, what it starts and stops |
| `Command.zig` | what a shell may ask, and each command's one line of text |
| `State.zig` | the sections and events a shell may read |
| `Host.zig` | what the application asks of its platform ([shell.md](shell.md)) |
| `Store.zig` | the application's own small file |
| `net/` | the network ([net.md](net.md)) |

## The owner

`App.run` is one task. It takes one message at a time from its mailbox (a `std.Io.Queue`
of 256), changes the application's state, publishes the sections that differ from what was
last published, says what happened as events, and calls `Host.wake` once if anything
moved. Nothing else writes that state.

| Message | From |
|---|---|
| a `Command` | a shell, by `App.post` |
| a report: a connection accepted or closed, a client attached, the code answered, discovery's standing, the devices heard | the network's tasks ([net.md](net.md), `Report.zig`) |
| a pairing that stood; a line to say; a second passed | tasks the owner started |

| Rule | |
|---|---|
| `App.post` copies the command and returns at once | a command holds its text inside itself. False when the mailbox is full: the shell says the command was not taken |
| The owner starts a task for whatever can take long: serving, discovery, pairing with a device, listing or fetching from one | it opens the shared folder and writes its own store itself, and waits on nothing else |
| A task's message waits for room in the mailbox, unless the owner is itself waiting for tasks to end; then it is dropped | so a task the owner waits for never waits for the owner. The owner makes that state again itself: connections closed, nothing heard |
| What the owner starts it stops | its task is cancelled only while it waits for a message, so what it is doing is finished first, a save among it. Then the mailbox is closed, what was already in it is carried out (a `pair`, `list` or `fetch` is only begun, and ended with the rest), every task is cancelled and waited for, the listener and the folder are closed |
| A stop is waited for up to 5 s (`App.end`, `stop_most`) | what does not answer (a shared folder's volume) cannot be interrupted, so the shell says what was waited for, frees nothing the waiting task uses, and ends the process. Commands still behind the one it waits in are not carried out, though they were posted before the stop, and an announcement not yet withdrawn is left to expire. A stop for which no task can be had to wait beside is waited for without a bound |

## Commands

Each has one form as a line. Every shell posts lines: the headless shell the ones it
reads, the window the ones it makes from what the person did.

| Line | Does |
|---|---|
| `name TEXT` | the name this computer announces and its `device` record gives: 1 to 32 bytes, no control characters. Discovery is started again under it |
| `share FOLDER`, or `share` | the folder served at `lib/<library>/audio`; alone, nothing is shared. Every connection is closed first, so the folder changes under none. A folder that cannot be opened is said, and the share stands |
| `port N` | the TCP port served on; 0 for any free one. Serving and discovery are started again on it |
| `announce INTERFACE`, or `announce` | the interface discovery runs on, by its name or one of its addresses; alone, discovery stops. Either is kept as the person's choice |
| `pair DEVICE DIGITS` | pairs with a device as its client, by the six digits it shows, and keeps the key for its connection back. One pairing at a time |
| `show_code` | issues this computer's own code, for a device that asks to attach: a minute, three tries |
| `hide_code` | withdraws it |
| `list DEVICE [PATH]` | a directory of a paired device's tree: an event an entry (its length, or `dir`, then its name), then how many |
| `fetch DEVICE PATH` | a file of a paired device's tree read whole, front to back: an event gives its length and core's content hash (XxHash64, seed 0) |
| `trace on`, `trace off` | each 9P message's type and size, a line each on the process's log, for connections accepted from then on |

`DEVICE` is a uid as Core reads one (`core.ids.Uid.parse`: exactly sixteen hexadecimal
digits in either case, no sign and no separator), or `ADDRESS:PORT`. `pair` takes either: a
uid is reached where discovery heard it. `list` and `fetch` take a device a key is held for, by
its uid or by the address it was paired at.

`PATH` is up to 4,096 bytes, as long as any device holds one
(`core.constants.files.path_bytes`); `FOLDER` is this computer's own, up to 1,024. A longer
one is refused: `the path given is longer than one may be`. `Command.line_most` is the longest line there is.

`list` and `fetch` are the application's client side, which browsing a controller's drive
is built on later; here they prove a server, this computer's own or a controller's, before
another device meets it.

## Published state

Sections are core's `rt.Published` and `rt.PublishedList`: the owner is the one writer; a
shell copies a section out in one attempt and reads again on its next turn if it met a
write. Every section is published once at the start.

| Section | Holds |
|---|---|
| `this` | uid, name, the port listened on (0 while not listening), the interface asked for, the address announced, and discovery's standing: off, announced, retrying |
| `share` | the folder's real path (empty for none), its library's name in the tree, connections being served |
| `networks` | up to 8 networks this computer is on now, which a controller could reach it by: each interface that is up, can multicast and is not the loopback, with its IPv4 address. Looked at again each second |
| `devices` | up to 16 devices heard or paired: uid, kind, name, address and port, whether it is heard now, whether a key is held. A device neither heard nor paired is let go |
| `pairing` | this computer's code while one is shown, with its seconds and tries left; whether a pairing with another device is under way |

## Events

What happened, in the application's own words, numbered from 1: a shell shows the text as
it is and decides nothing from it. Core's `rt.Ring` of 256, 512 bytes each; the owner
pushes and the one shell pops. Text longer than its 506 bytes is cut between characters and ends
in `…`, so an event that names a path says the rest first. An event that finds the ring full is lost, and its number
is then missing.

| Said | When |
|---|---|
| `settings not read: desktop.conf, WHY. The file is left as it is...`; `settings not kept: WHY` | at a start that could not read them; when a uid drawn, a network chosen at a start or a command's change could not be kept ([What is kept between runs](#what-is-kept-between-runs)) |
| `listening on port N, on every network this computer is on`; `cannot listen on port N: WHY` | at the start and at `port` |
| `sharing as lib/LIBRARY/audio: FOLDER`; `sharing nothing`; `cannot share: WHY, FOLDER` | at the start and at `share` |
| `connection accepted`; `connection closed`; `N connections closed`; `a connection was turned away` | serving |
| `attached, sealed: UID by the code shown` or `by its key` | a client attached; every attached connection is sealed |
| `code DIGITS shown: a minute, 3 tries`; `code spent: UID paired by it`; `code lapsed`; `code ended: its tries were spent`; `code withdrawn` | this computer's code |
| `paired with UID`; `pairing failed: WHY` | a pairing with another device |
| `announcing on INTERFACE: the one network this computer is on`; `announced on INTERFACE at ADDRESS`; `discovery unavailable (STAGE: WHY); again in N s; serving is untouched` | discovery |
| `heard KIND "NAME" UID at ADDRESS:PORT`; `UID is no longer heard` | the devices heard |
| `listed UID: N entries, /PATH`, after a line an entry; `fetched UID: N bytes, hash H, /PATH`; `list failed: WHY`; `fetch failed: WHY` | the client side |
| `... refused: WHY` | a command that could not be carried out |

A session's end is said only as far as core's link gives it: as a client, in the failure's
own words (the device showed no code, did not confirm it, closed, sent what is no 9P,
stopped answering); as a server, that the connection closed.

## What is kept between runs

`Store.zig` reads and writes `desktop.conf` in the directory `Host.data` gives: a
`key = value` line each, written whole beside itself and then put in place.

| Kept | Not kept |
|---|---|
| `uid`, drawn at the first run and written as sixteen hexadecimal digits; a line that is not sixteen hexadecimal digits is read as none, and a new uid is then drawn and kept: this computer is another device to those it was paired with | a pairing key: held in memory only, so a restart of either device is paired again (core's `docs/spec/ninep.md`) |
| `name`, `port` (5640 until set), `share`, `interface`: where discovery runs, or empty for off | a code |
| `converted_mib`: the most memory converted tracks are held in ([net.md](net.md#converted-files)), in MiB; 2048 until set, and written only when it is not. No command sets it: it is read at a start | a converted track |

A file that is not there, or a line that is not understood, leaves its default: the
application starts either way.

A file that is there and cannot be read whole is not a first run: the system refuses the
read, it is 4,096 bytes or longer, or it is a link whose target is not there now. It is
left as it is, and an event says so. That run has the defaults and a uid of its own, so it
is another device to those it was paired with; it keeps nothing, says so at each command
that would have been kept, and chooses no network by itself. The next start that reads the
file, its `uid` line among the rest, is the same device as before. A file that is read and
has no `uid` is given a new one, with nothing said.

Until the file holds an `interface` line nobody has chosen where discovery runs. At a
start in that state, with exactly one network found, the application runs discovery on it
and keeps that as the choice, so a computer on one network is found with nothing set.
With several, or none, discovery waits to be told. Once chosen, on or off, the
application does not choose again.

## Tests

`zig build test`, on the host, loopback only.

| Test | Shows |
|---|---|
| `src/app/test.zig`: commands change what is published, and what is kept outlasts the application | `name`, `share`; a refusal in words; the same uid, name and share at a second run |
| settings that are there and cannot be read are left as they are: a run without them keeps nothing and chooses no network, and the next that reads them is the same device | a file too long to read, byte for byte the same after a run that was told a name; its uid and name at the next start, once it is short enough |
| told to stop while it is busy, the application first keeps what it was keeping, and stops | the owner cancelled inside its start: the network it then chooses is in the file, and it ends |
| commands posted before a stop are carried out, though the stop meets the mailbox while another task has it | a name posted before a stop is in the file |
| a stop waits so long and no longer for what does not answer, and says what that was | with a listener that is not made standing for what does not answer; no test has a volume that does not, and none runs what a shell does then: the status 1 and its line, and `zl_close` returning with the application left |
| a new port and a new shared folder are kept before the old one's connections are waited for | the owner held where it counts them: the file has the new one already |
| a code is shown only when asked for; a client pairs by it, reads a file, and the code is spent | `show_code`, `hide_code`; no code from a `Tauth`; the events a script reads |
| the application pairs with a controller, which then resumes into it while discovery fails; the controller's tree is listed and fetched | `pair`, `announce`, `list`, `fetch`, both also at a path of 4,096 bytes, whose facts are whole in an event cut in its path; a wrong key refused; serving through discovery's retries |
| a deck hears the uid and port that the application answers with, also after the port has changed, and that it is gone when discovery is turned off | `announce`, `port`; the announcement decoded as a deck does, against the uid in the handshake at the port listened on |
| with one network to be found on and none chosen, discovery runs on it and the choice is kept; turned off, it stays off | the `networks` section; the first run's choice; `announce` alone kept |
| `State.zig`: words longer than their room end in a mark, cut between characters | what an event holds of a long text |
| `Command.zig`: each command's line; the longest line is a command, and a byte more of path is refused as too long; a line that is no command says why | the text form |
| `Store.zig`: what is saved is what is loaded; a file that is there and cannot be read whole is an error, not a first run; a line that is not understood changes nothing | the store |

The controller in these is the tests' own (`src/app/net/testing.zig`): core's server
machine over loopback, imported by tests alone.

## Open

| |
|---|
| No command lets a key go: core's pairs table has no way to drop one |
| Why a served connection ended: core's server link gives no reason, so an event can say only that it closed |
| The devices section holds IPv4 addresses only, as discovery does |
| A long list's window (the tracks) is not here: fixed with core's browse op and its capped copy ([library.md](library.md)) |
| Roots and the scan, drives, syncing a list, a snapshot, loading onto a controller's deck, the player: each a later step ([plan](../plan.md)) |
