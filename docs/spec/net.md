# The network

What this computer does on the local network: it serves files to a controller over 9P,
announces itself and hears other devices over mDNS, and pairs. The protocol, pairing, the
seal, the records and the discovery profile are core's
(`../zlktr-core/docs/spec/ninep.md`, `discovery.md`, `mdns.md`); this is the desktop's
side of them.

Source: `src/app/net/`, `platforms/posix/`. Started and stopped by the application's owner
([app.md](app.md)), which is told what happens here and never asked to wait for it.

## Parts

| File | Is |
|---|---|
| `Wire.zig` | a TCP stream's bytes for one of core's links: some bytes received, a link's bytes sent whole. Knows no 9P |
| `Remote.zig` | a device reached as a client: core's `ninep.link.Client` (16 files, 8 requests) over one stream. Its opening pairs by a code or resumes by a key; requests may be outstanding together |
| `Outward.zig` | the three things this computer asks of another device, each one connection: pair by the code it shows, list a directory, read a file whole. A failure is given in words |
| `Server.zig` | one accepted connection: core's `ninep.link.Server` over one stream, a task of its own, one lock a connection. A host that answers later does its work in tasks and calls `complete` |
| `Serve.zig` | the tree served, the accept loop, and what every connection shares: the folder, this device's name, the pairs table |
| `Discovery.zig` | core's `discovery` machine driven on one interface: the socket, the interface check, the answer's hold, retry |
| `Report.zig` | what these tasks tell whoever started them: a connection accepted or closed, a client attached, the code answered, discovery's standing, the devices heard |
| `Log.zig` | whole lines from concurrent tasks: the trace |
| `testing.zig` | the tests' own: a controller's server on core's machine, and a sink that keeps every report |
| `platforms/posix/Network.zig` | what `std.Io` does not carry: the multicast socket's options, a datagram's interface, destination and TTL, an accepted socket's keep-alive, signals |
| `platforms/posix/Interfaces.zig` | a snapshot of the local interfaces, and the choice of one by name |

## Serving

```
/device                      core's Device record: uid, kind desktop, name, program, connections free
/lib/                        one library; empty while nothing is shared
/lib/<library>/audio/<path>  the shared folder's files and folders, read-only
```

| Behaviour | |
|---|---|
| Listening | TCP, on every interface, at the port the application keeps: 5640 until set, 0 for any free one |
| A port another server listens on is refused, and said | the listener is the platform's (`platforms/posix/Network.zig`): `SO_REUSEADDR`, so a restart finds its port free at once, and never `SO_REUSEPORT`, which would let two servers share the port and the system deal connections between them. `std.Io`'s own reuse option sets both |
| Connections | eight at once, each a task; a ninth is closed as it is accepted. `device` says how many are free |
| A connection's limits | message size up to 128 KiB (a controller asks 64 KiB); 32 fids; 8 requests answered later at once; 64 nodes |
| The disk is never waited on while a request is answered | a walk's stats, a stat, an open and a read are each a task; the request is answered when its task ends, in whatever order they end |
| A file is read at the offset asked, through the handle its open made | nothing of a file is held in memory. A folder's entries are held while it is open |
| What is served | regular files and folders under the shared folder. Names beginning with a dot, links, and anything else are not listed and not walked |
| A file swapped for a link between its walk and its open is refused | the open checks the inode it stat'ed without following |
| Read-only | create, write, remove and wstat are refused `read_only`; an open for anything but reading is refused |
| A version | a file's qid version is its modification time in seconds, so a changed file is a new version |
| A library's name | sixteen hex digits from a hash of the shared folder's real path: the same across restarts |
| A vanished peer | keep-alive probes after 10 s idle, every 5 s, three times: let go in about 25 s |
| Sealed | every connection, from `Tattach` on, by core's link. There is no unsealed mode |

## Pairing

