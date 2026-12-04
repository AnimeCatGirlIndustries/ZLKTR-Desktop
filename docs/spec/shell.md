# Shells and the host

**Proposed.** Today the only program is `src/cli/main.zig`, and the only platform code is
`platforms/posix` (built) and `platforms/unsupported`. This is what
[plan](../plan.md) step 2 puts in their place.

## Purpose

A shell is what a person sees on one platform. It holds no rule of the application: every
decision is in `src/app`, so two shells cannot behave differently and a new platform is a
shell and nothing more.

## The contract

A shell is a Zig module chosen by the build from the target, with two things in it.

| A shell gives | To | Is |
|---|---|---|
| `Host` | the application | what `std.Io` cannot answer on this platform |
| `run(app) status` | `src/main.zig` | the platform's event loop, on the main thread, until the person quits |

| `Host` member | Answers | Added at |
|---|---|---|
| `wake()` | "something was published": callable from any thread, returns at once; the shell reads on its own thread | step 2 |
| `data` | the directory the application's own files are kept in | step 2 |
| `network` | the interface's facts, the multicast socket, the options of an accepted socket (`platforms/posix`) | step 2 |
| `awake(hold)` | hold off idle sleep while a controller plays from this computer | step 2 |
| `volumes` | drives appearing and leaving, as events to the owner | with drives |
| `secrets` | a named secret stored for this device only | with sign-in |
| `output` | the audio device ([audio.md](audio.md)) | with playback |

A member is added with its first caller, never before.

| A shell may | A shell may not |
|---|---|
| call `App.post` with a command | change, cache as truth, or derive application state |
| read a published section when woken, and draw it | call anything in `src/app` that waits |
| keep what is only presentation: a column's width, which row is selected, a window's place | decide what a command means, or whether it is allowed: it posts, and shows the refusal |
| ask its platform for a folder, a file or a permission, and post the answer | open a library, a socket or an audio file itself |

## Which shell a target gets

| Target | Shell | Selected by |
|---|---|---|
| macOS | `platforms/macos` | `target.result.os.tag`, never the build host |
| any target, when asked | `platforms/headless` | `-Dshell=headless` |
| Linux, Windows | `platforms/headless`, until one with windows exists | the same |

## The macOS shell

AppKit in Objective-C, compiled by Zig's own C compiler; no Xcode project.

```
platforms/macos/
  Shell.zig        Host for macOS and `run`; exports the bridge
  zlktr.h          the bridge's C declarations, both directions
  main.m           NSApplication, the menu bar, the run loop
  Window.m         the window: the source list, the tables, the status line
  Pairing.m        the two sheets: a controller's code typed in; this computer's code shown
  Info.plist       (macos.md)
```

| Topic | |
|---|---|
| Who owns `main` | Zig (`src/main.zig`): it has `std.Io` and the allocator, starts the owner, then calls the shell's `run`, which enters `NSApplication` on the same thread |
| The bridge | plain C functions. Objective-C calls Zig to post a command and to copy a section out; Zig calls one Objective-C function, the wake |
| The wake | queues one block on the main queue; a wake that arrives while one is queued adds nothing. The block reads each section's generation and reloads only the views whose section moved |
| The header is checked, not trusted | the build translates `zlktr.h` and `Shell.zig` compares, at compile time, every exported function's type with the header's declaration of it: a wrong argument is a build failure |
| Views | built in code, no nib. A table is an `NSTableView` whose data source reads rows the shell copied from a published section; a row not yet held draws empty and the range is asked for |
| Text | every string crossing the bridge is UTF-8 bytes with a length, copied on the Objective-C side into an `NSString` |
| Menus | target and action to the window's controller; each enabled state is read from published state |

The first window, at step 2:

| Part | Shows | Posts |
|---|---|---|
| Source list | This Computer; Devices | |
| This Computer | the name; the folder shared; the address and port served; discovery's standing | `name`, `share` (through the platform's folder panel), `announce` |
| Devices | each device heard or paired, with its standing | `pair` (a sheet takes the six digits), `forget` |
| Pairing code | this computer's code, its seconds and tries left | `show_code`, `hide_code` |
| Status line | connections served; the last refusal in plain words | |

## The headless shell

`platforms/headless/Shell.zig`, Zig only. It reads commands as lines of text on standard
input, in the words of [app.md](app.md)'s command table, and writes each section as a line
when it changes. Its `Host` keeps its files in a directory named by `ZLKTR_DATA`.

| It is for | |
|---|---|
| Checks that need a real process and a real network | the packet check `tools/check-discovery.py`; a controller run against this computer with nobody at a window |
| A target with no shell of its own | the application runs there with nothing written for it |
| Holding the contract honest | whatever a window can ask, a line can |

It has no flags and no behaviour of its own, and is not a second program: the commands it
reads are the application's, parsed by `Command.zig`, and each event is written as one
line, so a run's record is its output.

A controller's run against this computer needs of it, and it gives: a folder served and
stopped, with a line for the address and port really listened on; pairing outward with
the digits a controller shows, and that key offered when the controller connects back;
this computer's code shown on request; a device's directory listed and a file read whole
and checked; and, with `trace`, each message's type and size.

## Tests

| Check | Shows |
|---|---|
| `zig build test`, the bridge's types | every function in `zlktr.h` matches its export |
| `zig build test`, the headless shell over pipes | a command line posts the command; a published section is written |
| `zig build`, on macOS | the Objective-C compiles with warnings as errors and the bundle is made |
| `zlktr --smoke` | the bundle starts, builds its window without showing it, reads every section once and exits 0 |

## Open

| |
|---|
| All of it |
| A shell with windows for Linux or Windows |
| Accessibility labels and keyboard paths for every control |
| Drag and drop of files and folders onto the window (with roots, [library.md](library.md)) |
