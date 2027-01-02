# Desktop development

## Current behavior

One application owner accepts [commands](spec/app.md), maintains device and
folder state and publishes updates to the [macOS and headless shells](spec/shell.md).
The application serves the [folders a person adds](spec/library.md#roots), announces itself over IPv4 and pairs
with controllers on the local network. A controller can resume and read
files while the pairing key is available. Each folder is [scanned](spec/library.md#the-scan) into
a table of its audio files, in memory and shown on both shells. A file a deck plays is
[served converted](spec/net.md#converted-files) to the deck's form, at its
open; a deck stores such a file without decoding. A play the deck
reports is [kept in a log](spec/net.md#plays).

Run [local checks](../README.md) before changing the network path.
Loopback tests cover the protocol. Xcode's tests drive the macOS program's
side of the library. Neither verifies multicast permissions, physical
playback or reconnect behavior, and one draws a part of the window. See [network checks](spec/net.md) for the tested combinations.

## Next change

Proposed: [drives tied to this computer](spec/drives.md), which waits for core's exchange and the
controller's side; and [the analysis pass](spec/analysis.md), whose Core code comes first and which
runs once the library is stored. Converting ahead for the prepare playlists waits for their paths, and the stored
library for Core's tables; both are below. A folder dropped on the window is not taken yet, and
nothing watches a folder for changes between scans.

## Dependencies and verification

| Area | Dependency | Acceptance check |
|---|---|---|
| Signing | A development team in the computer's [own settings](spec/macos.md#signing) | Local-network permission granted once is kept across rebuilds and worktrees |
| Distribution | Developer ID and notarization | A notarized bundle announces and serves on another computer |
| Local library | Core catalogue placement, schema and version decisions, query service and MP3 identity | Import and reconcile a scan with bounded queries while serving |
| Play counts shown | The stored library | A file's count is its tag's and the log's plays together |
| Removable drives | Stable library format and safe writes | A controller opens a synced drive after clean eject |
| Tied drives | Core's exchange, list and edits, and the controller's side in the same landings | A drive enabled by a click has its lists changed on both sides, through a lost link and a restart of each |
| Playback | Core's playback, which is Core's to specify for every program, and an output device | Audition a track without interruption while scan and sync jobs run |
| Deck view | Playback and Core's deck model and drawing commands | Compare the same inputs and frames with the emulator |

Signing can proceed alongside. The stored library waits for
the questions in Core's `docs/spec/library.md`, at the commit `build.zig.zon` names.

## Open integration checks

- No test pins the uid of the headless `device` line.
- No volume was unplugged under a served root: a test renames the folder. A folder served is
  held open, so the system may refuse to eject its disk until it is removed.
- The longest path is served to Core's client on both systems: 1,023 bytes below the root on
  macOS, and on Linux the whole 4,096 a controller takes. The umbrella's `tools/test desktop-deck`
  reads files from the Linux build by the deck's own file layer, that path among them. The macOS
  program is not read by it, and no deck has loaded or played a file at the longest path. The
  test of a name that is not UTF-8 runs on Linux only, since macOS makes none. No test serves a
  name over 765 bytes: APFS holds none over 255, so the server's use of Core's name rule is by
  reading. No test would fail if the server named its library by another uid's text.
- On 2026-12-31 a deck loaded two converted tracks of about 63.6 MB from the macOS program over a
  wired network. The first was ready to play in 0.2 s and whole in 12.4 s. The second was asked
  2.0 s after the first, and was whole 23.0 s after it was itself asked, as the deck loads one at a
  time. This computer's own share, from each request to its reply, was 0.87 s of the two together.
  Whole in 2 to 5 s is what is wanted.
- No real library has been scanned, and no slow or failing disk: the scan ran on generated
  files. Neither the table's memory nor its scrolling was measured at 200,000 files.
- Exercise headless discovery on a direct LAN, including late publication,
  lost links, re-pairing after restart and selection changes during a load.
- Converting ahead for the prepare playlists waits for the library to supply
  their paths.
- Measure load time again once a deck loads two tracks at once, and over Wi-Fi. Verify both decks
  individually, then simultaneous use. Keep physical trials separate from
  the default checks.
- The limit on calling another device (`Outward.open_ms`, [net.md](spec/net.md), Calling a
  device) is run against devices the tests make on the loopback. No unit has been let go
  silent under a call, by a cable pulled or by its power.
- Decide how to expose the listening port. Ending a key is [proposed](spec/drives.md#what-a-shell-may-ask).
- A bounded build (`-Djobs`, [macos.md](spec/macos.md)): a release build for both
  architectures has not been run with it, and what Xcode does with `-jobs` was sampled
  once on one computer (one Swift compiler at a time at 1, eight with none); that `-jN` reaches the library's Zig was seen with a stand-in for
  Zig, not in a real build.
