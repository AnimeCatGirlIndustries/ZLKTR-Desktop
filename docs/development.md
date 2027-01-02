# Development

How Desktop is built, signed and tested. The [README](../README.md) has the commands, and what a
build leaves in the checkout. The project's own way of working is the umbrella's
[docs/development/](../../docs/development/README.md).

## Tests

```sh
zig fmt --check src build build.zig platforms
zig build test -Dshell=headless -j2
```

They run on this computer, over the loopback, with generated files and temporary folders. Without
`-Dshell=headless` a Mac runs Xcode's as well, and a window opens on its screen: GitHub runs those on
every push. What each test shows is its name, and what none shows is in each part's
[contract](README.md#contracts). From the umbrella `tools/test desktop-deck` runs the headless
program on Linux against the player's own network and disk threads, each in a container.

### Xcode's tests

| Check | Shows |
|---|---|
| `platforms/macos/Tests`, run by Xcode in `zig build test` | the Swift side over the library. They are of the Debug build, whatever `-Doptimize` says. The step prints Xcode's count and fails when no test ran; what Xcode said is kept in `.zig-cache/xcode/test.log`. For this run the program and its tests are linked without the map to the object files: at a failure XCTest opens those files from inside the program, and on an external drive macOS first asks a person, so the run waited with nothing said. Tests started in Xcode itself keep the map and may still ask |
| The program hosts those tests | Xcode starts the program, which shows its window for the run. The scheme sets `ZLKTR_HOSTS_TESTS`, under which the program starts no application of its own: were it to, every test's own would be refused |

## The macOS build

`build/macos.zig`, `platforms/macos/`.

| Topic | |
|---|---|
| Two halves | Zig builds the application, Core and the bridge as one static library, `libzlktr.a`. The Xcode project `platforms/macos/ZLKTR.xcodeproj` builds the program in Swift, links the library, and makes, signs and tests the bundle |
| One way | `zig build` runs `xcodebuild` on the project's one scheme and installs `ZLKTR.app` under the prefix. The project's first build phase runs `platforms/macos/build-library.sh`, which runs `zig build lib`. So a build started in Xcode and one started by `zig build` are the same build |
| What `zig build` passes on | its own Zig as `ZIG`, a Core checkout it was given with `--fork` as `ZIG_FORK`, and with `-Djobs=N` (at least 1) a bound on Xcode's width: `-jobs N` to `xcodebuild` and `ZIG_JOBS=N`, which the library's build phase gives its Zig as `-jN`. Three bounds, each its own: `zig build -j` for this build's own steps, which run beside Xcode; `-jobs` for Xcode's tasks; `-jN` for the Zig that is one of those tasks. A host that caps a build gives both `-jN` and `-Djobs=N`, and the most at once is then above N: up to about three times it (twice at 2). A build with no Xcode in it (`-Dshell=headless`, another system) takes `-Djobs` and does nothing with it. Of `-Dtarget` it uses the system alone and of `-Doptimize` whether it is debug: Xcode chooses the architectures |
| Needs | Zig 0.17.1 and Xcode 16 or later |
| The library | `zig build lib`, for one architecture: the target Xcode names, for the system `MACOSX_DEPLOYMENT_TARGET` names. Debug for Xcode's Debug, `safe` for Release. It needs no SDK: nothing in it names a framework. Every module comes from the Zig build, and a module's C sources are compiled into the same archive, so Xcode compiles and links nothing of Core's |
| Architectures | Debug builds this computer's; Release builds arm64 and x86_64 and the script joins the two libraries |
| The bundle | Release: the program whole, with the hardened runtime. Debug: Xcode's own arrangement, a small program beside `ZLKTR.debug.dylib`, for this computer and not to hand on |
| The header | `platforms/macos/zlktr.h` is the library's declarations and the Swift target's bridging header. The Zig build translates it and checks `Bridge.zig` against it ([shells](contracts/shells.md#the-macos-shell)) |
| Sources | `platforms/macos/App` and `Tests` are folders the project follows: a file added there is built, and the project file names none |
| Where it builds | Run by `zig build`, Xcode writes everything under the checkout's `.zig-cache/xcode`. Opened in Xcode, under Xcode's own derived data, which is kept apart for each checkout's path. Two worktrees share nothing |
| Zig, for Xcode | the `ZIG` setting: `zig build` gives its own; opened in Xcode, `zig` on `PATH`, then `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`; or name it in `Local.xcconfig` |

`zig build --fork` is started in the component's root. Zig 0.17.1 reuses a configuration that spells
the fork from an earlier build's directory, for its own compiles as for the path given to Xcode: after
a build from `src/`, `zig build lib --fork=../../../zlktr-core` from `platforms/macos` looked for Core
under the component and failed. The program's build stops with the reason.

The program is built for macOS 14, and has been run on 26.6 alone. On 2026-12-24, on arm64 with Xcode
27.3, Zig 0.17.1 and core a3c7ecc: a debug and a `safe` build and their tests; a program started with
`ZLKTR_DATA` set, which listened and served the folder its file named; the `safe` build, for both
architectures and with the hardened runtime, whose x86_64 half started under Rosetta and kept its uid;
and a `--fork` of a core that does not compile, which failed in Xcode's build phase.

### Settings

`platforms/macos/Config/ZLKTR.xcconfig` holds what every build shares. The project file holds only
what differs between Debug and Release and between the two targets.

| Setting | Value | For |
|---|---|---|
| `PRODUCT_BUNDLE_IDENTIFIER` | `com.zlktr.desktop` | |
| `MACOSX_DEPLOYMENT_TARGET` | 14.0 | the oldest system the program and the library are built for; `LSMinimumSystemVersion` follows it |
| `SWIFT_VERSION` | 6.0 | |
| `ENABLE_USER_SCRIPT_SANDBOXING` | NO | the build phase runs Zig, which keeps a cache and fetches Core at a checkout's first build |
| `ENABLE_HARDENED_RUNTIME` | YES, in Release | |

`Info.plist` is made by Xcode from the settings, with `platforms/macos/Info.plist` for the
one key a setting cannot carry.

| Key | Value | For |
|---|---|---|
| `NSLocalNetworkUsageDescription` | a sentence saying that players are found and served on the local network | the permission's prompt |
| `NSBonjourServices` | `_zlktr._tcp` | the same |
| `LSApplicationCategoryType` | music | |

## Signing

| With | Signature | Consequence |
|---|---|---|
| nothing set: a clean clone, and origin's checks | signed to run locally (`CODE_SIGN_IDENTITY = -`), no certificate | builds and runs on the computer that built it. A rebuilt program is a new identity to the system: a permission granted may be asked again |
| a team, in `Local.xcconfig` | Xcode's automatic signing with that team's development certificate | the same identity from build to build and from every checkout, so a permission is kept |
| a Developer ID and notarisation | for anyone else's computer | not set up: [the plan](plan.md#signing-and-handing-on). Release already has the hardened runtime |

A computer's settings are never in Git. `platforms/macos/Config/Local.xcconfig` is ignored,
and `Local.example.xcconfig` beside it shows what it may hold: `DEVELOPMENT_TEAM`,
`CODE_SIGN_IDENTITY`, another `PRODUCT_BUNDLE_IDENTIFIER`, `ZIG`, `ZIG_FORK`, `ZIG_JOBS`. Keep them once a computer
in `~/.config/zlktr/desktop.xcconfig`: `zig build` links that file as `Local.xcconfig` in
any checkout that has none, so a new worktree signs as the others do after its first
`zig build`.

## Permissions

| Permission | When asked | If refused |
|---|---|---|
| The local network | at the first announcement, or the first connection to a player | discovery reports it in the window's own words and keeps trying, and a person who allows it later needs no restart. Not tried |
| Folders | none while the program is not sandboxed: a folder chosen in the panel is read by its path | |

What is known of the first is in [macOS](reference/macos.md#the-local-network).

## Secrets

Proposed, for sign-in, a library's private signing key and this computer's key for each
[tied drive](contracts/tied-drives.md#what-is-kept), when they exist: the data-protection keychain,
items readable after first unlock, this device only and never synchronised, so a migrated or restored
computer is linked again and not taken for a clone. It needs a team's identity.
