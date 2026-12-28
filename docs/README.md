# Desktop documentation

The application serves audio from the folders a person adds over the local network.
[Development](plan.md) separates available behavior from the planned
library, drive sync and playback features.

| You want | Go to |
|---|---|
| How the whole fits: layers, modules, threads, what is core's and what is the desktop's | [architecture.md](architecture.md) |
| The order of work, what each step waits on, what is undecided | [plan.md](plan.md) |
| The application: its owner, the commands a shell posts, the state it reads | [spec/app.md](spec/app.md) |
| A shell: the contract every platform meets, the macOS shell, the headless shell | [spec/shell.md](spec/shell.md) |
| The network: serving, discovery, pairing, connections | [spec/net.md](spec/net.md) |
| The library on the desktop: roots, the scan, what is asked of core, drives | [spec/library.md](spec/library.md) |
| Playback: the real-time thread and what it is kept apart from | [spec/audio.md](spec/audio.md) |
| macOS: the bundle, the build, permissions, signing, file names | [spec/macos.md](spec/macos.md) |

The shared specifications (the tables, the record layouts, the device tree, 9P, pairing,
discovery, the container, sync) are `../zlktr-core/docs/spec/`. Nothing here repeats them.

## Words

| Word | Means |
|---|---|
| Library | a set of audio files and the one database describing them: a drive's, or this computer's local library |
| Drive | a stick or disk that carries a library between computers and controllers |
| Root | a folder a library's files are in. A drive has one; the local library has several |
| Device | a controller or a computer on the network |
| Controller | an XDJ-XZ running `zlktr-xz`. Its own documents say "the deck" |
| Shell | the part of the application a person sees on one platform: its windows and menus, or none |
| Owner | the one task that changes the application's state |
| Serving | answering another device's 9P requests from this computer's tree |
| Pairing | two devices proving a six-digit code to each other, after which they share a key |
| Seal | the encryption every 9P connection runs inside once pairing or a resume has checked |
