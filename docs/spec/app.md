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
| `roots.zig` | what a root is called, and which folders nest ([library.md](library.md#roots)) |
| `Scan.zig`, `Files.zig` | a walk of a root, and the files found ([library.md](library.md#the-scan)) |
| `value.zig` | what each value a person sets may be: one rule a value, for its command and for its line in that file |
| `net/` | the network ([net.md](net.md)) |

## The owner

`App.run` is one task. It takes one message at a time from its mailbox (a `std.Io.Queue`
of 256), changes the application's state, publishes the sections that differ from what was
last published, says what happened as events, and calls `Host.wake` once if anything
moved. Nothing else writes that state.

| Message | From |
|---|---|
| a `Command` | a shell, by `App.post` |
| a report: a connection accepted or closed, a client attached, discovery's standing, the devices heard | the network's tasks ([net.md](net.md), `Report.zig`) |
| a pairing that stood; a folder opened to be added; a root looked for, and there or not; a scan over; a line to say; a second passed | tasks the owner started |

| Rule | |
|---|---|
| `App.post` copies the command and returns at once | a command holds its text inside itself. False when the mailbox is full: the shell says the command was not taken |
| The owner starts a task for whatever can take long: serving, discovery, pairing with a device, opening a folder, looking whether one is there, closing one, scanning one | it writes its own store itself, and waits on nothing else |
| A task's message waits for room in the mailbox, unless the owner is itself waiting for tasks to end; then it is dropped | so a task the owner waits for never waits for the owner. The owner makes that state again itself: connections closed, nothing heard |
| What the owner starts it stops | its task is cancelled only while it waits for a message, so what it is doing is finished first, a save among it. Then the mailbox is closed, what was already in it is carried out (a `pair` is only begun, and ended with the rest), every task is cancelled and waited for, the listener and the folders are closed |
| A stop is waited for up to 5 s (`App.end`, `stop_most`) | what does not answer (a served folder's volume) cannot be interrupted, so the shell says what was waited for, frees nothing the waiting task uses, and ends the process. Commands still behind the one it waits in are not carried out, though they were posted before the stop, and an announcement not yet withdrawn is left to expire. A stop for which no task can be had to wait beside is waited for without a bound |

## Commands

Each has one form as a line. Every shell posts lines: the headless shell the ones it
reads, the window the ones it makes from what the person did.

| Line | Does |
|---|---|
| `name TEXT` | the name this computer announces and its `device` record gives: 1 to 32 bytes, no control characters. Discovery is started again under it |
| `add FOLDER` | one more folder served, a root ([library.md](library.md#roots)): at `lib/<library>/audio/<root>`. Its real path is kept. Refused, by a line: a folder that cannot be opened, one that is a root already, lies in one or holds one, and one more than 16 or than the settings have room for with every other setting at its longest, and one asked for while 16 others are still being opened. No connection is closed |
| `remove ROOT` | a root, by its uid, served and kept no longer. Its files are not touched. What a controller has open of it is read on until it is closed; nothing more of it is found |
| `scan` | each root served is scanned ([library.md](library.md#the-scan)): what is new or changed is read. One is begun for a root by itself whenever it is served |
| `rescan` | the same, with every file read again |
| `stop_scan` | every scan ends where it is. What was read stays |
| `sort COLUMN`, `sort COLUMN down` | the order of the files: `title`, `artist`, `album`, `tempo`, `rating`, `length`, `format`, `rate`, `bits`, `file` or `folder` |
| `rows N` | the files published are those from the one at `N` on, the first being 0. None are until a shell asks |
| `port N` | the TCP port served on; 0 for any free one. Serving and discovery are started again on it |
| `announce INTERFACE`, or `announce` | the interface discovery runs on, by its name or one of its addresses; alone, discovery stops. Either is kept as the person's choice |
| `pair DEVICE DIGITS` | pairs with a device as its client, by the six digits it shows, and keeps the key for its connection back. One pairing at a time |
| `trace on`, `trace off` | each 9P message's type, size and times, a line each on the process's log, for connections accepted from then on ([net.md](net.md#the-trace)) |

`DEVICE` is a uid as Core reads one (`core.ids.Uid.parse`: exactly sixteen hexadecimal
digits in either case, no sign and no separator), or `ADDRESS:PORT`. `pair` takes either: a
uid is reached where discovery heard it.

`FOLDER` is up to 1,024 bytes. A longer one is refused: `the path given is longer than one may be`. `Command.line_most` is the longest line there is, and the headless shell refuses one that is two or more bytes longer as a line, before it is read as a command.

One space or tab divides `add` from `FOLDER`, which is taken from there to the line's end as it is. One that begins or ends with a space or a tab,
ends with a carriage return or holds a line's end is refused by a word: the settings could
not give it back, and trimmed it would be another folder.

## Published state

Sections are core's `rt.Published` and `rt.PublishedList`: the owner is the one writer; a
shell copies a section out in one attempt and reads again on its next turn if it met a
write. Every section is published once at the start.

| Section | Holds |
|---|---|
| `this` | uid, name, the port listened on (0 while not listening), the interface asked for, the address announced, discovery's standing: off, announced, retrying; whether a pairing with another device is under way; and why what is set is not kept, in words, empty while it is |
| `share` | the library's name in the tree; connections being served |
| `roots` | up to 16 folders added, in the order they were: uid, the name each is served under, its real path, whether it is being opened, served or away, how many audio files are known of it, and whether a scan of it is under way |
| `files` | how many files are known, their order, and up to 128 of them from the row last asked for, as [library.md](library.md#before-the-database) says of a row; none where none was asked for. Published when anything of it changed: at least once a second during a scan, and at each other message to the owner |
| `networks` | up to 8 networks this computer is on now, which a controller could reach it by: each interface that is up, can multicast and is not the loopback, with its IPv4 address. Looked at again each second |
| `devices` | up to 16 devices heard or paired: uid, kind, name, address and port, whether it is heard now, whether a key is held. A device neither heard nor paired is let go |

## Events

What happened, in the application's own words, numbered from 1: a shell shows the text as
it is and decides nothing from it. Core's `rt.Ring` of 256, 512 bytes each; the owner
pushes and the one shell pops. Text longer than its 506 bytes is cut between characters and ends
in `…`, so an event that names a path says the rest first. An event that finds the ring full is lost, and its number
is then missing.

| Said | When |
|---|---|
| `serving FOLDER as lib/LIBRARY/audio/ROOT`; `ROOT is not there (WHY), and is looked for until it is: FOLDER` | a root found, at a start, at `add` or when it is back; one that is not there, once until it is |
| `scanned ROOT: N audio files met, M read`, or `scan stopped, ROOT: ...`; `N could not be read in ROOT, the first PATH`; `N left out in ROOT: ...` | a scan over. One another took the place of, and one of a root removed, says nothing |
| `cannot add: WHY, FOLDER`; `removed ROOT: FOLDER` | `add`, `remove` |
| `settings: another copy of this program runs with these files...`; `settings: no lock on them...: WHY`; `settings: desktop.conf was not read: WHY...`; `settings: desktop.conf has no uid line, or a wrong one...`; `settings: line N of desktop.conf WHY...`, for the first eight, then `settings: wrong lines of desktop.conf not named here: N`; `settings: desktop.conf has a wrong line and no right one for interface, so discovery is off...`; `settings not kept: WHY` | at a start that found another copy running, had no lock, could not read them, or found a line wrong; when a uid drawn, a network chosen at a start or a command's change could not be kept ([What is kept between runs](#what-is-kept-between-runs)) |
| `listening on port N, on every network this computer is on`; `cannot listen on port N: WHY` | at the start and at `port` |
| `connection accepted`; `connection closed`; `N connections closed`; `a connection was turned away` | serving |
| `attached, sealed: UID` | a client attached, by the key it holds; every attached connection is sealed |
| `a play is not kept: WHY. The device it was on asks again`; `plays.log: N lines are no play, and are passed over` | a play reported that the disk did not take, at the first of a run of them; the log read ([net.md](net.md#plays)) |
| `paired with UID`; `pairing failed: WHY` | a pairing with another device |
| `announcing on INTERFACE: the one network this computer is on`; `announced on INTERFACE at ADDRESS`; `discovery unavailable (STAGE: WHY); again in N s; serving is untouched` | discovery |
| `heard KIND "NAME" UID at ADDRESS:PORT`; `UID is no longer heard` | the devices heard |
| `... refused: WHY` | a command that could not be carried out |

A session's end is said only as far as core's link gives it: as a client, in the failure's
own words (the device showed no code, did not confirm it, closed, sent what is no 9P);
as a server, that the connection closed.

## What is kept between runs

`Store.zig` reads and writes `desktop.conf` in the directory `Host.data` gives: a
`key = value` line each, written whole beside itself and then put in place. Its form and its
most, 16 KiB, are Core's (`docs/spec/config-file.md` there, `config_file.Lines`): a `#` begins
a comment at a line's start only, so a folder's name may hold one. A byte-order mark before the
first line is passed over, and the next save leaves it out.

| Kept | Not kept |
|---|---|
| `uid`, drawn at the first run and written as sixteen hexadecimal digits | a pairing key: held in memory only, so a restart of either device is paired again (core's `docs/spec/ninep.md`) |
| `library`, the uid of this computer's one library, drawn at the first start that finds none: the library's own, so it can go with the library to another computer | |
| `name`, `port` (5640 until set), each root, `interface`: where discovery runs, or empty for off | |
| a play another device reports of a file served, in a file of its own, `plays.log` ([net.md](net.md#plays)) | |
| `converted_mib`: the most memory converted tracks are held in ([net.md](net.md#converted-files)), in MiB; 2048 until set, and written only when it is not. No command sets it: it is read at a start | a converted track |

No file is a first run: the defaults, and a uid drawn. The application starts with any file:

| The file | This run |
|---|---|
| is there and was not read: the system refuses the read, it is longer than 16 KiB, it is a link whose target is not there now, or it has no `uid` line or none that is right, as an empty file has | the defaults and a uid of its own, so it is another device to those it was paired with |
| has a wrong line: no setting, a setting this program does not have, a value its setting does not take, a setting given a second time (a root's folder or name among them), or a root whose folder is another's, lies in one or holds one, as its path is written | what the other lines set, and it goes on keeping what is set. Each of the first eight is named by its number and why, and the rest are counted |

One run has the directory at a time: it holds a lock on the file `lock` there from before it reads
anything until its last write. A second copy started meanwhile reads nothing, and is a run that
keeps nothing, as one whose settings were not read. Without that each would write over the other's
settings and plays. Where the lock cannot be had for another reason, as on a volume without locks,
the run says why and goes on without it.

A file not read is left as it is, since a save would lose what it says. The run keeps nothing,
says so at each command that would have been kept, chooses no network by itself, and has the
reason in `this` for as long as it lasts, which the window shows. The next start that reads the
file keeps again, as the same device.

A file with a wrong line is written over at the next change, and no start writes it for that
alone. The save puts the settings first, then the person's comments and each wrong line as a
comment, in the order they were: nothing a person wrote is lost, and the next start does not name
it again. To correct one, change the line of that setting, or of that root's, where the save
wrote one, since a second is a wrong line too. Where it wrote none, correct the line where it is
and take its `#` away.

| With a wrong line at a start | |
|---|---|
| No right `interface` line | discovery is off, as a person's choice is, and the next save keeps it so: the wrong line may have been that choice. The start says so |
| No right `library` line | the run draws a library of its own and does not save it for that alone, so the line can be corrected before anything is set |

A save that fails is said, and `this` has why until one succeeds: a disk's error, or a file that
would be longer than 16 KiB with its comments and wrong lines. What is set holds until the run
ends. A folder whose line has no room there is refused at `add`, in those words.

A file with no `uid` is mended by writing `uid = ` and this computer's sixteen digits into it,
which each device it was paired with knows it by. Where they are lost, delete the file: the
next start is a first run, and this computer is a new device to every other.

A root's two lines are `root.UID = FOLDER` and `name.UID = NAME`, the name it is served under.
The uid is drawn at `add` and the root's for good; a kept name is taken as it stands, even
one a person would read as another root's: only the same bytes as another's are refused. A root
with no name's line is named as if it were added at that start.

Until the file holds an `interface` line nobody has chosen where discovery runs. At a
start in that state, with exactly one network found, the application runs discovery on it
and keeps that as the choice, so a computer on one network is found with nothing set.
With several, or none, discovery waits to be told. Once chosen, on or off, the
application does not choose again.

## Tests

`zig build test`, on the host, loopback only.

| Test | Shows |
|---|---|
| `src/app/test.zig`: commands change what is published, and what is kept outlasts the application | `name`, `add`, `remove`; a refusal in words, a folder inside a root's among them; the same uid, name, library and roots at a second run |
| a folder that goes is away until it is back, with others served beside it, and is the same root then | a folder renamed and renamed back, with the look's interval short; looks while the process may have no handle; the one away removed, and the other served still. No volume is unplugged |
| settings with no uid are left as they are, and how to get out of it is said whole | the words, uncut, said and in `this`; the file byte for byte the same |
| a wrong library line is not written over by a start, which says that discovery is off for it; corrected, the library is the one it names | the file byte for byte the same; the library published at the second run |
| a second copy with the same files is another device and keeps nothing, and the next start after the first ends is the first's | two applications on one directory: the second's events, its uid, no `ctl`, a name it does not keep; then its start as the first |
| where there is no lock to be had the run says why, and keeps what is set | a folder in the lock's place |
| a save that fails is said and published until one succeeds, and a folder its file has no room for is refused in those words | a file of 16 KiB, its last line a comment; a longer name, then a shorter |
| settings with wrong lines keep what the others set and go on being kept: each is named, and is a comment in the next that are kept | a setting this program no longer has and a misspelt one; the file untouched by the start; a folder added beside the one there, and both at the next start, which names no line |
| settings that are there and cannot be read are left as they are: a run without them keeps nothing and chooses no network, and the next that reads them is the same device | a file too long to read, byte for byte the same after a run that was told a name, with no `ctl` in it; its uid and name at the next start, once it is short enough, and the library drawn then for a file that names none |
| told to stop while it is busy, the application first keeps what it was keeping, and stops | the owner cancelled inside its start: the network it then chooses is in the file, and it ends |
| commands posted before a stop are carried out, though the stop meets the mailbox while another task has it | a name posted before a stop is in the file |
| a stop waits so long and no longer for what does not answer, and says what that was | with a listener that is not made standing for what does not answer; no test has a volume that does not, and none runs what a shell does then: the status 1 and its line, and `zl_close` returning with the application left |
| a new port is kept before the old one's connections are waited for | the owner held where it counts them: the file has the new one already |
| the application pairs with a controller, which then resumes into it and reads while discovery fails | `pair`, `announce`; a wrong key refused; serving through discovery's retries; a play it reports in `plays.log` |
| a deck hears the uid and port that the application answers with, also after the port has changed, and that it is gone when discovery is turned off | `announce`, `port`; the announcement decoded as a deck does, against the uid in the handshake at the port listened on |
| with one network to be found on and none chosen, discovery runs on it and the choice is kept; turned off, it stays off | the `networks` section; the first run's choice; `announce` alone kept |
| a root is scanned as it is served, and on asking; the files are published in the order chosen from the row asked for; one stopped is said, and a root removed takes its files | 1,500 generated files, through commands and published state |
| a controller lists and reads while a root is scanned | 20 files read over the loopback, a scan of 1,000 begun again before each |
| `Scan.zig`: a scan reads each audio file of the root's folders once, and again only what changed; a file and a folder that cannot be read are said, and what was known stays; a scan to be ended ends between two reads; folders are walked as deep as a path may go; a root's folder that is deleted lets go of nothing; a scan whose task is cancelled ends there; memory running out anywhere ends it with everything let go | on a folder of generated files, with no owner |
| `Files.zig`: the order by each column; a file known at its version; what a whole scan lets go of, and a scan that is not its root's last; the order and the paths after 4,000 random changes | the table alone |
| `State.zig`: words longer than their room end in a mark, cut between characters | what an event holds of a long text |
| `Command.zig`: each command's line; the longest line is a command, and a byte more of path is refused as too long; a line that is no command says why | the text form |
| `Store.zig`: what is saved is what is loaded; a file that is there and cannot be read whole is an error, not a first run; a wrong line changes nothing and is named with why, the others are used, and a save keeps it as a comment, a whole file of them too; its number is the one an editor gives it, among comments, blank lines and either line's end; folders are kept as long as they fit the file, and one that does not is not taken | the store |
| `roots.zig`: a root is called by its folder, or as near as a deck's list can show, and no two alike; one folder lies in another by whole names | the names, and what does not nest |
| `value.zig`: a folder is one that a line of the settings gives back the same; a number is digits alone, within its type | the rules the commands and the store share |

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
