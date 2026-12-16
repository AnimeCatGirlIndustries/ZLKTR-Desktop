# The plan

The order of work and the only statement of what is built. A step is done when the thing
in "Shows it works" has been seen; a passing test is not a run on the unit.

## Steps

| | Step | Makes | Removes | Shows it works | Waits on | State |
|---|---|---|---|---|---|---|
| 1 | The documents | this set | the earlier specs, the streaming set, the findings; `test/discovery-peer.zig` and `tools/check-discovery-peer.py`, which named a file deleted earlier | `zig build test` | | done |
| 2 | The application, headless | `src/main.zig`; `App`, `Command`, `State`, `Host`, `Store` over the network code; `platforms/headless`; the uid kept; devices heard published; this computer's code issued on request; pairing with a device heard or at an address; a device's tree listed and fetched | `src/cli`; `FakeDeck` as shipped code (the tests keep a controller of their own); every printed line of the network's, now a report | the tests, driving commands and reading sections and events ([spec/app.md](spec/app.md), [spec/shell.md](spec/shell.md)) | | done. Run as two processes on loopback: pairing, the return by key, list, fetch, the port's refusal, a signal's stop. The headless shell itself has not been run on a network or against a controller, nor `tools/check-discovery.py` |
| 3 | The macOS shell | `platforms/macos`; `build/macos.zig`; `ZLKTR.app` with one window: this computer, the share, the pairing code, the devices, the activity; `core.lock` | | `zlktr --smoke`; the bridge's type check; both architectures build; **a person uses the window; on the unit, a controller on `zlktr-xz`'s main pairs with the application, connects back, browses and plays from it** | 2; a sitting at the unit | done. Built and smoke-run on both architectures; core pinned by `core.lock`; the network to announce on chosen from a menu. On the unit, 2026-12-12, `cc91b0e` against the controller's `8a878cf`: the system asked for the local-network permission, the application paired with the controller, and files were read from it; no number was taken ([spec/net.md](spec/net.md)) |
| 4 | Roots and the scan | `src/app/library`: roots, the scan job reading each file through core (header, audio key, texts, Serato's data), the files table in memory; roots served to a controller; folders dropped on the window | the single shared folder | a real folder of several thousand files scanned and cancelled; the table scrolls while a scan runs; a controller plays from a root | 3 | next |
| 5 | Signing | a Developer ID build, hardened, notarised | | a signed bundle announces and serves on a second computer | a team identity | |
| 6 | The local library | this build's `zlktr_library` (threads and the write-ahead log on); a service thread a library; import; the tracks table over `page`; lists | the files table in memory | 43,669 tracks imported and browsed by every sort; a second scan changes nothing | core's L2, L6, L7, L11, L12, L14; the track store (L17), where it changes the tables | |
| 7 | Drives | volumes; a drive's library opened; a list synced to a drive mounted here; eject | | a list synced to a drive is opened and played by a controller with no further work | 6; core's L4, L5, L9; core's file-name test on the unit | |
| 8 | A controller's drive from here | the deck view served; the same sync to a drive that is in a controller; a snapshot of that drive; a track loaded onto a deck through the controller's `/dev`-like tree | | a list synced over the network gives the drive the mounted sync gives; a set played on the unit appears here; a track sent while a deck plays, with nothing starved | 7; core's client writes, sync records and tree, with the `/dev`-like tree's design; `zlktr-xz`'s served tree | |
| 9 | Playback | `src/render`; `Host.output`; a loader; one track auditioned | | a track plays here and sounds as it does on the unit; a scan and a sync running meanwhile cost no underrun | the decision on the block and the arena. Core's decoders, conversion and waveforms are there | |
| 10 | The account | sign-in by a code shown here; secrets; the library's objects pushed and pulled | | a second computer signed in holds the same library | 5; 6; `zlktr-server` | |
| 11 | A deck here | the controller's deck model and screen run in a window | | the same inputs give the same frames and the same picture as the emulator | 9. The deck's step, state and commands are in core (`deck`), with its cues, loops and slip; so are its `draw`, `scene`, `jog` and `control` | |

Steps 4 and 5 wait on nothing in another project and may go in either order. Steps 6
onward are ordered by what they wait on, not by the desktop's choice.

## Picking it up

Step 4 is next and nothing of it is written. Its design is [spec/library.md](spec/library.md),
"Roots" and "The scan"; what it reads a file with is all in core at the commit `core.lock`
names.

| Order | Piece | Where |
|---|---|---|
| 1 | Roots in place of the one shared folder: `root` commands, the store's list, each root served under `lib/<library>/audio/<root>/` | `src/app/Command.zig`, `Store.zig`, `net/Serve.zig`'s tree |
| 2 | The scan as a task the owner starts: the walk, one file open at a time, core's header, audio key, `tags.texts` and Serato's data, one `Scanned` a file to the owner, cancellable | `src/app/library/`, new |
| 3 | The files table as a published window: the shell says which rows it shows, the owner publishes that slice, sorted by core's sort key | `src/app/State.zig`; [spec/app.md](spec/app.md), Open |
| 4 | The window: a table for it, a folder dropped on it posts the command | `platforms/macos/main.m` |

Smaller things left from steps 2 and 3, each in its spec's Open list: the window has no
field for the port; nothing holds off idle sleep while a controller plays from this
computer; no command lets a pairing key go; the headless shell and `tools/check-discovery.py`
have not been run on a network; the run against the unit took no numbers; this computer
serves no `ctl`, so a play made from it is not kept; discovery and serving are IPv4 only.

## What step 2 and 3 keep working

The one thing another project depends on is the wire: a controller pairs with this
computer, finds it by its announcement, resumes into its server and reads
`lib/<library>/audio`. Nothing in `zlktr-xz` or core runs or imports a desktop file. A
person opens `ZLKTR.app` for a sitting at the unit, or starts the headless shell by hand
(`ZLKTR_DATA=DIR zlktr`, then `share`, `announce` and `pair` as lines).

Procedures outside this repository used the command-line program. Each has its
replacement in the headless shell, and its owner is told the new command:

| Used for | By | Now |
|---|---|---|
| Serving a folder, announced, paired with a controller | a sitting at the unit (`zlktr-xz` `docs/unit.md`) | the headless shell's `share`, `announce`, `pair`; the window from step 3 |
| A pairing code known before connecting | core's 9P checks; `tools/check-discovery.py` | not carried: `show_code` issues one on request and an event gives its digits, which a script reads. In this repository's own tests the code's random bits are the test's |
| Pairing with a device, listing a path, reading a file | core's 9P checks against a controller and against this computer's own server | `pair`, `list`, `fetch` |
| What happened, a line an event; each message's type and size | a run's record | the `events` section, and `trace` |

## Asked of other projects

What is still owed. What has arrived: a track's text from its tags, the decoders, the
conversion, the waveforms, a directory's page, the jog, the controls' meaning, drawing, the
screen as data, and the deck's model (its step, state and commands, with cues, loops and
slip) are all in core at the commit `core.lock` names.

