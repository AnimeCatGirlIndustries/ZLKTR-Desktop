# What is kept between runs

Status: Built.

Source: `src/app/Store.zig`, `src/app/value.zig`, `src/app/App.zig`.

The program's own settings, in `desktop.conf`, and the lock on the folder it is in. The names of the
settings, their ranges and their defaults are the umbrella's
[settings](../../../docs/specs/drive/settings.md#a-desktops), and the file's form is
[the configuration file](../../../docs/specs/drive/config-file.md)'s, a file of text. Core reads its
lines (`config_file.Lines`).

## Implements

| | |
|---|---|
| spec:drive/settings#desktop-saves "A setting changed is saved at once. A save that fails is said, with why, until one succeeds" | the section `this` has why: a disk's error, or a file that would be longer than 16 KiB. What is set holds until the run ends |
| spec:drive/settings#desktop-in-place "The file is written beside the old one and then takes its name" | `desktop.conf.new`, synced first. The drive's own cache is not asked |
| spec:drive/settings#desktop-unread "is left as it is" | [a run that keeps nothing](#a-run-that-keeps-nothing) |
| spec:drive/settings#desktop-runs-once "A second copy of the program, started while the first runs, reads none of it and saves nothing" | the lock, [below](#the-lock) |
| spec:drive/settings#desktop-network-unsure "the next save keeps it so: the wrong line may have been that choice" | the start says that discovery is off for it |
| spec:drive/config-file#keeps-words "A save keeps what a person wrote" | the settings first, then the comments and each wrong line as a comment, in the order they were |
| spec:system/identity#drawn-once "A desktop draws its uid at its first run and keeps it with its settings" | so is the library's uid, at the first start that finds none: it is the library's own, and can go with it to another computer |

## Interfaces

The files are in the folder that `Host.data` names, which a [shell](shells.md) chooses.

| File | Holds |
|---|---|
| `desktop.conf` | `uid`, `library`, `name`, `port`, `interface`, and for each folder added `root.UID` and `name.UID` |
| `plays.log` | [the plays reported](plays-kept.md) |
| `lock` | nothing: the lock is on it |

A kept key is in none of them ([pairing](pairing.md)).

```
uid = 00000000000000a7
library = 000000000000011b
name = Studio
port = 5640
interface = en0
root.00000000000000b0 = /Music/Sets
name.00000000000000b0 = Sets
```

A root's uid is drawn when it is added, and its own for good. A root with no right line for its name
is named as if it were added at that start. A name given by hand is taken as it stands, even one a
person would read as another root's: only the same bytes as another's are refused.

## Behaviour

### At a start

| The file | This run |
|---|---|
| is not there | is a first run: the defaults, and a uid drawn |
| is there and was not read: the system refuses the read, it is too long, it is a link whose target is not there now, or it has no right `uid` line, as an empty file has | keeps nothing |
| has a wrong line | has what the other lines set, and goes on keeping what is set |
| has no `library` line, and no wrong line | draws a library, and saves it |
| has a wrong line, and no right `library` line | draws a library of its own, and does not save it for that alone: the wrong line may be the library's, and can be corrected before anything is set |

Besides what the [configuration file](../../../docs/specs/drive/config-file.md) has for a wrong line, one
is wrong that gives a root whose folder is another's, lies in one or holds one, as its path is
written.

A file with a wrong line is written over at the next change, and no start writes it for that alone.
To correct one after that, change the line of that setting, or of that root's, where the save wrote
one, since a second is a wrong line too. Where it wrote none, correct the line where it is and take
its `#` away.

### A run that keeps nothing

It leaves the file as it is, since a save would lose what it says. It has a uid of its own, so it is
another machine to those it was paired with. It says so at each command that would have been kept,
chooses no network by itself, and has the reason in the section `this` for as long as it lasts. The
next start that reads the file keeps again, as the same machine.

A file with no `uid` is mended by writing `uid = ` and this computer's sixteen digits into it, which
each player it was paired with knows it by. Where they are lost, delete the file: the next start is a
first run, and this computer is a new machine to every other.

### The lock

One run has the folder at a time: it holds a lock on `lock` from before it reads anything until its
last write. A second copy started meanwhile keeps nothing, since each would write over the other's
settings and plays. Where the lock cannot be had for another reason, as on a volume without locks,
the run says why and goes on without it.

## Limits and budgets

| | |
|---|---|
| The file | 16 KiB, core's `config_file.max_bytes` |
| A folder that has no room | is refused at `add`, in those words. Room is asked for with every other setting at its longest, so none set later is one too many |
| Wrong lines named at a start | 8, and the rest are counted |

## How it is checked

The tests in `src/app/Store.zig`. `src/app/test.zig`, its tests of settings that cannot be read, with
no uid, with wrong lines and with a wrong library line, of a second copy, of no lock to be had, and
of a save that fails.

## Open

None.
