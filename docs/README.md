# zlktr-desktop: documentation

The desktop application of ZLKTR: it keeps a DJ's library on a computer, serves it to a
controller over the local network, prepares and syncs drives, and later plays through the
computer's own audio device. macOS is the first platform. The controller's program is
`../zlktr-xz`; what both share is `../zlktr-core`.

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

## How these documents are kept

| Rule | |
|---|---|
| A spec says what the code does | present tense, with the source paths and the tests that check it |
| What is not built is headed **Proposed** | a proposal says what the code will do and what it waits on; when it is built the heading goes and the text stays true |
| A spec ends with **Open** | what is unbuilt, unmeasured or undecided in its part |
| A change of behaviour changes its spec in the same commit | |
| No dates, no names, no account of how a thing came to be | the history is git's |
| One place a fact | what core specifies is linked, never copied; status is [plan.md](plan.md)'s alone |
| A reading is written here as what it showed | the numbers and the result, the build each side ran, when, and who took it: the document is the record. Raw logs, captures and the unit's identity are never checked in, and nothing names or paths to where they are kept |

## How the code is kept

| Rule | |
|---|---|
| One path through the program | nothing only a test calls, no second way to do a thing, no code ahead of its caller. A helper a test needs is the test's |
| Nothing is kept for compatibility | a thing replaced is deleted in the change that replaces it. Stored and sent forms are core's, and core's rules govern them |
| What a controller could run, or what is pure, goes to core | it lands in core by core's own rule for how a piece arrives, on a branch of core; never written in another checkout's working tree |
| A platform's name appears only under `platforms/` | `src/` builds for every target from any host |
| A shell decides nothing | it draws what the application publishes and posts what the person did |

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
