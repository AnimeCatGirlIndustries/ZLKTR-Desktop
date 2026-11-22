# Sync and file transfer

> **Moving to `zlktr-core`** (Colin, O14, 2026-11-22); core's is right where they differ,
> and this copy becomes a link. Known stale here: every 9P connection is sealed end to end
> with ChaCha20-Poly1305 from `Tattach` on, LAN included (Colin; core O30), so "no
> encryption" below is wrong; pairing is settled (CPace, core spec/ninep.md); core's 9P
> reference was plan9port, not `diod` or the kernel's client; `wstat` is not used for
> `incoming/`: `ctl commit` is the only commit and `Twstat` is refused; `commit` and
> `apply` answer only once synced, which can take a whole set, so the reader sets no
> deadline on them; a key is a stick's (Colin, server spec/devices.md), no longer a
> recommendation. The desktop's streaming work is in [../streaming/](../streaming/).

Draft 1, proposed; nothing is built. How changes and files move between two libraries.
The files that carry them are in [api.md](api.md); the tables are in [schema.md](schema.md).

## What sync is

Between two **libraries**, not two devices: the local library and a drive, wherever the
drive is (mounted on this computer, or in a deck on the network). Each direction is the
same operation.

| Step | Does |
|---|---|
| 1. Changes | rows written since the peer last had them are sent, by `rev` |
| 2. Matching | tracks are joined across the two libraries |
| 3. Merge | each incoming row is applied by its table's rule |
| 4. Files | audio and analysis the receiver lacks, for the tracks it was asked to hold, are copied and verified |

A drive does not hold the whole local library. Which tracks a drive holds is the DJ's
choice: the playlists and tracks they put on it. Steps 1 to 3 run over what both hold.

## Changes: a counter, not a clock

Every library has a change counter, `library.rev` of its own row. A transaction that
writes takes the next value and stamps it on every row it touches. A delete of a synced
row sets `deleted = 1` with a new `rev`; the row stays until every known peer has it.

For each peer, a library keeps two numbers: the peer's `rev` it holds up to, and its own
`rev` the peer holds up to. "What changed since" is then one index range a table
(`WHERE rev > ?`), on either side, with nothing compared.

