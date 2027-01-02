# The application

Status: Built.

Source: `src/app/App.zig`, `src/app/Command.zig`, `src/app/State.zig`, `src/app/value.zig`,
`src/main.zig`.

Everything the program does that is neither drawing nor one system's own interface, as one module
with one way in and one way out. A [shell](shells.md) posts **commands**, and reads **published
state** and **events**. A test drives it exactly as a shell does.

## Implements

What each command and each section means to a person is in the [map](../mapping/README.md), which
names the definition each one reaches. These explain the code here:

| | |
|---|---|
| spec:drive/settings#at-once "A setting changed is in force at once" | a command changes the state, keeps it, and then starts anew what depends on it |
| spec:link/discovery#answers-first "It announces only an address and a port at which it already answers" | a new port is listened on before discovery starts again, and with no listener nothing is announced |
| spec:drive/settings#desktop-port-closes "A port changed closes every connection, and the desktop is found again at the new one" | the port is kept before anything of the old one is waited for |
| spec:link/who-talks#stop-serving "have a desktop stop: its announcement is withdrawn and its connections are closed" | [the end](#the-end) |

## Interfaces

### Commands

Each has one form as a line. Every shell posts lines: the headless shell the ones it reads, the
window the ones it makes from what the person did.

| Line | Does |
|---|---|
| `name TEXT` | the name this computer announces and its `device` record gives: 1 to 32 bytes, no control characters. Discovery is started again under it, and no connection is closed |
| `add FOLDER` | one more folder served, a root ([folders](folders-and-scan.md#a-root)): at `lib/<library>/audio/<root>`. Its real path is kept. Refused, by a line: a folder that cannot be opened, one that is a root already, lies in one or holds one, and one more than 16 or than the settings have room for with every other setting at its longest, and one asked for while 16 others are still being opened. No connection is closed |
| `remove ROOT` | a root, by its uid, served and kept no longer. Its files are not touched. What a player has open of it is read on until it is closed; nothing more of it is found |
| `scan` | each root served is scanned ([the scan](folders-and-scan.md#the-scan)): what is new or changed is read. One is begun for a root by itself whenever it is served |
| `rescan` | the same, with every file read again |
| `stop_scan` | every scan ends where it is. What was read stays |
| `sort COLUMN`, `sort COLUMN down` | the order of the files: `title`, `artist`, `album`, `tempo`, `rating`, `length`, `format`, `rate`, `bits`, `file` or `folder` |
| `rows N` | the files published are those from the one at `N` on, the first being 0. None are until a shell asks |
| `port N` | the TCP port served on; 0 for any free one. Serving and discovery are started again on it, which closes every connection |
| `announce INTERFACE`, or `announce` | the interface discovery runs on, by its name; alone, discovery stops. Either is kept as the person's choice |
| `pair UID DIGITS` | [pairs](pairing.md) with a player, reached where discovery heard it, by the six digits it shows |
| `trace on`, `trace off` | each 9P message's type, size and times, a line each on the process's log, for connections accepted from then on ([the trace](serving.md#the-trace)) |

`UID` and `ROOT` are uids by spec:system/identity#read-strictly "Sixteen digits, in capitals or not,
are a uid".

`FOLDER` is up to 1,024 bytes. A longer one is refused: `the path given is longer than one may be`.
`Command.line_most` is the longest line there is, and the headless shell refuses one that is two or
more bytes longer as a line, before it is read as a command.

One space or tab divides `add` from `FOLDER`, which is taken from there to the line's end as it is.
One that the settings could not give back is refused by a word
(spec:drive/config-file#text-held): trimmed it would be another folder.

### Published state

Sections are core's `rt.Published` and `rt.PublishedList`: the writer alone writes them. A shell
copies a section out in one attempt, and reads again on its next turn if it met a write. Every
section is published once at the start.

| Section | Holds |
|---|---|
| `this` | uid, name, the port listened on (0 while not listening), the interface asked for, the address announced, how discovery stands: off, announced, retrying; whether a pairing is under way; and why what is set is not kept, in words, empty while it is |
| `share` | the library's name in the tree; connections being served |
| `roots` | up to 16 folders added, in the order they were: uid, the name each is served under, its real path, whether it is being opened, served or away, how many audio files are known of it, and whether a scan of it is under way |
| `files` | how many files are known, their order, and up to 128 of them from the row last asked for, as [the table](folders-and-scan.md#the-files-table) says of a row; none where none was asked for. Published when anything of it changed: at least once a second during a scan, and at each other message to the writer |
| `networks` | up to 8 networks this computer is on now, which a player could reach it by: each interface that is up, can multicast and is not the loopback, with its IPv4 address. Looked at again each second |
| `devices` | up to 16 machines heard or paired: uid, kind, name, address and port, whether it is heard now, whether a key is held. A machine neither heard nor paired, nor being paired with, is let go |

### Events

What happened, in the program's own words, numbered from 1: a shell shows the text as it is and
decides nothing from it.

| Said | When |
|---|---|
| `serving FOLDER as lib/LIBRARY/audio/ROOT`; `ROOT is not there (WHY), and is looked for until it is: FOLDER` | a root found, at a start, at `add` or when it is back; one that is not there, once until it is |
| `scanned ROOT: N audio files met, M read`, or `scan stopped, ROOT: ...`; `N could not be read in ROOT, the first PATH`; `N left out in ROOT: ...` | a scan over. One another took the place of, and one of a root removed, says nothing |
| `cannot add: WHY, FOLDER`; `removed ROOT: FOLDER` | `add`, `remove` |
| `settings: another copy of this program runs with these files...`; `settings: no lock on them...: WHY`; `settings: desktop.conf was not read: WHY...`; `settings: desktop.conf has no uid line, or a wrong one...`; `settings: line N of desktop.conf WHY...`, for the first eight, then `settings: wrong lines of desktop.conf not named here: N`; `settings: desktop.conf has a wrong line and no right one for interface, so discovery is off...`; `settings not kept: WHY` | at a start that found another copy running, had no lock, could not read them, or found a line wrong; when a uid drawn, a network chosen at a start or a command's change could not be kept ([what is kept](kept-files.md)) |
| `listening on port N, on every network this computer is on`; `cannot listen on port N: WHY` | at the start and at `port` |
| `connection accepted`; `connection closed`; `N connections closed`; `a connection was turned away` | serving |
| `attached, sealed: UID` | a client attached, by the key it holds; every attached connection is sealed |
| `a play is not kept: WHY. The device it was on asks again`; `plays.log: N lines are no play, and are passed over` | a play reported that the disk did not take, at the first of a run of them; the log read ([plays](plays-kept.md)) |
| `paired with UID`; `pairing failed: WHY` | a [pairing](pairing.md) |
| `announcing on INTERFACE: the one network this computer is on`; `announced on INTERFACE at ADDRESS`; `discovery unavailable (STAGE: WHY); again in N s; serving is untouched` | discovery |
| `heard KIND "NAME" UID at ADDRESS:PORT`; `UID is no longer heard` | the machines heard |
| `... refused: WHY` | a command that could not be carried out |

A session's end is said only as far as core's link gives it: as a client, in the failure's own words
(the player showed no code, did not confirm it, closed, sent what is no 9P); as a server, that the
connection closed.

## Behaviour

### The writer

`App.run` is one task, which the source calls the owner. It takes one message at a time from its
mailbox, changes the application's state, publishes the sections that differ from what was last
published, says what happened as events, and calls `Host.wake` once if anything moved. Nothing else
writes that state.

| Message | From |
|---|---|
| a `Command` | a shell, by `App.post` |
| a report: a connection accepted or closed, a client attached, how discovery stands, the machines heard | the network's tasks (`Report.zig`) |
| a pairing over, and how; a folder opened to be added; a root looked for, and there or not; a scan over; a second passed | tasks the writer started |

| Rule | |
|---|---|
| `App.post` copies the command and returns at once | a command holds its text inside itself. False when the mailbox is full: the shell says the command was not taken |
| The writer starts a task for whatever can take long: serving, discovery, pairing, opening a folder, looking whether one is there, closing one, scanning one | it writes its own [settings](kept-files.md) itself, and waits on nothing else |
| A report of a task that serves or announces waits for room in the mailbox, unless the writer is itself waiting for tasks to end; then it is dropped | so a task the writer waits for never waits for the writer. It makes that state again itself: connections closed, nothing heard |
| What any other task found waits until it is taken, or the task is cancelled | the writer waits for those at its end alone, and then cancels them first: a pairing's end, a folder opened, a scan over are never lost while it runs |

### The end

What the writer starts it stops. Its task is cancelled only while it waits for a message, so what it
is doing is finished first, a save among it. Then the mailbox is closed and what was already in it is
carried out: a `pair` is only begun, and ended with the rest. Every task is cancelled and waited for,
and the listener and the folders are closed.

What does not answer, as a served folder's volume, cannot be interrupted. Past the limit the shell
says what was waited for, frees nothing the waiting task uses, and ends the process. Commands still
behind the one it waits in are not carried out, though they were posted before the end, and an
announcement not yet withdrawn is left to run out. An end for which no task can be had to wait beside
is waited for without a limit.

## Limits and budgets

| | |
|---|---|
| The mailbox | 256 messages (`std.Io.Queue`) |
| The events | core's `rt.Ring` of 256, 512 bytes each. One that finds it full is lost, and its number is then missing |
| An event's text | 506 bytes. Longer is cut between characters and ends in `…`, so one that names a path says the rest first |
| The end waited for | 5 s (`App.stop_most`) |
| Folders being opened at once, to be added | 16 |

## How it is checked

`zig build test`. `src/app/test.zig` drives the application as a shell does, over the loopback:
commands posted, sections and events read. `Command.zig`, `State.zig` and `value.zig` hold their own
tests. The player in them is the tests' own, `src/app/net/testing.zig`.

Not shown: a disk unplugged, for which a folder is renamed and renamed back in its place. And a
volume that does not answer at the end, for which a listener that is not made stands. What a shell
then does is run by no test.

## Open

| Open | Settled by |
|---|---|
| Why a served connection ended: core's server link gives no reason, so an event can say only that it closed | core's link |
| How to let a check choose what the program listens on: it is every interface | a use for it |
