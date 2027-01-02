# Plan

What comes next. What is open in one part is in its [contract](README.md#contracts), under Open, and
is not repeated here.

## Next

| Next | Waits for | Done when |
|---|---|---|
| [Drives tied to this computer](contracts/tied-drives.md) | core's exchange, list and edits, and the player's side in the same landings | a drive enabled by a click has its lists changed on both sides, through a lost link and a restart of each |
| The stored library: each folder a row, each file's facts kept, a window's rows asked of it | the questions in core's [library.md](../../zlktr-core/docs/spec/library.md), its placement, tables and version decisions, its query service, and an MP3's fingerprint | a scan is imported and reconciled with bounded queries while serving |
| [The analysis pass](contracts/analysis.md) | core's pass over a file as a value, and the stored library | each row of its tests |
| Play counts shown | the stored library | a file's count is its tag's and the log's plays together |
| Converting ahead for the prepare playlists | the library, for their paths | a track on one is loaded with no wait for its conversion |
| Drives prepared here | the stored library's format, and safe writes to a drive | a player opens a prepared drive after a clean eject |
| Playback | core's playback, and an output device | a track is auditioned without interruption while a scan runs |
| A deck's view | playback, and core's deck model and drawing commands | the same inputs and frames agree with the emulator's |

## Signing and handing on

Proposed, and it can go on beside the rest: three programs and two certificates.

| Program | Made by | Is in | Signed with |
|---|---|---|---|
| The one being worked on | `zig build`, or Xcode | the checkout's `zig-out`, or Xcode's derived data | the computer's development certificate; with none, as on a clean clone and in GitHub's checks, signed to run locally |
| The one a person uses | the umbrella's `tools/desktop`, from the landed commit | `~/Applications` | the same development certificate |
| One for other people's computers | a release build, not written yet | a download | a Developer ID Application certificate, then notarised and stapled |

The first two wait for the certificate and for `~/.config/zlktr/desktop.xcconfig` with its
`DEVELOPMENT_TEAM` and `CODE_SIGN_IDENTITY = Apple Development`. `tools/desktop` builds with
`zig build`, which links that file into its fresh checkout as into any other. No build has been
signed so yet: the first shows whether a permission is then kept across rebuilds and worktrees.

For the third, no secret is in a file that a build reads. The certificate's private key is in the
login keychain. The notary's credentials are there too, under a profile's name that
`xcrun notarytool store-credentials` is given; the release build names the profile alone. Releases are
made on a computer that has both, and GitHub's checks keep needing neither. It is done when a
notarised bundle announces and serves on another computer.

The bundle identifier is settled before the first signed build. A development signature is known by
the identifier and that certificate's name, a Developer ID one by the identifier and the team
([TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)).
So a changed identifier, or a program signed with the other certificate, may be asked again for each
permission.

| Open | Settled by |
|---|---|
| A Developer ID, and how a copy on another person's computer is updated | the certificate and the notary's credentials made, then the release build |
| Whether to sandbox: a sandboxed program keeps a security-scoped bookmark a root and a keychain access group | before the first program for others |
| An unattended computer, as a venue's: a user's keychain is locked after a restart until someone logs in | the same, with the [secrets](development.md#secrets) |
| An icon: an asset catalogue in `platforms/macos/App` | the design |

## Checks still to make

Physical trials are kept apart from the tests that run by default.

- A sitting with a unit that captures the events, the player's log and what was heard: each deck by
  itself and then both, over a cable and over Wi-Fi.
- A release build for both architectures with `-Djobs`. What Xcode does with `-jobs` was sampled once
  on one computer: one Swift compiler at a time at 1, eight with none. That `-jN` reaches the
  library's Zig was seen with a stand-in for Zig, and not in a real build.
