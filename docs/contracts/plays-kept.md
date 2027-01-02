# The plays kept

Status: Built.

Source: `src/app/net/Plays.zig`, `src/app/net/Serve.zig`.

The log of the plays that players report of this computer's files. What is reported, and what each
report is answered, is [defined](../../../docs/specs/link/play-sent.md). The line written to `ctl`,
the decision and the log's form are core's
([plays.md](../../../zlktr-core/docs/spec/plays.md)).

## Implements

| | |
|---|---|
| spec:link/play-sent#yes-means-kept "Yes is said only when the play is on the holder's disk" | a report is answered once its line is written and synced. The drive's own cache is not asked, as with the [settings](kept-files.md) |
| spec:link/play-sent#once "A play is kept once, however often it is told" | whether a play is known is asked in the turn that writes it, one report at a time |
| spec:link/play-sent#kept-already "a play of that uid kept" | looked for first, whatever has become of the file |
| spec:link/play-sent#another-file "no file there, or one with another stamp" | the file is looked at as a walk does: each folder above it, following no link. None this program may see, or one whose root is away, is no file |
| spec:link/play-sent#not-now "that its disk does not say whether the file is there, or that the play cannot be put on it" | the first of a run of them is told to the shells, with why |
| spec:library/plays#files-untouched "No audio file is written for a play" | |

## Interfaces

`plays.log` is in the program's own folder, beside `desktop.conf`: a play a line, in core's form.
Each has when it was heard of, the machine that reported it, the play's uid, the root's uid, the
file's stamp and its path below the root.

`Plays.take` decides one report and keeps it. It is called by a connection's task, with the file as
that task found it. A run that [keeps nothing](kept-files.md#a-run-that-keeps-nothing) serves no
`ctl`, so a player keeps no play for it.

## Behaviour

- A root renamed keeps its plays, as they are kept by its uid. A folder removed and added again is
  another root, and its earlier plays stay under the old uid.
- The turn is taken whole though the connection ends meanwhile, so an entry is never left half
  written for that.
- What was written of a play that could not be kept is cut away, then or when the log is next read.
- The log is read at the first report, and at any that finds another file there, or another length,
  than the last one left. So one a person removed, edited or replaced is the log from then on.
- An entry cut short at the log's end is cut away, the last one too where an editor saved it with no
  line's end. The log is synced before a play in it is answered as kept. Whole lines that are no play
  are left, and how many is said each time it is read.

## Limits and budgets

The plays known are held in memory, 8 bytes each and the table's room. The whole log is read into
memory while it is read. Nothing shortens it.

## How it is checked

The tests in `src/app/net/Plays.zig`. `src/app/net/test.zig`: "a play of a file served is kept once:
reported again, after a restart, and with its file gone; any other is refused by its word". The
umbrella's `tools/test desktop-deck` has the player's own threads report one.

Shown by reading alone: that the log is synced. A disk that refuses is stood for by a folder in the
log's place and by a handle that may not write, and not by a full disk.

## Open

| Open | Settled by |
|---|---|
| The count of a track's plays is shown nowhere: it is what its file's tag says and the log's plays of it. No command reads the log | the stored library |
| A disk that fails each look at one file has its play refused `busy` for as long as it does | none asked for: the player tells its other plays before that one again |
