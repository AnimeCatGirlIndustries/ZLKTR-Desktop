# The network

What this computer does on the local network: it serves files to a controller over 9P,
announces itself and hears other devices over mDNS, and pairs. The protocol, pairing, the
seal, the records and the discovery profile are core's
(`../zlktr-core/docs/spec/ninep.md`, `discovery.md`, `mdns.md`); this is the desktop's
side of them.

Source: `src/app/net/`, `platforms/posix/`. Run today by `src/cli/main.zig` as
`zlktr serve`; [plan](../plan.md) step 2 moves it under the application's owner.

## Parts

| File | Is |
|---|---|
| `Wire.zig` | a TCP stream's bytes for one of core's links: some bytes received, a link's bytes sent whole. Knows no 9P |
| `Remote.zig` | a device reached as a client: core's `ninep.link.Client` (16 files, 8 requests) over one stream. Its opening pairs by a code or resumes by a key; requests may be outstanding together |
| `Server.zig` | one accepted connection: core's `ninep.link.Server` over one stream, a task of its own, one lock a connection. A host that answers later does its work in tasks and calls `complete` |
| `Serve.zig` | the tree served, the listener, the pairs table, and outward pairing |
| `Discovery.zig` | core's `discovery` machine driven on one interface: the socket, the interface check, the answer's hold, retry |
| `Log.zig` | whole lines from concurrent tasks |
| `FakeDeck.zig` | a stand-in controller's server; the tests use it |
| `platforms/posix/Network.zig` | what `std.Io` does not carry: the multicast socket's options, a datagram's interface, destination and TTL, an accepted socket's keep-alive, signals |
| `platforms/posix/Interfaces.zig` | a snapshot of the local interfaces, and the choice of one by name |

## Serving

```
/device                      core's Device record: uid, kind desktop, name, program, connections free
/lib/                        one library
/lib/<library>/audio/<path>  the shared folder's files and folders, read-only
```

| Behaviour | |
|---|---|
| Listening | TCP, port 5640 unless told; loopback, or every interface when asked |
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
| A device with no key asks to attach here | a code is issued and printed, lives a minute and allows three tries (core's `Pairs`) |

Keys are held in memory only. A restart of either device is paired again: a code each
time a controller is switched on. A pairing that outlasts a restart is a later piece of
its own.

## Discovery

| Behaviour | |
|---|---|
| Announced | `_zlktr._tcp`, with PTR, SRV, TXT (`uid`, `kind=desktop`, `name`) and A together, as a controller's decoder requires; twice at start, a second apart. A goodbye (TTL 0) is sent before the socket closes, best effort |
| Heard | other devices' announcements and answers, kept by core's machine (eight devices); a question a minute |
| Answers | held at least 50 ms after the question, at most one a second |
| One interface, by name | the socket joins 224.0.0.251:5353 on it and shares the port with the system's responder. Its address may change; another interface is never followed |
| A datagram is taken only from that interface | by its ingress index, and addressed to the group or to the interface's own address. Truncated datagrams, and ones whose interface is unknown, are dropped |
| The interface is checked at most a second apart | a change withdraws the announcement where it can, closes the socket, joins again and announces the new address under the same uid and port |
| A failed attempt | closes its socket and is tried again after 1, 2, 4, 8, 16, then 30 s; the delay resets after a minute announced |
| Discovery never disturbs serving | the listener, connections, the uid and the keys kept outlive every discovery failure |
| IPv4 only | as a controller announces and connects today |

## Tests

`zig build test` on the host, loopback only: 12 in `src/app`, 7 in `platforms/posix`, 1 in
`src/cli`.

| Test (`src/app/net/test.zig`, `Discovery.zig`) | Shows |
|---|---|
| a deck-sized client pairs, finds the library, lists audio and reads a track whole | serving, at a controller's message size |
| a second connection is served while the first is open and idle; requests outstanding together are each answered | a task a connection; answers out of order |
| discovery failures preserve active file access and retained reciprocal pairing across reconnects | outward pairing, the return by key, and serving through discovery's retries |
| a receive waiting on an idle peer is canceled, and says so | cancellation |
| discovery retries open, send and receive failures, then withdraws before closing on cancellation | the retry ladder and the goodbye's order |
| address changes cancel pending replies; idle link loss and rejoin rebuild only discovery | the interface's life |
| the desktop's announcement holds its PTR, SRV, TXT and A as the deck reads them | the records |

`tools/check-discovery.py` checks the packets of a running server with an independent
decoder (python-zeroconf): both announcements, an answer, the uid against the 9P
challenge, the goodbye.

On the unit: a controller paired, found this computer, connected back, browsed
`lib/<library>/audio` and loaded and played files from it on both decks. That run was
before the seal and before core's discovery machine; its evidence is
`../xz-vault/sittings/20261125-ninep-browser/` and
`../xz-vault/runs/zlktr-desktop/20261125-unit-pairing/`.

## Proposed

With the application ([app.md](app.md)):

| Change | |
|---|---|
| The owner holds the uid, the name, the pairs table and the devices | `Serve.serve` is taken apart: the listener and the tree stay in `net`, started and stopped by the owner |
| The uid is drawn once and kept | today it is drawn at each start. A controller's key is looked up by uid, and the server's sign-in names a desktop by it |
| Devices heard are published | today they are only logged |
| This computer's code is issued when a person asks | today an unknown device's `Tauth` issues one. Core's rule is that a code is shown only by a person at the device |
| Outward pairing names a device heard | the address comes from discovery, not from a person |
| The interface is chosen in the window from those found | |
| `FakeDeck.zig` becomes the tests' own controller | imported by tests alone |
| What is served is the library | `lib/<uid>/` gains what core's `tree.md` gives a library when core has it; the shared folder becomes the library's roots, and what a controller browses is the deck view ([library.md](library.md)) |
| A track is loaded onto a controller's deck from here | by writing to the controller's `/dev`-like tree, which exposes its decks and controls as files. Allowed for a paired controller, refused by the controller on a locked or heard deck, and a setting here turns it off |

Proposed in core (`../zlktr-core/docs/ninep-plan.md`, "A play written back to the library
it came from"), and this computer's part as the device that holds the library:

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
| A controller on core's sealed link has not been run against this computer's server. The server running on the workstation for sittings is an earlier build that a sealed controller cannot open a session with |
| A folder swapped for a link below the shared folder is followed; an open beneath the root that follows nothing would close it |
| An interface that goes down and up with the same address between two checks is missed; a route-event source would see it |
| More than one interface at once; probing and conflict; known-answer suppression; unicast replies |
| The `/dev`-like tree's files, and whether this computer serves the same shape: core's `tree.md`, with `zlktr-xz` |
| Whether a play is taken before the library has a database (plan steps 2 to 5), when keeping it means rewriting a tag in the person's audio file, or refused `read_only` until step 6 |
| A read is not held to a deadline here. A controller drops a connection whose read takes too long, so audio a controller has loaded may need reading ahead |
| What happens when the person refuses the platform's local-network permission ([macos.md](macos.md)) |
