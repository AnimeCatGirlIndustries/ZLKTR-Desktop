# The library

The files in the folders a person added, and the table of them.
[The panel](README.md) lists the controls, and says what a row's Status is.
What is known of a file is what the file says of itself, held in memory: no
library is stored.

## Actions

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| Views and the selection: another view | The tabs | a click. The window opens at the one last shown | Built | [the window][window] | none |
| Views and the selection: a device selected | The devices | a click on its row, which `Pair…` then acts on | Built | [the window][window] | none |
| A scan: of a folder added | Add Folder… | a folder chosen: it is scanned as it is served | Built | [the scan][scan] | [src/app/test.zig][app test] |
| A scan: what was found in a folder, let go | Remove | a click | Built | [the scan][scan] | [src/app/test.zig][app test] |
| A scan: what is new or changed, read | Scan | a click | Built | [`scan`][commands] | [src/app/test.zig][app test] |
| A scan: every file read again | Read All Again | a click | Built | [`rescan`][commands] | [src/app/test.zig][app test] |
| A scan: ended where it is | Stop | a click, while one is under way | Built | [`stop_scan`][commands] | [src/app/test.zig][app test] |
| Finding a track: the order, by a detail | A column's head | a click; another turns the order round. Not Played orders nothing | Built | [`sort`][commands] | [EngineTests.swift][engine test]; the order, [Files.zig][files] |
| Finding a track: along the list | The tracks | scrolled | Built | [`rows`][commands] | [EngineTests.swift][engine test] |

## Indications

| Reaches | Shown by | Says | Status | Carried by | Held by |
|---|---|---|---|---|---|
| A scan: how many files a folder has, and that it is being read | The folders | a number, and "Scanning" before it | Built | [the section `roots`][state] | [EngineTests.swift][engine test] |
| A scan: how many files there are, and that one is under way | The count | "N tracks", and "scanning…" after it; with no folder, that one is to be added | Built | [the section `files`][state] | [EngineTests.swift][engine test], for the number |
| A scan: what one met and read, and what it could not | The activity | a line at its end | Built | [the events][events] | [src/app/test.zig][app test]; [Scan.zig][scan test] |
| A track's text and marks: the text | The tracks | title, artist, album, tempo, rating; a file with no title goes by its name | Built | [the section `files`][state] | [Scan.zig][scan test], for the title and the tempo; the rest, Core's `src/import.zig` |
| Files that play: which do not, and why | The tracks | a word under Not Played, and the row in grey | Built | [the section `files`][state] | [Scan.zig][scan test], for the word |
| Files that play: what a file is | The tracks | length, format, rate, bits | Built | [the section `files`][state] | [Scan.zig][scan test], for the rate; the rest, Core's `src/import.zig` |
| Finding a track: where a file is | The tracks | its name, and its folder | Built | [the section `files`][state] | [EngineTests.swift][engine test] |
| Finding a track: the order chosen | A column's head | a mark that points up or down | Built | [the section `files`][state] | none |

## Not on this target

| Definition | Why |
|---|---|
| A track | proposed: the table has a row a file |
| Lists | proposed |
| Prepare playlists: what is in one | proposed, with no place in the window yet |
| Categories, jumps and a track's details | not built: the table's columns are all there is of a file |
| What a device holds | not built: a drive is no device here |
| A rating changed on a player | a player's |
| A playlist made on a player | a player's |
| Plays | a player's: nothing is played here |
| The history | proposed. The plays players report are kept in a file, and no list shows them |
| The history changed by hand | not built |
| Tracks in memory | a player's |
| The library's files | proposed: no library is stored |
| The audio's fingerprint | not built here: a scan makes none |
| A track's text and marks: the marks | not built: no cue, loop or grid of a file is shown |
| Finding a track: by text | not built |

## Undefined

None.

## The target's numbers

| Name | Value | Unit |
|---|---|---|
| The most files held | 200,000 | files |
| The rows of the table asked for at once | 128 | rows |

[window]: ../spec/shell.md#the-macos-shell
[scan]: ../spec/library.md#the-scan
[commands]: ../spec/app.md#commands
[state]: ../spec/app.md#published-state
[events]: ../spec/app.md#events
[app test]: ../../src/app/test.zig
[files]: ../../src/app/Files.zig
[scan test]: ../../src/app/Scan.zig
[engine test]: ../../platforms/macos/Tests/EngineTests.swift
