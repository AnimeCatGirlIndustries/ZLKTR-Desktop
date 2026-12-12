# Playback

**Proposed.** Nothing of it is built, and nothing is reserved for it in the tree: no
module, no empty type. This fixes the separation the rest of the application is built to
keep, so that playback is added without moving anything.

## Purpose

The computer plays through its own audio device: first one track auditioned from the
library, later a deck that runs here as it runs on the controller. It sounds as the
controller does because it runs the controller's code: core's resampler at the shared
shape, core's decoders and conversion, and the controller's block and deck model as each
moves to core.

## The separation

| | Library and network side | Playback side |
|---|---|---|
| Code | `src/app` | `src/render` |
| May import | core's modules, `std`, `std.Io` | `zlktr_core` only |
| Threads | the owner, tasks, a thread a library | the audio device's callback; a loader |
| May wait | on sockets, disks, SQLite | the callback: on nothing. The loader: on the disk |
| Memory | allocates | the callback: none. Everything it touches is placed before the device starts |

They meet at two points and nowhere else.

| Meeting point | Direction | Form |
|---|---|---|
| A request to load | owner to loader | a file's path and what core's header reader said of it; never a row, a connection or a library handle |
| The player's state | callback to owner | core's `rt.Published`, read by the owner on a timer and published on to shells |

Control reaches the callback through core's `rt.Ring`; pages reach it through an arena it
only reads. The build enforces the left column: `src/render` is a module whose imports
are core alone, so a line that names the library or `std.Io` there does not compile.

## The callback's rules

Core's (`../zlktr-core/docs/spec/realtime.md`), unchanged on a computer:

| Rule | |
|---|---|
| No allocation, no lock, no system call, no wait | not a futex wake either |
| A message through a ring, state through a published value; there is no third way | |
| A page not resident is silence, and counted | never waited for |
| The device asks for frames; the callback makes exactly those | the device's clock is the transport's clock |
| Positions, times, tempos and counts are integers; samples are `f32` | |

## The device

`Host.output`, added with the first caller:

| The host gives | |
|---|---|
| The device's rate and channel count | what the engine converts to |
| `start(render, context)` and `stop()` | `render(context, frames: [*]f32, count)` is called on the device's thread; `stop` returns only when no call is in flight |
| Underruns the platform reports | counted beside the engine's own |

On macOS the device is an output audio unit on the hardware layer with a render callback,
not `AVAudioEngine`: the callback is a plain C function into `src/render`, and a device
and its channels can be chosen for a cue output later.

Start and stop order: the device's format is fixed, the arena and rings are placed, the
loader runs, then the device starts; stopping is the reverse.

## What it needs, and where each is

| Need | Where it is | State |
|---|---|---|
| Decoders: PCM unpacking, FLAC, MP3 | core: `audio.pcm`, `audio.flac`, and the module `zlktr_mp3` over minimp3 | in core |
| Conversion of a file's rate | core: `audio.convert`. `Convert(target_rate, chunk_frames)` gives `fits(file_rate, file_frames)`, asked first; `needs`, the file's frames a chunk reads; and `make`, the chunk as `[2]f32`, a block at a time, exact at its edges in any order. A converted track's length is `units.framesAt` | in core |
| Waveforms as pages land | core: `audio.waveform` | in core |
| A block made from pages | `zlktr-xz` `src/deck/engine/block.zig`, pure | undecided |
| The arena: pages, their format, the read under a writer | `zlktr-xz` `src/deck/arena`, pure but for its mapping | undecided |
| The jog's tracker and the platter's state machine; what a deck's controls mean | core: `jog`, `control` | in core |
| The deck's step, state and commands | `zlktr-xz` `src/deck/engine/deck.zig`, `command.zig` | planned to core |
| A mix of more than one deck to one device | nowhere: each deck of a controller has its own device | to be designed |
| A loader for a computer | the controller's is its own and stays there | the desktop's, over core's decoders |

The controller's engine runs at 44,100 Hz in blocks of 128 frames. A file is converted to
that rate once, at its load, as the controller converts it, so a track sounds the same on
both. A computer's device is commonly 48,000 Hz and asks for frames in its own counts, so
the desktop's callback either sets the device to the engine's rate or converts once more at
the output with core's resampler.

## Open

| |
|---|
| All of it |
| Whether the block and the arena move to core. Without them the desktop cannot share the controller's sound path and would need a source of its own under core's resampler |
| The output's rate: the device set to the engine's, or a conversion at the output |
| The first player's reach: one track from the library, with no deck model, or the deck model from the start |
| A cue output beside the main one |
| Time-stretch and key lock exist nowhere in the project |
| Core's ring and published value under a reader that pre-empts the writer on one core is still to be run there |
