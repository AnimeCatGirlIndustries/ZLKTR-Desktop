# Serving

Status: Built.

Source: `src/app/net/Serve.zig`, `src/app/net/Server.zig`, `src/app/net/Wire.zig`,
`src/app/net/Log.zig`, `platforms/posix/Network.zig`.

The folders a person added, served to players over 9P. What a machine's files are, and who may ask for
them, is [defined](../../../docs/specs/link/machines-files.md). The protocol, the seal and the tree's
fixed places are core's ([ninep.md](../../../zlktr-core/docs/spec/ninep.md),
[tree.md](../../../zlktr-core/docs/spec/tree.md#the-fixed-places-defined-once)). Here are what is
below `audio/`, the `device` record, and how requests share this computer's disks.

## Implements

| | |
|---|---|
| spec:link/who-talks#answers-on-all "A machine answers a connection on every network it is on" | TCP on every interface, at the port [kept](kept-files.md) |
| spec:link/who-talks#proved-first "A connection gives nothing until the machine that began it has proved a code or a kept key" | by a kept key alone: this computer shows no code ([pairing](pairing.md)) |
| spec:link/who-talks#sealed "From the proof on, everything in both directions is sealed" | core's link, from `Tattach` on |
| spec:link/machines-files#read-only "Nothing in the tree can be written, made, renamed or removed by another machine" | create, remove and wstat are refused `read_only`, and so is an open for anything but reading. `ctl` alone is opened to write, and to nothing else: [plays](plays-kept.md) |
| spec:link/machines-files#left-out "A name that begins with a dot, a link, a name that is no text and a path too long are neither listed nor opened" | `Root.takes`, for a walk, a listing and the scan alike. So is anything that is neither a file nor a folder |
| spec:link/machines-files#root-removed "What was open of it is read on to its end" | whoever uses a root holds it. Its folder is closed when the last lets go |
| spec:link/machines-files#stamp | the file's modification time in whole seconds, as its qid's version. A converted file's is its source's |
| spec:link/machines-files#files-converted | [converted files](converted-files.md) |

## Interfaces

`Serve.run` is a task of the [application's](application.md): the accept loop, and a task for each
connection (`Server.zig`) over core's `ninep.link.Server`. What every connection shares is
`Serve.Shared`: the roots, this desktop's name, the kept keys, the converted tracks and the log of
plays. `add` and `remove` change the roots while connections are served. What happens is reported
(`Report.zig`): a connection accepted, closed or turned away, a client attached.

```
/device                             core's Device record
/ctl                                core's commands, written one a write: `played`
/lib/<library>/audio/<root>/<path>  the root's files and folders
```

`<library>` is the library's uid, and `<root>` the name the folder is [served under](folders-and-scan.md#a-root).

### The trace

`trace on` ([a command](application.md#commands)) says each message of the connections accepted from
then on, a line each on the process's log, by one clock in microseconds: spec:link/who-talks#tell-each.
`#1` is the connection, by the order they were accepted in:

```
9P #1 11608407 us <- tread, 23 bytes, waited for 76 us, taken up after 1 us
9P #1 11608592 us -> sealed, 65556 bytes, held up for 0 us, made in 169 us, in the socket after 7 us
```

| Said | Is |
|---|---|
| `<-`, its time | when this program had the bytes that made the message whole |
| `waited for` | how long it was waiting for them. Near 0, they may have come earlier: a receive is not begun while a reply is being sent, past the one that was waiting when the sending began, so the time is the latest the message can have come |
| `taken up after` | how long it then waited for the connection: for replies being made and sent, and requests before it being taken up |
| `->`, its time | when the sending of the reply began |
| `held up for` | how long the reply, its bytes read, had waited for the connection: for the replies before it to be made and sent |
| `made in` | how long it was copied and sealed; for one answered at once, all of its answering |
| `in the socket after` | how long until the system had taken all of it: the time of a copy while there is room, and of the wire and the device's reading when there is none. Its last byte is not on the wire yet |
| `not taken` | the sending failed; the connection ends. One that is still being sent has no line yet |
| A size | of a message, in the clear; of a sealed reply's record, 20 bytes more than its message |

With one request outstanding, from its arrival to its reply's sending is this computer's part,
and from the reply in the socket to the next request is the wire, the way back and the device's
turn. With several, `taken up after` and `held up for` are waits for the connection while
earlier requests are taken up and earlier replies are made and sent: how much of that was this
computer's is on those replies' own lines, by `made in`, and how much the socket's by `in the
socket after`. Add those up, and the waits to neither side. The next request may then have been
sent before the reply. A sealed reply says neither its type nor its request: replies go out in
the order they were made, which need not be the requests'. The lines are in the order they were
written, so one may have an earlier time than the line above it. Writing them takes time with
the connection held, more on a slow standard error. What ends a connection has no line.

## Behaviour

### Requests

- **The disk is never waited on while a request is answered.** A walk's stats, a stat, an open, a
  read and a play are each a task, and the request is answered when its task ends, in whatever order
  they end.
- A file served as it is is read at the offset asked, through the handle its open made, and nothing
  of it is held in memory. A converted file is held whole.
- A file swapped for a link between its walk and its open is refused: the open looks at the path
  without following a link, and refuses where the file it then opened has another inode.
- A request given up keeps none of the connection's 8: its task has one of 8 places more until the
  disk lets it go, and a wait for a conversion ends at once.
- An open the system refuses for want of a handle is refused `read_failed`, and the connection goes
  on. An open folder holds a handle, as an open file does.
- A root removed, or whose folder went, is `no_such_file` to a walk, a stat and an open from then on.
- `audio/` lists the roots by name, with no disk asked, and with none served is empty. So a volume
  that does not answer holds up no listing of the others.

### A folder's listing

- Its open takes a handle and reads nothing. Each read makes the entries that fit the reply, on from
  where the last ended, so a folder of any size holds its handle, its place, the few names the system
  gave last (2 KiB) and at most one entry.
- As 9P has it, a read begins at 0, which begins the folder again, or where the last one ended.
  Another offset is refused `malformed`, and a second read of the fid while one is under way `busy`.
  A read of `/`, `lib/` or the library with no room for its next entry, or from an offset that is
  neither an entry's start nor the end, is refused `malformed` too.
- After a read that was given up or failed the folder is read from 0. One given up goes on to its own
  end first, and until then the next is `busy`.
- Once a read has an entry and has taken its time it answers with what it has. An empty answer is the
  end alone. The time is looked at after every name. One file whose header is slow to come cannot be
  cut short and may pass it, and so may a long run of names that are not served before the first
  entry.
- An entry added or removed while a folder is read may be missed, or be given twice: the system's own
  directory read says no more.

### A connection's life

- A port another server listens on is refused, and said. The listener is `platforms/posix`'s:
  `SO_REUSEADDR`, so a restart finds its port free at once, and never `SO_REUSEPORT`, which would let
  two servers share the port and the system deal connections between them. `std.Io`'s own option sets
  both.
- One that has proved no key when an opening's time is out is closed, whatever it goes on sending and
  whether or not it reads what it is answered: it holds one of the eight places, and keeps a Mac
  awake. One that has is held for as long as its peer keeps it.

## Limits and budgets

| | |
|---|---|
| Connections | 8 at once, each a task. A ninth is closed as it is accepted. `device` says how many are free |
| An opening | 5 s from the accept to the proof of a key (`Outward.open_ms`) |
| A vanished peer | asked after 10 s idle, every 5 s, three times: let go in about 25 s |
| A message | up to 64 KiB (`Wire.msize`), which is what a player asks |
| A connection | 32 fids, 64 nodes, 8 requests answered later at once. Each of its 16 places has a buffer of 64 KiB, 1 MiB in all. With all 16 held the next request that needs one is refused `busy` |
| A folder's read | answers within 1 s where it can (`Serve.folder_turn_ns`): a player gives an answer 10 s |
| A name | 765 bytes, by core's `files.op.isName` |
| A path | the whole of it, from `lib/`, 4,096 bytes, as a player holds it, and the part below the root what this system opens in one call: 1,023 bytes on macOS. A name whose path would pass either is neither listed nor walked, so nothing is listed that cannot be opened, and a [scan](folders-and-scan.md#the-scan) says how many it left out. On macOS the root's name takes nothing from that. On Linux a longer name leaves less |

## How it is checked

`src/app/net/Serve.zig` and `src/app/net/test.zig`, whose player is core's own session over the
loopback (`src/app/net/testing.zig`). The path's limit is tested at exactly its bytes, on Linux at a
whole path of 4,096, and a byte past it.

The umbrella's `tools/test desktop-deck` runs the headless program on Linux against the player's own
network and disk threads, each in a container on a network of theirs: they pair, and the player
lists, reads and reports a play. It reads the longest path too.

| Not shown | |
|---|---|
| The trace with several requests outstanding, or a send that waits | by reading |
| Of two opens of one fid outstanding together | the refusal of the later (`busy`), and a file served as it is |
| A name over 765 bytes | by reading: APFS holds none over 255 |
| A name that is not UTF-8, on macOS | the test runs on Linux alone, since macOS makes none |
| That the library is named by its own uid | no test would fail if another uid's text were served |

## Open

| Open | Settled by |
|---|---|
| A folder swapped for a link below a root is followed | an open beneath the root that follows nothing |
| A disk that does not answer keeps the task of a request given up: once 16 are held, the next is refused `busy` until the disk answers | none asked for |
| A listing reads the header, tags and pictures of every file in the folder it has no size for. A folder of thousands of files on a slow disk is long to list the first time, one of more than 16,384 files is read again at every listing, and a file whose bytes are elsewhere (a cloud provider's placeholder) is fetched by a browse | the stored library, which has each file's facts |
| No volume was unplugged under a served root: a test renames the folder. A folder served is held open, so the system may refuse to eject its disk until it is removed | a disk pulled, and one ejected |
| No player has loaded or played a file at the longest path | a load of one |
| A sitting with a unit that captures the events, the player's log and what was heard | [the plan](../plan.md#checks-still-to-make) |
| Proposed: what is served becomes the library, `lib/<library>/` gaining what core's [tree.md](../../../zlktr-core/docs/spec/tree.md) gives one, and over a tied drive's grant that profile's lists ([tied drives](tied-drives.md)) | core, when it has it |
| Proposed: a track loaded onto a player's deck from here, by writing to a tree the player serves. Allowed for a paired player, refused by the player on a locked or heard deck, and a setting here turns it off | the player's tree, with zlktr-xz |
| Proposed: a file sent to a drive that is in a player | core's write requests, and the player's side |
