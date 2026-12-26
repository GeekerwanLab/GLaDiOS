// SPDX-License-Identifier: GPL-3.0-only
// Steam owns the files, CDN session and integrity checks. A guest may
// request a range of an already open resource, never a path or a URL.
#import "DeckPacks.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <sys/stat.h>

enum { MaxPacks = 28 };
typedef struct { dev_t device; ino_t inode; off_t size; } Pack;
typedef int (*Supply)(void *session, uint32_t file, uint64_t offset, uint64_t length);
static Pack packs[MaxPacks];
static size_t count;
// pread/preadv/mmap don't share a cursor. The Swift supply callback
// coalesces overlapping chunks and limits concurrent network transfers.
static pthread_mutex_t *const rangeLock = NULL;
static void *session;
static Supply supply;

static pthread_mutex_t *cursorLock(Pack *pack) {
    // dup aliases resolve to the same slot. A failed bind can rewrite packs on retry.
    static pthread_mutex_t locks[MaxPacks] = { [0 ... MaxPacks - 1] = PTHREAD_MUTEX_INITIALIZER };
    return &locks[pack - packs];
}

__attribute__((visibility("default")))
bool DeckBindSteamPacks(void *context, Supply fill, const int *files, const int64_t *sizes, size_t n) {
    if (session || !context || !fill || !files || !sizes || n != MaxPacks) return false;
    for (size_t i = 0; i < n; i++) {
        struct stat s;
        int mode = fcntl(files[i], F_GETFL);
        if (mode < 0 || (mode & O_ACCMODE) != O_RDWR || fstat(files[i], &s) || !S_ISREG(s.st_mode) ||
            s.st_nlink != 1 || sizes[i] <= 0 || sizes[i] != s.st_size) return false;
        for (size_t j = 0; j < i; j++) {
            if (s.st_dev == packs[j].device && s.st_ino == packs[j].inode) return false;
        }
        packs[i] = (Pack){s.st_dev, s.st_ino, s.st_size};
    }
    session = context;
    supply = fill;
    count = n;
    return true;
}

static bool ready(Pack *pack, off_t pos, size_t length) {
    if (pos < 0) {
        errno = EINVAL;
        return false;
    }
    if (!length || pos >= pack->size) return true;
    size_t available = (size_t)(pack->size - pos);
    int error = supply(session, (uint32_t)(pack - packs), pos, MIN(length, available));
    if (error) errno = error;
    return !error;
}

#include "DeckPackIO.inc"
