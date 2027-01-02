# The desktop and a player

What a desktop serves, being found on the network, pairing with a player, and
the drives tied to it. [The panel](README.md) lists the controls, and says
what a row's Status is. How the drives look, and the words they use, are the
umbrella's `docs/design/screens/desktop.md`, "Drives".

## Actions

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| A machine's files: a folder served | Add Folder… | a click, then folders chosen in the system's panel | Built | [`add`][commands] | [src/app/test.zig][app test] |
| A machine's files: one served no longer | Remove | a click. The files are not touched, and a player reads on what it has open | Built | [`remove`][commands] | [src/app/net/test.zig][net test] |
| Discovery: on, and on which network | Announce on | a network chosen | Built | [`announce`][commands] | [src/app/test.zig][app test] |
| Discovery: off | Announce on | "Not announced" chosen | Built | [`announce`][commands] | [src/app/test.zig][app test] |
| A play sent: one a player reports, kept | The computer's networks | the player's report: a play is kept once, in a file | Built | [plays][plays] | [src/app/net/test.zig][net test] |
| Discovery: reached by a player | The computer's networks | a connection made to the port served on | Built | [the network][net] | [src/app/net/test.zig][net test] |
| spec:link/pairing#give-code | Pair… | a click, with a device's row selected and no pairing under way: it asks for the code | Built | [the window][window] | none |
| spec:link/pairing#give-code | The pairing sheet | the six digits the player shows, then `Pair` or Return | Built | [`pair`][commands] | [src/app/test.zig][app test] |
| spec:link/pairing#give-up | The pairing sheet | `Cancel`, or Escape | Built | [the window][window] | none |
| spec:link/who-talks#tell-each | The headless program's input | `trace on`, `trace off` | Built | [the trace][trace] | [Command.zig][command], for the line |
| Access by a drive: a drive that asks, enabled | The drives | `Enable`, on its row; for a new drive, with the profile it is to have | Proposed | [`enable`][ask] | |
| Access by a drive: refused this once | The drives | `Not now`, on its row | Proposed | [`not_now`][ask] | |
| Access by a drive: one that asks, refused from then on | The drives | `Block` | Proposed | [`block`][ask] | |
| Access by a drive: one that is linked, or known and not here, made worthless | The drives | `Invalidate` | Proposed | [`invalidate`][ask] | |
| Access by a drive: a block that was not saved, tried again | The drives | `Try Again` | Proposed | [`invalidate`][ask], of a drive blocked and not saved | |
| Access by a drive: a link ended | The drives | `End Link` | Proposed | [`end`][ask] | |
| Access by a drive: a block taken away | The drives | `Allow It to Ask Again` | Proposed | [`unblock`][ask] | |
| Access by a drive: a drive forgotten | The drives | `Forget` | Proposed | [`forget`][ask] | |
| Access by a drive: a drive named | The drives | its name changed in place | Proposed | [`name_drive`][ask] | |
| Access by a drive: the list gone to | The bar over the tracks | its button | Proposed | the design's desktop.md | |
| Access by a drive: the list gone to | A notification | a click, which enables nothing | Proposed | the design's desktop.md | |
| Access by a drive: whether new drives may ask | The drives | the switch `Let new drives ask` | Proposed | [`new_drives`][ask] | |
| Profiles: one named | The drives | its name changed in place | Proposed | [`name_profile`][ask] | |
| Profiles: one removed | The drives | `Remove`, of one whose drive is gone or blocked, after a question | Proposed | [`remove_profile`][ask] | |
| Prepare playlists: the additions one could not take, seen | The drives | the line that counts them, opened and dismissed | Proposed | [`missed`, `seen`][ask] | |

## Indications