| Of | What | For step |
|---|---|---|
| core's library plan | the tables settled (its C1, C3, C6); the statements, the service, import and the scan's reconciliation (L2, L6, L7, L11, L12) | 6 |
| core's library plan | the service's ops: [spec/library.md](spec/library.md)'s table is the desktop's draft | 6 |
| core's library plan | SQLite tested there with threads and the write-ahead log on (L14) | 6 |
| core | an MP3's audio region, so an MP3 has a key (its C5) | 6 |
| core, `zlktr-xz` | a decision on the block and the arena | 9, 11 |
| core, with the desktop and `zlktr-xz` | the track store (proposed there: L17); the `/dev`-like tree's files; one name for a snapshot | 6, 8 |
| core's 9P plan and library plan | a play written back to the library it was played from: the `played` command on `ctl`, and the one write path it uses (L15) | 6; refused or kept in the file's tag before then ([spec/net.md](spec/net.md)) |
| core, `zlktr-xz` | the measured run of a controller on the sealed link against this computer (core's 9P plan, H5): the first run paired and read files, and measured nothing | 3 |
| core | `third_party` and the schema's file in its package's paths, if the desktop is ever to take it by hash | 6 |

## Undecided

What the plan takes until told otherwise.

| | Question | The plan takes | Otherwise |
|---|---|---|---|
| U1 | The toolkit | AppKit in Objective-C, compiled by Zig | Swift needs `swiftc` in the build and a bridging header; one drawn interface on every platform gives up native tables, drag and drop and accessibility |
| U2 | A shell with no window, and how much of the command-line program's use it carries | it exists, for checks that need a real process and for targets with no shell of their own; it carries what a controller's run against this computer needs: serving, announcing, pairing, a code shown on request, a device listed and a file fetched, and events as lines. A code fixed in advance is not carried | without it those runs start the bundle, and a target with no shell runs nothing. What it carries is the application's own commands and nothing besides; the window gets the same ones |
| U3 | This computer's uid | drawn once and kept | drawn at each start, as today: every restart is a new device to a controller and to the server |
| U4 | This computer's pairing code | issued only when a person asks | issued whenever an unknown device asks, as today |
| U5 | The sandbox | off | on: a stored permission a root, entitlements, and a team identity sooner |
| U6 | The name and identifier | `ZLKTR.app`, `com.zlktr.desktop` | |
| U7 | A files table before the database (step 4) | built, in memory, and replaced at step 6 | nothing is shown of a root until core's tables are settled |
| U8 | A DJ's own labels on tracks; how a session with no date is dated; the merge rules | as core's specs propose them | each touches a table |
| U9 | The first player | one track auditioned, no deck model | the deck model from the start, which waits on more of core |

## The repository

| | State |
|---|---|
| Where work continues | in the ZLKTR umbrella repository, as its `zlktr-desktop` submodule; the standalone checkout is retired |
| Publishing | the public repository's `main` is the project's `main`: a change that has passed its checks is pushed (never force), and the umbrella's pointer is then moved to the pushed commit |
| License | none chosen. Until the owner picks one, the public repository's code is all rights reserved |
| History | commits from before the native application's documents hold documents, since deleted, that named local disk paths and one internal agent-session identifier. No key, certificate, log, capture or unit identity is in any commit. The owner knows; history is not rewritten, since a rewrite changes every commit other repositories name |
| A retired agent worktree | the standalone checkout keeps one agent worktree, whose branch is at `main` with nothing of its own. Once its session has ended: `git worktree list` to find it, then `git worktree remove <path>` and `git branch -d <branch>` |
