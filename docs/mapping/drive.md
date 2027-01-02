# What is set and kept

The desktop's own settings, which are in one file, and what there is of a
drive. [The panel](README.md) lists the controls, and says
what a row's Status is.

## Actions

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| Settings: the desktop's name | Name | typed, then Return, or the field left | Built | [`name`][commands] | [src/app/test.zig][app test] |
| Settings: the port served on | The headless program's input | `port N` | Built | [`port`][commands] | [src/app/test.zig][app test] |
| Settings: the port served on | `desktop.conf` | its line `port`, written while the program is not running | Built | [what is kept][kept] | [Store.zig][store] |
| The configuration file: a line put right | `desktop.conf` | the line written again, while the program is not running | Built | [what is kept][kept] | [src/app/test.zig][app test] |
| Identity: kept, or begun anew | `desktop.conf` | its line `uid` written back, or the file deleted: the desktop is then another to every player | Built | [what is kept][kept] | [src/app/test.zig][app test], for a file with no such line |

## Indications

| Reaches | Shown by | Says | Status | Carried by | Held by |
|---|---|---|---|---|---|
| Settings: why none is kept | The settings' warning | the reason, for as long as it lasts | Built | [the section `this`][state] | [EngineTests.swift][engine test], for the reason |
| The configuration file: a line that is wrong | The activity | its number, and why | Built | [the events][events] | [src/app/test.zig][app test] |

## Not on this target

| Definition | Why |
|---|---|
| Layout | proposed: a drive plugged into the computer is read as any folder is, and nothing is written to one |
| Settings carried from another unit | not built |
| Eject | proposed: a folder served is held open, so its drive may not eject until the folder is removed |
| The look's file | proposed: the window has the system's look |

## Undefined

None.

## The target's numbers

| Name | Value | Unit |
|---|---|---|
| The longest the settings' file may be | 16 | KiB |

[commands]: ../contracts/application.md#commands
[state]: ../contracts/application.md#published-state
[events]: ../contracts/application.md#events
[kept]: ../contracts/kept-files.md
[store]: ../../src/app/Store.zig
[app test]: ../../src/app/test.zig
[engine test]: ../../platforms/macos/Tests/EngineTests.swift
