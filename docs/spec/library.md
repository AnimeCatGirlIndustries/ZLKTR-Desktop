# The library on the desktop

**Proposed, but for [Roots](#roots), which are served, and [the scan](#the-scan), whose files are
shown from memory.** No database or import exists in this repository. What a library is, its tables,
its keys, its container and how libraries sync are core's
(`../zlktr-core/docs/spec/tables.md`, `schema.md`, `container.md`, `drive.md`, `sync.md`,
and `../zlktr-core/docs/library-plan.md` for what is built). This is what the desktop adds
around them and what it asks core to hold.

## The split

| Part | Whose | State in core |
|---|---|---|
| A file's header, its audio region, its embedded picture | core `audio` | built; stereo 16 and 24-bit WAV and AIFF, FLAC, MP3, counted frame by frame where no encoder tag says its length. Other files are refused by a word |
| What identifies a file's audio | core `audio_key` | built; an MP3 has none yet |
| Serato's grid, cues and loops | core `tags`, `serato` | built |
| A track's text: title, artist, album, genre, year, label, remixer, producer, comment, the key's text; its tempo, its rating in stars, its count of plays | core `tags.texts` | built, from ID3v2 in a WAV, an AIFF and an MP3, and from a FLAC's comments |
| Text ordered the same on every device | core `sortkey` | built |
| From a file's facts to its rows | core `import` | built |
| New, unchanged, changed, moved, missing | core, the scan's reconciliation | planned |
| The tables; open and create; the statements; the browse; the write batch | core `zlktr_library` | open and create built; the tables proposed and unsettled; the rest planned |
| The database as ops handed over and results taken later | core, the service | planned |
| Migration, compaction, what is worked out from plays, a drive checked | core `library_admin` | planned |
| Decoding; a file converted to the engine's rate; the overview and detail waveforms | core `audio.pcm`, `audio.flac`, the module `zlktr_mp3`; `audio.convert`; `audio.waveform` | built |
| A file served in a deck's page form | core `audio.form_file`, over `audio.form`, `audio.converting` and `audio.form_tags`; the serving and the tracks held are the desktop's ([net.md](net.md#converted-files)) | built |
| A directory's names, in order and bounded, its pages read from them | core `listing.Window` | built |
| The tracks as columns | core, the track store | proposed |
| Walking a root; reading a file's bytes; which thread turns a service; jobs and their progress; drives arriving and leaving; folder access | the desktop | this document |

## The library's form

| Part | Held in | State |
|---|---|---|
| Library data: lists, history, sessions, plays, filters | SQLite, one file a library | core's tables, unsettled |
| Track data | a columnar store that lists refer to by track, read over 9P as any file is | proposed in core (`../zlktr-core/docs/spec/store.md`): an Arrow file held as an entry of core's container. Nothing of it is built |

What follows is written against core's tables as they stand. Where track data moves out of
SQLite, import still makes it and the service still pages it; what changes is where a row
of the tracks table comes from, which is core's side of the ops below.

## Roots

A root is a folder the person added. Until the database exists the application's store
keeps the list ([app.md](app.md)); afterwards each is a row of the library's `root` table.

| Rule | |
|---|---|
| A path is bytes, kept as the platform gave them | never normalised; core's rule until its test on the unit settles the form |
| Roots do not nest | adding a folder inside a root, or one that holds a root, is refused by a word, and a line of the settings that says one is wrong. Read from the real paths, as the system gives them |
| A root has a uid | drawn when it is added; the row's own when the database exists. A folder removed and added again is a new root |
| A root has a name, which is its folder under `audio/` | given when it is added: its folder's name, without dots, spaces and tabs at its start. Where another root has a name alike, a number follows it: `Music 2`. Alike is by Core's sort key with no articles (`sortkey`), so case, accents, the ways Unicode has of writing one letter and most punctuation do not tell two apart; where a key is as long as one may be the bytes are compared, the case of a to z aside. `Folder` stands for a name that is none by Core's rule (`files.op.isName`), no UTF-8 or none that a line of the settings gives back, so no folder is refused for its name alone. It is kept, so a path a deck holds is the same after a restart, a disk's return and any other root's coming or going. No command changes it |
| A root that is not there (a disk unplugged) is shown as away | its files are not treated as deleted, and nothing of it is served. Every root's folder is looked for every 5 s (`App.Options.look_s`), each by a task of its own; found again it is served as before. A look the system has no handle or memory for says nothing of the folder, and changes nothing. The look sees a folder that is another than the one served, as after a disk came back between two looks |

## The scan

One walk of a root's folders, as a task the owner starts: when the root is served (added, found
at a start, or back after it was away) and on asking. It reads what each audio file says of
itself into the files table, and decides nothing about rows. Source: `src/app/Scan.zig`.

```
walk a folder ─► for each regular file with a name core reads as audio (`import.isAudioName`)
                   known at its size and time? then nothing more
                   open, and give core a source that reads at an offset
                   core's `import.read`: header ─► audio region ─► audio key; the texts
                 ─► what the table shows of it, in the table
```

| Rule | |
|---|---|
| Passed over | names beginning with a dot (so `.Spotlight-V100`, `.fseventsd`, `.Trashes` and `._*` on a drive, and `.zlktr`), links, anything not a regular file or a folder. These are what no controller is served (`Serve.Root.takes`), and a name whose path is too long to be served is left out, and counted |
| One file open at a time a scan; one scan a root | a slow disk is not hit from many tasks |
| Each scan has a number, and speaks while that is its root's last | one begun in another's place ends the other. What a scan of a root removed, stopped or begun again says is not taken (`Files.current`) |
| It ends between any two reads once it is to | told to stop, another begun, its root removed or away. A read the volume does not answer is waited for by its task alone |
| A file is known by its size and its time, to the millisecond | taken from the open file before a byte of it is read. One known is not opened, one core refused among them. `rescan` reads every file |
| A file or a folder that cannot be read is said | how many, and the first. What was known of a file stays, with core's word `read_failed`, and it is read at the next scan whatever its time; what lies below a folder not read stays as it was |
| A file is gone only when a whole walk did not meet it | not after a scan that was stopped, and not for a root that is away: at the end of a walk the root's path is asked whether the folder there is the one walked, since one deleted lists as empty. A file or folder gone between its folder's read and its own is passed over |
| A file core refuses is in the table | with core's word, so the person sees why a controller will not load it. A tag that does not hold together refuses nothing: the audio stands without its text |
| A volume mounted at a folder below a root is walked as any folder, as it is served | the root's path alone is asked about at the end, so with that volume unmounted its files are gone from the table at the next scan, and back at the one after its return. Before files have rows in a store, a walk has to tell such a volume from its root's |
| A scan never runs on the main thread or the owner | what is served is not waited for by it, nor it by what is served |

What import takes later is core's own (`import.trackRow`, `import.fileRow`): the scan reads a file
by the function that will make its rows, and drops here what the table does not show, the audio
key among it.

### Before the database

The files table (`src/app/Files.zig`) is in memory, behind a lock that is held for work on memory
alone: scans write it, and the owner publishes the window of it a shell asks for
([app.md](app.md#published-state)). A row has a title, artist, album, tempo, rating, length,
format, rate, bits, file and folder, and core's word where a controller would refuse the file. A
file with no title goes by its name, and a text is kept to the 128 bytes that are shown.

| Rule | |
|---|---|
| Ordered by the column chosen, up or down | a text by core's sort key with its English articles, a number by its size; a file without the value is after all that have it. Files alike are in the order of their roots' uids and then of their paths, so the order is the same at every scan |
| At most 200,000 files | what is past it is not opened, and is said. Files whose folder has another name are let go only at the scan's end, so with near as many held as may be, the next scan takes those that had no room. A file takes about 370 bytes in all, by the process's memory before and after 50,000 of them |
| A root removed takes its files; one that is away keeps them | |

Nothing is stored, and no row of any table is made: the tables are unsettled in core, and nothing
here is built on them. A start reads every file again.

Measured on one computer with 50,000 generated files of a few hundred bytes on an external disk,
a release build with safety: the first scan 10 s, one that reads every file again from the
system's cache 1.5 s, one that found nothing changed 0.1 s, a stop under 1 ms, a sort 50 to 80 ms.
A second process on the loopback, listing folders of 500 files and fetching files, 400 requests
in all, took 2.3 ms (median) and 93 to 159 ms (most) with no scan, and 2.3 to 2.6 ms and 95 to
107 ms while scans ran one after another. Real files are longer and their tags larger; no real library has been scanned.

Roots are served to a controller as `lib/<library>/audio/<root>/…` ([net.md](net.md)), the
path core's `tree.md` describes: a name for the wire. What the library stores is the root's uid and
the path below it, since a root removed leaves its name to the next. A
deck lists that tree as it is: after the library and `audio`, a row a root, by its name, and
the music in it. One root is one such row, never passed over by this computer: were its files
served at `audio/` itself, a second root would change the path of every track.

### With the database

| Piece | |
|---|---|
| The local library | `library.db` in the application's data directory, opened by core's `openLocal` (write-ahead log) |
| SQLite | core's module `zlktr_library`, taken from core's package. Wanted with the write-ahead log, which `openLocal` needs, and with threads, which the service's thread needs; the package builds it with both off, and which options it offers a consumer is open in core (`../zlktr-core/docs/library-development.md`, decision 4) |
| The service | one thread a library open, started by the owner; nothing else calls SQLite. Ops are handed over and results come back as messages |
| Import | core's function turns what a file said into rows; the owner hands the service a write batch |
| A scan after the first | core's reconciliation is asked, a file at a time, against the row found for its path |
| The table a window shows | pages of core's capped copy, read by the ops below |

## Ops asked of the service

The desktop's draft, recorded in core's library plan as a proposal; none is fixed until
`zlktr-xz` has read it and core's tables are settled.

| Op | Binds | Gives back | Needed by | Bounded |
|---|---|---|---|---|
| `facts` | | the library's uid, kind, rev and schema version | both | yes |
| `page` | a view (the library, or a list's uid); a sort column; a cursor `(value, id)` or an end; forward or back; up to a cap of rows | a capped copy of the browse columns, and the cursor past the last row | both | yes |
| `find` | a view; a sort; typed text | the cursor of the first row whose sort key begins with it | both | yes |
| `track` | a track's uid | the row whole, its files, points and grid | both | yes, by the tables' caps |
| `lists` | a parent list or the top; a cursor; up to a cap | a capped copy of list rows | both | yes |
| `overviews` | up to a screenful of tracks | where each track's overview lies in its pack; the packs are then read by the asker | both | yes |
| `files` | a root; a cursor by path; up to a cap | path, size, time and audio key of each file row | a scan | yes |
| `write` | a batch of rows | the rev it made, and the tables and lists it touched | both | yes, by the batch's cap |
| `changed` | a rev | the library's rev now, and the tables and lists touched since | both | yes |

Two things only a window needs are not ops of the shared service. They are the desktop's
own statements in core's `library_admin`, with their plans tested as every statement's
is, and never called on the main thread:

| Statement | Binds | Gives back | Cost |
|---|---|---|---|
| `seek` | a view; a sort; a row's ordinal | the cursor at that ordinal, for a jump of the scroll bar | walks the index to the ordinal |
| `count` | a view | the rows the view shows, for the scroll bar's length | walks the index |

Text search across every field is likewise the desktop's own: an index in a file of its
own.

## Drives

| Piece | |
|---|---|
| Arriving and leaving | `Host.volumes` tells the owner; a volume with `.zlktr/library.db` is a library, opened by core's `openDrive` (rollback journal, never the write-ahead log) with a service thread of its own |
| Preparing | the desktop creates the library at core's schema version, writes each audio file whole by core's rule for a file on a drive, then its rows, then its assets into core's container |
| File names | written to a drive exactly as read |
| The platform's litter | passed over by the scan; a prepared drive is marked not to be indexed ([macos.md](macos.md)) |
| Ejecting | every service on the drive closed and its files synced before the platform is asked to unmount |
| Migration | a drive is migrated up only by a desktop holding it, never down; a higher major version is refused by core's word |

## Sync, the deck view and the snapshot

| Piece | |
|---|---|
| Syncing a list to a drive | copies its tracks and their rows. It is one operation with one set of rules and one result, whether the drive is mounted on this computer or is in a controller on the network. Only the transport differs: file calls and the drive's own service here, 9P there. The mounted path is many times faster |
| The deck view | what this computer serves a controller to browse is the lists marked for decks, not the whole library: a controller holds a remote library in a fixed reservation smaller than a large library |
| A snapshot | what is taken from a drive in a controller so that nothing on it is lost: its plays and sessions as rows merged into the local library, a consistent copy of its `library.db`, its `deck.conf`, and a listing of audio the local library lacks. A controller's diagnostic files are not in it |

The sync is written once against a destination that takes whole files and row batches;
a mounted drive and a controller are its two implementations.

## Open

| |
|---|
| All of it but the roots, the scan and the files table is unbuilt |
| Core's tables are unsettled, and every step past open and create waits on them: the questions are the open ones in core's library plan |
| An MP3 has no audio key until core defines its region |
| The track store is a proposal in core; its tables may change shape with it |
| "Snapshot" also names the portable copy of a library a device serves in core's specs; the two are to be named apart or made one, in core |
| Whether a file core refuses (mono, 32-bit, float, M4A) is listed in a library at all |
| Musical key: core asks the desktop to propose the stored cases |
| The merge rules of a sync, tags as a DJ's own labels, and how a session with no date is dated are proposals nobody has confirmed (core's O8) |
| Watching a root for changes between scans |
| A sandboxed application needs a stored permission a root; whether to sandbox is open ([macos.md](macos.md)) |
| Analysis (tempo, grid, key) exists nowhere |
