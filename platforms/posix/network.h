/* Translate the target's declarations instead of duplicating libc layouts. */
#include <sys/socket.h>
#include <net/if.h>
#include <ifaddrs.h>
#include <errno.h>
#ifdef __APPLE__
#include <net/if_media.h>
#include <sys/sockio.h>
#include <sys/ioctl.h>
#endif
