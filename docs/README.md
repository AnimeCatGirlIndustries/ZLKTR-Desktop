# Documents

How Desktop is built and what each of its parts does. What it is for and how it is started is in the
[README](../README.md); the rules of working here are in [AGENTS.md](../AGENTS.md). What a thing means
to a person, on any machine, is in the umbrella's [definitions](../../docs/specs/README.md), and how
it is used in the umbrella's [manual](../../docs/manual/desktop/README.md).

| Document | Holds |
|---|---|
| [architecture.md](architecture.md) | layers, threads, what is core's and what is the desktop's, and where each thing is in the source |
| [development.md](development.md) | the tests, the macOS build and its settings, signing, permissions |
| [mapping/README.md](mapping/README.md) | what each control and part of the window does, by the project's definitions |
| [reference/macos.md](reference/macos.md) | what was found out about the system |
| [plan.md](plan.md) | what comes next, and the checks still to make |

## Contracts

What each part does, in the form the umbrella's
[guide](../../docs/development/documentation.md#a-components-contract) gives a contract.

| The application | Holds |
|---|---|
| [application.md](contracts/application.md) | its one writer, the commands a shell posts, the state and the events it reads, and its end |
| [shells.md](contracts/shells.md) | what every platform meets, the headless shell, the macOS shell, and a Mac kept awake |
| [kept-files.md](contracts/kept-files.md) | the settings kept between runs, and the lock |
| [folders-and-scan.md](contracts/folders-and-scan.md) | the folders added, the scan, and the table of files |

| The network | Holds |
|---|---|
| [serving.md](contracts/serving.md) | the folders served, every limit of a connection, and the trace |
| [converted-files.md](contracts/converted-files.md) | the audio converted for a player, and what is held of it |
| [plays-kept.md](contracts/plays-kept.md) | the log of the plays that players report |
| [pairing.md](contracts/pairing.md) | pairing with a player by its code |
| [discovery.md](contracts/discovery.md) | being found, and hearing who is there |

| Proposed | Holds |
|---|---|
| [tied-drives.md](contracts/tied-drives.md) | drives tied to this computer: requests and Enable, profiles and their lists, a drive in this Mac |
| [analysis.md](contracts/analysis.md) | the analysis pass: where it runs, what it gives way to, how it ends and goes on |
