# Files converted for a player

Status: Built.

Source: `src/app/net/Converted.zig`, `src/app/net/Serve.zig`.

The served audio in the [converted form](../../../docs/specs/audio/converted-form.md): each file's
size before a sample of it is made, the conversion, and the converted tracks held in memory. Which
file is converted, how large it becomes and every byte written of it are core's (`audio.form_file`,
[audio-form.md](../../../zlktr-core/docs/spec/audio-form.md)). `Converted.zig` reads the source for
it, a task a track, and holds the result.

## Implements

| | |
|---|---|
| spec:audio/converted-form#what-is-converted, every file that plays and no other | core's `form_file.planOf`, given the file's bytes and its size |
| spec:audio/converted-form#in-form-already "A file that is in the form already is handed on as it is" | the same |
| spec:audio/converted-form#size-known "The file's size is known before a sample is made, so a list can say it and convert nothing" | a listing, a stat and an open give the served file's exact size |
| spec:audio/converted-form#made-at-open "A file is converted when it is opened, and may be read while it is being made" | not at a stat and not at a listing |
| spec:audio/converted-form#source-changed "Where the source fails, or is another by the end than when it was opened, what was made is dropped" | [below](#a-read) |
| spec:audio/files-that-play#served-anyway "A desktop hands a file it cannot convert to a player as it is, and the player refuses it" | so is a file longer than a player takes, but converted |
| spec:link/machines-files#not-changed-open "A file in the converted form, once it is made, never changes while it is open" | an open whose conversion had ended keeps the bytes it opened |

## Interfaces

Serving calls `plan` for a file's size, opens a track, reads it and closes it. `forget` lets go what
is kept of a root that is served no longer.

## Behaviour

### The size

It is worked out from the source's header, its tags and its pictures, and for an MP3 that does not
say its length from every frame's header to the file's end. It is read once and kept by the path and
the file's inode, size and modification time. A source that changed is read again, and so is one
whose conversion failed. A read that fails while a size is worked out keeps nothing: the file is
listed as it is that once.

### A read

- It waits until the bytes it asks are made, and is then answered from memory. Reads are answered in
  the order their bytes are made, so a read of the file's end waits for the whole conversion.
- A conversion fails when the source is cut short or not decoded; when its header, tags or pictures
  are no longer what its size was worked out from; or when its inode, size or modification time at
  the end are not those at its open.
- Every read of one that failed is refused `read_failed`, whatever had been made. The track is let go
  at its last close, and the next open converts again.

### The tracks held

- A second open of a path, while its source is unchanged, reads the same track. A source changed
  between two opens is another track, and the old one goes at the first open of the path after its
  last close.
- A converted track stays in memory after its close. Where an open or a close passes the limit, the
  track opened longest ago goes first, and never one that is open.
- A track still being made that nobody has open goes the same way: its conversion stops at the next
  piece it makes, and its bytes go then.
- Once nothing is open of a root that is served no longer, its tracks and the sizes kept of its files
  go. Where something of it is open still when it is served again, as from a disk that came back, they
  stay.

## Limits and budgets

| | |
|---|---|
| Converted tracks held | 2 GiB (`Converted.limit_most`), about thirteen of ten minutes. With enough open at once, more |
| Sizes kept | 16,384 paths. Past that all are forgotten together |
| Conversions at once | not capped: every file a player holds open, up to 32 a connection and eight connections |
| The memory one works in | about 5 MB, and its waveform's rows, 800 bytes a second of sound. Neither counts to the 2 GiB |

How long a conversion takes, read on 2026-12-27, one to four runs a row: an M1 of 8 processors with
other work on it (load 4 to 6), `Converted.zig` alone in a safe build, no network; 420 s of pink
noise, stereo, whose served file is 111 MB. Times are from the open.

| Source | First 5 s made | Whole |
|---|---|---|
| WAV, 44,100 Hz, 16 bits | 0.01 s | 0.3 s |
| WAV, 48,000 Hz, 16 bits | 0.03 s | 1.3 s |
| WAV, 96,000 Hz, 24 bits | 0.04 s | 2.2 to 2.9 s |
| MP3, 44,100 Hz, 320 kbit/s | 0.02 s | 0.6 s |
| FLAC, 44,100 Hz, 16 bits | 0.05 s | 2.1 s |
| FLAC, 96,000 Hz, 24 bits | 0.1 s | 6.1 s |
| eight of that FLAC at once | 0.2 s | 10.8 s, all eight |

The slowest makes 18 MB a second, more than a 100 Mbit link carries (about 12), so one track read
front to back is held up by the link and not by its conversion. Of eight at once each is made at
about 10 MB a second. Music was not timed.

A load by a unit, on 2026-12-31 over a wired network, of two converted tracks of about 63.6 MB from
the macOS program: the first was ready to play in 0.2 s and whole in 12.4 s. The second was asked
2.0 s after the first, and was whole 23.0 s after it was itself asked, as the player loads one at a
time. This computer's share, from each request to its reply, was 0.87 s of the two together. Whole in
2 to 5 s is what is wanted.

## How it is checked

`src/app/net/test.zig`, its tests of "a file a deck takes is served in a deck's page form: …", of an
AIFF, a FLAC and an MP3, of what is served as it is, of the limit, of a conversion let go or failed,
and of a source changed before its conversion's end and part of the way through.

## Open

| Open | Settled by |
|---|---|
| Converting ahead for the prepare playlists: about 5 s from a track's start and from each cue point and loop start | the library, which is to supply their paths |
| A range made out of order, for a player that asks a cue point's audio before the track's start has been made | the same |
| A read waits for its conversion with no deadline here, and a player drops a connection whose read takes too long. Audio a player has loaded may need reading ahead | a load timed from a slow disk |
| The load above with two tracks loaded at once, and over Wi-Fi | a player that loads two at once |
| A source changed with its inode, size and modification time all as they were is not seen: its kept size is used, and its conversion fails or is of both files until its size is read again | none asked for |
| An MP3 that does not say its length is read through for its size, a small read a frame, some 2,300 a minute of music, and again when its conversion begins. A first listing of many is the slowest | timing it |
| A FLAC whose header counts far more audio than it holds takes memory for the whole count, what it lacks as silence, and so does an MP3 within its bound: 10 MB may count 2.8 hours | a limit on what one track may take |
| A conversion told to stop does not see it while it reads the source, and its bytes are counted gone meanwhile | the same |
