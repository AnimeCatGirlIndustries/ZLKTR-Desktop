# Data streaming between the desktop and a controller

The desktop's side of moving data to and from a controller (an XDJ-XZ running xzii) over
9P2000. Written 2026-11-22. Its sources are the sessions that own each part, which were asked
by message that day, and a read of `../xzii` (main 71e90c0b), `../zlktr-core` (main 6f31f32)
and the desktop's draft specs. Nothing described here is built on the desktop.

**Scope.** A desktop and a controller on one local network. Most data flows to the
controller: tracks, their rows, their assets and settings. Backup flows the other way: the
desktop pulls a stick's library, its settings and what was played at a gig. Either end may
attach to the other, because every device serves the same tree. **Out of scope:** venues,
visits, locks, the server's relay and the internet path (later), and a controller playing
from another controller.

| You want | Go to |
|---|---|
| What must be true, numbered, with where each came from | [requirements.md](requirements.md) |
| The controller as a peer: hardware, threads, memory, the stick, the network, its 9P limits | [controller.md](controller.md) |
| How the desktop does it: roles, connections, push, backup, serving, pairing, sealing, threads | [design.md](design.md) |
| The fields of the sync batches and events, drafted for `zlktr-core` to own | [records.md](records.md) |
| The order of work, how each step is tested, who else it waits on | [plan.md](plan.md) |
| Gaps, contradictions, risks and decisions for Colin | [open.md](open.md) |
| The proof of concept: what runs, how to run it, on the host and in the emulator | [poc.md](poc.md) |

## How this sits with the other documents

| Document | Owner | Relation |
|---|---|---|
| `docs/spec/api.md`, `sync.md`, `schema.md` (on `main` since 47f7d01) | the zlktr-desktop session that wrote them | the tree, the merge rules, the tables. This set builds on them and does not repeat them. Where this set needs one of them changed, it says so in [open.md](open.md) |
| `../zlktr-core/docs/spec/ninep.md`, `wire.md` | zlktr-core | the codec, pairing and the rules for records. They are built or specified there |
| `../xzii/docs/components/deck/notes/remote-plan.md` | xzii Library/Disk | what the deck's tree serves, its hand-off to the disk thread, and the write path |
| `../xzii/docs/components/deck/notes/streaming-plan.md` | xzii 9P Streaming | the deck's `deck-remote` thread, its client, the remote library, sealing, limits |
| `../xzii/docs/components/deck/notes/database-plan.md` | xzii Library Database | the deck's SQLite layer, `batch_rows`, the measurements |

## Words

These are added to the desktop's own (`docs/README.md`):

| Word | Means |
|---|---|
| Controller | a deck: the XDJ-XZ running xzii. "The deck" in xzii's documents |
| Push | the desktop writes into a controller's tree: a file into `incoming/` then `commit`, or rows into `apply` |
| Pull | the desktop reads from a controller's tree: `changes`, `library.db`, `settings`, or audio |
| Backup | a pull that leaves the desktop holding everything on a stick that cannot be made again |
| Top-up | a push of a few tracks to a stick that is in a controller |
| Serving | answering another device's 9P requests from one's own tree |
| Lull | a moment when no lane loaded from a stick is playing. The stick is written freely then |
| Seal | the encryption layer every connection runs inside once pairing has checked (ChaCha20-Poly1305) |
