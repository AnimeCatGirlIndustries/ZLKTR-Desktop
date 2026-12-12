# macOS

What is particular to the first platform. The shell's shape is in [shell.md](shell.md).
What is measured is under "Known"; the rest is **Proposed**.

## Known

Measured with this computer's server running on this platform; `platforms/posix/Network.zig`
is the code that lives with these.

| Fact | Evidence |
|---|---|
| The bundle, with the linker's ad-hoc signature and the two local-network keys in its Info.plist, is asked for the local-network permission by the system when it first announces; once allowed, its announcement is sent and other devices' are received, with no entitlement | 2026-12-12, the owner, `ZLKTR.app` built from `cc91b0e` on this workstation: at its first start the prompt appeared and was allowed; it then paired with the controller and the controller read files from it, which needs the announcement sent and the controller's heard |
| Local-network privacy is judged for the process responsible for the launch, not for the binary. Raw multicast `sendto` from a process started by an agent's terminal failed with `EHOSTUNREACH`, and Network.framework reported the cause as local network denied; the same binary started from the person's own terminal sent and received | 2026-11-25, the desktop's 9P session, build `2d1e8fe`. From the agent's terminal: Zig's and a C probe's `sendto` (built with Apple's SDK, `IP_MULTICAST_IF` set and read back as set) failed `EHOSTUNREACH`, while a Python socket with the same options sent; a Network.framework TCP probe to the default gateway reported `localNetworkDenied`, and the system log attributed the access to the probe with the terminal multiplexer (Zellij) as the responsible process; a Bonjour browse reported ready, which says nothing of raw multicast. From the owner's terminal, the same binary sent both startup announcements, answered a PTR query with the identity its 9P challenge gave, and sent a goodbye with every TTL 0, checked by python-zeroconf 0.136.0 over four captured packets |
| A send refused that way looks like an unreachable host. Discovery reports the stage and the error and retries; serving is untouched | `src/app/net/Discovery.zig`, the retry test |
| The multicast socket shares UDP 5353 with the system's responder (`SO_REUSEADDR`, `SO_REUSEPORT`), is bound to one interface (`IP_BOUND_IF`, `IP_MULTICAST_IF`), and reads each datagram's interface, destination and TTL from its control data | `platforms/posix/Network.zig`, "kernel UDP metadata retains source, destination, interface, TTL and truncation" |
| An interface's link state is its media status where the driver gives one, else its up and running flags. A down and up between two checks with the same address is not seen | `platforms/posix/Interfaces.zig` |
| File names come back in the form they were written and compare without regard to normalisation; a controller compares bytes | core's rule: a path is bytes, written to a drive as read |
| Finder and Spotlight write `.Spotlight-V100`, `.fseventsd`, `.Trashes` and `._*` onto a drive | passed over by a scan ([library.md](library.md)) |

## The build

`build/macos.zig`.

| Topic | |
|---|---|
| One command | `zig build` makes `zig-out/ZLKTR.app` for a macOS target; no Xcode project and no second build system |
| Needs | Zig 0.17.1 and the macOS SDK (Xcode's or the command-line tools') for the frameworks' headers and stubs |
| Objective-C | compiled by Zig's C compiler as a source of the shell's module, with ARC and `-Wall -Wextra -Werror` |
| Frameworks | AppKit |
| The other architecture | `-Dtarget=x86_64-macos` (or `aarch64-macos`) with `-Dmacos-sdk=<path>`: off the host's own architecture Zig is not given the SDK and must be told. Built from an arm64 host, the x86_64 bundle passes `--smoke` under Rosetta |
| The bundle | `Contents/MacOS/zlktr` and `Contents/Info.plist` |
| The signature | the linker's ad-hoc one |

### Info.plist

Made by the build, from `build/macos.zig`.

| Key | Value | For |
|---|---|---|
| `CFBundleIdentifier` | `com.zlktr.desktop` | |
| `CFBundleExecutable` | `zlktr` | |
| `LSMinimumSystemVersion` | the oldest system of the build's target: this host's own unless `-Dtarget` names one, as `aarch64-macos.13.0` does | the program is built for that system and no older |
| `NSLocalNetworkUsageDescription` | a sentence saying controllers are found and served on the local network | the permission's prompt |
| `NSBonjourServices` | `_zlktr._tcp` | the same |
| `NSHighResolutionCapable` | true | |

## Proposed

### Permissions

| Permission | When asked | If refused |
|---|---|---|
| Local network | at the first announcement or the first connection to a controller: seen | refused: discovery reports it in the window's own words and keeps retrying; a person who allows it later needs no restart. Not tried |
| Folders | none while the application is not sandboxed: a folder chosen in the panel is read by path | |

### Signing

| Stage | Signature | Consequence |
|---|---|---|
| Development | the linker's ad-hoc signature | a rebuilt binary is a new identity to the system: a permission granted may be asked again |
| For anyone else's computer | a Developer ID, the hardened runtime, notarisation | needs a team identity; none is installed on the workstation |

### Secrets

For sign-in and a library's private signing key, when they exist: the data-protection
keychain, items readable after first unlock, this device only and never synchronised, so
a migrated or restored computer is linked again and not taken for a clone. It needs the
team identity above.

### Staying awake

While a controller has a file open on this computer the application holds a power
assertion against idle sleep and App Nap, and the window says so.

## Open

| |
|---|
| Whether a bundle signed with a team identity behaves as the ad-hoc one does for local-network permission: to be checked with the first signed build |
| Whether to sandbox: a sandboxed application keeps a security-scoped bookmark a root and a keychain access group |
| A team identity, notarisation, and how an installed copy is updated |
| The oldest system supported: nothing has been built or run for one older than the workstation's |
| An unattended computer (a venue's): a user's keychain is locked after a restart until someone logs in |
| An icon; `Contents/Resources` |
