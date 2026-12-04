# Shells and the host

A shell is what a person sees on one platform. It holds no rule of the application: every
decision is in `src/app`, so two shells cannot behave differently and a new platform is a
shell and nothing more.

Source: `src/app/Host.zig`, `platforms/headless/`, `platforms/posix/`. The macOS shell is
**Proposed** ([plan](../plan.md) step 3).

## The contract

A shell is a Zig module the build chooses from the target and gives `src/main.zig` under
the name `shell`.

| A shell gives | Is |
|---|---|
| `init(process)`, `deinit()` | its own setup from the process: where its files are |
| `host()` | the `Host` the application is made with |
| `run(application) status` | its loop, on the main thread, until the person is done; the process's exit status |
| `explain(error)` | why `init` failed, in words |

| `Host` member | Answers | State |
|---|---|---|
| `wake()` | "something was published or said": callable from any task, returns at once; the shell reads on its own thread | built |
| `data` | the directory the application's own files are kept in | built |
| `network` | discovery's sockets and interface facts for an interface a person named; the options of an accepted connection; a TCP listener that refuses a port another server holds (`platforms/posix`) | built |
| `awake(hold)` | hold off idle sleep while a controller plays from this computer | with the macOS shell |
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

| Target | Shell | State |
|---|---|---|
| every target | `platforms/headless` | built; the only shell |
| macOS | `platforms/macos`, with `-Dshell=headless` for the other | proposed |

The choice is by `target.result.os.tag`, never the build host.

## The headless shell

`platforms/headless/Shell.zig`, Zig only. It reads commands as lines on standard input, in
the words of [app.md](app.md)'s command table, and writes what the application publishes
and says as lines on standard output. It has no flags and decides nothing.

| Line written | |
|---|---|
| `event N TEXT` | each event, in order |
| `this uid=… name="…" port=… interface=… address=… discovery=…` | when the section moves |
| `share folder="…" library=… connections=…`, or `share none connections=…` | |
| `devices N`, then `device UID kind=… name="…" address=…:… heard=yes\|no paired=yes\|no` each | |
| `pairing code=… seconds=… tries=… outward=yes\|no`, or `pairing none outward=…` | |
| `refused LINE: WHY` | a line that is no command, or one the application could not take |

| Behaviour | |
|---|---|
| Its files | the directory the environment's `ZLKTR_DATA` names, made if it is not there. With none named the process says so and exits 2 |
| Ending | a `quit` line, or SIGINT or SIGTERM, whether or not its input is still open: what was said last is written, and the status is 0. The end of the input does not end it: a script may say what it wants and leave the application serving |
| What it serves and announces at the start | what `desktop.conf` in that directory holds, so a check writes that file and starts the process |
| The log | the process's standard error: the trace's lines |

| It is for | |
|---|---|
| Checks that need a real process and a real network | `tools/check-discovery.py`; a controller run against this computer with nobody at a window |
| A target with no shell of its own | the application runs there with nothing written for it |
| Holding the contract honest | whatever a window can ask, a line can |

## The macOS shell

**Proposed.** AppKit in Objective-C, compiled by Zig's own C compiler; no Xcode project.

```
platforms/macos/
  Shell.zig        the contract above for macOS; exports the bridge
  zlktr.h          the bridge's C declarations, both directions
  main.m           NSApplication, the menu bar, the run loop
  Window.m         the window: the source list, the tables, the status line
  Pairing.m        the two sheets: a controller's code typed in; this computer's code shown
  Info.plist       (macos.md)
```

| Topic | |
|---|---|
| The bridge | plain C functions. Objective-C calls Zig to post a command, to copy a section out and to take an event; Zig calls one Objective-C function, the wake |
| The wake | queues one block on the main queue; a wake that arrives while one is queued adds nothing. The block reads each section's generation and reloads only the views whose section moved |
| The header is checked, not trusted | the build translates `zlktr.h` and `Shell.zig` compares, at compile time, every exported function's type with the header's declaration of it: a wrong argument is a build failure |
| Views | built in code, no nib. A table is an `NSTableView` whose data source reads rows the shell copied from a published section |
| Text | every string crossing the bridge is UTF-8 bytes with a length, copied on the Objective-C side into an `NSString` |
| Menus | target and action to the window's controller; each enabled state is read from published state |

The first window:

| Part | Shows | Posts |
|---|---|---|
| Source list | This Computer; Devices | |
| This Computer | the name; the folder shared; the address and port served; discovery's standing | `name`, `share` (through the platform's folder panel), `announce`, `port` |
| Devices | each device heard or paired, with its standing | `pair` (a sheet takes the six digits) |
| Pairing code | this computer's code, its seconds and tries left | `show_code`, `hide_code` |
| Activity | the events, as they are said | |

## Tests

| Check | Shows |
|---|---|
| `platforms/headless/Shell.zig`: a line posts its command, what is published is written as lines, a line that is no command is refused, and the shell stops while its input is open | the headless shell's text in and out over an application on loopback, its input a stream that stays open as a terminal's does |
| `zig build test` compiles the program for the host | `src/main.zig` and the shell fit the application |
| `zig build -Dtarget=x86_64-linux-musl` | the program builds for a target that is not the host |

Proposed, with the macOS shell: the bridge's type check; the Objective-C compiled with
warnings as errors and the bundle made on every build; `zlktr --smoke`, which starts the
bundle, builds its window without showing it, reads every section once and exits 0.

## Open

| |
|---|
| The macOS shell |
| The headless shell has been run as a process on loopback only: two instances paired, listed and fetched from each other. It has not been run on a network or against a controller, and `tools/check-discovery.py`, changed to start it, has not been run since |
| The headless shell listens on every interface, as the application does; nothing lets a check keep it to loopback |
| A shell with windows for Linux or Windows |
| Accessibility labels and keyboard paths for every control; drag and drop onto the window |
