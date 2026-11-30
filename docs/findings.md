# Findings: where things stand, and what is recommended

Written 2026-11-21 from a read of xzii's `main`, RAMBO, and answers from xzii's
Orchestrator and Library/Disk Management sessions. The specs this led to are in
[spec/](spec/); this is the analysis behind them and the decisions that are Colin's.

## The short version

1. **There is nothing to be compatible with yet.** xzii has no database, no schema in
   code, no HTTP, no network protocol of any kind, and writes nothing to a stick. The
   library exists as a plan. So the schema, the API and the shared types are designed
   once, for both programs, now.
2. **The desktop app is the tool xzii's plan was waiting for.** Its library plan proposes
   a host tool that prepares a stick with "the deck's own code built for the host". The
   deck's processor is about a fourteenth of an M1's and a cold walk of a stick costs 65 ms
   a directory: building a library is the computer's job and the deck opens what it finds.
3. **One file a library, and the drive is the library.** A drive is in a computer or in a
   deck, never both, so its database has one writer at a time and never merges with
   itself. Sync is between the local library and a drive, driven by a change counter and
   by plays as an append-only log, so counts made at a gig and at home add up.
4. **The shared model cannot be built on today's `Track` and `Lane`.** xzii is replacing
   them (a deck loads an *item*: a stem set of one to eight stems, or a deck program), and
   seven decisions in that plan wait on Colin. The schema here already takes the new shape.
5. **Files and frames move by 9P** (decided): a page read at an offset is exactly its
   `read`, so it lays onto the disk thread as it stands, and playing across the network
   later is an addition. Our own client and server in user space, not the kernel's mount.
6. **The deck has no wall clock.** Nothing it writes can carry a date. Sessions and plays
   are timed from the session's start, ordered by the change counter, and dated by the
   desktop; rotation and filter views are worked out by the desktop and stored for the
   deck to show.
7. **No Ableton Live specification was found**, in xzii or in the projects beside it. xzii
   has Ableton *Link* (tempo sync) as types with no SDK linked yet. If the Live spec is
   somewhere else, it was not read.

## What xzii has today

| Area | In code | Only planned |
|---|---|---|
| Library | tag readers for ID3 in WAV/AIFF (`deck/library/tags.zig`); Serato's beat grid and hot cues and loops read from a file's own tags (`beatgrid.zig`, `markers.zig`); FLAC tags on a branch | title, artist, key as a model; any table; playlists; history |
| Storage | the disk thread, one stick, mounted read-write, exFAT only; WAV, AIFF, FLAC streamed into a 512 MiB arena | SQLite; `XZII/library.db`; analysis files; MP3; a second stick; eject; any write |
| Model | `deck/model/`: `Points` (cue, 8 hot cues, 8 loops), `Grid`, the settings table, `Track`/`Paged` | the item, the stem set |
| Settings | one table of rows; `deck.conf` text at the stick's root, staged at mount and applied on the DJ's press | writing a changed setting back |
| Controller state | `engine/control.zig` (`Button`, `Record`, `Snapshot`), `timing/records.zig`, `ui/Controller.zig`, `input/` (MCU links, controls, touch) | LEDs as a model; the mixer (two fader-up controls and raw frames are all that is read) |
| Network | DHCP and link-local addresses; a UDP latency probe; SSH in the image | everything else |

