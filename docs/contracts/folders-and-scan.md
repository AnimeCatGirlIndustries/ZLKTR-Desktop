# Folders and the scan

Status: Built.

Source: `src/app/roots.zig`, `src/app/Scan.zig`, `src/app/Files.zig`, `src/app/App.zig`.

The folders a person added, the walk that finds the audio files in them, and the table of what was
found. What a scan finds and lets go is [defined](../../../docs/specs/library/scan.md), and the
table's order too ([finding a track](../../../docs/specs/library/finding-a-track.md#a-desktops-list)).
What is read of one file is core's `import`
([import.md](../../../zlktr-core/docs/spec/import.md)).

Nothing is stored yet: a start reads every file again. The stored library is
[to come](../plan.md#next).

## Implements

| | |
|---|---|
| spec:library/scan#no-folder-twice "A folder that the library has, that lies inside one of its folders or that holds one is refused" | `roots.nested`, by whole names, from the real paths as the system gives them |
| spec:library/scan#one-a-folder "Another asked for ends the one under way and begins anew" | each scan has a number, and speaks while that is its root's last |
| spec:library/scan#known "A file is known by its place, its length and its time, to the millisecond" | taken from the open file before a byte of it is read |
| spec:library/scan#gone "A file is let go only when a scan went through the whole folder and did not meet it" | at the end of a walk the root's path is asked whether the folder there is the one walked, since one deleted lists as empty |
| spec:library/scan#unread-keeps "What was known of it stays, and the next scan reads it again" | with core's word `read_failed`. What lies below a folder not read stays as it was |
| spec:library/scan#holds-up-nothing "What is served and played goes on while one runs" | a scan is a task, never the main thread's or the writer's |
| spec:library/finding-a-track#text-order "A text is ordered as a person reads it" | core's `sortkey`, with its English article |
| spec:library/finding-a-track#always-the-same "Files alike in the detail are always in one order, by folder and then by path" | the folders by their roots' uids |

## Interfaces

### A root

A root is a folder a person added, kept in the [settings](kept-files.md): its uid, its path and its
name.

| | |
|---|---|
| Its path | is bytes, kept as the system gave them and never normalised. Whether a player has the same bytes of a name a Mac wrote is [open](../../../docs/specs/drive/layout.md#open) |
| Its name | is what it is served under, in `lib/<library>/audio/`: its folder's name, without dots, spaces and tabs at its start. It is kept, so a path a player holds is the same after a restart, a disk's return and any other root's coming or going. No command changes it |
| A name another root has | gets a number after it, `Music 2`. Alike is by core's sort key with no articles, so case, accents, the ways Unicode has of writing one letter and most punctuation do not tell two apart. Where a key is as long as one may be the bytes are compared, the case of a to z aside |
| `Folder` | stands for a name that is none by core's rule (`files.op.isName`), no UTF-8, or none that a line of the settings gives back. So no folder is refused for its name alone |

A player lists the tree as it is: after the library and `audio`, a row a root, and the music in it.
One root is one such row. Were its files served at `audio/` itself, a second root would change the
path of every track.

### The files table

`Files.zig` is in memory, behind a lock that is held for work on memory alone. Scans write it, and the
writer publishes the window of it a shell asks for ([the section `files`](application.md#published-state)).
A row has a title, artist, album, tempo, rating, length, format, rate, bits, file and folder, and
core's word where a player would refuse the file. A text is kept to the 128 bytes that are shown.

## Behaviour

### A root that is away

Every root's folder is looked for every 5 s, each by a task of its own. One that is not there is
shown as away, and nothing of it is served. Found again it is served as before, and scanned. A look
the system has no handle or memory for says nothing of the folder, and changes nothing. A look sees a
folder that is another than the one served, as after a disk came back between two looks.

### The scan

```
walk a folder ─► for each regular file with a name core reads as audio (`import.isAudioName`)
                   known at its size and time? then nothing more
                   open, and give core a source that reads at an offset
                   core's `import.read`: the header; the tags' texts
                 ─► what the table shows of it, in the table
```

- It passes over what [serving](serving.md) does, by the same `Root.takes`.
- One file is open at a time, and a root has one scan, so a slow disk is not hit from many tasks.
- It ends between any two reads once it is to: told to stop, another begun, its root removed or away.
  A read the volume does not answer is waited for by its task alone.
- A file or folder gone between its folder's read and its own is passed over.
- A volume mounted at a folder below a root is walked as any folder, as it is served. Its root's path
  alone is asked about at the end, so with that volume unmounted its files are gone from the table at
  the next scan, and back at the one after its return.

## Limits and budgets

| | |
|---|---|
| Roots | 16 |
| A look for a root | every 5 s (`App.Options.look_s`) |
| Files held | 200,000 (`Files.files_most`). Files whose folder has another name are let go only at the scan's end, so with near as many held as may be, the next scan takes those that had no room |
| A file | about 370 bytes in all, by the process's memory before and after 50,000 of them |
| Folders waiting to be walked | 65,536 (`Scan.folders_most`). One met with that many waiting is counted as not read |
| Folders not read | 65,536, by the same number. Past it the root stands for them all, and nothing is taken for gone |

Measured on one computer with 50,000 generated files of a few hundred bytes on an external disk, a
release build with safety: the first scan 10 s, one that reads every file again from the system's
cache 1.5 s, one that found nothing changed 0.1 s, a stop under 1 ms, a sort 50 to 80 ms. A second
process on the loopback, listing folders of 500 files and fetching files, 400 requests in all, took
2.3 ms (median) and 93 to 159 ms (most) with no scan, and 2.3 to 2.6 ms and 95 to 107 ms while scans
ran one after another.

## How it is checked

The tests in `src/app/roots.zig`, `src/app/Scan.zig` and `src/app/Files.zig`. `src/app/test.zig`: "a
folder that goes is away until it is back, with others served beside it, and is the same root then",
"a root is scanned as it is served, and on asking; the files are published in the order chosen from
the row asked for; one stopped is said, and a root removed takes its files", "a controller reads while
a root is scanned".

## Open

| Open | Settled by |
|---|---|
| No real library has been scanned, whose files are longer and their tags larger, and no slow or failing disk. Neither the table's memory nor its scrolling was measured at 200,000 files | a scan of one, timed |
| A root watched for changes between scans | none chosen |
| Before files have rows in a store, a walk has to tell a volume mounted below a root from the root's own | the stored library |
| A window's scroll bar needs how many rows a list has, and a row by its place. Core's proposed queries give neither: they go from a key, with no offset and no total | core's [tree.md](../../../zlktr-core/docs/spec/tree.md) and [schema.md](../../../zlktr-core/docs/spec/schema.md) |
| Working out a track's musical key, for which core asks the desktop to propose the stored cases | none chosen |
| Whether a file core refuses is listed in a library at all, and an MP3's audio key, which core has not defined | core, with the library's storage |
