# The analysis pass

Status: Proposed

Source: none yet.

One pass over a file's sound makes what is kept of it: the waveform's sizes, and
later the spectrogram, the transients and the grid. What is made, its form, which files are passed over and in which
order are core's, in documents later than the commit this program is built with:
`../zlktr-core/docs/spec/library.md` (What is found in a track's audio), `waveform.md` and `waveform-sizes.md`. Here is
where the pass runs, what it gives way to, and how it ends and goes on.

## Implements

Waveform data, which the umbrella's [index](../../../docs/specs/README.md) has: its sizes that are to be kept with a
track are proposed, and have no definition yet.

## Interfaces

### Parts

| Part | Is to be |
|---|---|
| core, `audio` | the pass over a file as a value: it takes the sound in order, a block at a time, and gives the entries at the end. No file, no thread and no clock, so a player runs the same |
| `src/app/Analysis.zig` | two threads that read, decode and hand over blocks, and a task beside each, which gives its thread a file and takes its result |
| The library's one writer | writes the entries and the rows that name them. No thread of the pass opens the database or a pack |
| `Host` | two more questions: that the thread it is asked on be put below the others, for good; and which volume an open file or folder is on, and whether it is the one this computer starts from, as `std.Io` says neither |
| `App.zig` | begins and ends it, and publishes how many files wait, how many are under way, and whether it is held |

### What uses it

| | |
|---|---|
| The window | the small picture in a track's row, and later the strip and the lanes |
| A file converted for a player | is to have its rows and its whole-track picture from the entries where there are any, and peaks alone where there are none. It never waits for a pass. [Open](#open): how the two are told apart |
| A player that lists this library | reads the small pictures' file, as `waveform-sizes.md` has it |
| A drive | each entry goes with its track |

## Behaviour

### Where it runs

| Rule | |
|---|---|
| On two threads of its own, a file each | a first value. They are lowered once, as they begin, and never given to anything else: on Linux a thread without rights can go down and not come back |
| Lowered to | the utility class on macOS, which may use every core when nothing else asks; on Linux `nice` 19, the last to have a turn |
| A lowered thread takes no lock that the owner, a connection, a scan or the writer takes | stopped while it held one, it would hold up whoever waits for it. Its task, which is not lowered, gives it a file and takes its result through a place that the two alone share, and does all the asking and telling |
| A lowered thread allocates nothing | the allocator is a lock that everybody takes. Its task has what a file needs, by its length, before it hands the file over, and lets it go after |
| Never two files at once on one volume, but for the one this computer starts from | a slow disk is not read from two places. Two folders may be on one volume, so it is the volume that is asked about |
| A volume being scanned | has no file begun on it until the scan has ended. One under way goes on. The volume is that of the folder a person added, also where the scan walks into another mounted below it |
| A source of its own | a handle it opens, closed at its end. It takes nothing from the converted tracks held, and puts nothing there |

### What it gives way to

It is **held** while a player is being served. Held, it begins no file, and one under way stops before its next block and keeps what it has.

| A player is being served | |
|---|---|
| from a request for a file's bytes until 1 s after its answer | 1 s is a first value, and so is the next row's 10. So a load is held through as one |
| and for at most 10 s of a request that has no answer | a deck [gives an answer 10 s](serving.md#limits-and-budgets), and a disk that does not answer one is not to stop the pass on every other |
| The same of a conversion, from its beginning | until 1 s after its last piece, and for at most 10 s without a piece. A request that waits for a converted file's bytes is not counted beside it: it may wait for a minute while pieces come |
| One past its 10 s | is counted no more until it ends, and while there is one, nothing asked of its volume holds the pass. So a player that asks a dead disk again and again does not either |
| A folder's listing, the library's store and the small pictures' file | count as a file's bytes do |

| | Because |
|---|---|
| A load holds it, and the time between loads is the pass's | a deck has a track of a usual length whole in its memory, and plays from there. A longer one it reads on as it plays, some minutes at a time, and the pass goes on between |
| Serving says so by writing numbers that the pass reads, for each volume: when its last answer was given or piece made, and since when its oldest request waits | and waits for nothing |
| The clock is the one that stands still while the computer sleeps | |
| Playback on this computer, once it is built | its audio thread is above both by its class. The reading ahead for it holds the pass as a player's load does |
| No command stops it or holds it | |
| It asks for no wakefulness | an idle computer may sleep, and the pass goes on when it wakes. While a device is connected [it stays awake](shells.md#staying-awake) |

### What ends it, and how it goes on

**A file cut short is begun again from its start.** Nothing of a half-read file is kept: every entry is of the whole
track. What is lost is one file's work, and keeping the filters' and the decoder's state instead would be a format of its own.

A pass is **told to end** by a flag that it looks at between blocks and while it is held.

| When | Then |
|---|---|
| The application quits | told to end. What does not answer is waited for as long as [a stop waits for anything](application.md#the-end). What is still to be made is found again at the next start |
| The file's folder is removed | told to end, and its files wait no more |
| Its disk goes | told to end, or its read fails. Its files wait until the folder is back |
| A drive is to be ejected, or is tied no longer | told to end, and its handle is closed before the system is asked to let go of the drive |
| A scan finds that the file changed, or is gone | told to end. A changed one waits again as it now is |
| The file is not the one of its row | its size and time are compared with the row's as it is opened, and again at the end, when it is also asked whether its path still leads to it. Where they differ nothing is kept, and it waits for a scan. Entries are kept under the row's audio key, so a file replaced since its scan would leave another sound's |
| The file cannot be decoded to its end | nothing is kept, and core's rule says when it is tried again |
| A read fails and the disk is there | the first is said for each of the folders a person added, with how many, and it is tried at that folder's next scan |
| A read does not answer | its thread waits, and so do the files of its volume. The other goes on with the other volumes. With both so the pass stands until one answers |
| The entries cannot be written | no further file of that library is begun, this computer's or a drive's, and why is said once. It goes on at the next start, or once the next scan ends. Else the whole collection would be decoded for nothing |
| No thread, handle or memory can be had | said once, the same |
| The writer cannot take them yet, as while it tidies | the task keeps the result and its thread begins no other file |
| One comes that goes first | it is the next begun, and none under way is ended for it. Two kinds go first: what is on a prepare playlist, and a file here that a player has opened. Serving tells the pass's tasks of the second |
| Stopped while entries are being written | as core has it: those that were whole stand, and the next pass makes the others |

**What waits is not kept.** It is the files whose entries are missing or of an older method, asked of the library at a
start and after a scan. So a list of work can never say other than the library does.

## Limits and budgets

| | |
|---|---|
| A block is 4,096 frames | 93 ms of sound at 44,100 Hz. Between two blocks it looks whether it is to end or to hold. What is done after the last block, as a grid is, looks as often |
| Memory | a decoder, the filters and the entries being made, for two files: the rows are 2.9 MB for an hour, and a grid's strengths about half of that. Core says how much, by the rate and the length |

## How it is checked

By tests to be written first. The clock is the test's, and its disks are folders whose reads it can hold.

1. a conversion begun while a pass is under way: the pass takes no further block. 1 s after the last piece it goes on, and gives the same entries as one never held
2. requests answered one after another for longer than 1 s: no file is begun, and one is 1 s after the last
3. a conversion, and a request, on a disk that never answers: the pass goes on after 10 s on another volume, and serving and the owner go on throughout. A second request on that disk holds nothing, and one answered on a disk that is well holds the pass until 1 s after. A read of a converted file's end waits for longer than 10 s while pieces come: held until 1 s after the last piece
4. each row of the table of endings, at the first block, in the middle, at the last and while held: no handle left open, no entry of a half-read file, and the file waiting or not as the table says
5. a file replaced between its row and its first block, and between its first and its last: no entry, and none under the old key
6. three files on one volume, in two folders, and three on another: never two at once on the one that is not the starting one, and none begun on one that is being scanned
7. entries that cannot be written: one file is decoded, one line is said, and no other is begun until the next scan ends
8. a stop between two entries' writing: the next pass makes the missing one alone
9. a pass's thread stopped at any place, the decoder's opening and the making of the entries among them: the owner takes commands, a scan ends and a play is kept
10. each thread is lowered before it opens its first file, by the system's own word
11. a file that a player opens is the next begun, before those that came earlier

## Open

| | Closes it |
|---|---|
| How long a collection takes | timed on real files, at the lowered class. For 43,669 tracks of six minutes the peaks and bands alone are 4 to 7 hours of processor time, worked out from `waveform.md`'s 52 to 90 ms a minute of sound, taken at the usual class. The spectral value and the decoding are not in that |
| Whether two at once, a block of 4,096, 1 s and 10 s are right | a load from a deck timed with the pass running and without, from the starting disk and from a slow one |
| How a player tells a converted file with bands from one without | core's `audio-form.md`: today one mark names one content, and a converter writes the waveform for every file or for none. To be settled with step 2 |

### In which order

| Step | Waits for |
|---|---|
| 1. In core: the rows with their bands, the spectral value, the two small pictures, and the pass over a file as a value | nothing |
| 2. The rows at 200 a second, in the file converted for a player and on its lane | the deck's side, in the same landings |
| 3. `Analysis.zig` with its holding and its ending | the library's store, its packs and its writer. Before them a result would be lost at each quit, and a whole collection decoded again at each start |
| 4. The spectrogram, the transients and the grid, in the same pass | the spectrogram's form, and for the other two the umbrella's `docs/development/timing-plan.md`, A1 and A2. Each kind that comes after step 3 is missing for every file, so the collection is decoded once more for it |
