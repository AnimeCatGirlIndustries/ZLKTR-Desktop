/* The bridge between the application (Zig) and the macOS shell (Objective-C), both
 * directions (docs/spec/shell.md, The macOS shell). The build translates this file and
 * platforms/macos/Shell.zig is compiled against that translation: a declaration here that
 * does not match its definition there fails the build.
 *
 * Text is UTF-8 bytes with a length, never NUL-terminated, but for what zl_post returns.
 * Every call returns at once; none waits on the application. */
#ifndef ZLKTR_H
#define ZLKTR_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define ZL_NAME_MOST 32
#define ZL_PATH_MOST 1024
#define ZL_INTERFACE_MOST 15
#define ZL_KIND_MOST 8
#define ZL_DEVICES_MOST 16
#define ZL_NETWORKS_MOST 8
#define ZL_EVENT_MOST 506
#define ZL_CODE_DIGITS 6

/* This computer on the network. */
typedef struct {
    uint64_t uid;
    char name[ZL_NAME_MOST];
    uint16_t name_len;
    uint16_t port; /* 0 while not listening */
    char ifname[ZL_INTERFACE_MOST];
    uint16_t ifname_len; /* 0 for none */
    uint8_t address[4];
    uint8_t discovery; /* 0 off, 1 announced, 2 retrying */
} ZlThis;

/* The folder served. */
typedef struct {
    char folder[ZL_PATH_MOST];
    uint16_t folder_len; /* 0 for none */
    char library[16];
    uint8_t connections;
} ZlShare;

/* A device heard or paired. */
typedef struct {
    uint64_t uid;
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

/* ---- the shell calls the application */

/* A command as its line of text (docs/spec/app.md). NULL when it was taken; else why it
 * was not, as static NUL-terminated words to show. */
const char *zl_post(const char *line, size_t len);

/* Each copies a section out and returns true, or returns false when it met a write: the
 * shell then keeps what it has and reads again at its next wake, which is asked for. */
bool zl_read_this(ZlThis *out);
bool zl_read_share(ZlShare *out);
bool zl_read_pairing(ZlPairing *out);
/* The devices, into out[0..ZL_DEVICES_MOST): how many, or -1 when it met a write. */
int zl_read_devices(ZlDevice *out);
/* The networks, into out[0..ZL_NETWORKS_MOST): how many, or -1 when it met a write. */
int zl_read_networks(ZlNetwork *out);
/* The next event not yet taken; false when there is none. */
bool zl_take_event(ZlEvent *out);

/* ---- the application calls the shell */

/* Something was published or said. From any thread; returns at once. */
void zl_shell_wake(void);
/* The shell's loop, on the main thread, until the person quits: the exit status. With
 * `smoke` the window is built and filled from what is published, never shown, and the
 * call returns 0 at once; `snapshot`, when not NULL, is a path its picture is written to
 * as a PNG. */
int zl_shell_run(bool smoke, const char *snapshot);

#endif
