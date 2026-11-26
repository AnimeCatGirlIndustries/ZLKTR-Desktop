# Platforms and the portable core

Draft 1, proposed. How this project is laid out so that macOS comes first and the next
targets cost a shell each. Adapted from RAMBO, read at
`/Volumes/Primary MK1/Projects/RAMBO` (commit 6721021, 2026-09-04, the newer of the two
copies on this machine; `~/Projects/RAMBO` stops at 2026-08-15).

## What RAMBO does, and what is taken

| RAMBO | Taken | Changed |
|---|---|---|
| The portable core is `src/`; each OS has one entry point under `platforms/<os>/`; the core never imports a platform | yes | |
| The OS is passed in: the core gets a `std.Io` and an environment lookup from the host and never reads a clock, a file or a variable itself | yes: the core takes `std.Io`, an allocator, and a `Host` value for what `std.Io` does not cover (the application's data directory, volumes appearing and leaving, reopening a folder the user granted) | |
| Outputs are small vtables in the manner of `std.mem.Allocator`; renderers are compile-time duck types | yes, for `Host` | no renderer in the core at all |
| One owner of the core, fed by typed mailboxes on `std.Io.Queue`; the UI thread posts commands and reads published state | yes: xzii's rule too (one tagged union a queue) | a handful of mailboxes, not twenty |
| The host resolves configuration once; nothing below it touches the file system | yes | |
| `build/` split into one file a concern | yes | no native application exists yet, so there is no option for one |
| The platform is chosen from the **build host** | no | chosen from the target (`target.result.os.tag`), so any host cross-builds the core and the command-line program for every target |
| macOS is a Zig static library linked by a hand-kept Xcode project; the C header is written by hand and checked by name only | no | `zig build` makes the whole application bundle; if a Swift shell is chosen, the build calls `swiftc` and the header is generated from the Zig exports |
| Each build variant makes its own copy of the core modules at a forced optimisation level | no | one module instance a build |
| Linux and Windows entry points duplicate each other | no | what two shells share lives above the core in one module |

## Layout

```
build.zig                 targets and steps only
build/                    one file a concern: options, modules, macos, tests
src/
  app/                    the desktop's engine: no OS, no UI
    scan/                   walking roots, the scanner's jobs
    sync/                   driving a sync: matching, merge, sending files
    jobs/                   scan, transfer, verify: bounded, cancellable, reporting
    App.zig                 the one owner: commands in, published state out
  host/                   the Host interface and what every desktop shell shares
  cli/                    `zlktr`: scan, sync, serve, query. Every target, no window
platforms/
  macos/                  the application's entry point and its Host
  linux/  windows/        later
docs/

../zlktr-core/            the shared library, its own repository (decided): imported by this
                          project and by zlktr-xz (xzii, when it migrates); found by path
                          today (build/core.zig), pinned by hash later
  model/                  the types and pure functions
  ninep/                  the 9P codec, pairing, and the client and server machines over
                          whole messages
  rt/
  tags.zig, audio_key.zig tag readers; the audio key
```

That is core's layout as it stands (2026-11-22); its own README is the authority. The type
layer links no C. SQLite, the schema's code and the browser's queries will be a separate
module of core. The analysis file's codec is held (core O10) and is not in core yet.

| Layer | May import | Knows the OS |
|---|---|---|
| `zlktr-core` | `std`; its SQLite module links SQLite | no, and no I/O of its own: it is handed bytes, a database handle and an allocator |
| `app` | `zlktr-core`, `std` | no: through `std.Io` and `Host` only |
| `host`, `cli` | `app` | through `std` only |
| `platforms/<os>` | everything | yes: the only place `builtin.os.tag` and a framework appear |

The deck is, to this layering, one more program over `zlktr-core`, supplying its ring
where the desktop supplies `std.Io`. That seam is the one hard part: the deck's threads
wait on `io_uring` directly and never allocate on a hot path, so `zlktr-core` is the parts
that are pure (codecs, the query builder, the 9P state machine over whole messages) with
the I/O left to each side. It starts with what is the library's and stable; the engine's
types the deck's threads read every block (`points`, `grid`, the settings table) join it
when they stop moving ([model.md](model.md#what-goes-in-what-stays-out)).

## Build steps

| Step | Makes |
|---|---|
| `zig build` | the command-line program for the host |
| `zig build app` | the application for the target OS (macOS: `zlktr.app`) |
| `zig build test` | `app` tests on the host, and `zlktr-core`'s through its own build; no window, no network beyond loopback |
| in `zlktr-core`: `zig build test` | its tests on the host, and a build for `arm-linux-musleabihf` in the default set, so a change that breaks the deck's build fails there |
| `zig build check-schema` | loads `docs/spec/schema.sql` and the browser's queries, and fails on one that does not run along an index |

## Dependencies

| Dependency | For | Linked |
|---|---|---|
| SQLite (the amalgamation, 3.54.1) | the database | statically, built from source by the Zig toolchain, the same version on the desktop and the deck. Not the system's: macOS ships its own build with its own options, and one database is opened by both programs |
| nothing else, in the core | 9P, mDNS, tag reading and FLAC are our own Zig, as in xzii. Between devices: no HTTP and no JSON | |
| an HTTPS and WebSocket client, in the desktop above the core | reaching zlktr.com: linking, sign-in, sync of library objects, the tunnel for visits | Zig's `std` client (HTTP/1.1, TLS 1.3), not exercised yet at 0.17.1. Toward the server the bodies are JSON (Colin, by way of zlktr-server, 2026-11-22). 9P inside the tunnel is unchanged |

## The first platform: macOS

| Topic | |
|---|---|
| Version | Zig 0.17.1, the version this tree and xzii declare. (RAMBO is on 0.16.0, so its `std.Io` code is a pattern to follow, not source to copy.) |
| A drive on macOS | Finder and Spotlight write `.Spotlight-V100`, `.fseventsd`, `.Trashes` and `._*` files onto exFAT. The scanner skips them; the application marks a library drive not to be indexed. The deck ignores what it does not know |
| File names | macOS hands back names in whatever form they were written, and compares them normalisation-insensitively; Linux compares bytes. Core stores a path as bytes, never normalised, until O26's test on the unit (names with accents and Japanese written on macOS, opened on the deck) fixes the rule. Until then the desktop writes names to a drive as it found them |
| Secrets | the sign-in's refresh token and each library's private signing key, behind `Host`: on macOS the data protection keychain, items accessible after first unlock, this device only, not synchronised, so a migrated or restored Mac does not carry them and is linked again instead of revoked as cloned. Needs the application signed with a team identity and a keychain access group shared with the command-line program. Proposed, not decided |
| Folder access | a sandboxed application keeps a security-scoped bookmark to each folder the user added: `root.host_ref`. Outside the sandbox it is unused. Whether to sandbox is open |
| Volumes | appearing and leaving come from the host (`Host.volumes`), as a stream of events into the core's mailbox |

## Gaps

| Gap |
|---|
| The user interface's toolkit is not chosen: [findings](../findings.md#decisions-for-colin), D3. Nothing above depends on it; the core and the command-line program come first either way |
| How much of `zlktr-core` the deck can take as it is, against its rules for hot paths and its ring, is unproven until the first piece (the schema and its queries) is built for both |
| `std.Io` at 0.17.1: its networking and file-watching were not exercised here |
| Signing, notarising and updating the macOS application. Needed sooner than the window: the keychain above requires a team identity |
| The venue's desktop, always on and unattended: a user keychain is locked after a reboot until someone logs in, so it needs automatic login or its secrets in the System keychain under a daemon |
