# Drives that are tied to this computer

**Proposed. Nothing of it is built.** A drive in a controller asks this computer for its library and for the
drive's lists, and a person clicks Enable here, every time. What a tie, a grant, a profile and an edit
are, what crosses the network and what a grant opens are core's: `../zlktr-core/docs/spec/profiles.md` and
`device-keys.md`. This is what the application adds: what it keeps, what a shell may ask and read, and
in what order things are done. How the window looks is the umbrella's `docs/design/screens/desktop.md`.

It takes the place of pairing by a code ([net.md](net.md#pairing)), which goes in the change that brings it.

## Parts

| File | Is to be |
|---|---|
| `src/app/Drives.zig` | the drives known, as a value with its file: no network and no clock of its own |
| `src/app/Profiles.zig` | each profile's lists, over core's list and `apply`, with their files |
| `src/app/net/Requests.zig` | the requests that wait, their places and times, and the grants: what core's server asks its host |
| `App.zig` | carries out each command below. It alone writes `Drives` and `Profiles`; a list's file is synced by a task |

## What is kept

In the application's directory, beside `desktop.conf` and never in it. Each file is readable by its user alone
before a byte is written, and is held under the directory's one lock
([app.md](app.md#what-is-kept-between-runs)). None is served, traced or named in an event.

| File | Holds | Written |
|---|---|---|
| `drives` | an entry a drive, at most 256, a first value: a uid of this computer's own for it, the drive's public key, the private half of this computer's key for it, its library and profile, the name a person gave it, when it was last enabled, and whether it is blocked and since when | whole, as `desktop.conf` is |
| `profiles/<uid>.list` | the profile's name, its prepare playlist with the revision, and the selected playlist and the place, each with its id | whole, soon after each edit, and before the edit is answered |
| `profiles/<uid>.past` | the uids of entries removed and the ids of revisions, the last 65,536 of each, as core has it | added to, and written anew when half of it is past that number |

The order for an edit: what it removes and its new revision go to `.past`, synced; then `.list`, whole; then the
answer. A stop between the two leaves a removal noted for an entry that is still in the list, and a
revision that nobody was given. Both are harmless: the list says what is there, and an id nobody
holds is asked about by nobody. So neither file need be proved against the other. A record cut
short at the end of `.past` is dropped at the start.

| When | Then |
|---|---|
| `drives` is there and cannot be read | every request is answered `busy`, the person is told, and this run does not write it |
| A profile's `.list` cannot be read | its drive's request is answered `busy`, and the person is told. Other profiles go on |
| The run keeps nothing (another copy has the directory) | as with `drives` unread |
| The disk is full at a first tie | no entry, so no Enable, and why is said |
| The disk is full at a known drive's Enable | it stands, and the date is lost |
| The disk is full at an edit | the edit is refused, and the controller keeps its change until it is taken |
| The disk is full at an invalidation | it stands in memory, is said not to be for good, and is tried again at the next change and at the program's end |

## What a shell may ask

| Line | Does |
|---|---|
| `enable REQUEST` | a known drive's request, or one for the library alone |
| `enable REQUEST new`, `enable REQUEST PROFILE` | a new drive's: a profile made for it, or one that there is. One of the two must be said, and neither may be for a known drive |
| `not_now REQUEST` | ends it, or dismisses one whose asker has gone |
| `block REQUEST` | ends it, and the key is refused from then on |
| `end DRIVE` | the drive's grant, or an Enable that still waits for a yes on the controller. It may ask again |
| `invalidate DRIVE` | the same, and the drive is blocked |
| `unblock DRIVE` | it may ask again. It opens nothing |
| `name_drive DRIVE TEXT` | what this computer calls it |
| `new_drives on`, `new_drives off` | whether a drive that is not known may ask. Kept, and on until set |

`REQUEST` is a number given from 1 and never again in the same run, so a click on a row that has just
changed enables nothing else. `DRIVE` and `PROFILE` are uids. A command for a request that is over, or whose
asker has gone, is refused by a word, and never taken for the next one.

`pair` goes. The commands that change a list come with core's edits, one a kind.

## What a shell may read

| Section | Holds |
|---|---|
| `requests` | up to 20: number, kind (known, new, library alone), the drive's uid and profile where it is known, the names the other side gave and the socket, the digits where there are any, when it ends, whether its asker has gone, whether it asks again from the same controller, and at which controller that key is linked or asks as well |
| `drives` | each drive known: uid, name, profile, when last enabled, blocked since when, and its standing: away, waiting for a yes on the controller and until when, linked and to which controller, lost since when |
| `profiles` | uid, name, its drive if it has one |

What is the other side's word and what is this computer's own record are separate fields, so a shell
cannot show one as the other.

| Said, as an event | When |
|---|---|
| a request came; was enabled, refused, blocked; ended with no answer; its asker left | each once |
| a tie ended at the controller, by a no there or with no answer in time | with both, that nothing was kept |
| a drive linked, lost, back, ended | each once |
| two controllers ask as one drive | when the second does |
| additions a list could not take, with their names | at the synchronising |

### What every shell holds to

| | |
|---|---|
| A request never | brings the program to the front, opens a window or a sheet, takes the keyboard's focus, moves what is under the pointer, or makes a sound: this computer may be playing to a room |
| Enable | is no default button, so Return and Space do it only when a person has moved to it |
| Before Enable can be pressed | the row has said what it gives, that the key is linked elsewhere if it is, and for a profile that has a drive that the old one stops |
| The Dock's badge | is the number of requests that wait for a person, and nothing at none |
| A system notification | only when a person switched them on, at most one a minute. A click on it shows the list, and enables nothing |
| A screen reader | is told of a request once, without interrupting, and reads the digits one by one |

The headless shell takes the same lines, so a computer with no window can enable a drive, and a check can.

## Connections and time

| | |
|---|---|
| Places | the linked have the eight there are today ([net.md](net.md#serving)). Known drives' requests have 16 of their own, requests with digits 4 |
| A connection that has asked for nothing yet | has the 5 s of an opening, as today, and one of the linked's places until it asks. Each row of core's limits is counted from its request |
| What a request costs | a task and a socket. The 1 MiB of a connection's read places is taken at the attach |
| A request answers `waiting` | every 1 s, within the 2 s core allows |
| Each time here (5 minutes, 10 minutes, 1 s) | is counted on a clock that runs while the Mac sleeps (`.boot`). The program's other waits are on `.awake`, which stops |
| Idle sleep | is held off by a link and not by a request ([macos.md](macos.md#staying-awake)): else anyone who holds a copied drive keeps the Mac awake. A known drive whose request was lost to sleep asks again when its controller finds this computer |

## The order of an Enable

| A known drive | A new drive |
|---|---|
| 1. the date is saved, or is not | 1. the profile, if it is a new one, and then the entry are saved. If either is not, nothing was enabled |
| 2. the grant is made, and the one this key had is ended | 2. the grant is made, and the answer given |
| 3. the answer is given | 3. nobody attached within 5 minutes of the click, or the connection ended: the grant is ended, and the entry and a profile made for it are removed |
| | 4. at the attach: a profile's old drive is blocked and its grant ended, and that is saved |

Removed at a start as well: an entry that never attached, which is so marked until it has.

An end, an invalidation and a click on Enable all go through the owner one after another, and each takes the
grants' lock. So an attach on its way finds the grant gone and is refused.

## A drive in this Mac

With the drive in this computer no controller is there to ask, and no Enable is needed: the person is at the
computer itself. The application writes to no drive today, so all of this is new.

| | Step |
|---|---|
| 1 | `Host` tells of a volume. A key file on it is read by core's rule, and its public key looked up in `drives` |
| 2 | Not known, or tied elsewhere: an ordinary drive. Blocked: said, and neither its lists read nor anything written |
| 3 | Known: the changes in its lists are taken, as from a controller, and saved here |
| 4 | Then the drive's copy is written |
| 5 | Then it is scanned, by core's rule for a scan, which is being written |

Ejecting waits for 4, or says what would be lost.

Measured 2027-01-02 on macOS 26.6, on an exFAT disk image and not on a stick:

| | |
|---|---|
| A file's time | is kept to 10 ms, rounded down, with the offset from UTC beside it, and is the same after a remount. Set before the last sync, it stays |
| `cp` of a file with extended attributes | puts a second file, `._` and the name, beside it. So a file is copied here by its bytes and its time alone |
| A read that is to prove what is on the drive | needs `msync(MS_INVALIDATE)` over a mapping of the file and then `F_NOCACHE`. `F_NOCACHE` alone gave the bytes the system still held, after those on the disk had been changed. A stick may answer from memory of its own all the same |

## Order of work

| | | Needs |
|---|---|---|
| 1 | The requests and the grants, `drives`, the commands and sections, and both shells; the code goes | core's exchange, and the controller's side in the same set of landings |
| 2 | Profiles and the prepare playlist, edited here and from a controller | 1, and core's list and edits |
| 3 | The controller's drives shown here: folders, lists and settings, read only | 1, and the controller serving them |
| 4 | A drive in this Mac: its lists, the scan, and copying to it | 2, core's scan, the library's tables, and an audio key here |

## Tests, written first

Each over loopback with made keys and generated files, no drive of a person's:

1. nothing of the library is answered before Enable, for each kind of request, and everything core's table names after it
2. two requests, the first over as `enable` comes for it: refused, and the second still waits
3. a request whose asker left: its Enable does nothing, its place is free at Not now, and not before its 5 minutes without it
4. digits asked for a thousand times from many addresses: four rows, and a known drive's request is still shown
5. a new drive's Enable with the save failing at each write, with no attach, and with the program stopped before the
   attach: no entry and no new profile, and a profile's old drive still links
6. a known drive's Enable with the disk refusing: linked
7. an invalidation during a read, before the attach, and with its save failing: no byte after it, and said
8. `.past` and `.list` stopped after each write: the next start has the list as before or after the edit, and an edit sent
   again changes nothing
9. each file with a byte changed and cut at each length: read, or not read and never written over
10. a link lost for just under and just over its limit, by a clock the test moves
11. 24 connections held open: a linked controller's reads go on

By a person, on the window: that a request moves no focus while a name is being typed, and what VoiceOver says.

## Open

| |
|---|
| Where the private halves are kept once the program is signed: the system's keychain needs the signing team ([macos.md](macos.md#proposed)) |
| What macOS asks of a person before a program may read a removable volume, and whether an unsigned build is asked again after each rebuild: not looked at |
| How a stick's times read on a controller, and the other way: one stick written on each |
| A profile whose drive is gone for good: how a person removes it, and what becomes of its list |
| The limits of 256 drives and 16 and 4 places are choices, not measurements |
