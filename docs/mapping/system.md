# The program's start and end

[The panel](README.md) lists the controls, and says what a row's Status is.

## Actions

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:link/who-talks#stop-serving | The close button | a click: what was announced is withdrawn, the connections are closed, and the program ends | Built | [the window][window] | none |
| spec:link/who-talks#stop-serving | The headless program's input | `quit` | Built | [the headless program][headless] | [Shell.zig][shell test], that no more is read and the shell's task ends |

## Indications

| Reaches | Shown by | Says | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:link/who-talks#shows-not-serving | The start's alert | why the program could not start. The program then ends | Built | [the window][window] | none |
| spec:system/standby#shows-kept-awake | The status line | that it is, while a device is connected | Built | [the window][awake] | [EngineTests.swift][engine test], that it is kept |

## Not on this target

| Definition | Why |
|---|---|
| Auto standby and the screen saver | the computer's own |
| spec:system/standby#rest | a player's |
| spec:system/standby#wake | a player's |
| spec:system/standby#shows-standby | a player's |
| spec:system/standby#shows-refused | a player's |
| spec:system/what-the-unit-starts#turn-on | a player's |
| spec:system/what-the-unit-starts#turn-off | a player's |
| spec:system/what-the-unit-starts#shows-starting | a player's |
| spec:system/what-the-unit-starts#shows-what-runs | a player's |
| Update and maintenance | a player's |
| Recording | a player's |
| Language and the touch screen's calibration | not built: one language |
| Brightness | the computer's own |

## Undefined

None.

## The target's numbers

| Name | Value | Unit |
|---|---|---|
| How long the program's end is waited for | 5 | s |
| The activity's lines kept | 1,000 | lines |

[window]: ../contracts/shells.md#the-macos-shell
[headless]: ../contracts/shells.md#the-headless-shell
[awake]: ../contracts/shells.md#staying-awake
[shell test]: ../../platforms/headless/Shell.zig
[engine test]: ../../platforms/macos/Tests/EngineTests.swift
