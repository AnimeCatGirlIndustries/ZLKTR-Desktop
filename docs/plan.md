# Desktop development

## Current behavior

One application owner accepts [commands](spec/app.md), maintains device and
share state and publishes updates to the [macOS and headless shells](spec/shell.md).
The application serves a single folder, announces it over IPv4 and pairs
with controllers on the local network. A controller can resume and read
files while the pairing key is available. A file a deck plays is
[served converted](spec/net.md#converted-files) to the deck's form, at its
open; a deck stores such a file without decoding once its byte path is built. The desktop has no durable
play-report endpoint yet.

Run [local checks](../README.md) before changing the network path.
Loopback tests cover the protocol. Xcode's tests drive the macOS program's
side of the library. Neither verifies multicast permissions, physical
playback or reconnect behavior, and none draws the window. See [network checks](spec/net.md) for the tested combinations.

## Next change · roots and cancellable scanning

Follow the [library design](spec/library.md). Keep the first files table in
memory and isolate it from the later database service.

1. Test adding and removing roots, including persistence across restart.
   Replace the single folder in commands and the store. Preserve traversal
   checks under `lib/<library>/audio/<root>/`.
2. Give the scanner one open file at a time. Send a bounded result to the
   owner. Test cancellation during a read, malformed tags, duplicate paths
   and a removed root. A stale result cannot repopulate a removed root.
3. Publish the requested window of sorted rows. Keep the interface responsive
   while scanning. The shell posts a command when a folder is dropped.
4. Exercise a large generated directory, cancel and restart. Check controller
   access during scanning independently of the UI and sorting tests.

## Dependencies and verification

| Area | Dependency | Acceptance check |
|---|---|---|
| Signing | A development team in the computer's [own settings](spec/macos.md#signing) | Local-network permission granted once is kept across rebuilds and worktrees |
| Distribution | Developer ID and notarization | A notarized bundle announces and serves on another computer |
| Local library | Core catalogue placement, schema and version decisions, query service and MP3 identity | Import and reconcile a scan with bounded queries while serving |
| Play counts | Core's `played` grammar and the holder's durable write path | A retried report counts once, or returns an explicit refusal |
| Removable drives | Stable library format and safe writes | A controller opens a synced drive after clean eject |
| Remote drives | Device tree operations and conflict policy | Sync through a controller, preserve plays and distinguish interrupted transfers |
| Playback | [Audio isolation](spec/audio.md), loader and output device | Audition a track without interruption while scan and sync jobs run |
| Deck view | Playback and Core's deck model and drawing commands | Compare the same inputs and frames with the emulator |

Signing can proceed alongside scanning. The stored library must resolve
label semantics, undated sessions and merge precedence before writing
interoperable data. See Core's `docs/library-plan.md` at the commit `build.zig.zon` names.

## Open integration checks

- Core's names not yet taken: the macOS shell writes a device's uid by its own format
  (`Sections.swift`), which Swift cannot ask of Core without a bridge function. A path on
  another device (`list`, `fetch`) is held to 1,024 bytes, under Core's cap of 4,096: the headless
  shell's line is 2,048 bytes and an event's text 506. The event already cuts the answer
  for a path past about 460 bytes (a fetch's hash first, then its length; by the line's
  format, not tried over a connection), so a path's limit and an answer's room are both open.
  No test hears the `heard` and `is no longer heard` lines, and the headless `device` line's
  uid is unpinned.
- The served folder's path limit (`Serve.path_max`) is tested on macOS only, where it is
  1,023 bytes. On Linux it is 4,095 by the same expression, and the limit's test skips
  there, since a client's path (the library's name before it) cannot reach it under Core's
  4,096; no Linux run has served a path near it. No test serves a name over 765 bytes:
  APFS holds none over 255, so the server's use of Core's name rule is by reading. The
  test places its files from the limit, so it holds the limit to what is listed and
  walked, not to the system's own figure.
- Exercise headless discovery on a direct LAN, including late publication,
  lost links, re-pairing after restart and selection changes during a load.
- Converting ahead for the prepare playlists waits for the library to supply
  their paths. No command sets the converted tracks' limit.
- Measure transfer and load time on the sealed link, and a track's conversion time. Verify both decks
  individually, then simultaneous use. Keep physical trials separate from
  the default checks.
- Decide how to revoke a key, expose the listening port and prevent sleep
  during serving. IPv6 remains outside the current serving path.
- A bounded build (`-Djobs`, [macos.md](spec/macos.md)): a release build for both
  architectures has not been run with it, and what Xcode does with `-jobs` was sampled
  once on one computer (one Swift compiler at a time at 1, eight with none); that `-jN` reaches the library's Zig was seen with a stand-in for
  Zig, not in a real build.
