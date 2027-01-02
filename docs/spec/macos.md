# macOS

What is particular to the first platform: the Xcode project, signing, permissions. The
program's shape is in [shell.md](shell.md).
What is not built is under [Proposed](#proposed).

## Known

Measured with this computer's server running on this platform; `platforms/posix/Network.zig`
is the code that lives with these.

| Fact | Evidence |
|---|---|
| First announcement requires local-network permission | The bundle with both usage keys prompted on first use. After permission was granted the controller paired and read files. See [network checks](net.md). |
| Permission follows the responsible launching process | The same binary sent multicast from an authorized terminal and failed with `EHOSTUNREACH` in a restricted launch context. Check Network.framework for `localNetworkDenied` before changing routing. A ready Bonjour browser alone does not establish raw multicast access. |
| A send refused that way looks like an unreachable host. Discovery reports the stage and the error and retries; serving is untouched | `src/app/net/Discovery.zig`, the retry test |
| The multicast socket shares UDP 5353 with the system's responder (`SO_REUSEADDR`, `SO_REUSEPORT`), is bound to one interface (`IP_BOUND_IF`, `IP_MULTICAST_IF`), and reads each datagram's interface and destination from its control data | `platforms/posix/Network.zig`, "kernel UDP metadata retains destination, interface and truncation" |
| An interface's link state is its media status where the driver gives one, else its up and running flags. A down and up between two checks with the same address is not seen | `platforms/posix/Interfaces.zig` |
| File names come back in the form they were written and compare without regard to normalisation; a controller compares bytes | core's rule: a path is bytes, written to a drive as read |
| Finder and Spotlight write `.Spotlight-V100`, `.fseventsd`, `.Trashes` and `._*` onto a drive | passed over by a scan ([library.md](library.md)) |

## The build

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
| The header | `platforms/macos/zlktr.h` is the library's declarations and the Swift target's bridging header. The Zig build translates it and checks `Bridge.zig` against it ([shell.md](shell.md)) |
| Sources | `platforms/macos/App` and `Tests` are folders the project follows: a file added there is built, and the project file names none |
| Where it builds | Run by `zig build`, Xcode writes everything under the checkout's `.zig-cache/xcode`. Opened in Xcode, under Xcode's own derived data, which is kept apart for each checkout's path. Two worktrees share nothing |
| Zig, for Xcode | the `ZIG` setting: `zig build` gives its own; opened in Xcode, `zig` on `PATH`, then `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`; or name it in `Local.xcconfig` |

### Settings

`platforms/macos/Config/ZLKTR.xcconfig` holds what every build shares; the project file
holds only what differs between Debug and Release and between the two targets.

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
| `NSLocalNetworkUsageDescription` | a sentence saying controllers are found and served on the local network | the permission's prompt |
| `NSBonjourServices` | `_zlktr._tcp` | the same |
| `LSApplicationCategoryType` | music | |

### Signing

| With | Signature | Consequence |
|---|---|---|
| nothing set: a clean clone, and origin's checks | signed to run locally (`CODE_SIGN_IDENTITY = -`), no certificate | builds and runs on the computer that built it. A rebuilt program is a new identity to the system: a permission granted may be asked again |
| a team, in `Local.xcconfig` | Xcode's automatic signing with that team's development certificate | the same identity from build to build and from every checkout, so a permission is kept |
| a Developer ID and notarisation | for anyone else's computer | not set up: [Open](#open). Release already has the hardened runtime |

A computer's settings are never in Git. `platforms/macos/Config/Local.xcconfig` is ignored,
and `Local.example.xcconfig` beside it shows what it may hold: `DEVELOPMENT_TEAM`,
`CODE_SIGN_IDENTITY`, another `PRODUCT_BUNDLE_IDENTIFIER`, `ZIG`, `ZIG_FORK`, `ZIG_JOBS`. Keep them once a computer
in `~/.config/zlktr/desktop.xcconfig`: `zig build` links that file as `Local.xcconfig` in
any checkout that has none, so a new worktree signs as the others do after its first
`zig build`.

### Checks

| Check | Shows |
|---|---|
| `platforms/macos/Tests`, run by Xcode in `zig build test` | the Swift side over the library. They are of the Debug build, whatever `-Doptimize` says. The step prints Xcode's count and fails when no test ran; what Xcode said is kept in `.zig-cache/xcode/test.log`. For this run the program and its tests are linked without the map to the object files: at a failure XCTest opens those files from inside the program, and on an external drive macOS first asks a person, so the run waited with nothing said. Tests started in Xcode itself keep the map and may still ask |
| The program hosts those tests | Xcode starts the program, which shows its window for the run. The scheme sets `ZLKTR_HOSTS_TESTS`, under which the program starts no application of its own: were it to, every test's own would be refused |
| Not checked by any test | the program's own start: which directory it chooses, `ZLKTR_DATA`, the alert when the application cannot start. The window's drawing, but for the table of tracks. Both were looked at by a person on the date below. That a Mac left idle stays awake, that App Nap is held off, and what the window says of it: none has been looked at |
| Measured 2026-12-24 on the revision that added the project, with Core a3c7ecc: arm64, macOS 26.6, Xcode 27.3, Zig 0.17.1 | `zig build` and `zig build test`, debug and `-Doptimize=safe`; `zig build --fork=../zlktr-core` with a Core that does not compile failed in Xcode's build phase; the program started with `ZLKTR_DATA` set, listening and sharing the folder its file named; `zig build -Doptimize=safe` made a program for both architectures with the hardened runtime, and its x86_64 half started under Rosetta and kept its uid |

## Staying awake

While a device is connected to this computer the program holds an activity
(`ProcessInfo.beginActivity`) against idle sleep and App Nap, and the window says so. A
connection and not an open file: a deck with its tracks loaded may have none open, and its
next load would find the computer asleep. Any connection counts; one that proves no key is
closed after 5 s, and one whose peer vanished is let go in about 25 s ([net.md](net.md)). The
display may sleep. A lid closed, a person's own Sleep and an empty battery are the system's.

## Proposed

### Awake for a link, and not for a request

With [requests that wait for a click](drives.md#places) the activity is held for a connection that
has a grant and for no other: one that only asks may wait for hours.

### Three programs, two certificates

| Program | Made by | Is in | Signed with |
|---|---|---|---|
| The one being worked on | `zig build`, or Xcode | the checkout's `zig-out`, or Xcode's derived data | the computer's development certificate; with none, as on a clean clone and in origin's checks, signed to run locally |
| The one its owner uses | the umbrella's `tools/desktop`, from the landed commit | `~/Applications` | the same development certificate |
| One for other people's computers | a release build, not written yet | a download | a Developer ID Application certificate, then notarised and stapled |

The first two wait for the certificate and for `~/.config/zlktr/desktop.xcconfig` with its
`DEVELOPMENT_TEAM` and `CODE_SIGN_IDENTITY = Apple Development`. `tools/desktop` builds with
`zig build`, which links that file into its fresh checkout as into any other. No build has been
signed so yet.

For the third, no secret is in a file that a build reads. The certificate's private key is in
the login keychain. The notary's credentials are there too, under a profile's name that
`xcrun notarytool store-credentials` is given; the release build names the profile alone.
Releases are made on a computer that has both, and origin's checks keep needing neither.

Settle the bundle identifier before the first signed build. A development signature is known by
the identifier and that certificate's name, a Developer ID one by the identifier and the team
([TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)).
So a changed identifier, or a program signed with the other certificate, may be asked again for
each permission.

### Permissions

| Permission | When asked | If refused |
|---|---|---|
| Local network | at the first announcement or the first connection to a controller: seen | refused: discovery reports it in the window's own words and keeps retrying; a person who allows it later needs no restart. Not tried |
| Folders | none while the application is not sandboxed: a folder chosen in the panel is read by path | |

### Secrets

For sign-in, a library's private signing key and this computer's key for each [tied
drive](drives.md#what-is-kept), when they exist: the data-protection
keychain, items readable after first unlock, this device only and never synchronised, so
a migrated or restored computer is linked again and not taken for a clone. It needs the
team identity above.

## Open

| |
|---|
| Whether a program signed with a team keeps its local-network permission across builds, as the system is documented to: no team is installed on the workstation, so the first build signed with one is the check |
| Whether to sandbox: a sandboxed application keeps a security-scoped bookmark a root and a keychain access group |
| A Developer ID, notarisation, and how a copy on another person's computer is updated. [Proposed](#three-programs-two-certificates): the certificate and the notary's credentials are to be made, then the release build |
| `zig build --fork` started outside the component's root: Zig 0.17.1 reuses a configuration that spells the fork from an earlier build's directory, for its own compiles as for the path given to Xcode. Measured 2026-12-24: after a build from `src/`, `zig build lib --fork=../../../zlktr-core` from `platforms/macos` looked for Core under the component and failed. The program's build stops with the reason; a later Zig is the fix |
| The program is built for macOS 14 and has been run on 26.6 alone |
| An unattended computer (a venue's): a user's keychain is locked after a restart until someone logs in |
| An icon: an asset catalogue in `platforms/macos/App` |
