# Records for streaming and sync: fields, drafted for zlktr-core

zlktr-core asked for this (2026-11-22). Core owns the layout, the codec and the vectors; these
are the **requirements**: what each field means and which table it mirrors. They follow
`wire.md`'s rules: little endian, a length first, text as `u16` length plus UTF-8, optional as
a presence byte, enums at their stored width, new fields at the end. `DeviceState` is left out
because it waits on O3. Table and column names are the desktop's `schema.sql`.

## `changes`: request and answer

The request is a line of text, written to a fresh fid:

```
since <rev> [limit <rows>]
```

| Answer header field | Type | Means |
|---|---|---|
| `library` | Uid | the library answered for |
| `from_rev` | Rev | the `<rev>` asked |
| `upto_rev` | Rev | every row with `from_rev < rev ≤ upto_rev` is in this answer |
| `library_rev` | Rev | the library's `rev` now. When `upto_rev < library_rev`, ask again from `upto_rev` |
| `rows` | u32 | the count of row records that follow |

| Row record field | Type | Means |
|---|---|---|
| `table` | enum `SyncTable` | `track`, `file`, `track_file`, `point`, `grid`, `list`, `list_track`, `tag`, `track_tag`, `session`, `play`, `note` (the merged tables in sync.md) |
| `op` | enum | `upsert` or `delete` (a row whose `deleted` = 1) |
| `uid` | Uid | the row's identity. For a row keyed by a pair (`track_file`, `list_track`, `track_tag`, `point`), the parent's uid plus the slot or child uid, as below |
| `rev` | Rev | the row's `rev` in the answering library |
| `writer` | Uid | the device that wrote the row (core server.md's request) |
| `body` | the table's own row record | the row's columns. Absent for `delete` |

| Rule | Why |
|---|---|
| An answer never splits one `rev`: all rows of a transaction arrive together, and `limit` is rounded up to a whole `rev` | the merge sees whole transactions |
| The answer is read with as many `Tread`s at rising offsets as it needs, on the one fid | 9P's own way; the answer is bounded by `limit` |
| On a deck, `limit` is capped by the deck (a `device` field, `changes_rows`), because the answer is built by the disk thread in bounded units | the disk thread's bound |

## `apply`: request and answer

| Request header field | Type | Means |
|---|---|---|
| `library` | Uid | the target library |
| `rows` | u32 | at most `batch_rows`; more is refused `batch_too_large` |

| Row record field | Type | Means |
|---|---|---|
| `table`, `op`, `uid`, `body` | as in `changes` | |
| `seen_rev` | Rev | the target library's `rev` of this row that the writer last saw; 0 for a new row (core server.md's request) |
| `writer` | Uid | the device the change originated on (for merged rows, the original writer, not the desktop that sent them) |

| Answer field | Type | Means |
|---|---|---|
| `taken` | bool | whether the batch was written |
| `upto_rev` | Rev | the target library's `rev` after the batch, when taken |
| `conflicts` | u32, then records | each: `table`, `uid`, the refusal (`changed`), and the row as it now is |

| Rule | Why |
|---|---|
| A batch is one transaction: all of it or none. If any row conflicts, nothing is written and every conflict is returned | the deck makes one commit and needs no partial state. The desktop merges again and resends |
| A `play` or `session` row never conflicts (union by uid) | sync.md |
| An `apply` naming a `file` whose bytes are not in place is refused `file_not_in_place` | sync.md: rows come after their files |

## `events`

Each event is one record with a tag. A read returns every event since that fid's last read.

| Tag | Fields | Means |
|---|---|---|
| `library` | `library` Uid, `state` enum (`appeared`, `scanning`, `ready`, `read_only`, `refused`, `gone`), `refusal` optional, `rev` Rev | a library came, changed state, or left. `rev` on `ready` |
| `library_rev` | `library`, `rev` | the library's `rev` moved: a play ended, or an `apply` was taken. A desktop syncs on this, and a guest remakes its copy of `library.db` |
| `play` | `library`, `play` Uid, `track` Uid, `state` (`begun`, `ended`) | |
| `job` | `job` u32, `kind` enum (`scan`, `incoming`, `commit`, `apply`), `state` enum (`queued`, `running`, **`waiting`**, `done`, `failed`), `done` u64, `total` u64, `refusal` optional | **`waiting` means the write rule is holding the job until a lull**, so the desktop can say why a push paused |
| `fault` | `fault` enum, `raised` bool | |
| `settings` | (none) | the settings changed; read `settings` |
| `resync` | (none) | the reader fell behind; read `state` again |
| `deck` | DeviceState's deck record | **left out**, waits on O3 |

## `device` (additions needed by streaming)

| Field | Type | Means |
|---|---|---|
| `batch_rows` | u32 | the most rows one `apply` may carry |
| `changes_rows` | u32 | the most rows one `changes` answer carries |
| `write_ahead_ms` | u32 | the write rule's figure, so a desktop can explain a wait |
| `connections_free` | u8 | so a second desktop can be told politely |

## Taken up by zlktr-core (2026-11-22)

Core holds these as the desktop's requirements in its `docs/spec/sync-records.md`, which is
uncommitted until Colin says commit. Its answers to this draft's gaps:

| Was a gap | Answer |
|---|---|
| The keys of pair-keyed rows | no derived uid. A row's key is what names it in the schema, written as a tagged value with its table: `track_file` by the track's uid and the stem's index; `point` by the track's uid, its kind and slot; `list_track` by the list's and the track's uids; `track_tag` by the track's and the tag's; `grid` by the track's uid |
| Refusal words | `batch_too_large`; `file_not_in_place`. Both go in Refusal's sync group |
| Assets | through their own writable node, never in `apply`. A gap waiting on O10 |
| `grid` in `SyncTable` | provisional: it exists as a row only if the container plan stands (O10) |
| No deadline on `apply` | a reader of that fid puts no deadline on it. The deck's rule that a missed read deadline drops the connection is for audio reads, not for this |
