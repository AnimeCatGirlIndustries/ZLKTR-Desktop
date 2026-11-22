# zlktr-desktop: documentation

The desktop application beside xzii (our software for the XDJ-XZ): it manages the
library, prepares and syncs drives, and loads tracks onto a deck over the network. macOS
first. The deck's own documentation is in `../xzii/docs`.

Everything here is a draft: proposed, not built. Each spec ends with its gaps. The model,
the schema, sync and the device tree are moving to `../zlktr-core` now (O14, 2026-11-22):
core's versions are right where they differ, and these copies become links once core's
import lands. The desktop's own documents are findings, platform and
[streaming/](streaming/). The server's side is `zlktr-server`'s docs.

| You want | Go to |
|---|---|
| What was found, what is recommended, and the decisions that are open | [findings.md](findings.md) |
| The structs and enums both programs share, and where they live | [spec/model.md](spec/model.md) |
| The tables | [spec/schema.md](spec/schema.md), defined by [spec/schema.sql](spec/schema.sql) |
| The protocol: the one 9P tree a device serves: state, browsing, loading, sync, files | [spec/api.md](spec/api.md) |
| How changes and files move between libraries; 9P | [spec/sync.md](spec/sync.md) |
| The portable core and the platform shells | [spec/platform.md](spec/platform.md) |

## Words

| Word | Means |
|---|---|
| Library | a set of audio files and the one database describing them: a drive, or this computer's local library |
| Drive | a stick or disk that carries a library between computers and decks. exFAT |
| Root | a folder a library's files are in. A drive has one; the local library has several |
| Device | a controller or a computer on the network |
| Track | what a deck loads and a row shows: a stem set (a plain file is a set of one) or a deck program |
| Variation | another form of one piece (a remix, a clean version, an instrumental, a stem set, another encoding), grouped with the others; the best one leads |
| List | a folder, a playlist, or a filter view |
| Session | one sitting at the decks |
| Play | a track played in a session, and how |
| Rotation | how often a track has been played lately: one to three flames |
