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
| `Remote.zig` | a device reached as a client: core's `ninep.link.Client` (16 files, 8 requests) over one stream. Its opening pairs by a code or resumes by a key. The program pairs by it and asks nothing more; the tests read this computer's own files through it, with requests outstanding together |
| `Outward.zig` | the one thing this computer asks of another device, in one connection: to pair by the code it shows. How long it waits is [below](#calling-a-device). A failure is given in words |
| `Server.zig` | one accepted connection: core's `ninep.link.Server` over one stream, a task of its own, one lock a connection. A host that answers later does its work in tasks and calls `complete` |
| `Converted.zig` | the served folders' audio in a deck's page form: which files are served converted, each one's size before a sample is made, the conversion, and the converted tracks held ([Converted files](#converted-files)) |
| `Serve.zig` | the tree served, the accept loop, and what every connection shares: the roots, this device's name, the pairs table |
| `Plays.zig` | the plays other devices report of this computer's files: the log they are kept in, and the turn each report takes ([Plays](#plays)) |
| `Discovery.zig` | core's `discovery` machine driven on one interface: the socket, the interface check, the answer's hold, retry |
| `Report.zig` | what these tasks tell whoever started them: a connection accepted or closed, a client attached, discovery's standing, the devices heard, a play that could not be kept, lines of the log that are no play |
| `Log.zig` | whole lines from concurrent tasks: [the trace](#the-trace) |
| `testing.zig` | the tests' own: a controller's side of a pairing, a sink that keeps every report, and a file opened, read whole or closed over a `Remote` |
| `platforms/posix/Network.zig` | what `std.Io` does not carry: the multicast socket's options, a datagram's interface, destination and TTL, an accepted socket's keep-alive, signals |
| `platforms/posix/Interfaces.zig` | a snapshot of the local interfaces, and the choice of one by name |

## Serving

```
/device                      core's Device record: uid, kind desktop, name, program, connections free
/ctl                         core's commands, written one a write: `played` ([Plays](#plays))
/lib/<library>/audio/        this computer's one library: a folder a root served
/lib/<library>/audio/<root>/<path>  the root's files and folders, read-only: a file a deck
                             plays in a deck's page form, any other as it is
```

| Behaviour | |
|---|---|
| Listening | TCP, on every interface, at the port the application keeps: 5640 until set, 0 for any free one |
| A port another server listens on is refused, and said | the listener is the platform's (`platforms/posix/Network.zig`): `SO_REUSEADDR`, so a restart finds its port free at once, and never `SO_REUSEPORT`, which would let two servers share the port and the system deal connections between them. `std.Io`'s own reuse option sets both |
| Connections | eight at once, each a task; a ninth is closed as it is accepted. `device` says how many are free |
| A connection's limits | message size up to 128 KiB (a controller asks 64 KiB); 32 fids; 8 requests answered later at once; 64 nodes. A request given up keeps none of the 8: its task has one of 8 places more until the disk lets it go, and a wait for a conversion ends at once. With all 16 held the next request that needs one is refused `busy`. A place's buffer is 128 KiB, 2 MiB a connection |
| The disk is never waited on while a request is answered | a walk's stats, a stat, an open, a read and a play are each a task; the request is answered when its task ends, in whatever order they end |
| A file served as it is is read at the offset asked, through the handle its open made | nothing of it is held in memory. A converted file is held whole ([Converted files](#converted-files)) |
| `/`, `device`, `ctl`, `lib/`, the library and `audio/` are core's | their names, qids, stats, walks and listings are `ninep.tree`'s (`../zlktr-core/docs/spec/tree.md`, The fixed places, defined once). Here are what is below `audio/` and the `device` record. A read of `/`, `lib/` or the library with no room for its next entry is refused `malformed`, and so is one from an offset that is neither an entry's start nor the end. With no root served `audio/` is empty |
| A folder is read a piece at a time | its open takes a handle and reads nothing. Each read makes the entries that fit the reply, on from where the last ended, so a folder of any size holds its handle, its place, the few names the system gave last (2 KiB) and at most one entry. As 9P has it, a read begins at 0, which begins the folder again, or where the last one ended; another offset is refused `malformed`, and a second read of the fid while one is under way `busy`. After a read that was given up or failed the folder is read from 0; one given up goes on to its own end first, and until then the next is `busy` |
| A folder's read answers in time | once it has an entry and has taken 1 s (`Serve.folder_turn_ns`) it answers with what it has: a deck gives an answer 10 s. An empty answer is the end alone. The time is looked at after every name. One file whose header is slow to come cannot be cut short and may pass it, and so may a long run of names that are not served before the first entry |
| A folder that changes while it is read | an entry added or removed meanwhile may be missed, or one be given twice: the system's own directory read says no more |
| No handle left | an open the system refuses for want of one is refused `read_failed`, and the connection goes on. A look for a root's folder that finds none left leaves the root as it stands. An open folder holds a handle, as an open file does |
| What is served | regular files and folders under the roots. Names beginning with a dot (Core's `listing.hidden`), links, and anything else are not listed and not walked. A name that is not UTF-8 is 9P's to refuse (Core's `codec.textOk`): it is left out of its folder's listing, the rest listed, and no walk can name it |
| A path below a root | each name by Core's rule (`files.op.isName`: at most 765 bytes). The whole path from `lib/` is held to Core's cap (`constants.files`, 4,096 bytes), as a client holds it, and the path below the root to what this system opens in one call: 1,023 bytes on macOS, where that is the limit. A name whose path would pass it is neither listed nor walked, so nothing is listed that cannot be opened: a person at a deck does not see it, and this computer says after each scan how many it left out ([library.md](library.md#the-scan)). On macOS the root's name takes nothing from that: its 1,023 bytes and the longest name before them are under half of the cap. On Linux a longer name leaves less. A test serves a file at exactly the limit, on Linux at a whole path of 4,096 bytes, and finds one a byte longer, and a folder past it, not listed |
| A file swapped for a link between its walk and its open is refused | the open checks the inode it stat'ed without following |
| Read-only | create, remove and wstat are refused `read_only`, and so is an open for anything but reading. `ctl` alone is opened to write, and to nothing else |
| A version | a file's qid version is its modification time in seconds, so a changed file is a new version. A converted file's is its source's |
| A library's name | its uid, sixteen hex digits, drawn once and kept ([app.md](app.md#what-is-kept-between-runs)): the same across restarts, and whatever folders are served |
| Roots come and go while connections are served | `audio/` lists the roots served, by name and with no disk asked, so a volume that does not answer holds up no listing of the others. A root removed, or whose folder went, is `no_such_file` to a walk, a stat and an open from then on; a file or folder of it that is open is read on through its handle, and its folder is closed when the last of them is |
| An opening | 5 s from the accept to the proof of a key (`Outward.open_ms`, the limit on a device called too, and the deck's own on its opening). A connection that has proved none by then is closed: it held one of the eight places, and a Mac awake. One that has is held for as long as its peer keeps it |
| A vanished peer | keep-alive probes after 10 s idle, every 5 s, three times: let go in about 25 s |
| Sealed | every connection, from `Tattach` on, by core's link. There is no unsealed mode |

### Plays

A device that plays a file served here reports the play to `ctl`, which is core's grammar, and core
decides what it comes to (`../zlktr-core/docs/spec/plays.md`, The holder). No audio file is written.

| | |
|---|---|
| The log | `plays.log` beside `desktop.conf`, a play a line in core's form: when it was heard of, the device, the play's uid, the root's uid, the file's version and its path below the root. So a root renamed keeps its plays; a folder removed and added again is another root, whose earlier plays stay under the old uid |
| A report is answered with success | once its line is written and synced, or where the log has the play already, whatever has become of its file. The drive's own cache is not asked, as with the settings |
| One that cannot be put on the disk | is refused `busy`, and the device asks again. What was written of it is cut away, then or when the log is read again for the next report. The first of a run of them is said, with why |
| One at a time | whether a play is known is asked in the turn that writes it, so one reported twice at once stands once. The turn is taken whole though its connection ends |
| A file is looked at as a walk does | each folder above it, following no link. None there, none this program may see, or another version than the player saw, is `unknown_item`, and the device forgets the play: so is a play of a file whose root is away. Where the disk cannot say, the report is refused `busy` and said as above |
| The log is read | at the first report, and at any that finds another file there or another length than the last left: one removed, edited or replaced meanwhile is the log from then on. The plays known take 8 bytes each and the table's room. An entry cut short at its end is cut away, the last one too where an editor saved it with no line end, and the log is synced before a play in it is answered as kept. Whole lines that are no play are left, and how many is said each time it is read |
| A run that keeps nothing ([app.md](app.md#what-is-kept-between-runs)) | has no `ctl`, so a device keeps no play for it |

### The trace

`trace on` ([app.md](app.md#commands)) says each message of the connections accepted from then
on, a line each, by one clock in microseconds. `#1` is the connection, by the order they were
accepted in:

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

## Converted files

A controller plays 44,100 Hz stereo 24-bit audio. A file it plays is served already in
that form, under the same path: core's page form (`../zlktr-core/docs/spec/audio-form.md`),
which a deck stores as it arrives with no decode and no conversion. Which file is
converted, its size and every byte written of it are core's (`audio.form_file`);
`Converted.zig` reads the source for it, a task a track, and holds the result.

| Behaviour | |
|---|---|
| Which files | one whose header core reads (`audio.parse`: WAV, AIFF, FLAC, MP3), at a rate a deck takes (`constants.audio.file_rates_hz`), whose length the conversion counts, whose served form fits core's layout, and whose header counts no more audio than the file can hold (a WAV's or an AIFF's audio bytes within the file, and a WAV written to a pipe, whose header gives its length as 0xFFFFFFFF, is as long as its file; an MP3's seconds at 8 kbit/s at the least; a FLAC's count is not held to anything). A file in the page form already, whole and by its own mark, is served as it is: a second conversion would only make it again. Any other file is served as it is: a deck refuses audio at another rate, or audio past the file's end, as it did. A file a deck would refuse for its length alone (over an hour) is served converted, and the deck refuses it |
| What is served | the file core's layout gives: the header and the conversion's mark, the source's tags as an `id3 ` chunk, the audio, the waveform a deck draws, and the source's pictures. The mark names the converter's version, the source's version, rate and length |
| The size, before a sample is made | a listing, a stat and an open give the served file's exact size. It is worked out from the source's header, its tags and its pictures, and for an MP3 that does not say its length from every frame's header to the file's end, read once and kept by the path and the file's inode, size and modification time: 16,384 paths, all forgotten together past that. A changed source is read again, and so is one whose conversion failed. A read that fails while a size is worked out keeps nothing: the file is listed as it is that once |
| When it is converted | at its open: one task a track, front to back, into memory of the file's whole size. Not at a stat or a listing: a browsed folder converts nothing |
| A read | waits until the bytes it asks are made, then is answered from memory. Reads are answered in the order their bytes are made: a read of the file's end waits for the whole conversion. A conversion fails when the source is cut short or not decoded, when its header, tags or pictures are no longer what its size was worked out from, or when its inode, size or modification time at the end are not those at its open. Every read of it from then on is refused `read_failed`, whatever had been made; the track is let go at its last close and the next open converts again |
| One conversion a source | a second open of the same path, while the source is unchanged, reads the same track. A source changed between two opens is another track; an open whose conversion had ended keeps the bytes it opened, and the old track goes at the first open of the path after its last close |
| What is held | converted tracks stay in memory after their close, up to a limit: 2 GiB until set, `converted_mib` in `desktop.conf` ([app.md](app.md)). An open that would pass it, a close that leaves more than it held, and a smaller limit set each let go first the track opened longest ago, never one that is open: with enough tracks open at once more than the limit is held. A track still being made that nobody has open goes the same way: its conversion stops at the next piece it makes, and its bytes go then |
| A root served no longer | once nothing of it is open, its converted tracks and the sizes kept of its files go; the other roots' stay. Where something of it is open still when it is served again, as a disk that came back, they stay |

How long a conversion takes, read on 2026-12-27, one to four runs a row: an M1 of 8 processors with other work
on it (load 4 to 6), `Converted.zig` alone in a safe build, no network; 420 s of pink noise,
stereo, whose served file is 111 MB. Times are from the open.

| Source | First 5 s made | Whole |
|---|---|---|
| WAV, 44,100 Hz, 16 bits | 0.01 s | 0.3 s |
| WAV, 48,000 Hz, 16 bits | 0.03 s | 1.3 s |
| WAV, 96,000 Hz, 24 bits | 0.04 s | 2.2 to 2.9 s |
| MP3, 44,100 Hz, 320 kbit/s | 0.02 s | 0.6 s |
| FLAC, 44,100 Hz, 16 bits | 0.05 s | 2.1 s |
| FLAC, 96,000 Hz, 24 bits | 0.1 s | 6.1 s |
| eight of that FLAC at once | 0.2 s | 10.8 s, all eight |

The slowest makes 18 MB a second, more than a 100 Mbit link carries (about 12), so one track
read front to back is held up by the link and not by its conversion; a read of what lies
after the audio (the waveform, the pictures) waits for the whole of it. Eight at once, the
most timed, still give the first 5 s in 0.2 s; each is then made at about 10 MB a second.
Their number is not capped. Music was not timed.

Not built: converting ahead for the prepare playlists (about 5 s from a track's start and
from each cue point and loop start, core's `audio-form.md`, "The desktop's side"), which
waits for the library to supply their paths. A range made out of order, for a deck that
asks a cue point's audio before the track's start has been made, is not built either: the
conversion is front to back.

## Calling a device

| Behaviour | |
|---|---|
| One connection a pairing | made and closed. Its life until the session is open is core's `ninep.reach` (`../zlktr-core/docs/spec/ninep.md`, Reaching a peer): the deadline, who answered, the first reason it is over |
| The connect and the opening | 5 s together (`Outward.open_ms`), a choice. Past it the call fails with "the device did not open a session within 5 s", and a pairing given up so is over: the next is taken |
| Who answers | a pairing names no device: it takes who holds the code |
| The application stops | a call is canceled wherever it waits, and does not wait its limit out |
| A send under a limit | is of 2 KiB at most: the limit is on the wait for room, and a larger send could wait past it |

## Pairing

| Direction | How |
|---|---|
| This computer pairs with a controller | it connects to the controller as a client under its own uid and proves the six digits the controller shows. Both then hold one key, kept here in core's `ninep.pairs.Pairs` (four keys) |
| The controller connects back | it finds this computer by its announcement, and resumes with that key. No second code |
| A device with no key asks to attach here | it is refused: this computer shows no code. The deck shows one and a person types it here, which is the one way to pair |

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

`zig build test` on the host, loopback only.

| Test (`src/app/net/test.zig`, `Discovery.zig`) | Shows |
|---|---|
| a deck-sized client finds the library, lists audio and reads a track whole; one that gives a code is refused | serving, at a controller's message size, to a client that resumes by its key as a deck does, which is how every test here opens; the attach reported |
| a deck's file ops, by Core's session as a volume, are answered by this server | core's `files.peer`, which the deck reads another device by, at a deck's sizes: `lib` and a folder of 41 names listed in several pieces, each name once; four reads outstanding together, each its own bytes, a fifth not taken; one given up after it was sent, whose buffer is left alone and whose flush the server answers; a missing name, a file asked as a folder, a folder as a file and an open to write, each its own fault; the server's stop said as the end |
| a traced connection says when each request came and when each reply was sent | a file read by a paired client that asks one thing at a time: a reply after each request, no time before the line's above it, none below 0; the opening's replies by their types and every one after the confirmation sealed. Nothing with several outstanding or with a send that waits: by reading |
| roots come and go while a controller is connected: each is a folder of audio, what is open of one removed is read on, and nothing more of it is found | two roots with a file of the same path; one connection throughout; a track converted of the root that stays is held throughout |
| a root removed whose last file is closed while its conversion is being stopped lets the track go once | ten times over, with a limit of nothing |
| no more roots are served than there is room for, and a node on one removed is refused | the table's 16; a stat, a walk and an open from a node whose root went |
| a play of a file served is kept once: reported again, after a restart, and with its file gone; any other is refused by its word | core's client and the log read back: another version, no such file, a folder, a file below a link, a root, no such root, another library, a track's row, a line that is no command, and `ctl` opened to read. A server that keeps none has no `ctl` |
| `Plays.zig`'s own: an entry cut short, a line that is no play, a disk that does not take a play, a log removed or emptied while it is used, a file that cannot be looked at, a report canceled, one play reported eight times at once | the log's bytes after each. The disk's refusals are a folder in the log's place and a handle that may not write; no full disk. That the log is synced is by reading: no test takes the power away |
| a device that takes the connection and says nothing is given up, six times over, with a queue short enough that some connects are never answered; a call canceled 400 times, at once and up to 0.2 ms on | the limit, shorter than the program's, against listeners of the test's own. In the application, a second pairing is taken after the first was given up. With the connect's own limit taken out the first test fails |
| a file a deck takes is served in a deck's page form: its size in a listing before a sample is made and the same at its open, its bytes core's, read from its end first or in order | a 48,000 Hz WAV with a tempo, a title and a cover: the served bytes are those core's functions give of the source, assembled apart; a read of the last bytes before any other is right; a deck's readers find the mark, the tempo and the cover in what was served; a second open holds nothing more; those bytes put in the folder as a file are served as they are and nothing is held for them; a 44,100 Hz file's samples arrive unchanged |
| a name that is not 9P's text is left out of a listing, which a client reads whole | a file of such a name beside a good one, on Linux; macOS makes no such name and the test skips there |
| an AIFF, and a FLAC and an MP3 of more frames than the decoding keeps places of, are served in a deck's page form: their bytes core's, their tempo and cover read from what was served | a FLAC of constant frames and an MP3 of silence, 100 frames each, made by field: the decoded sources' path through the conversion's own memory. An AIFF of 48,000 Hz 16-bit samples, its audio the same as that of a WAV of the same samples, and its tempo read from its `ID3 ` chunk |
| a source appended to or written in place between its open and its conversion's end fails the conversion; one replaced is converted as it was opened, and the next open is of the new file | on the cache alone: the comparison of the source's facts at a conversion's end. Each change is made after the facts are taken and before the first sample is read. The time alone moved fails it too; a file left as it was is converted. A file renamed over the path does not touch the one that is open, so its conversion is whole and right |
| a source changed part of the way through its conversion is treated as one changed before it: an append and a write in place fail it, one replaced is converted whole | on the cache alone, the conversion held between two chunks with at least a tenth of the file made; one whose audio was all made before it was held is made again |
| a folder's read told to stop ends at the file it is at, not at the folder's end | on the host alone: 400 files, told after five were read; one that ended first is begun again |
| a folder's open reads no file; reads with room for two entries give each name once and then the end; the start again, a read filled exactly, an offset that is neither, two reads at once, room for none, a read given up, a read whose time is up at once, and a folder let go while it is read | on the host alone, 40 files |
| a folder the system gives no handle for is refused, and opens once there is one | on the host alone, the process's own limit lowered |
| as many requests as a connection holds are taken while as many given up still have their tasks | on the host alone: with the connection's lock held no task ends, so eight given up have theirs while eight more are asked |
| two opens of one fid outstanding together leave it one: what the later to finish made is let go, of a converted file and of a folder | on the host alone, since core's client sends one open a fid: both are asked before either is answered, and one close lets the track go. |
| what a deck does not take is served as it is; a source that changes is another track at its next open, and an open file's bytes do not change | a 64,000 Hz file byte for byte; a header that counts more audio than its file holds; a source rewritten under an open file whose conversion had ended |
| converted tracks are held up to the limit: past it the one opened longest ago goes first, never one that is open | the limit, at a close, at an open and when it is set |
| a track nobody has open is let go while it is still being made, and a read of a conversion that failed is refused whatever was made | on the cache alone: a conversion stopped at its close (the stop is not tried if the conversion has already ended: it is 450 chunks long); a source cut short between its size being kept and its open, whose conversion fails where the file ends, and the size kept forgotten |
| a second connection is served while the first is open and idle; requests outstanding together are each answered | a task a connection; answers out of order |
| one file's reads are answered while another's wait for its conversion; reads given up leave their places to what is asked next, and those still wanted are answered | a conversion held still: two reads by each of two fids of its file wait, and four of another file's are answered; the first fid's two given up, six more are all taken, and the two end though nothing more is made; two more asked in their places wait with the other fid's two, and the four are answered once the bytes are made |
| a receive waiting on an idle peer is canceled, and says so | cancellation |
| `platforms/posix`: a port one server listens on is refused to a second, and is free again when the first has gone | the listener |
| `platforms/posix`: the networks found are each an interface once, never the loopback, at an address a device could reach | the networks |
| discovery retries open, send and receive failures, then withdraws before closing on cancellation | the retry ladder, each failure reported with its stage, and the goodbye's order |
| address changes cancel pending replies; idle link loss and rejoin rebuild only discovery | the interface's life |
| a deck's question is answered after the hold, and a deck's announcement is heard and reported | the answer's hold; the devices heard |

Pairing outward, the return by key, and serving through discovery's retries are the
application's tests ([app.md](app.md)).

No test shows that a packet leaves this computer. With the unit, the controller's
connection back after pairing does: it finds this computer by its announcement. Pairing
alone does not, since this computer then calls a device it heard. Nor does a test open
`platforms/posix`'s multicast socket (the port shared, the group joined, the interface and
TTL set); its Linux part has met no controller.

Physical check on 2026-12-12 using the application as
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

A discovery regression can look like a pairing failure. If the controller
publishes a peer without waking its disk thread, browsing stays idle even
after authentication. Verify that a late peer triggers a wake-up and that
a missing peer schedules a bounded retry. Test the initial pairing state
before accepting input from the PAIR control.

## Proposed

| Change | |
|---|---|
| What is served is the library | `lib/<uid>/` gains what core's `tree.md` gives a library when core has it; what a controller browses is the deck view ([library.md](library.md)) |
| A track is loaded onto a controller's deck from here | by writing to the controller's `/dev`-like tree, which exposes its decks and controls as files. Allowed for a paired controller, refused by the controller on a locked or heard deck, and a setting here turns it off |

Agreed with core and `zlktr-xz`, built when the controller's side is:

| Change | |
|---|---|
| IPv6 | a socket a family with `IPV6_V6ONLY` set, one port for both listeners, AAAA announced, only stable addresses given to the machine, IPv4 tried first |
| Writing | core's client write requests, when built: a file sent to a drive that is in a controller |

## Open

| |
|---|
| Of the application against the unit, two loads are measured ([the development guide](../plan.md#open-integration-checks)). A sitting that captures the events, the controller's log and what was heard is still to be made |
| A folder swapped for a link below a root is followed; an open beneath the root that follows nothing would close it |
| An interface that goes down and up with the same address between two checks is missed; a route-event source would see it |
| More than one interface at once; probing and conflict; known-answer suppression; unicast replies |
| The `/dev`-like tree's files, and whether this computer serves the same shape: core's `tree.md`, with `zlktr-xz` |
| The count of a track's plays is shown nowhere here: it is what its file's tag says and the log's plays for the file. Nothing shortens the log, and no command reads it |
| A disk that does not answer keeps the task of a request given up: once 16 are held, given up and live together, the next is refused `busy` until the disk answers. A folder's read given up keeps the folder until it ends, and the folder's next read is refused `busy` until then |
| A file's read is not held to a deadline here, and a read of a converted file waits for its conversion. A controller drops a connection whose read takes too long, so audio a controller has loaded may need reading ahead |
| Converted files, not tested: of two opens of one fid outstanding together, the refusal of the later (`busy`) and a file served as it is. A load on the unit is measured in [the development guide](../plan.md#open-integration-checks) |
| A source changed with its inode, size and modification time all as they were is not seen: its kept size is used, and its conversion fails or is of both files until the path's size is read again |
| An MP3 that does not say its length is read through for its size, a small read a frame, some 2,300 a minute of music, and again when its conversion begins: a first listing of many is the slowest. Not timed |
| A disk that fails each look at one file has its play refused `busy` for as long. Core's list (`plays/reports.zig`, from 5acd608) asks the other plays before it again; a deck with an older Core, or with a list of its own as `zlktr-xz`'s main has now, asks the oldest first, and its later ones wait |
| A listing reads the header, tags and pictures of every file in the folder it has no size for, as the listing comes to it: a folder of thousands of files on a slow disk is long to list the first time, in many short answers, a folder of more than 16,384 files is read again at every listing, and a file whose bytes are elsewhere (a cloud provider's placeholder) is fetched by a browse |
| A FLAC whose header counts far more audio than it holds takes memory for the count until its conversion fails, and so does an MP3 within its bound: 10 MB may count 2.8 hours. A conversion told to stop does not see it while it reads the source, and its bytes are counted gone meanwhile. Conversions are not capped in number: every file a client holds open is converted at once and held whole, up to 32 files a connection and eight connections, whatever the limit says |
| The limit counts converted tracks only. The memory a conversion works in (about 5 MB a track being made, and its waveform's rows, 400 bytes a second of it) and the sizes kept by path are beside it |
| What happens when the person refuses the platform's local-network permission ([macos.md](macos.md)) |
