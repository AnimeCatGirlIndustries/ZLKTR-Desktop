# Shells and the host

A shell is what a person sees on one platform. It holds no rule of the application: every
decision is in `src/app`, so two shells cannot behave differently and a new platform is a
shell and nothing more.

There are two. The headless shell is Zig, and with `src/main.zig` is a whole program. The
macOS shell is a Swift program in an Xcode project, which links the application as a
library.

Source: `src/app/Host.zig`, `platforms/headless/`, `platforms/macos/`, `platforms/posix/`,
`build/macos.zig`.

## The contract

Whoever starts the application gives it a `Host`, starts its owner, and stops the owner
when the person is done: `src/main.zig` for the headless shell, `platforms/macos/Bridge.zig`
for the macOS program.

| `Host` member | Answers | State |
|---|---|---|
| `wake()` | "something was published or said": callable from any task, returns at once; the shell reads on its own thread | built |
| `data` | the directory the application's own files are kept in | built |
| `network` | the networks this computer is on now; discovery's sockets and interface facts for the one chosen; the options of an accepted connection; a TCP listener that refuses a port another server holds (`platforms/posix`) | built |
| `awake(hold)` | hold off idle sleep while a controller plays from this computer | not built |
| `volumes` | drives appearing and leaving, as messages to the owner | with drives |
| `secrets` | a named secret stored for this device only | with sign-in |
| `output` | the audio device ([audio.md](audio.md)) | with playback |

A member is added with its first caller, never before.

| A shell may | A shell may not |
|---|---|
| call `App.post` with a command | change, cache as truth, or derive application state |
| read a published section and take events when woken, and show them | call anything in `src/app` that waits |
| keep what is only presentation: a column's width, which row is selected, a window's place | decide what a command means, or whether it is allowed: it posts, and shows what is said |
| ask its platform for a folder, a file or a permission, and post the answer | open a library, a socket or an audio file itself |

## Which shell a target gets

| Target | Shell | Made |
|---|---|---|
| macOS | `platforms/macos` | `zig-out/ZLKTR.app`, by Xcode |
| macOS, with `-Dshell=headless` | `platforms/headless` | `zig-out/bin/zlktr` |
| every other target | `platforms/headless` | `zig-out/bin/zlktr` |

The choice is by `target.result.os.tag`, never the build host. The macOS program is built
on macOS alone: Xcode makes it.

## The headless shell

`platforms/headless/Shell.zig`, Zig only. It reads commands as lines on standard input, in
the words of [app.md](app.md)'s command table, each ended by `\n` or `\r\n`, and writes what the application publishes
and says as lines on standard output. It has no flags and decides nothing.

| Line written | |
|---|---|
| `event N TEXT` | each event, in order |
| `this uid=… name="…" port=… interface=… address=… discovery=…` | when the section moves |
| `unkept TEXT` | after `this`, while nothing set is kept in this run: why |
| `share library=… connections=…` | |
| `roots N`, then `root UID name="…" standing=opening\|served\|away files=… scanning=yes\|no folder="…"` each | |
| `files N sort=… down=yes\|no first=…`, then `file title="…" artist="…" album="…" tempo=… rating=… length_ms=… format=… rate=… bits=… refused=… file="…" folder="…"` each | rows once `rows` asked for some; 0 and `none` where the file does not say |
| `devices N`, then `device UID kind=… name="…" address=…:… heard=yes\|no paired=yes\|no` each | |
| `networks N`, then `network NAME address=…` each | |
| `pairing code=… seconds=… tries=… outward=yes\|no`, or `pairing none outward=…` | |
| `refused LINE: WHY` | a line that is no command, or one the application could not take |