Types are spread over about a dozen files and many take their sizes from the board at
compile time. The inventory of duplicated ideas is in
[model.md](spec/model.md#what-consolidation-finds-in-xzii).

xzii's `build.zig` already registers its host library as a public module, `deck`, but that
module is the whole program, `io_uring` and all. It is not something a desktop can import.

## Library management in the applications that exist

From general knowledge of these programs, not from anything measured here.

| Program | Gets right | Gets wrong |
|---|---|---|
| rekordbox | the export model: a prepared stick is complete and a player opens it instantly; "My Tag"; related tracks | two databases in two formats (the computer's and the stick's) with a lossy step between; history made on players comes back as a list to import by hand; play counts do not add up across devices |
| Serato | the library is the files: analysis and cues ride in the tags, so a drive is its own truth and nothing needs exporting | crates are opaque files; no sessions worth the name off the computer; it rewrites audio files to store a cue |
| Traktor | one collection, readable (XML); deep filtering | one computer's collection, hard to carry; no drive story |
| Engine DJ | SQLite on the drive, the same format on the computer and the player; play history written by the player | sync is whole-database and slow at size; conflicts lose edits |
| Mixxx | open schema; crates and playlists; history as playlists | history is flat, with no "how it was played" |

What none of them do: treat a **play** as a recorded event that travels with the track and
merges, and treat a **drive** as a first-class library with one schema everywhere. Engine
DJ comes closest and stumbles on merge. Those two are what this design is built around.

## Suggestions

Beyond what was asked for, each cheap now and awkward later.

| Suggestion | Why |
|---|---|
| Plays are the truth; `play_count`, `last_played` and rotation are derived | counts from two places add; a rule change ("a play is 30 s on air") re-counts history instead of orphaning it |
| Rotation and played-shading are settings over plays | the window and thresholds are the DJ's. The desktop computes rotation live; for a drive it stores the result, because the deck cannot know what day it is |
| Widen the audio key to three windows | stems of one set have equal length and often a silent start: the proposed key (length and the first 64 KiB) would give them one key. [schema.md](spec/schema.md#what-identifies-what) |
| A change counter, not timestamps, for sync | the deck has no wall clock; "what changed since" is one index range |
| Tags (a DJ's own labels) | filter views need something to select on that is not in the file's tags; it is the feature DJs name first in rekordbox |
| A note may sit at a frame of a track | "vocal comes in here, mix out before" is what a note on a track usually is |
| Filter views are one text grammar, evaluated by the desktop and stored as rows on a drive | the deck shows a view as a playlist along an index and evaluates nothing while decks play |
| The device that holds a drive is the one that stores a file sent to it | the disk thread stays the only writer of a stick, behind the playing decks |
| Variation groups have no parent, and rank is computed | which copy was imported first stops mattering; the best encoding leads without the DJ doing anything |
| 9P2000, the original, not `.L` | `.L` is for Linux's kernel client, which is not used; the original is smaller and its errors are words |
| A command-line program before any window | proves the schema, scan, sync and API on every target with no UI risk, and is the tool that prepares a stick on day one |
| The deck state sent over the network is its own small type, made from the snapshot | the snapshot is sized by the board and published a block; the wire outlives both |

## Decided

| | Decision | From |
|---|---|---|
| D1 | The shared library is its own repository, `../zlktr-core`, imported by every project. xzii is to migrate to `../zlktr-xz` (not yet created). It begins with what is the library's and stable; the deck's engine types follow when they stop moving (Library/Disk's advice, kept) | Colin, 2026-11-21 |
| D2 | A variation is another form of one piece: a remix, a set with stems, a clean or explicit version, an instrumental, another encoding. Members of a group are peers, ranked so the poorly encoded copy never leads; the browser can hide played tracks, variations and explicit ones ("clean only"). [schema.md](spec/schema.md#variations) | Colin, 2026-11-21 |
| D4 | Pairing: the serving device shows a code and the person types it on the device that wants access; checked through 9P's `auth` by a password-authenticated key exchange (CPace over ristretto255, draft-irtf-cfrg-cpace-21) confirmed both ways, so a recorded exchange gives nothing offline and the client knows it reached the device that showed the code. The code lasts a minute and allows three tries; the key is held in memory until the server stops and never stored, so a restarted device is paired again. The connection is then sealed (D12). The refusal is `not_paired`. Spec and code: `zlktr-core` `docs/spec/ninep.md`, `src/ninep/` | Colin, in xzii's 9P session, as recorded in `zlktr-core` (dbb2397) |
| D6 | Playing across the network is planned for and not built now. It includes one device streaming off another's drive, as linked CDJ-2000s do, and as a port to such a player would | Colin, 2026-11-21 |
| D9 | Files and frames move by 9P, laid on the disk thread's existing reads; not HTTP, which brings much that reading bytes does not need. [sync.md](spec/sync.md#the-file-protocol-9p) | Colin, 2026-11-21 |
| D11 | 9P for everything, and the protocol small and basic: no HTTP, no JSON. Between devices only, since D13. A device serves one tree of three kinds of file. [api.md](spec/api.md) | Colin, 2026-11-21 |
| D12 | Every 9P connection is sealed end to end with ChaCha20-Poly1305 from `Tattach` on, LAN included. Supersedes D4's "no TLS" | Colin, recorded in `zlktr-core` as O30 |
| D13 | The server speaks no 9P. It talks to browsers and desktops only, over HTTPS and WebSocket, with JSON bodies; a controller never reaches it. It stores each library as objects it never opens (a snapshot and the change batches after it, with a compare and swap on the head) and merges, derives and reads nothing: the desktop pulls, merges by its own rules and pushes. A desktop is linked to an account by a code it shows, entered at zlktr.com; sign-in is an access token and a rotating refresh token. Visits run 9P between two desktops inside a WebSocket tunnel the server passes unread. Specs: `zlktr-server` `docs/design.md` ("The fence"), `docs/spec/sync.md`, `docs/spec/sign-in.md` | Colin, in the zlktr-server session, 2026-11-22, relayed |
| D14 | A library carries a public signing key (`library.sign_alg`, `sign_key`); a key is a stick's. The private half stays with the desktop that prepared the drive, never on the stick or the server. The key lets a deck ask to begin a session and the account's word, signed in, begins it. The server judges a key online; a key may expire and may be invalidated at any time, after which a new one is made and written. With a key expired or invalidated, sync is not tried and the stick still plays | Colin, in the zlktr-server session, 2026-11-22, relayed |
| D15 | A venue runs a desktop, always on and connected, that stands between its decks and the server: it checks the venue's account, locks the venue's controllers by a handshake on the LAN with a challenge shown on the unit, builds the library its decks read, and reads a visitor's collection through the tunnel and serves it to its deck, so a deck only ever has a LAN source. A controller nobody locked is refused nothing | Colin, in the zlktr-server session, 2026-11-22, relayed |
| D16 | The shared specs (schema, sync, the device tree, the filter grammar) are held by `zlktr-core` now, not at step 9; this project's copies become links and schema changes are sent to core | Colin, recorded in `zlktr-core` as O14, 2026-11-22 |
| D8 | One database file a library, no `assets.db`; assets are a table pointing to files; what can be made again (analysis, beat grid, waveforms) goes in a container format of our own; all of it under a dot directory `.zlktr` on the drive, in place of `XZII/`. (This project had recommended keeping `XZII/` as plain files.) Format and schema: `zlktr-core` | Colin, recorded in `zlktr-core` `docs/open.md` (e4237d1), 2026-11-29, relayed |


## Decisions for Colin

Each with a recommendation; none is taken as decided.

| | Question | Recommended | Why |
|---|---|---|---|
| D3 | The desktop's user interface | native shells over the core (AppKit or SwiftUI first), not one drawn UI | a library manager is tables of 40,000 rows of text in every script, drag and drop, and folder permissions: what an OS toolkit already does. The core holds all the logic, so a shell is thin. The second target gets the command-line program at once and its shell after. The other route, one immediate-mode UI on every platform (RAMBO vendors Dear ImGui), ships a second target sooner and handles text and input less well |
| D5 | May the desktop load a track onto a deck with nobody touching the deck | yes for a paired device, refused on a locked deck, and a setting turns it off | the deck's own rule already protects a playing deck |
| D7 | Tags: in or out | in | above |

| D10 | A session the deck wrote and no computer saw while it ran has no date. (A controller never reaches the server (D13), but a venue's desktop (D15) or any desktop present can give the deck the time, which makes this rarer) | the desktop shows it undated, in order, and lets the DJ date it | the alternative is the desktop setting the deck's clock at connect, which dates only sessions it was present for |

Also waiting on Colin, in xzii and not here: the deck-kinds plan's D1 to D7, which fix
what an item is.

## Order of work proposed

| | Step | Shows it works |
|---|---|---|
| 1 | `../zlktr-core` created with the stable library set: the schema's enums, item kinds, the audio key, tag readers and the `deck.conf` codec moved from xzii by their owners | the deck's host tests pass importing it; it builds for the deck's target |
| 2 | The schema in code: open, migrate, the browser's queries, with SQLite built from source | `check-schema`; a library of 43,669 synthetic tracks opened and paged, timed on the Mac and on the unit |
| 3 | The scanner and tag readers on the desktop; `zlktr scan` prepares a drive | a real drive scanned; the deck's disk thread opens its database (xzii's step 5) |
| 4 | The 9P codec and the tree's read side (`device`, `state`, `query`), and `zlktr serve`; the same on the deck | the desktop lists a stick that is in the deck |
| 5 | Sync of rows: the change feed and merge | two libraries edited apart converge; plays add |
| 6 | Sending files (`incoming/`, `commit`) | a track sent to a stick in the deck while a deck plays, verified, with nothing starved |
| 7 | Loading from the desktop; sessions and plays written by the deck | a set played on the unit appears as a session on the desktop |
| 8 | The window | |
| 9 | Editing | the next pass |

## Handoff (2026-11-22, before iris was restarted)

For whoever picks this project up; the sessions that wrote the above are archived.

| Owed | State |
|---|---|
| Replace `docs/spec/{schema.md,schema.sql,sync.md,api.md}` and the shared parts of `model.md` with links to `zlktr-core`'s `docs/spec/tables.md`, `schema.sql`, `sync.md`, `tree.md`, `model.md`, `device-state.md` | core's import is on core's `main` (6e75438 is in it). Not yet done here. Each copy opens with a note listing what is stale; schema changes go to core, not into a copy here |
| `docs/streaming/`'s links to `../spec/` | to be repointed at core's files with the above |
| Sign-in and accounts | the contract is `zlktr-server`'s `docs/spec/sign-in.md` (device code shown by the desktop, access plus rotating refresh token, JSON toward the server). Reviewed and accepted from here. On zlktr-server's `main` at 6468d0e: revocation ends every token and socket at once; a socket closes with `expired` when its token ends; the code request requires the desktop's `uid` |
| Secrets on macOS | proposed in [platform.md](spec/platform.md) (data protection keychain, this device only); not decided |
| `zlktr serve` | **done** for the unit (Colin, 2026-11-26; zlktr-xz D127): on the unit it pairs, shows pages of files, loads songs and plays ([desktop-discovery.md](streaming/desktop-discovery.md)). Still owed before it serves anyone else: positional reads, not whole files in memory; each walk step opened relative to its directory with no-follow; the seal |
| How work reached `main` | the streaming session committed in its worktree (branch `worktree-bridge-cse_01EgJTEGHCMDmCp2VvpE2XNf`) and this checkout fast-forwarded `main` to it. Nothing has a remote; nothing is pushed |