| Direction | How |
|---|---|
| This computer pairs with a controller | it connects to the controller as a client under its own uid and proves the six digits the controller shows. Both then hold one key, kept here in core's `ninep.pairs.Pairs` (four keys) |
| The controller connects back | it finds this computer by its announcement, and resumes with that key. No second code |
| A device with no key asks to attach here | it is answered only if a person asked for a code: one is then shown for a minute and allows three tries (core's `Pairs`). A `Tauth` never issues one |

Keys are held in memory only. A restart of either device is paired again: a code each
time a controller is switched on. A pairing that outlasts a restart is a later piece of
its own.

## Discovery

| Behaviour | |
|---|---|
| Announced | `_zlktr._tcp`, with PTR, SRV, TXT (`uid`, `kind=desktop`, `name`) and A together, as a controller's decoder requires; twice at start, a second apart. A goodbye (TTL 0) is sent before the socket closes, best effort |
| Heard | other devices' announcements and answers, kept by core's machine (eight devices); a question a minute |
| Answers | held at least 50 ms after the question, at most one a second |
| One interface, by name | the socket joins 224.0.0.251:5353 on it and shares the port with the system's responder. Its address may change; another interface is never followed. Which one is the person's choice from the networks found, or the application's at a first start with exactly one ([app.md](app.md)) |
| A datagram is taken only from that interface | by its ingress index, and addressed to the group or to the interface's own address. Truncated datagrams, and ones whose interface is unknown, are dropped |
| The interface is checked at most a second apart | a change withdraws the announcement where it can, closes the socket, joins again and announces the new address under the same uid and port |
| A failed attempt | closes its socket and is tried again after 1, 2, 4, 8, 16, then 30 s; the delay resets after a minute announced |
| Discovery never disturbs serving | the listener, connections, the uid and the keys kept outlive every discovery failure |
| IPv4 only | as a controller announces and connects today |

## Tests

`zig build test` on the host, loopback only: 20 in `src/app`, 9 in `platforms/posix`, 1 in
`platforms/headless`.

| Test (`src/app/net/test.zig`, `Discovery.zig`) | Shows |
|---|---|
| a client pairs with a controller, attaches, lists the root and reads device | this computer's client against a controller's tree |
| a deck-sized client pairs, finds the library, lists audio and reads a track whole; with no code shown it is refused | serving, at a controller's message size; no code from a `Tauth`; the attach reported |
| a second connection is served while the first is open and idle; requests outstanding together are each answered | a task a connection; answers out of order |
| a receive waiting on an idle peer is canceled, and says so | cancellation |
| `platforms/posix`: a port one server listens on is refused to a second, and is free again when the first has gone | the listener |
| `platforms/posix`: the networks found are each an interface once, never the loopback, at an address a device could reach | the networks |
| discovery retries open, send and receive failures, then withdraws before closing on cancellation | the retry ladder, each failure reported with its stage, and the goodbye's order |
| address changes cancel pending replies; idle link loss and rejoin rebuild only discovery | the interface's life |
| the desktop's announcement holds its PTR, SRV, TXT and A as the deck reads them | the records |
| a deck's question is answered after the hold, and a deck's announcement is heard and reported | the answer's hold; the devices heard |

Pairing outward, the return by key, and serving through discovery's retries are the
application's tests ([app.md](app.md)).

`tools/check-discovery.py` checks the packets of a running copy of the application with an
independent decoder (python-zeroconf): both announcements, an answer, the uid against the
9P challenge, the goodbye. It starts the headless shell; it has not been run since it was
changed to.

On the unit, 2026-12-12, the owner at the unit and at this computer: the application as
`ZLKTR.app` built from `cc91b0e` (core `171a8c4`), against the controller's flash root
built from its `8a878cf` (core `92a8597`, on the sealed link).

| What was done | Result |
|---|---|
| The application opened for the first time with no interface chosen and one network found | the system asked for the local-network permission; allowed |
| Pairing with the controller from the window | paired |
| The controller reading from this computer | files were sent over |

Pairing in the window is made from a row of Devices, which holds only what discovery
heard, and the controller reaches this computer by its announcement: so the announcement
left the bundle and the controller's was received, and the sealed resume and the reads
worked between the two cores. No number was taken: not which files or how many, on which
decks, how long a load took, or whether a track was heard.

Earlier, before the seal and before core's discovery machine, the desktop's `zlktr serve`
at `2d1e8fe` against the controller's RAM trials, the owner at the unit with the desktop's
and the controller's sessions, 2026-11-25 and 26:

| Trial (UTC) | Controller | What happened |
|---|---|---|
| first, 2026-11-25 | `383b829` | touching PAIR on the unit did nothing: the controller published no pairing state at start, so its controls refused PAIR while its screen drew the row as ready. Fixed in the controller at `c42909a` |
| second, 2026-11-26 04:54 to 05:09 | `c42909a` | no PAIR was attempted in the window |
| third, 05:14 to 05:29 | `c42909a` | the first pairing by a code on the unit succeeded; this computer listened and announced, but the controller never connected back: it did not tell its disk thread a peer had been published, nor schedule a retry while idle. Fixed at `9d0bf27` |
| fourth, 05:53 to 06:08 | `9d0bf27` | paired by the code; the controller connected back, authenticated by the kept key, 96 ms after pairing. Eight loads of five different WAV files from `lib/<library>/audio`, on both lanes, each with its frames and its 44,100 Hz rate as the served file's header gives them, each wholly resident 1.2 to 1.5 s after it was asked for. The owner heard the selected track play, loaded the other deck while the first played without fault, selected by encoder and by touch, and went through all three pages of the folder with NEXT and back with PREV |

Not shown in the fourth: playing on through a lost link, a session reconnecting, a selection
changed during a load, and the second lane heard on its own.

## Proposed

| Change | |
|---|---|
| What is served is the library | `lib/<uid>/` gains what core's `tree.md` gives a library when core has it; the shared folder becomes the library's roots, and what a controller browses is the deck view ([library.md](library.md)) |
| A track is loaded onto a controller's deck from here | by writing to the controller's `/dev`-like tree, which exposes its decks and controls as files. Allowed for a paired controller, refused by the controller on a locked or heard deck, and a setting here turns it off |

Proposed in core (`../zlktr-core/docs/ninep-plan.md`, "A play written back to the library
it came from"); core holds the command's grammar (`ctl`) and the refusal `not_kept`. This
computer's part, as the device that holds the library, is not built:

| Change | |
|---|---|
| A play made from what this computer serves is counted here | the tree gains a `ctl` file that takes `played <library> <play> track <uid>` or `file <path>`. The write to it succeeds once the play is kept, and a play named by its uid is counted once however often it arrives |
| Where it is kept | by the library's one write path (core's L15): the database where there is one, else the file's own tag. With only a shared folder and no database, the tag is all there is, and serving is then no longer read-only on this computer's side |
| An event | when a play is kept, and when one is refused, with core's word |

Agreed with core and `zlktr-xz`, built when the controller's side is:

| Change | |
|---|---|
| IPv6 | a socket a family with `IPV6_V6ONLY` set, one port for both listeners, AAAA announced, only stable addresses given to the machine, IPv4 tried first |
| Writing | core's client write requests, when built: a file sent to a drive that is in a controller |

## Open

| |
|---|
| The run of the application against the unit has no record but its report: a sitting that captures it (the events, the controller's log, what was loaded and heard) is still to be made |
| A folder swapped for a link below the shared folder is followed; an open beneath the root that follows nothing would close it |
| An interface that goes down and up with the same address between two checks is missed; a route-event source would see it |
| More than one interface at once; probing and conflict; known-answer suppression; unicast replies |
| The `/dev`-like tree's files, and whether this computer serves the same shape: core's `tree.md`, with `zlktr-xz` |
| This computer serves no `ctl`, so a play made from what it serves is not kept: core's rule is that a holder with no `ctl` is a play forgotten. Whether a play is kept before the library has a database, when keeping it means rewriting a tag in the person's audio file, is undecided |
| A read is not held to a deadline here. A controller drops a connection whose read takes too long, so audio a controller has loaded may need reading ahead |
| What happens when the person refuses the platform's local-network permission ([macos.md](macos.md)) |
