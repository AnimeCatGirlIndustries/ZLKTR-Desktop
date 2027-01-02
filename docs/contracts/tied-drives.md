# Drives that are tied to this desktop

Status: Proposed

Source: none yet.

A drive in a player asks this computer for its library and for the
drive's lists, and a person clicks Enable here, every time. What a tie, a grant, a profile and an edit
are, what crosses the network, what a grant opens and every limit and time are core's:
`../zlktr-core/docs/spec/profiles.md` and `device-keys.md`, on core's main and later than the commit this program is
built with. This is what the application adds: what it keeps, what a shell may ask and read, and in what order
things are done. What the window shows and how it makes itself known is the umbrella's
`docs/design/screens/desktop.md`.

What makes a drive's library one is core's [drive.md](../../../zlktr-core/docs/spec/drive.md).

It takes the place of pairing by a code ([pairing.md](pairing.md)).

## Implements

Access by a drive, profiles and prepare playlists, which the umbrella's
[index](../../../docs/specs/README.md) has as proposed: none has a definition written yet.

## Interfaces

### Parts

| File | Is to be |
|---|---|
| `src/app/Drives.zig` | the drives known, as a value with its file |
| `src/app/Profiles.zig` | each profile's lists, over core's list and `apply`, with their files |
| `src/app/net/Requests.zig` | what core's server asks its host: the requests that wait, and the grants, under one lock |
| `App.zig` | carries out each command below. It alone changes `Drives` and `Profiles` |

### What a shell may ask

| Line | Does |
|---|---|
| `enable N` | a `link` or a `library` |
| `enable N new`, `enable N PROFILE` | a `tie`: for a profile made for it, or for one there is. One of the two must be said, and is refused for the other kinds |
| `not_now N` | ends a request, or dismisses one that is `gone` or `failed` |
| `block N` | the same, and its key is blocked: a `library`'s until the program ends, any other for good if the list has room |
| `end N` | a grant, in any standing. In `answering` it takes the click back |
| `invalidate DRIVE` | the drive is blocked. Of one that is blocked and not saved, the save is tried again. Of one blocked and saved, nothing is done |
| `unblock DRIVE` | it may ask again. It opens nothing |
| `forget DRIVE` | its entry goes. Refused while it has a request or a grant. Its `link` is then refused, as its key is not known, and a person on the player may tie it anew, a blocked one too, which a shell says first |
| `remove_profile PROFILE` | the profile and its lists go, out of every entry that names it. Refused while an entry that is not blocked has it, or a tie that waits is to have it. Its files go first and then its name, so a stop between leaves one that cannot be read, to be removed again |
| `name_drive DRIVE TEXT`, `name_profile PROFILE TEXT` | 1 to 33 bytes of UTF-8 with no control characters. A drive's first name, and that of a profile made for it, is the one it gave, or `Drive` and the first four digits of its uid here where it gave none |
| `missed PROFILE` | the additions it could not take are published, in place of another's |
| `seen PROFILE` | they are forgotten |
| `new_drives on`, `new_drives off` | whether `tie` and `library` may be asked. A line of `desktop.conf`, on until set. A wrong line is off, as the person may have switched it off |

`DRIVE` and `PROFILE` are uids of this computer's.

- `block` and `invalidate` end **every** request and **every** grant of that key, whatever their standing. It has two
  grants while a tie waits for its yes beside an older link.
- `enable` looks the key up again under the grants' lock, and is refused when it is blocked, or its request is over or
  `gone`.
- The grant is made after the save, and only if the request then still stands and its key is not blocked.
- With 256 entries a new tie is refused, and says to forget one; a new drive's `block` holds until the
  program ends, as a `library`'s does, and says the same. With 256 profiles a tie for a new one is refused, and
  says to remove one.

The commands that change a list come with core's edits, one a kind.

### What a shell may read

