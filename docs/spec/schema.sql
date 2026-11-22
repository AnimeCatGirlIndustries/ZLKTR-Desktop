-- MOVING TO zlktr-core (O14, 2026-11-22): core's schema is right where they differ; this
-- copy is stale and becomes a link. See the note at the top of schema.md.
--
-- The library database: draft 1. Described in schema.md; this file is the definition.
-- One file per library (a drive's XZII/library.db, or the local library's), same schema
-- on the deck and on the desktop.
--
-- Conventions
--   *_ms      wall time, milliseconds since the Unix epoch, UTC. Written only by a
--             device that has a clock: the deck has none, so every one is nullable
--   *_at_ms   milliseconds since the row's session began, by a monotonic clock
--             (played_ms, heard_ms and length_ms are lengths of time; mtime_ms is the file system's)
--   *_frames  frames of the file's own audio at the file's own rate
--   uid       random 64-bit integer, the row's identity in every library it is copied to
--   id        this file's rowid: never leaves the file
--   rev       the library's change counter when the row was last written (schema.md, Sync)
--   enums     integers; the cases and their numbers are the Zig enums of model.md
--
-- Per connection, not stored here (schema.md, Opening a library):
--   a drive:  journal_mode=PERSIST, synchronous=FULL, journal_size_limit, foreign_keys=ON
--   local:    journal_mode=WAL, synchronous=NORMAL, foreign_keys=ON

PRAGMA application_id = 0x5A4C4B54;  -- "ZLKT"
PRAGMA user_version = 1;

-- One value a row: created_ms, the scanner's version, the settings a library carries.
CREATE TABLE meta (
    key   TEXT PRIMARY KEY,
    value
) WITHOUT ROWID;

-- This library (is_self = 1, exactly one row) and every library it has exchanged
-- changes with. A library is a drive, or the local library of one computer.
CREATE TABLE library (
    id            INTEGER PRIMARY KEY,
    uid           INTEGER NOT NULL UNIQUE,
    is_self       INTEGER NOT NULL DEFAULT 0 CHECK (is_self IN (0, 1)),
    kind          INTEGER NOT NULL,           -- LibraryKind: local, drive, remote
    name          TEXT    NOT NULL,
    colour        INTEGER,                    -- 0xRRGGBB
    rev           INTEGER NOT NULL DEFAULT 0, -- self: the change counter. A peer: its rev we hold up to
    acked_rev     INTEGER NOT NULL DEFAULT 0, -- a peer: our rev it holds up to
    last_sync_ms  INTEGER,
    -- the library's public signing key: written by the desktop that prepares the drive,
    -- never by the deck; replaced or cleared at any time. NULL when it has none
    sign_alg      INTEGER,                    -- KeyAlgorithm, core's: ed25519 = 1; a new algorithm is a new number
    sign_key      BLOB,                       -- the public key's bytes (32 for Ed25519)
    CHECK ((sign_alg IS NULL) = (sign_key IS NULL)),
    CHECK (sign_key IS NULL OR length(sign_key) BETWEEN 1 AND 64)  -- the cap sizes the deck's fixed field; core's constant
);
CREATE UNIQUE INDEX library_self ON library (is_self) WHERE is_self = 1;

-- Where this library's files are. A drive has one root, the drive itself (path '').
-- The local library has one a folder.
CREATE TABLE root (
    id            INTEGER PRIMARY KEY,
    uid           INTEGER NOT NULL UNIQUE,
    volume        TEXT,            -- the volume's own id (its UUID); NULL for a drive's root
    path          TEXT    NOT NULL, -- absolute on its volume, '/' separated; '' for a drive's root
    label         TEXT,
    host_ref      BLOB,            -- what the host needs to reopen it (macOS: a security-scoped bookmark). Never synced
    scanned_ms    INTEGER,
    UNIQUE (volume, path)
);

-- One audio file. A description, never a promise of bytes: a remote library has
-- file rows and no audio.
CREATE TABLE file (
    id            INTEGER PRIMARY KEY,
    audio_key     INTEGER NOT NULL,  -- identity of the audio, whatever the file is called (schema.md)
    root_id       INTEGER NOT NULL REFERENCES root (id),
    path          TEXT    NOT NULL,  -- relative to its root, '/' separated, NFC
    size_bytes    INTEGER NOT NULL,
    mtime_ms      INTEGER NOT NULL,
    content_hash  BLOB,              -- of the whole file; set when a transfer or a verify computed it
    container     INTEGER NOT NULL,  -- Container: wav, aiff, flac, mp3, m4a
    encoding      INTEGER NOT NULL,  -- Encoding: pcm, flac, mp3, aac, alac
    rate_hz       INTEGER NOT NULL,
    channels      INTEGER NOT NULL,
    depth_bits    INTEGER NOT NULL,
    bitrate_kbps  INTEGER,           -- a lossy file's; NULL for PCM, FLAC and ALAC
    frames        INTEGER NOT NULL,
    analysis      INTEGER NOT NULL DEFAULT 0, -- Analysis: none, partial, complete
    missing       INTEGER NOT NULL DEFAULT 0 CHECK (missing IN (0, 1)),
    rev           INTEGER NOT NULL,
    UNIQUE (root_id, path)
);
CREATE INDEX file_audio_key ON file (audio_key);

-- What a deck loads and a row of the browser shows: a stem set (a plain file is a set
-- of one) or a deck program.
CREATE TABLE track (
    id              INTEGER PRIMARY KEY,
    uid             INTEGER NOT NULL UNIQUE,
    kind            INTEGER NOT NULL DEFAULT 0, -- ItemKind: stem_set, deck_program
    title           TEXT    NOT NULL DEFAULT '' COLLATE NOCASE,
    artist          TEXT    NOT NULL DEFAULT '' COLLATE NOCASE,
    album           TEXT    NOT NULL DEFAULT '' COLLATE NOCASE,
    genre           TEXT    NOT NULL DEFAULT '' COLLATE NOCASE,
    label           TEXT    NOT NULL DEFAULT '' COLLATE NOCASE,
    remixer         TEXT    NOT NULL DEFAULT '' COLLATE NOCASE,
    comment         TEXT    NOT NULL DEFAULT '',
    year            INTEGER,
    tempo_micro_bpm        INTEGER,           -- 128,000,000 is 128 beats a minute
    key             INTEGER,           -- Key: 24 cases; NULL when unknown
    gain_mdb        INTEGER,           -- thousandths of a dB to apply
    frames          INTEGER,           -- length; NULL for a deck program
    rate_hz         INTEGER,
    colour          INTEGER,
    rating          INTEGER NOT NULL DEFAULT 0 CHECK (rating BETWEEN 0 AND 5), -- 0 is unrated
    added_ms        INTEGER,
    content         INTEGER NOT NULL DEFAULT 0, -- Content: unknown, clean, explicit
    quality         INTEGER NOT NULL DEFAULT 0, -- how good its audio's encoding is; higher is better (schema.md)
    -- variations: the forms of one piece (a remix, a clean edit, an instrumental, a stem
    -- set, the same audio in another encoding) share a group
    variation_group INTEGER,           -- the group's uid; NULL for a track with no variations
    variation_kind  INTEGER NOT NULL DEFAULT 0, -- VariationKind
    variation_label TEXT,              -- "Club Mix", "Radio Edit"
    variation_rank  INTEGER NOT NULL DEFAULT 0, -- its place in its group, best first; 0 is the one shown when variations are hidden
    variation_pinned INTEGER NOT NULL DEFAULT 0 CHECK (variation_pinned IN (0, 1)), -- the DJ chose it to lead
    -- kept from `play` by the writer of a play, so the browser sorts on them by index
    play_count      INTEGER NOT NULL DEFAULT 0,
    last_played_rev INTEGER,           -- the rev of its latest counted play: the order "last played" sorts in
    last_played_ms  INTEGER,           -- when that was, where a clock knew
    rotation        INTEGER NOT NULL DEFAULT 0 CHECK (rotation BETWEEN 0 AND 3), -- flames, as last worked out by a device with a clock
    deleted         INTEGER NOT NULL DEFAULT 0 CHECK (deleted IN (0, 1)),
    rev             INTEGER NOT NULL
);
-- One index a column the browser sorts by: a screen of rows is read along it from a key.
CREATE INDEX track_title        ON track (title, id);
CREATE INDEX track_artist       ON track (artist, id);
CREATE INDEX track_album        ON track (album, id);
CREATE INDEX track_genre        ON track (genre, id);
CREATE INDEX track_tempo          ON track (tempo_micro_bpm, id);
CREATE INDEX track_key          ON track (key, id);
CREATE INDEX track_rating       ON track (rating, id);
CREATE INDEX track_added        ON track (added_ms, id);
CREATE INDEX track_play_count   ON track (play_count, id);
CREATE INDEX track_last_played  ON track (last_played_rev, id);
CREATE INDEX track_variation    ON track (variation_group, variation_rank) WHERE variation_group IS NOT NULL;
CREATE INDEX track_rev          ON track (rev);

-- The files of a track: stem n of a stem set. A plain file is stem 0 alone.
CREATE TABLE track_file (
    track_id  INTEGER NOT NULL REFERENCES track (id) ON DELETE CASCADE,
    stem      INTEGER NOT NULL CHECK (stem BETWEEN 0 AND 7),
    file_id   INTEGER NOT NULL REFERENCES file (id),
    name      TEXT,              -- "drums", "vocals"
    PRIMARY KEY (track_id, stem)
) WITHOUT ROWID;
CREATE INDEX track_file_file ON track_file (file_id);

-- A defined point of a track: the cue, a hot cue, a loop. At most 26 a track.
CREATE TABLE point (
    track_id    INTEGER NOT NULL REFERENCES track (id) ON DELETE CASCADE,
    kind        INTEGER NOT NULL,  -- PointKind: cue, hot_cue, loop
    slot        INTEGER NOT NULL,  -- which hot cue or loop
    frame       INTEGER NOT NULL,
    end_frame   INTEGER,           -- a loop's end
    swatch      INTEGER,           -- an index into the palette's swatches
    colour      INTEGER,           -- the colour its source gave it (0xRRGGBB), which a palette change re-maps from
    name        TEXT,
    PRIMARY KEY (track_id, kind, slot)
) WITHOUT ROWID;

-- The browser's row waveform: 256 columns of 4 bytes.
CREATE TABLE row_waveform (
    track_id  INTEGER PRIMARY KEY REFERENCES track (id) ON DELETE CASCADE,
    columns   BLOB NOT NULL CHECK (length(columns) = 1024)
);

-- The tree in the side bar: folders, playlists, and filter views.
CREATE TABLE list (
    id         INTEGER PRIMARY KEY,
    uid        INTEGER NOT NULL UNIQUE,
    parent_id  INTEGER REFERENCES list (id),
    kind       INTEGER NOT NULL,   -- ListKind: folder, playlist, filter
    name       TEXT    NOT NULL COLLATE NOCASE,
    position   INTEGER NOT NULL,   -- order among its siblings
    filter     TEXT,               -- a filter view's expression (model.md, Filter); NULL otherwise
    materialised_rev INTEGER,      -- a filter view: the library's rev its list_track rows were worked out at
    sort       INTEGER,            -- SortColumn the view opens in
    descending INTEGER NOT NULL DEFAULT 0 CHECK (descending IN (0, 1)),
    deleted    INTEGER NOT NULL DEFAULT 0 CHECK (deleted IN (0, 1)),
    rev        INTEGER NOT NULL,
    CHECK ((kind = 2) = (filter IS NOT NULL))
);
CREATE INDEX list_parent ON list (parent_id, position);
CREATE INDEX list_rev    ON list (rev);

-- A playlist's tracks in order, and a filter view's matches as last worked out.
-- Positions are spaced so a move writes one row.
CREATE TABLE list_track (
    list_id   INTEGER NOT NULL REFERENCES list (id) ON DELETE CASCADE,
    position  INTEGER NOT NULL,
    track_id  INTEGER NOT NULL REFERENCES track (id),
    added_ms  INTEGER,
    PRIMARY KEY (list_id, position)
) WITHOUT ROWID;
CREATE INDEX list_track_track ON list_track (track_id);

-- A label a DJ puts on tracks, for filter views to select by. (Beyond what was asked:
-- findings.md, Suggestions.)
CREATE TABLE tag (
    id       INTEGER PRIMARY KEY,
    uid      INTEGER NOT NULL UNIQUE,
    name     TEXT    NOT NULL UNIQUE COLLATE NOCASE,
    colour   INTEGER,
    deleted  INTEGER NOT NULL DEFAULT 0 CHECK (deleted IN (0, 1)),
    rev      INTEGER NOT NULL
);
CREATE TABLE track_tag (
    track_id  INTEGER NOT NULL REFERENCES track (id) ON DELETE CASCADE,
    tag_id    INTEGER NOT NULL REFERENCES tag (id) ON DELETE CASCADE,
    PRIMARY KEY (track_id, tag_id)
) WITHOUT ROWID;
CREATE INDEX track_tag_tag ON track_tag (tag_id, track_id);

-- A controller or a computer this library has met.
CREATE TABLE device (
    id            INTEGER PRIMARY KEY,
    uid           INTEGER NOT NULL UNIQUE,
    kind          INTEGER NOT NULL,   -- DeviceKind: desktop, xdj_xz, server
    name          TEXT    NOT NULL,
    last_seen_ms  INTEGER
);

-- One sitting at the decks.
CREATE TABLE session (
    id          INTEGER PRIMARY KEY,
    uid         INTEGER NOT NULL UNIQUE,
    device_id   INTEGER REFERENCES device (id),
    name        TEXT    NOT NULL DEFAULT '',
    started_ms  INTEGER,             -- wall time of its beginning; NULL until a device with a clock learns it
    length_ms   INTEGER,             -- how long it ran; NULL while it runs, and after a power cut
    deleted     INTEGER NOT NULL DEFAULT 0 CHECK (deleted IN (0, 1)),
    rev         INTEGER NOT NULL
);
CREATE INDEX session_started ON session (started_ms);  -- the desktop's order; the deck orders sessions by rev
CREATE INDEX session_rev     ON session (rev);

-- A track played in a session, and how. Never updated once ended, never deleted
-- except with its session: play_count, last_played_ms and rotation come from here.
CREATE TABLE play (
    id            INTEGER PRIMARY KEY,
    uid           INTEGER NOT NULL UNIQUE,
    session_id    INTEGER NOT NULL REFERENCES session (id) ON DELETE CASCADE,
    track_id      INTEGER NOT NULL REFERENCES track (id),
    deck          INTEGER NOT NULL,   -- 0 or 1
    loaded_at_ms  INTEGER NOT NULL,
    started_at_ms INTEGER,            -- first played; NULL when loaded and never played
    ended_at_ms   INTEGER,
    played_ms     INTEGER NOT NULL DEFAULT 0, -- time it was moving
    heard_ms      INTEGER,            -- time it was moving and heard; NULL when the mixer was not read
    heard_basis   INTEGER,            -- OnAirBasis: what "heard" was judged by (today: its channel fader off the bottom)
    from_frame    INTEGER,            -- where it was first played from
    to_frame      INTEGER,            -- where it was when it ended
    tempo_micro_bpm      INTEGER,            -- the tempo it mostly played at
    key_shift     INTEGER NOT NULL DEFAULT 0, -- semitones
    counted       INTEGER NOT NULL DEFAULT 0 CHECK (counted IN (0, 1)), -- met the rule for a play
    rev           INTEGER NOT NULL
);
CREATE INDEX play_session ON play (session_id, loaded_at_ms);
CREATE INDEX play_track   ON play (track_id, rev);
CREATE INDEX play_rev     ON play (rev);

-- A note on a track, a session, a play or a list. A track's note may sit at a place in it.
CREATE TABLE note (
    id           INTEGER PRIMARY KEY,
    uid          INTEGER NOT NULL UNIQUE,
    target_kind  INTEGER NOT NULL,   -- NoteTarget: track, session, play, list
    target_uid   INTEGER NOT NULL,   -- by uid: a note may arrive before what it is on
    frame        INTEGER,            -- a place in a track; NULL for the whole thing
    body         TEXT    NOT NULL,
    created_ms   INTEGER,
    edited_ms    INTEGER,
    deleted      INTEGER NOT NULL DEFAULT 0 CHECK (deleted IN (0, 1)),
    rev          INTEGER NOT NULL
);
CREATE INDEX note_target ON note (target_kind, target_uid);
CREATE INDEX note_rev    ON note (rev);