| Behaviour | |
|---|---|
| Its files | the directory the environment's `ZLKTR_DATA` names, made if it is not there. With none named the process says so and exits 2 |
| Ending | a `quit` line, or SIGINT or SIGTERM, whether or not its input is still open: what was said before it is written, what is said while the application stops may not be, and the status is 0. An application that has not stopped after 5 s is not waited for longer: standard error says what it was at, and the status is 1. The end of the input does not end it: a script may say what it wants and leave the application serving |
| What it serves and announces at the start | what `desktop.conf` in that directory holds, so a check writes that file and starts the process. The file needs a `uid` line, sixteen hexadecimal digits: one without it is not read ([app.md](app.md#what-is-kept-between-runs)) |
| The log | the process's standard error: the trace's lines |

| It is for | |
|---|---|
| Checks that need a real process and a real network | a controller run against this computer with nobody at a window |
| A target with no shell of its own | the application runs there with nothing written for it |
| Holding the contract honest | whatever a window can ask, a line can |

## The macOS shell

A Swift program, SwiftUI, in the Xcode project `platforms/macos/ZLKTR.xcodeproj`. The build,
the settings and signing are in [macos.md](macos.md).

| File | Is |
|---|---|
| `zlktr.h` | the library's C declarations: the application's life, commands, sections, events |
| `Bridge.zig` | the library: the application started and stopped for the program, and each section copied out |
| `App/ZLKTRApp.swift` | the program's entry, its one window, and the application's life tied to the program's |
| `App/Engine.swift` | the library as the views see it: the sections last read, the activity, `post` |
| `App/Sections.swift` | each section as a Swift value, made from the header's struct |
| `App/ContentView.swift`, `App/TracksView.swift` | the window's views |
| `Tests/` | the program's tests |

| Topic | |
|---|---|
| The library | `zl_open(directory, loopback, wake)` makes the application's own `std.Io` and allocator, opens its files' directory, and starts the owner; `zl_close()` cancels the owner, which withdraws the announcement, closes connections and ends every task before the call returns. One application a process: the functions take no context, and a second `zl_open` is refused in words |
| Commands and state | plain C functions. Swift posts a command as its line of text, the same line the headless shell reads, and is given why if it was not taken; it copies each section out and takes each event. Swift names nothing of Core's or of `src/app` |
| The header is checked, not trusted | the Zig build translates `zlktr.h`; `Bridge.zig` fills the header's own structs and compares, at compile time, every function it exports with the header's declaration of it. A wrong argument is a build failure; so is a size in the header that differs from the application's |
| A new section | its value in `src/app/State.zig`, its struct and reader in `zlktr.h`, the copy in `Bridge.zig`, its Swift value in `Sections.swift`. An optional crosses as a value and a flag, text as bytes and a length, a uid as Core's text of it, always sixteen digits |
| The wake | the library calls `wake` from any thread; the program queues one read on the main queue, and a wake that finds one waiting adds nothing. The read copies the seven sections and takes the events; a section that met a write keeps what was read before and is read again at once |
| Views | SwiftUI, drawn from the `Engine`, which is observed: a view is drawn again when what it read changes. The table of tracks is AppKit's `NSTableView`, which asks for the rows it draws and no others: the program asks the application for the window those are in, with as many rows before them as after, and draws a row empty until it is there |
| A field being typed in | is not overwritten by what is published until the person is done with it. Return posts what was typed when it differs from what is published, each time it is pressed. Leaving the field posts it too, unless that text was posted already, and the field then shows what is published |
| Controls | every command's control is always offered, and the application says when it cannot be done. `Pair…` alone waits for a row that has an address and for no pairing under way, which are the command's own arguments |
| Quitting | the program's end stops the application first, in order, and waits for it up to 5 s; then standard error says what was still waited for, and the program ends, an announcement not yet withdrawn left to expire |
| Its files | `~/Library/Application Support/ZLKTR`, or the directory the environment's `ZLKTR_DATA` names, as for the headless shell |
| The log | the process's standard error: the trace's lines. With `ZLKTR_TRACE` in the environment, whatever it says, the trace is on from the first connection, since the window has no control for it: `open --env ZLKTR_TRACE=1 --stderr FILE ZLKTR.app`, with a FILE that is not there yet |

The window has two parts, This Computer and Tracks, and opens at the one last shown. This
Computer has three panes one above another, each with a divider to move: this computer, which
scrolls since the folders are as many as a person adds, the devices, and the activity.

| Part | Shows | Posts |
|---|---|---|
| Settings | nothing, or why what is set is not kept in this run ([app.md](app.md#what-is-kept-between-runs)) | |
| Name | this computer's name | `name` |
| Folders | each folder added: the name it is served under, its path, "Not connected" while it is away, how many audio files are known of it, and "Scanning" while it is | `add`, through the system's folder panel; `remove`, for the folder's row |
| Announce on | a menu: not announced, and each network found, by its interface's name and address; the one chosen selected, and listed as not connected when it is not among those found. Below it, in words: where this computer is served and whether it is announced there, and connections | `announce`, with the name chosen or alone |
| Pairing code | this computer's code with its seconds and tries left | `show_code`, `hide_code` |
| Devices | each device heard or paired: name, kind, address, heard, paired | `pair`, for the row selected, by a sheet that takes the six digits |
| Tracks | how many files are known, and a table of them: the columns of the files section, and "Not Played" with core's word for a file no controller plays, whose row is grey. The columns' widths and order are kept by the system | `scan`, `rescan`, `stop_scan`; `sort`, by a column's head; `rows`, by scrolling |
| Activity | the events as they are said, and each command the application could not take; the last 1000 lines | |

## Tests

| Check | Shows |
|---|---|
| `platforms/headless/Shell.zig`: a line posts its command, what is published is written as lines, a line that is no command is refused, and the shell stops while its input is open | the headless shell's text in and out over an application on loopback, its input a stream that stays open as a terminal's does |
| `platforms/headless/Shell.zig`: why nothing is kept is written after this computer's line, and nothing of it while what is set is kept | the `unkept` line, with a wrong line in the settings and with none |
| `platforms/headless/Shell.zig`: a last line that is too long and has no end is refused, and is the end of the input | the input's end inside a line that is too long is read as its end, and not as a failure |
| `zig build test` compiles the headless program for the host | `src/main.zig` and the shell fit the application |
| `platforms/macos/Bridge.zig`, on macOS | the library opened, asked, read and closed, and opened again with what it kept; a device's uid crosses as Core's text of it; the header's types match |
| `platforms/macos/Tests`, by Xcode, in `zig build test` on macOS | the program's side of the library ([macos.md](macos.md), Checks) |
| `zig build -Dtarget=x86_64-linux-musl`; `-Dshell=headless` | the headless program builds for a target that is not the host |

## Open

| |
|---|
| The Swift window has not been used against the unit. The window it replaced was: the permission asked for, the controller paired with, files read from this computer. The application under it is the same; the first sitting with a controller repeats that |
| One test draws a part of the window, the table of tracks; for the rest they stop at the `Engine` |
| The window has no field for the port: it is set in `desktop.conf` |
| `Host.awake`: nothing holds off idle sleep while a controller plays from this computer |
| The headless shell has been run as a process on loopback only: two instances paired, listed and fetched from each other. It has not been run against a controller (the window has), and no packet it sent on a network has been seen ([net.md](net.md)) |
| No test here ends the process by SIGINT or SIGTERM. The umbrella's `tools/test desktop-deck` ends it by SIGTERM, on Linux |
| The headless shell listens on every interface, as the application does; nothing lets a check keep it to loopback |
| A shell with windows for Linux or Windows |
| Accessibility labels and keyboard paths for every control; drag and drop onto the window |