| Reaches | Shown by | Says | Status | Carried by | Held by |
|---|---|---|---|---|---|
| A machine's files: which are served, and which folder is away | The folders | the name each is served under, its path, and "Not connected" | Built | [the section `roots`][state] | [src/app/test.zig][app test] |
| A machine's files: a folder that could not be added | The activity | a line with why | Built | [the events][events] | [src/app/test.zig][app test] |
| Discovery: where the desktop can be found | The status line | the address and the port where it is announced; the port alone with "not announced", or while announcing fails and is tried again | Built | [the section `this`][state] | none |
| spec:link/who-talks#shows-not-serving | The status line | "Not listening" | Built | [the section `this`][state] | none |
| spec:link/who-talks#shows-not-serving | The activity | that it cannot listen on its port, and why | Built | [the events][events] | [src/app/test.zig][app test] |
| Discovery: which networks there are | Announce on | each network's name and address, and "not connected" for a chosen one that is gone | Built | [the section `networks`][state] | [src/app/test.zig][app test], for the networks |
| Discovery: who is heard | The devices | name, kind, address, and "yes" under Heard | Built | [the section `devices`][state] | [src/app/test.zig][app test] |
| Discovery: that it fails | The activity | why, and when it is tried again | Built | [the events][events] | [src/app/test.zig][app test] |
| spec:link/who-talks#shows-clients | The activity | a line for each connection made, attached, closed or turned away | Built | [the events][events] | [src/app/test.zig][app test] |
| spec:link/who-talks#shows-messages | The log | a line each, while `trace` is on | Built | [the trace][trace] | [src/app/net/test.zig][net test] |
| spec:link/who-talks#shows-clients | The status line | how many are connected | Built | [the section `share`][state] | [EngineTests.swift][engine test] |
| spec:link/pairing#shows-paired | The devices | "yes" under Paired | Built | [the section `devices`][state] | [src/app/test.zig][app test] |
| spec:link/pairing#shows-paired | The activity | "paired with", and with whom | Built | [the events][events] | [src/app/test.zig][app test] |
| spec:link/pairing#shows-why-not | The activity | why it failed | Built | [the events][events] | [src/app/test.zig][app test] |
| A play sent: one that could not be kept | The activity | a line with why | Built | [the events][events] | [Plays.zig][plays test], but for its words |
| Access by a drive: who asks, who is linked, who is known or blocked | The drives | a row each, those that ask first | Proposed | [the sections `requests` and `drives`][read] | |
| Access by a drive: the figures to compare with the player's, and the time left | The drives | six figures on the row of a new drive, or of a player with no drive, until the yes at the player | Proposed | [the section `requests`][read] | |
| Access by a drive: how a link stands | The drives | that the answer is awaited at the player, linked, lost since a time, pulled, or ended at the player | Proposed | [the section `requests`][read] | |
| Access by a drive: that it may be a copy | The drives | how many players ask as this drive, or where it is linked now | Proposed | [the section `requests`][read] | |
| Access by a drive: that a new one waits, or the list cannot be had | The drives | the line above the list | Proposed | [the sections `requests` and `drives`][read] | |
| Access by a drive: why an Enable or a block did not hold | The drives | on its row: that the list could not be saved, or that a link is to be ended first | Proposed | the design's desktop.md | |
| Access by a drive: how many ask | The bar over the tracks | a number | Proposed | [the section `requests`][read] | |
| Access by a drive: how many ask | The Dock's badge | a number, and none at zero | Proposed | [the section `requests`][read] | |
| Access by a drive: that one asks | A notification | that one does | Proposed | [the section `requests`][read] | |
| Profiles: which a drive has | The drives | its name on the drive's row; those with no drive last | Proposed | [the section `profiles`][read] | |
| Prepare playlists: how many additions one could not take | The drives | a number, on its profile's row | Proposed | [the section `profiles`][read] | |

## Not on this target

| Definition | Why |
|---|---|
| A machine's state | proposed |
| Accounts and venues | proposed |
| Libraries kept alike | proposed |
| spec:link/who-talks#shows-connected | a player's: a desktop says which players connect to it |
| spec:link/pairing#ask-code | a player's: a desktop shows no code |
| spec:link/pairing#cancel-code | the same |
| spec:link/pairing#shows-code | the same |
| spec:link/pairing#shows-end | the same |
| Linked players | a player's |
| Control mode | not built |

## Undefined

None.

## The target's numbers

| Name | Value | Unit |
|---|---|---|
| The port served on, until another is set | 5640 | |
| The most folders | 16 | folders |
| The most connections at once | 8 | connections |
| The most devices listed | 16 | devices |
| The most networks listed | 8 | networks |

[window]: ../contracts/shells.md#the-macos-shell
[commands]: ../contracts/application.md#commands
[state]: ../contracts/application.md#published-state
[events]: ../contracts/application.md#events
[ask]: ../contracts/tied-drives.md#what-a-shell-may-ask
[read]: ../contracts/tied-drives.md#what-a-shell-may-read
[plays]: ../contracts/plays-kept.md
[command]: ../../src/app/Command.zig
[plays test]: ../../src/app/net/Plays.zig
[net]: ../contracts/serving.md
[trace]: ../contracts/serving.md#the-trace
[app test]: ../../src/app/test.zig
[net test]: ../../src/app/net/test.zig
[engine test]: ../../platforms/macos/Tests/EngineTests.swift
