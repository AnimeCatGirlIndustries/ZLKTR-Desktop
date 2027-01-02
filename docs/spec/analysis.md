# The analysis pass

**Proposed. Nothing of it is built.** One pass over a file's sound makes what is kept of it: the waveform's sizes, and
later the spectrogram, the transients and the grid. What is made, its form, which files are passed over and in which
order are core's, on its main and later than the commit this program is built with:
`../zlktr-core/docs/spec/library.md` (What is found in a track's audio), `waveform.md` and `waveform-sizes.md`. Here is
where the pass runs, what it gives way to, and how it ends and goes on.

## Parts

| File | Is to be |
|---|---|
| core, `audio` | the pass over a file as a value: it takes the sound in order, a block at a time, and gives the entries at the end. No file, no thread and no clock, so a player runs the same |
| `src/app/Analysis.zig` | the files that wait, and the tasks that read, decode and hand over blocks |
| `Host` | one more question: the thread it is asked on is put below the others, and back |
| `App.zig` | begins and ends it. What it publishes is how many files wait, how many are under way, and whether it is held |

## Where it runs

| Rule | |
|---|---|
| A task a file, two at once at most | a first value. Never two on one volume but the one this computer starts from: a slow disk is not read from two places |
| Never on the owner, the main thread or a connection's task | |
| Below everything else | its thread is put in the system's class for long work nobody waits for, which lowers its disk reads too on macOS. It is put back as the task ends, since the thread goes on to other tasks |
| A block is 4,096 frames | 93 ms of sound at 44,100 Hz. Between two blocks it looks whether it is to end or to hold |
| A source of its own | a handle it opens, closed at its end. It takes nothing from the converted tracks held, and puts nothing there |
| Memory | a decoder, the filters and the entries being made, for two files. The rows are 800 bytes a second, 2.8 MB for an hour |

## What it gives way to

It is **held** while a player is being served: while any file is being converted, and until 1 s after the last read of a
file was answered, a first value. Held, it begins no file, and one under way stops before its next block and keeps what it has.

| | Because |
|---|---|
| A whole load holds it | a deck loads a track whole and then plays it from its own memory, so a load is seconds long, and the time between loads is the pass's |
| It is told by two numbers, the conversions under way and the time of the last read, which serving writes and the pass reads | serving never takes a lock that the pass holds. A thread put below the others and stopped with a lock would hold up whoever waits for it |
| A scan does not hold it | a file is passed over once the scan has given it its row, so the two run side by side. On a volume being scanned the pass begins no file until the scan has ended |
| Playback on this computer, once it is built | its audio thread is above both by its class. The reading ahead for it holds the pass as a player's load does |
| No command stops it or holds it | it is to be unfelt. If it ever is felt, the holding is put right |
| It asks for no wakefulness | a computer that sleeps stops it, and it goes on as it wakes |

## What ends it, and how it goes on

**A file cut short is begun again from its start.** Nothing of a half-read file is kept: every entry is of the whole
track, and the waveform's part for a track of six minutes is 0.3 to 0.6 s of processor time, the decoding not counted.
Keeping the filters' and the decoder's state for that would be a format of its own.

| When | Then |
|---|---|
| The application quits | each pass ends before its next block. Files whose entries are not all there are found again at the next start |
| The file's folder is removed | its passes end, and its files wait no more |
| Its disk goes | the read fails, or the look for the folder does: its passes end, and its files wait until it is back |
| A scan finds that the file changed | its pass ends, and the file waits again as it now is |
| The file is changed while it is read | its size and time are asked again at the end, as for a conversion. They differ: nothing is kept, and the file is for the scan |
| The file cannot be decoded to its end | nothing is kept, and it is not tried again until it or its reader has changed, which is core's rule |
| A read failed and the disk is there | said once a folder, and tried at the next scan of it |
| One comes that goes first: a person loads it, or puts it on a prepare playlist | it is the next begun. None under way is ended for it, as one is over in seconds |
| Stopped while entries are being written | the ones that were whole stand. The next pass decodes the file again and makes the others alone |

**What waits is not kept.** It is the files whose entries are missing or of an older method, asked of the library at a
start and after a scan. So a list of work can never say other than the library does.

## What uses it

| | |
|---|---|
| The window | the small picture in a track's row, and later the strip and the lanes |
| A file converted for a player | takes its rows and its whole-track picture from the entries where there are any. Where there are none it is converted as today, peaks alone, and does not wait |
| A player that lists this library | reads the small pictures' file, as `waveform-sizes.md` has it |
| A drive | each entry goes with its track |

## In which order

| Step | Waits for |
|---|---|
| 1. The rows with their bands, in core | nothing: written, in review |
| 2. The spectral value and the two small pictures, in core, and the pass over a file as a value | step 1 |
| 3. The rows at 200 a second, in the file converted for a player and on its lane | the deck's side, in the same landings |
| 4. `Analysis.zig` with its holding and its ending | the library's store and its packs. Before them a result would be lost at each quit, and a whole collection decoded again at each start |
| 5. The spectrogram, the transients and the grid, in the same pass | their own forms, in core |

## Tests, written first

1. a conversion begun while a pass is under way: the pass takes no further block until it has ended, and then gives the same entries as one never held
2. reads answered one after another for longer than 1 s: no file is begun. The clock is the test's
3. each row of the table of endings, with the pass stopped at its first block, in the middle and at its last: no handle left open, no entry of a half-read file, and the file waiting or not as the table says
4. a disk that does not answer: serving, the owner and the other volume's pass go on
5. three files on one volume and three on another: never two at once on the one that is not the starting one
6. a stop between two entries' writing: the next pass makes the missing one alone
7. a file that changes between its first block and its last
8. a thread that ran a pass is in its old class for the task that it runs next

## Open

| | Closes it |
|---|---|
| How long a collection takes | decoding timed on real files. For 43,669 tracks of six minutes the peaks and bands alone are 4 to 7 hours of processor time, worked out from `waveform.md`'s 52 to 90 ms a minute of sound |
| Whether two at once, a block of 4,096 and 1 s are right | a load from a deck timed with the pass running and without, from the starting disk and from a slow one |
| The class on Linux | tried there. One that lets a thread be put back without rights is needed |