A counter and not a wall clock because the deck has no wall clock at all
([schema.md](schema.md#sessions-and-plays)), and on a computer a clock that jumps would
lose or resurrect edits.

## Matching

| Case | Joined by |
|---|---|
| The row was copied from one library to the other before | `uid` |
| Both scanned the same audio independently | `audio_key` of stem 0, with equal `frames`; the receiver's track takes the sender's `uid` |
| Neither | a new track on the receiver |

## Merge rules

One rule a table. Each is chosen so that no question is put to the DJ in the ordinary case.

| Rows | Rule | Because |
|---|---|---|
| `play` | union by `uid`; never changed once ended | a play happened; both sides keep it. `play_count` and `last_played_ms` are recomputed from the union, so counts made on a drive and on the computer add up instead of overwriting |
| `session` | union by `uid`; `name` from the side that changed it; `started_ms` from whichever side has one | the desktop is what dates a session the deck wrote |
| `note` | union by `uid`; a body edited on one side only since the last sync, that side's; on both, the local library's | notes are added far more than edited, and the deck cannot stamp an edit with a time |
| `track`'s descriptive fields, `rating`, `colour`, variation | changed on one side only since the last sync: that side. Changed on both: the local library's, and the drive's value is kept in a conflict list the desktop shows | the computer is where editing is done |
| `point` | by slot: a slot changed on one side only since the last sync takes that side's value; a slot changed on both takes the local library's, and the drive's goes to the conflict list | a cue set at a gig must not be lost to an unrelated edit at home |
| `list`, `list_track` | a list changed on one side only: that side, whole. On both: the local library's, the other kept as a copy named for its drive | merging two reorderings invents an order nobody made |
| `tag`, `track_tag` | union; a delete wins over no change | |
| `file`, `root`, `library`, `device` | not merged: each library describes its own files and peers | |
| `library.sign_alg`, `library.sign_key` | never carried by sync, in either direction: written when a drive is prepared and by nothing else | a drive is its own library with its own key, so a lost stick is invalidated alone (the server's session's recommendation to Colin; not yet his decision) |

### Who merges, and in what order

A merge is the desktop's alone. The deck appends plays to the library on its stick and
never merges; a batch arriving over the API for a stick in a deck was merged by the
desktop before it was sent.

The desktop writes merged plays in play order, setting each track's `last_played_rev` as
it goes, so that the receiving library's `rev` order is play order as far as anything
knows it:

| Order | By |
|---|---|
| Sessions that have a `started_ms` | that time |
| Plays within a session | `loaded_at_ms` |
| Sessions with no `started_ms` | after those that have one, in their origin library's `rev` order |

Agreed with xzii's Library/Disk position.

## Files

| Topic | Proposed |
|---|---|
| What is copied | a track's audio files, its analysis file, and its rows |
| Where it lands on a drive | audio under one directory the desktop owns on that drive, laid out as `Artist/Album/file` from the tags; the DJ's own folders already on the drive are indexed where they are and never moved. Analysis under `XZII/analysis/` |
| Who sends, who stores | the sender writes the file into the holder's tree (`incoming/`); the device that holds the drive stores it. One connection, one direction; on a deck the bytes reach the stick only through its disk thread ([api.md](api.md#sending-files-to-a-library)) |
| Written how | to another name, synced, renamed: the rule every write to a drive follows (xzii `storage.md`, "The stick") |
| Verified | the holder computes the file's `content_hash` as it writes and compares with the sender's at `commit`, before the rename; the rows are applied after the files they name are in place |
| Resumed | by file: a file is whole or absent, so a broken sync restarts at the first file not there |
| While a set plays | on the deck, a transfer is work of the lowest priority on the disk thread, cut into chunks, and never starts a chunk longer than the audio ahead of the playheads (the bound xzii's plan sets for every write) |

## The file protocol: 9P

Decided by Colin, 2026-11-21: files and frames move by 9P, not HTTP. Playing across the
network is not built now and is planned for, so the protocol is chosen for it: a stream of
frames is sent this way, and it sits on the disk I/O the deck already has. HTTP would
bring a great deal that reading bytes at an offset does not need.

9P is a file system as messages (walk, open, read at an offset, write, stat), thirteen
requests of fixed little-endian layout. The dialect is the original 9P2000, not the
`.L` variant made for Linux's kernel client ([api.md](api.md#the-protocol)).

### How it sits on the disk thread

The disk thread's unit of work is one page: bytes of one file from an offset, read through
the ring into an arena page, published, and the order of reading decided again. A 9P read
is the same sentence with a socket in place of a file.

| The disk thread today (xzii `storage.md`) | Over 9P |
|---|---|
| A lane has an open file | a lane has a fid: `walk` to the file, `open` |
| A WAV's or AIFF's page is one read at the frame's own offset (`pcm.Info.offsetOf`), 24,576 bytes, issued through the ring straight into the arena page | one `Tread(fid, offset, count)`. The reply is read into two buffers, the 11-byte `Rread` header and then the arena page (a vectored read on the ring), so the audio is not copied |
| A FLAC's page is a fill: the frame holding the page's first frame is found, then several reads and a decode, each read synchronous in the thread's turn | each of those reads is a round trip the thread waits out, with every other lane behind it. 2 ms a read on a stick; unbounded on a network unless each carries the deadline. A FLAC lane on a connection is not promised until its cost a page is measured |
| One read in flight; every page taken is published before the next decision | one `Tread` in flight a connection, by the same rule. The tag is there for `flush`, not for pipelining |
| A load opens the file, asks its size and reads its header and tags, synchronously | `Twalk` and `Topen`, `Tstat`, then `Tread`s: round trips that block the thread at a load, each bounded by the same deadline |
| A read that fails publishes silence and is counted; a lane never waits on a page that cannot be read | a `Tread` unanswered within its deadline **drops the connection**: every lane on it gets the pulled stick's answer. A late `Rread` on a kept connection would still arrive and have to be consumed, or every later reply is out of step; keeping it means `Tflush` and tags tracked until `Rflush`. The first version takes the one rule that is already built, and a connection that misses a deadline is not one to keep playing from |
| A stick pulled: files closed, pages silent, `gone` once a lane | a connection lost: fids forgotten, pages silent, `gone` once a lane. The same answer for the same fault |
| `urgency` and `ahead` decide whether other work may go first | unchanged: they know nothing of where bytes come from |

So the `Reader`, the schedule, the reservation and the arena do not change, and neither
does anything a deck thread sees. What changes is in two places, both of which exist
(checked against the thread by its owner, xzii's Library/Disk position):

| Place | Today | Then |
|---|---|---|
| `Files`, the type the thread's machine (`deck/stream/disk.zig`) is generic over: `present`, `open(path)`, `close`, `size`, `readAt(handle, offset, buffer)`. Everything that is not a plain page read goes through `readAt`, synchronously: headers, tags, a FLAC's search and fills | a handle is a stick's descriptor | a handle is a descriptor or a fid |
| The ring's read (`deck/runtime/Disk.zig`): the one thing issued asynchronously, one in flight, its completion calling `machine.finished` | a read of a file | a read of a file, or a `Tread` sent and its reply awaited |

A TCP stream delivers a reply in pieces. On the deck the read is asked for whole ("wait
for all of it"): it completes once, when the last byte is in, and the thread sits in its
ring meanwhile as it does for a stick's read. So a page read stays one thing in flight
with one completion, the codec is functions over whole messages with no state between
completions, and the deadline is one timeout linked to that one read. The disk thread's
owner chose this over a codec that carries a partial reply: that would add a state the
dropped-connection path has to clear, and buy nothing.

A transfer onto a stick is the other direction: the sender writes, and the deck's server
hands each chunk to the disk thread, which writes it as its copy between sticks would (one
file at a time, chunked between page reads, progress in a table), with a socket as its
source. A deck reading files *from* another device, as a client, is the playing case
below and is not needed for a transfer.

### Choices

| Choice | Because |
|---|---|
| Our own client in the program, on its ring, with our deadlines. Not the kernel's `v9fs` mount | a cable pulled under a kernel 9P mount over TCP leaves the reading thread stuck in a system call it cannot abandon, and the disk thread also serves the sticks. "A fault is normal operation" needs the deadline to be ours. It also keeps the kernel project out of it: no `CONFIG_NET_9P` |
| One implementation, both roles | the desktop serves its local library and reads a deck's sticks; the deck does the same the other way. One codec, written as functions over bytes with no I/O of its own, so the deck drives it from its ring and the desktop from `std.Io`. Host-tested against itself and against `diod` and the kernel's client as references |
| The messages | all of 9P2000 and nothing added: `version`, `attach`, `walk`, `open`, `create`, `read`, `write`, `clunk`, `stat`, `wstat` (a rename, and a sync), `flush`, `remove`, `error`; `auth` when pairing is decided |
| `msize` | 1 MiB asked for, and never accepted below 32 KiB (a page of 24,576 bytes and its header), so a page is always one round trip and a copy is not chopped small; **to measure** on the unit's Ethernet port (its speed is not known here) against the stick's 20 MiB/s |
| What is exported | the device's one tree ([api.md](api.md#the-tree)): under `lib/<library uid>/`, `audio/<file path>` and `analysis/<hh>/<key>.anl`. Nothing outside a library's roots can be named |
| Above it, ours | 9P has no encryption, no real authentication, no checksum and no resume. A transfer is verified by the file's hash before its rename and resumed by file; who may attach is settled by pairing ([findings](../findings.md#decided), D4) |

### Planned for now, built later: playing across the network

What the first build must leave room for, so that playing from another device's library is
an addition and not a redesign:

The case Colin named (2026-11-21): one device streaming off another, as linked CDJ-2000s
play from the stick in one of them, and as a port of this software to such a player
would. So the far end of a connection is as likely another deck as a computer, and a
device may have no drive of its own.

| Leave room for | By |
|---|---|
| A deck that serves, not only reads | every device exports the libraries it holds by 9P, a deck included: the serving end's reads are more work for its disk thread, at the lowest priority behind its own playing decks, bounded as a transfer is |
| A stick pulled from the serving deck | reaches the reader at once as an error on its fids; the reader gives its lanes the pulled-stick answer |
| How many remote lanes a deck may serve while its own play | a number **to measure**, not assume: a served read is one more claimant on a stick that gives about 20 MiB a second, one request at a time |
| A device with no library of its own | nothing assumes a device holds a drive: its browser, loads and plays all name a library by `uid`, wherever it is. Plays are written to the library the track is in, by the device that holds it, on the player's behalf |
| More than two devices, and devices of other kinds | `DeviceKind` grows by a case; a device's decks are a list, not two |
| A lane whose bytes come from a connection | the source union above, from the first transfer on, though only the file case reads for a lane at first |
| A library that is not a mount | a track is named by library and track `uid` everywhere, never by a path under `/run/stick`; `LibraryState.where` already says here, local, or on a device |
| A slower, less certain source | what is kept ahead of a playhead and around each point is a number a source: a network source wants more than a stick's 2 s, **to measure**. The reservation is still made before anything is read and a load that cannot keep its promises is refused |
| A connection that drops mid-track | the pulled-stick answer; whether a lane then holds what it has or stops is the deck's decision when it is built |
| The analysis file | it is read over the same connection from the same export |

### Everything else is in the same tree

Decided by Colin (2026-11-21): 9P for everything. A device's state, a screen of rows, a
change batch, a load asked for and a job's progress are files in the one tree a device
serves ([api.md](api.md)); there is no HTTP.

## Gaps

| Gap |
|---|
| Nothing here is measured: a 9P read's round trip on the unit, a sync of 1,000 tracks, the merge's cost on the deck |
| On xzii's side, raised there by Library/Disk: the disk thread doing network I/O reverses what the Timing position was told (that it does none), so the socket's place among the threads and beside Link on the Ethernet is to agree with Timing and Runtime/Supervisor; and a transfer needs the disk thread's write path, which does not exist yet |
| Playing across the network is planned and not designed past the table above: what must be resident ahead for a network source, and what a lane does when its connection drops |
| Deleting from a drive: when a track removed from the local library is removed from a drive, and whether its file goes with it |
| Conflict list: where the desktop keeps the losing side's values |
| Discovery and pairing are decisions, not designs: [findings](../findings.md#decisions-for-colin) |
