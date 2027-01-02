# Shells and the host

Status: Built. [One part](#awake-for-a-link-and-not-for-a-request) and four rows of `Host` say that they are proposed.

Source: `src/app/Host.zig`, `platforms/headless/Shell.zig`, `platforms/macos/Bridge.zig`,
`platforms/macos/zlktr.h`, `platforms/macos/App/`, `platforms/posix/Network.zig`.

A shell is what a person sees on one platform. It holds no rule of the application: every decision is
in `src/app`, so two shells cannot behave differently, and a new platform is a shell and nothing more.

There are two. The headless shell is Zig, and with `src/main.zig` is a whole program. The macOS shell
is a Swift program in an Xcode project, which links the application as a library.

## Implements

What each part of the window shows, and what each control posts, is in the
[map](../mapping/README.md). Here:

| | |
|---|---|
| spec:system/standby#kept-awake "A desktop with a window keeps its computer from sleeping by itself while anything is connected to it, and no longer" | [staying awake](#staying-awake) |
| spec:link/who-talks#stop-serving | the program's end, and the headless shell's |

## Interfaces

### The contract

Whoever starts the application gives it a `Host`, starts its writer, and stops it when the person is
done: `src/main.zig` for the headless shell, `platforms/macos/Bridge.zig` for the macOS program.

| `Host` member | Answers | State |
|---|---|---|
| `wake()` | "something was published or said": callable from any task, returns at once; the shell reads on its own thread | built |
| `data` | the directory the application's own files are kept in | built |
| `network` | the networks this computer is on now; discovery's sockets and interface facts for the one chosen; the options of an accepted connection; a TCP listener that refuses a port another server holds (`platforms/posix`) | built |
| `volumes` | drives appearing and leaving, as messages to the writer | proposed, with drives |
| `lower` | the thread it is called on is put below the others, for good | proposed, with [the analysis pass](analysis.md) |
| `volumeOf` | which volume an open file or folder is on, and whether it is the one the computer starts from | proposed, with the analysis pass |
| `secrets` | a named secret stored for this device only | proposed, with sign-in |

A member is added with its first caller, never before.

| A shell may | A shell may not |
|---|---|
| call `App.post` with a command | change, cache as truth, or derive application state |
| read a published section and take events when woken, and show them | call anything in `src/app` that waits |
| keep what is only presentation: a column's width, which row is selected, a window's place | decide what a command means, or whether it is allowed: it posts, and shows what is said |
| ask its platform for a folder, a file or a permission, and post the answer | open a library, a socket or an audio file itself |

### The headless shell

It reads [commands](application.md#commands) as lines on standard input, each ended by `\n` or
`\r\n`, and writes what the application publishes and says as lines on standard output. It has no
flags and decides nothing.

| Line written | |
|---|---|
| `event N TEXT` | each event, in order |
| `this uid=… name="…" port=… interface=… address=… discovery=… pairing=yes\|no` | when the section moves |
| `unkept TEXT` | after `this`, while what is set is not kept: why |
| `share library=… connections=…` | |
| `roots N`, then `root UID name="…" standing=opening\|served\|away files=… scanning=yes\|no folder="…"` each | |
| `files N sort=… down=yes\|no first=…`, then `file title="…" artist="…" album="…" tempo=… rating=… length_ms=… format=… rate=… bits=… refused=… file="…" folder="…"` each | rows once `rows` asked for some; 0 and `none` where the file does not say |
| `devices N`, then `device UID kind=… name="…" address=…:… heard=yes\|no paired=yes\|no` each | |
| `networks N`, then `network NAME address=…` each | |
| `refused LINE: WHY` | a line that is no command, or one the application could not take |

### The macOS shell

A Swift program, SwiftUI, in the Xcode project `platforms/macos/ZLKTR.xcodeproj`. The build, its
settings and signing are in [development.md](../development.md).

| File | Is |
|---|---|
| `zlktr.h` | the library's C declarations: the application's life, commands, sections, events |
| `Bridge.zig` | the library: the application started and stopped for the program, and each section copied out |
| `App/ZLKTRApp.swift` | the program's entry, its one window, and the application's life tied to the program's |
| `App/Engine.swift` | the library as the views see it: the sections last read, the activity, `post`; and idle sleep held off while there are connections |
| `App/Sections.swift` | each section as a Swift value, made from the header's struct |
| `App/ContentView.swift`, `App/TracksView.swift` | the window's views |
| `Tests/` | the program's tests |

| Topic | |
|---|---|
| The library | `zl_open(directory, loopback, wake)` makes the application's own `std.Io` and allocator, opens its files' directory, and starts the writer; `zl_close()` cancels it, which withdraws the announcement, closes connections and ends every task before the call returns. One application a process: the functions take no context, and a second `zl_open` is refused in words |
| Commands and state | plain C functions. Swift posts a command as its line of text, the same line the headless shell reads, and is given why if it was not taken; it copies each section out and takes each event. Swift names nothing of Core's or of `src/app` |
| The header is checked, not trusted | the Zig build translates `zlktr.h`; `Bridge.zig` fills the header's own structs and compares, at compile time, every function it exports with the header's declaration of it. A wrong argument is a build failure; so is a size in the header that differs from the application's |
| A new section | its value in `src/app/State.zig`, its struct and reader in `zlktr.h`, the copy in `Bridge.zig`, its Swift value in `Sections.swift`. An optional crosses as a value and a flag, text as bytes and a length, a uid as Core's text of it, always sixteen digits |

## Behaviour

### Of the headless shell

| Behaviour | |
|---|---|
| Its files | the directory the environment's `ZLKTR_DATA` names, made if it is not there. With none named the process says so and exits 2 |
| Ending | a `quit` line, or SIGINT or SIGTERM, whether or not its input is still open: what was said before it is written, what is said while the application stops may not be, and the status is 0. An application that has not stopped after 5 s is not waited for longer: standard error says what it was at, and the status is 1. The end of the input does not end it: a script may say what it wants and leave the application serving |
| What it serves and announces at the start | what `desktop.conf` in that directory holds, so a check writes that file and starts the process. The file needs a `uid` line, sixteen hexadecimal digits: one without it is not read ([kept files](kept-files.md)) |
| The log | the process's standard error: the trace's lines |

It is for checks that need a real process and a real network, and for Linux, which has no window
here. And it holds the contract honest: whatever a window can ask, a line can.

### Of the macOS shell

| | |
|---|---|
| The wake | the library calls `wake` from any thread; the program queues one read on the main queue, and a wake that finds one waiting adds nothing. The read copies the six sections and takes the events; a section that met a write keeps what was read before and is read again at once |
| Views | SwiftUI, drawn from the `Engine`, which is observed: a view is drawn again when what it read changes. The table of tracks is AppKit's `NSTableView`, which asks for the rows it draws and no others: the program asks the application for the window those are in, with as many rows before them as after, and draws a row empty until it is there. The columns' widths and order are kept by the system |
| A field being typed in | is not overwritten by what is published until the person is done with it. Return posts what was typed when it differs from what is published, each time it is pressed. Leaving the field posts it too, unless that text was posted already, and the field then shows what is published |
| Controls | every command's control is always offered but those of `port` and `trace`, which have none, and the application says when it cannot be done. `Pair…` waits for a row to be selected and for no pairing under way, which are the command's own arguments |
| Quitting | the program's end stops the application first, in order, and waits for it up to 5 s; then standard error says what was still waited for, and the program ends, an announcement not yet withdrawn left to expire |
| Its files | `~/Library/Application Support/ZLKTR`, or the directory the environment's `ZLKTR_DATA` names, as for the headless shell |
| The log | the process's standard error: the trace's lines |

The window has two parts, This Computer and Tracks, and opens at the one last shown. This Computer
has three panes one above another, each with a divider to move: this computer, which scrolls since
the folders are as many as a person adds, the devices, and the activity.

### Staying awake

While a player is connected the program holds an activity (`ProcessInfo.beginActivity`) against idle
sleep and App Nap. It is a connection that counts and not an open file: a player with its tracks
loaded may have none open, and its next load would find the computer asleep. One that proves no key,
and one whose peer vanished, are soon [let go](serving.md#limits-and-budgets). The display may sleep.
A lid closed, a person's own Sleep and an empty battery are the system's.

### Awake for a link, and not for a request

Proposed: with [requests that wait for a click](tied-drives.md#places-and-times) the activity is held
for a connection that has a grant and for no other. One that only asks may wait for hours.

## Limits and budgets

| | |
|---|---|
| The end waited for | 5 s, by either shell ([the end](application.md#the-end)) |
| One application a process | the library's functions take no context, and a second `zl_open` is refused in words |
| A wake | returns at once. One that finds a read waiting adds nothing |

## How it is checked

`zig build test`: `platforms/headless/Shell.zig`, `platforms/macos/Bridge.zig` and, on macOS and
without `-Dshell=headless`, the Xcode project's own
([development.md](../development.md#xcodes-tests)). GitHub runs them on macOS and Linux. The
umbrella's `tools/test desktop-deck` runs the headless program as a process, and ends it by SIGTERM.

| Not shown | |
|---|---|
| The window's drawing, but for the table of tracks | for the rest the tests stop at the `Engine` |
| The macOS program's own start: which folder it chooses, `ZLKTR_DATA`, the alert when the application cannot start | looked at by a person on 2026-12-24 |
| That a Mac left idle stays awake, that App Nap is held off, and what the window says of it | looked at by nobody |
| The headless program ended by SIGINT, its status after `quit`, and that what was said last is written then | |
| The uid of the headless `device` line | |
| The headless shell against a unit | it has been run against the player's own programs, on Linux. The window has been used against a unit by a person, who paired and loaded tracks |

## Open

| Open | Settled by |
|---|---|
| The port has no field in the window, and the trace no control | each is a feature to come |
| A folder dropped on the window is not taken | the same |
| Accessibility labels and keyboard paths for every control | the same |
| The headless shell listens on every interface, as the application does: nothing lets a check keep it to the loopback | a check that needs it |
| A shell with windows for Linux or Windows | none is planned |