| Section | Holds |
|---|---|
| `requests` | up to 32 (core's 20, eight grants and four that failed): number, kind, standing, when that ends, the drive's uid and recorded profile where the key is known, the names and the socket the other side gave, the digits while they count, whether it asks again from the same player, and the players, up to four, where that key is linked or asks as well |
| `drives` | each entry: uid, name, profile, when last enabled, blocked, and blocked but not saved. Whether the undoing of a tie is not saved. Why there are none to be had, while that is so. Whether new drives may ask |
| `profiles` | uid, name, its drive if it has one that is not blocked, how many additions it could not take, and why it cannot be read |
| `missed` | of the one profile asked for: those additions' titles and artists |

What is the other side's word and what is this computer's own record are separate fields, so a shell cannot show one as the
other. `share`'s connections are the grants', and do not count requests. `device`'s connections free are the
grants' places free.

An event is said once for each: a request that came, was enabled, refused, blocked, or ended with no answer; a tie that failed;
a link made, lost, back or ended; a key that two players ask by; additions a list could not take, counted.

## Behaviour

### What is kept

In the application's directory, beside `desktop.conf`. None of it is served, traced, or named with its content in an
event.

| File | Holds |
|---|---|
| `drives` | an entry a drive, at most 256, a first value: a uid of this computer's own for it, the drive's public key, the private half of this computer's key for it, its library, its profile or none, its name, when it was last enabled, whether it is blocked; and, while a tie waits for its yes, the profile it is to have, or the uid drawn for a new one. And each profile's uid and name, at most 256 too: **a profile is there when this file names it** |
| `profiles/<uid>.list` | the profile's prepare playlist with the revision; the selected playlist and the place, each with its id; and the names of the last 64 additions that the list could not take, until a person has seen them |
| `profiles/<uid>.past` | the uids of entries removed and the ids of revisions, as many as core has a desktop remember |

An entry made by Block on a new drive's request holds its uid here, its key, its name and the block alone.

| How each is written | |
|---|---|
| `drives`, `.list` | whole, beside itself, readable by its user alone before a byte is in it; synced, put in place, and the directory synced. `desktop.conf`'s writing has neither the last nor the permission, so this is a writer of its own |
| `.past` | added to and synced; written whole when it holds half as many again as it must |
| A new file that a cut write left | is removed at the start, as it holds secrets |
| By whom | a task, one write at a time in the order of the changes, never the application's writer |
| A profile's files that `drives` does not name | stay, and are said at the start: an older `drives` may have been put back. Only those of a uid that a waiting tie was to make are removed, and only while they are as they were first written, an empty list at its first revision |
| With no lock on the directory, whatever the reason | not at all, and not read. `desktop.conf` is kept without a lock where a volume has none; these are not, since two programs would undo each other's invalidations |

For an edit: what it removes and its new revision go to `.past`; then `.list`; then the answer. A stop between the two
leaves a removal noted for an entry that is still listed, and a revision nobody was given. Neither does harm. A
record cut short at the end of `.past` is dropped at the start.

| When | Then |
|---|---|
| `drives` cannot be read, or is not there beside a profile's files; there is no lock; or this run [keeps nothing](kept-files.md#a-run-that-keeps-nothing) or has a uid or a library of its own drawn in place of a wrong line | every request is answered `busy`, the shells are told for as long as it lasts, and this run does not write it. A tie to a uid that the next start does not have would be dead, and would have cost the profile its old drive |
| A profile's `.list` or `.past` cannot be read, is not there, or is damaged before its last record | a request by its drive is `busy`, a tie to it is refused, and the shells are told. Neither file is written. Other profiles go on |
| The save fails at a first tie's click | nothing is enabled, and why is said |
| at its attach | [the session ends](#the-order-of-an-enable), and the tie came to nothing |
| at a known drive's Enable | it stands, and the date is lost |
| at an edit | it is refused, and the player keeps its change until it is taken |
| at a block or an invalidation | it stands in memory and is published as not saved; tried again at the next change, at an `invalidate` of that drive, and at the program's end |
| at the undoing of a tie | the same, but that no command of its own tries it again: the drive may have no entry left to name |

### Requests and links

Each has a number, given from 1 and never again in the same run. A request keeps its number when it becomes a link. So a
click on a row that has just changed does nothing to another.

| Kind | By core's table, asks for | Is |
|---|---|---|
| `link` | a link for a tied drive | a known key, with a profile |
| `tie` | a first tie, with digits | a key that is new; or one known here already, whose first tie was cut short or whose person ties it again |
| `library` | the library alone, with digits | a player with no tied drive: a key of one run, no entry and no profile |

| Standing | |
|---|---|
| `waiting` | for a click here |
| `gone` | its asker has left. One with digits only, which keeps its place for its time; a `link` goes with its asker |
| `answering` | enabled, and waiting for the yes on the player. **Its digits are still published**: the person there compares them now |
| `failed` | the tie came to nothing at the player, until it is dismissed or the same key asks again. It holds no place, and with four there the oldest goes |
| `linked` | |
| `lost` | the network went, and it may resume |
| `finishing` | the drive was pulled, and the reads it began go on |

A `link` or `library` request of one key that is in another standing at another player is a row of its own.

### The order of an Enable

| A `link` | A `tie` | A `library` |
|---|---|---|
| The date is saved, or is not | The entry is saved with the profile it is to have, or the uid of one to be made. A key that is known keeps its entry as it was, with this beside it | |
| The grant is made, and the one this key had is ended | The grant is made | The grant is made |
| The answer is given | The answer is given | The answer is given |
| With nobody attached, it is `lost` from the answer on | With nobody attached in core's time from the click, or the connection ended, the tie [came to nothing](#a-tie-that-comes-to-nothing) | The same, with nothing to undo |
| | At the attach a new profile's files are written, and then, in one write of `drives`, the profile is there, the entry has it for good, and the drive that had it, if that is another key, is blocked and has none. Then that drive's grant and requests end, and so does an older grant of this key, as of a copy | |

The attach itself is answered at once, since a host may not wait there. **Every request after it waits for that write**, `tie`
the first of them, as an open waits for the disk. So the player writes its tie, and a list is read or changed, only
once this computer has it for good. If the write fails the session ends, and the tie came to nothing.

#### A tie that comes to nothing

What was waiting is taken out of the entry, and the entry goes if there is nothing else in it. A known key is left with the
entry, the profile and the grant it had, and the drive that has the profile still links. At a start the same is done for
every entry that still waits. A new profile is in `drives` only from the attach on, so until then no other drive can be
given it. The files written for it are removed first, and then the entry is, so a stop between is mended at the next start.

If the write of the attach fails once its file is in place, at the directory's sync, it counts as failed: the undoing is
written over it, and is published as not saved until that succeeds.

A drive that lost its profile to another and is unblocked has no profile. Its `link` is refused, as core has a desktop refuse a
tie it does not know, and a person ties it anew on the player.

### A drive in this Mac

With the drive in this computer no Enable is needed: the person is at the computer itself. The application
writes to no drive today, so all of this is new.

| | Step |
|---|---|
| 1 | `Host` tells of a volume. A key file on it is read by core's rule, and its key looked up. Blocked here, whatever the rest of the file says: that is said, and neither its lists are read nor anything written |
| 2 | No entry, or the file's library and profile are not the entry's, or it has no tie: an ordinary drive |
| 3 | The entry's: the changes in its lists are taken by core's rule, as from a player, and saved here. With `prepare.list` not readable, or that save failing, nothing is written to the drive, and why is said |
| 4 | The drive's copy is written |
| 5 | The drive is scanned, and its plays taken once drives keep a log. Where the scan finds the drive's own copy of a listed track, the entry says so and the copy is written again |
| 6 | For as long as it is in, a change to its lists here is written to it soon after |

Ejecting waits for what is not yet written, or says what would be lost.

Measured 2027-01-02 on macOS 26.6, on an exFAT disk image and not on a stick:

| | |
|---|---|
| A file's time | is kept to 10 ms, rounded down, with the offset from UTC beside it, and is the same after a remount. Set before the last sync, it stays |
| `cp` of a file with extended attributes | puts a second file, `._` and the name, beside it. So a file is copied here by its bytes and its time alone |
| A read that is to prove what is on the drive | needs `msync(MS_INVALIDATE)` over a mapping of the file and then `F_NOCACHE`. `F_NOCACHE` alone gave the bytes the system still held, after those on the disk had been changed. A stick may answer from memory of its own all the same |

| A drive in this Mac, besides | |
|---|---|
| A file put on it | copied by core's rule for a file added to a drive, and then what names it. Its name is written exactly as it was read |
| A list put on it | copies no file. A track's file copied to a drive is an act of its own |
| What is taken back from it | its plays and the changes made to its lists. Its settings are shown and stay its own. A player's diagnostic files are not taken |
| What the system writes on it | is passed over by the scan ([macOS](../reference/macos.md#files-and-disks)). A prepared drive is marked not to be indexed |
| Ejecting | everything open on the drive is closed and synced before the system is asked to unmount it |

## Limits and budgets

### Places and times

| | |
|---|---|
| Grants | eight at most, first value, lost ones among them, each with its connection's place kept for it. So a link can always resume. With all eight given an Enable that needs one more is refused, and says to end one. A `link` takes the place of the grant its key has, and needs none |
| Requests | core's places, beside those eight |
| Connections that have asked nothing yet | eight of their own, for the 5 s of an opening as today. They take no place of a grant's. With all held the one whose last message is oldest is closed for the newcomer, so a link that resumes, which takes a few messages, is not kept out by connections that say nothing. One closed all the same is made again by the player, within the grant's time |
| Two connections by one grant | the newer stands, and the older is closed when the newer has attached. An edit still under way on the older is refused |
| A connection's read places, 1 MiB | are to be taken at the attach, not at the accept as today. Until then a connection has its socket, its task and its link's buffers |
| Times | on a clock that runs while the Mac sleeps (`.boot`). The program's waits today are on `.awake`, which stops |
| `waiting` is answered | every 1 s, within core's limit |
| Idle sleep | is held off by a grant's connection and not by a request ([proposed](shells.md#awake-for-a-link-and-not-for-a-request)). A known drive whose request was lost to sleep asks again when its player finds this computer |

## How it is checked

By tests to be written first, over loopback with made keys and generated files, by commands and sections as a shell
has them:

1. nothing of the library is answered before Enable, for each kind; after it, each row of core's table of what a grant opens
2. each command in each kind and standing: done, or refused by a word with nothing changed
3. `enable` for a request that is over while another waits: the other still waits
4. one with digits whose asker left: its Enable does nothing; Not now and Block free its place, and nothing else does before
   its time. A known drive's goes at once
5. digits asked for a thousand times from many addresses: core's number of rows, and a known drive's request is still shown
6. a new drive's tie with the save failing, and the program stopped, at each write, before and after the attach: either it
   is tied for good, or there is no entry, no new profile and no file of one, and the profile's old drive still links
7. the same for a key that is known, tied again to its own profile and to another: one entry always, the old one where it failed,
   and a copy's grant there was goes on until the attach and not after
8. the digits are published from the request to the attach, and not after
9. a known drive's Enable with the disk refusing: linked. Nobody attaches after it: the grant ends at the limit
10. four requests of one key, one blocked: all end, and none can be enabled. An invalidation during a read, before the attach,
    and with its save failing: no byte after it, and it is published as not saved. Once the disk takes writes
    again, an `invalidate` of it saves it, and that goes; so too after a `block` of a new drive that was not saved. The
    same with a copy linked and a tie of its key waiting.
    With 256 entries a new drive's `block` holds, makes no entry, and is gone at the next start
11. a drive that lost its profile, unblocked: refused, and tied anew
12. `.past` and `.list` stopped after each write: the list as before or after the edit, and an edit sent again changes nothing.
    An edit whose link has a successor is refused
13. each file with a byte changed, cut at each length, and not there: read, or not read and never written over. A leftover
    of a cut write is gone after a start. `drives` gone, or an older one put back: no profile's file is removed
14. a second copy of the program, a directory with no lock, and `desktop.conf` unread or with a wrong `uid` or `library`:
    every request `busy`, and no file touched
15. a link lost for just under and just over its limit, and across a sleep, by a clock the test moves
16. every place of each kind held, the silent ones taken again 100 times a second: a lost link resumes within its time, and a linked
    player's reads go on. With eight grants a drive that has one is enabled again, and a ninth is refused
17. while a tie to a new profile waits: no other tie can name it. One that waits for an old profile: it cannot be removed.
    A profile removed, and its invalidated drive unblocked: tied anew, and not `busy`
18. a drive in this Mac, by a folder that stands for it: each step stopped and each write failing; no change of the
    drive's is lost; a blocked one is not written,
    one that lost its profile and one blocked as new among them

By a person, on the window: what the umbrella's design says of focus, and what VoiceOver says.

## Open

| |
|---|
| Where the private halves are kept once the program is signed ([secrets](../development.md#secrets)) |
| What macOS asks of a person before a program may read a removable volume, and whether an unsigned build is asked again after each rebuild: not looked at |
| How a stick's times read on a player, and the other way: one stick written on each |
| The limits of 256 drives and profiles, eight grants, eight silent connections and 64 names are choices, not measurements |

### Order of work

| | | Needs |
|---|---|---|
| 1 | Requests, grants, `drives`, the commands and sections, both shells. In the same change `pair`, its sheet, `Outward.zig`, the keys table, `this`'s pairing flag and the devices' `paired` go, and the 5 s of an opening move to `Serve.zig`. Nothing is lost by it: this computer calls a player only to get the key for the player's own connection | core's exchange, and the player's side in the same landings |
| 2 | Profiles and the prepare playlist, changed here and on a player | 1, and core's list and edits |
| 3 | The players' drives shown here, and edits asked of a player: by a tied drive's grant, or with none there by this computer's asking, `look DEVICE`, whose digits are published and answered here as they are there | 1, and the player serving them |
| 4 | A drive in this Mac: its lists, the scan, and copying to it | 2, core's rule for a scan, the library's tables, and an audio key here |
