/* The application as a library, for the macOS program (docs/spec/shell.md, The macOS
 * shell). Zig builds `libzlktr.a` from platforms/macos/Bridge.zig, which is compiled
 * against the translation of this file: a declaration here that does not match its
 * definition there fails the build. The Xcode project links the library and reads this
 * file as its bridging header.
 *
 * One application a process. Every call is made on the main thread and returns at once,
 * but zl_close, which waits for what the application started to end. Text is UTF-8 bytes
 * with a length, never NUL-terminated, but for the words zl_open and zl_post return. */
#ifndef ZLKTR_H
#define ZLKTR_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define ZL_UID_DIGITS 16
#define ZL_NAME_MOST 32
#define ZL_PATH_MOST 1024
#define ZL_UNKEPT_MOST 200
#define ZL_INTERFACE_MOST 15
#define ZL_KIND_MOST 8
#define ZL_ROOT_NAME_MOST 765
#define ZL_ROOTS_MOST 16
#define ZL_DEVICES_MOST 16
#define ZL_NETWORKS_MOST 8
#define ZL_EVENT_MOST 506
#define ZL_CODE_DIGITS 6
#define ZL_SHOWN_MOST 128
#define ZL_REFUSAL_MOST 24
#define ZL_FORMAT_MOST 8
#define ZL_WINDOW_MOST 128

/* This computer on the network. A uid is its text, as a command names it: always
   ZL_UID_DIGITS hexadecimal digits, lower case, with no length beside it. */
typedef struct {
    char uid[ZL_UID_DIGITS];
    char name[ZL_NAME_MOST];
    uint16_t name_len;
    uint16_t port; /* 0 while not listening */
    char ifname[ZL_INTERFACE_MOST];
    uint16_t ifname_len; /* 0 for none */
    uint8_t address[4];
    uint8_t discovery; /* 0 off, 1 announced, 2 retrying */
    char unkept[ZL_UNKEPT_MOST]; /* why nothing set is kept in this run, in words */
    uint16_t unkept_len;         /* 0 while what is set is kept */
} ZlThis;

/* A folder added. */
typedef struct {
    char uid[ZL_UID_DIGITS];
    char name[ZL_ROOT_NAME_MOST]; /* what a controller lists it as */
    uint16_t name_len;
    char folder[ZL_PATH_MOST];
    uint16_t folder_len;
    uint8_t standing; /* 0 opening, 1 served, 2 away */
    uint32_t files;   /* its audio files, as its last scans found them */
    bool scanning;
} ZlRoot;

/* The folders' audio files, and which of them are the rows given: `len` from the one at
   `first`, counted from 0, in the order of `column`. */
typedef struct {
    uint32_t count;
    uint32_t first;
    uint32_t len;
    uint8_t column; /* title, artist, album, tempo, rating, length, format, rate, bits, file, folder */
    bool down;
} ZlFiles;

typedef struct {
    char title[ZL_SHOWN_MOST]; /* its tag's, or the file's name */
    uint16_t title_len;
    char artist[ZL_SHOWN_MOST];
    uint16_t artist_len;
    char album[ZL_SHOWN_MOST];
    uint16_t album_len;
    char file[ZL_SHOWN_MOST];
    uint16_t file_len;
    char folder[ZL_SHOWN_MOST]; /* what a controller lists its root as, and the folders to it */
    uint16_t folder_len;
    char refusal[ZL_REFUSAL_MOST]; /* why no controller plays it, a word */
    uint16_t refusal_len;          /* 0 for one that plays */
    char format[ZL_FORMAT_MOST];
    uint16_t format_len;
    uint32_t tempo_micro_bpm; /* here and below, 0 where the file does not say */
    uint32_t rate_hz;
    uint64_t length_ms;
    uint8_t bits;
    uint8_t rating; /* in stars */
} ZlFile;

/* A device heard or paired. */
typedef struct {
    char uid[ZL_UID_DIGITS];
    char kind[ZL_KIND_MOST];
    uint16_t kind_len;
    char name[ZL_NAME_MOST];
    uint16_t name_len;
    uint8_t address[4];
    uint16_t port; /* 0 when it is not known where the device is */
    bool heard;
    bool paired;
} ZlDevice;

/* A network this computer is on now, which a controller could reach it by. */
typedef struct {
    char name[ZL_INTERFACE_MOST];
    uint16_t name_len;
    uint8_t address[4];
} ZlNetwork;

typedef struct {
    bool showing;
    char code[ZL_CODE_DIGITS];
    uint8_t seconds_left;
    uint8_t tries_left;
    bool outward; /* a pairing with another device is under way */
} ZlPairing;

/* One thing that happened, in the application's words. */
typedef struct {
    uint32_t number;
    uint16_t len;
    char text[ZL_EVENT_MOST];
} ZlEvent;

/* ---- the application's life */

/* Something was published or said: read the sections and take the events. Called from any
 * thread, and must return at once. Never NULL. */
typedef void (*ZlWake)(void);

/* Starts the application with its files in the directory `data` names, made if it is not
 * there. With `loopback` it listens on this computer alone, which is for checks. NULL when
 * it started; else why it did not, as static NUL-terminated words to show.
 *
 * While it is open the process ignores SIGPIPE and SIGIO through handlers that do nothing,
 * which the application's threads are interrupted by; zl_close puts back what was there,
 * but for an application it leaves as it is. */
const char *zl_open(const char *data, size_t len, bool loopback, ZlWake wake);

/* Stops it in order: the announcement withdrawn, connections closed, every task ended.
 * `wake` is not called after this returns. Nothing happens when none is open. It waits up
 * to five seconds; an application that has not stopped by then, for a volume that does not
 * answer, is left as it is, which is said on standard error, and the process is to end:
 * its announcement may then not be withdrawn, and zl_open opens no other. */
void zl_close(void);

/* ---- commands, published state and events */

/* A command as its line of text (docs/spec/app.md). NULL when it was taken; else why it
 * was not, as static NUL-terminated words to show. */
const char *zl_post(const char *line, size_t len);

/* Each copies a section out and returns true, or returns false when it met a write: the
 * program then keeps what it has and reads again soon. */
bool zl_read_this(ZlThis *out);
/* The connections being served. */
bool zl_read_connections(uint8_t *out);
bool zl_read_pairing(ZlPairing *out);
/* The folders added, into out[0..ZL_ROOTS_MOST): how many, or -1 when it met a write. */
int zl_read_roots(ZlRoot *out);
/* The files, and those of the window last asked for by `rows` into rows[0..ZL_WINDOW_MOST). */
bool zl_read_files(ZlFiles *out, ZlFile *rows);
/* The devices, into out[0..ZL_DEVICES_MOST): how many, or -1 when it met a write. */
int zl_read_devices(ZlDevice *out);
/* The networks, into out[0..ZL_NETWORKS_MOST): how many, or -1 when it met a write. */
int zl_read_networks(ZlNetwork *out);
/* The next event not yet taken; false when there is none. */
bool zl_take_event(ZlEvent *out);

#endif
