# The desktop's map

What each control and each part of the window does, and which of
the project's definitions it reaches. A definition says what a thing means, for
any machine; this folder says where it is on a computer.

The definitions are the umbrella's `docs/specs/`: a row names one as its index
does. The words are the glossary's there. The form of these files is the
umbrella's `docs/development/documentation.md`, "A target's mapping", and its
`tools/check-docs` holds them to it: everything on this page is in a row of the
file it names, and every definition is reached or said not to be.

| File | Holds |
|---|---|
| [library.md](library.md) | the files found in the folders, and the table of them |
| [link.md](link.md) | what is served, the network, players, and the drives tied to a desktop |
| [drive.md](drive.md) | what is set and kept, and what there is of a drive |
| [system.md](system.md) | the program's start and end, and the computer kept awake |
| [deck.md](deck.md) | the decks and the mixer, which this target does not have |

A row's Status is the guide's: `Built`; or `Proposed`, the project's meaning,
not built.

The window is the Mac's. What a control asks of the program it posts as a
[command](../contracts/application.md#commands), a line of text. The headless program, which
has no window, takes the same lines on its input and writes what the window
shows on its output. So it has a row of its own only for what the window has no
control for.

The activity has a line for every [event](../contracts/application.md#events), and one with
why for each command that was refused. The rows that name it are those a
definition has something to say of.

What the window system brings to every window, its menus and its keys, is not
listed.

## Controls

| Name | Where | Mapped in |
|---|---|---|
| The tabs | the window's top: This Computer, Tracks | [library](library.md) |
| Name | This Computer, a field | [drive](drive.md) |
| Add Folder… | This Computer, beside Folders | [library](library.md), [link](link.md) |
| Remove | This Computer, on each folder's row | [library](library.md), [link](link.md) |
| Announce on | This Computer, a menu | [link](link.md) |
| Pair… | This Computer, above the devices | [link](link.md) |
| Scan | Tracks | [library](library.md) |
| Read All Again | Tracks | [library](library.md) |
| Stop | Tracks | [library](library.md) |
| A column's head | Tracks, over each column | [library](library.md) |
| The close button | the window's frame | [system](system.md) |
| The headless program's input | a program with no window, a line a command | [link](link.md), [drive](drive.md), [system](system.md) |
| `desktop.conf` | a text file in the program's own folder | [drive](drive.md) |

## Lights

None.

## Screens

| Name | Where | Mapped in |
|---|---|---|
| The settings' warning | This Computer, at its top | [drive](drive.md) |
| The folders | This Computer, a row each | [library](library.md), [link](link.md) |
| The status line | This Computer, under Announce on | [link](link.md), [system](system.md) |
| The devices | This Computer, a table | [library](library.md), [link](link.md) |
| The pairing sheet | over the window, from Pair… | [link](link.md) |
| The drives | This Computer, a list, with a line above it. Proposed | [link](link.md) |
| The bar over the tracks | Tracks. Proposed | [link](link.md) |
| The Dock's badge | the program's icon. Proposed | [link](link.md) |
| A notification | the system's, once a person has switched it on. Proposed | [link](link.md) |
| The activity | This Computer, a list of what happened | [library](library.md), [link](link.md), [drive](drive.md) |
| The count | Tracks, beside the title | [library](library.md) |
| The tracks | Tracks, a table | [library](library.md) |
| The start's alert | a box of the system's, at a start that fails | [system](system.md) |
| The log | the standard error of either program | [link](link.md) |

## Sockets

| Name | Where | Mapped in |
|---|---|---|
| The computer's networks | each interface with an address that a player could reach | [link](link.md) |

## On no control and no light

Definitions that a person meets through others, and nothing in the window
reaches by itself.

| Definition | Why |
|---|---|
| The converted form | made when a player opens a file. Nothing shows it |
| Waveform data | made with the converted form, for the player |
