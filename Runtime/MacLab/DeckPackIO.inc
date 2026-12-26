// SPDX-License-Identifier: GPL-3.0-only
// Shared guest read calls. The backing store implements ready() and keeps
// a stable table of open files for the lifetime of the guest.
#include <errno.h>
#include <limits.h>
#include <pthread.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <unistd.h>

static Pack *lookup(int fd) {
    if (!count || fd < 0) return NULL;
    struct stat info;
    int saved = errno;
    int rc = fstat(fd, &info);
    errno = saved;
    if (rc || !S_ISREG(info.st_mode)) return NULL;
    for (size_t i = 0; i < count; i++)
        if (info.st_ino == packs[i].inode && info.st_dev == packs[i].device) return &packs[i];
    return NULL;
}

void DeckPackStream(FILE *file) {
    // The stdio buffer must not read ahead into an unverified sparse region.
    if (file && lookup(fileno(file))) setvbuf(file, NULL, _IONBF, 0);
}

static size_t packFread(void *dst, size_t width, size_t items, FILE *file) {
    Pack *pack = lookup(fileno(file));
    if (!pack) return fread(dst, width, items, file);
    if (!width || !items) return 0;
    if (items > SIZE_MAX / width) {
        errno = EOVERFLOW;
        return 0;
    }
    flockfile(file);
    pthread_mutex_t *lock = cursorLock(pack);
    pthread_mutex_lock(lock);
    size_t n = ready(pack, ftello(file), width * items) ? fread(dst, width, items, file) : 0;
    pthread_mutex_unlock(lock);
    funlockfile(file);
    return n;
}

static ssize_t packRead(int fd, void *dst, size_t size) {
    Pack *pack = lookup(fd);
    if (!pack) return read(fd, dst, size);
    pthread_mutex_t *lock = cursorLock(pack);
    pthread_mutex_lock(lock);
    ssize_t n = ready(pack, lseek(fd, 0, SEEK_CUR), size) ? read(fd, dst, size) : -1;
    pthread_mutex_unlock(lock);
    return n;
}

static ssize_t packPread(int fd, void *dst, size_t size, off_t pos) {
    Pack *pack = lookup(fd);
    if (!pack) return pread(fd, dst, size, pos);
    if (rangeLock) pthread_mutex_lock(rangeLock);
    ssize_t n = ready(pack, pos, size) ? pread(fd, dst, size, pos) : -1;
    if (rangeLock) pthread_mutex_unlock(rangeLock);
    return n;
}

static bool vectors(Pack *pack, const struct iovec *vec, int n, off_t offset) {
    if (n < 0 || n > IOV_MAX || (n && !vec)) {
        errno = EINVAL;
        return false;
    }
    size_t size = 0;
    for (int i = 0; i < n; i++) {
        if (vec[i].iov_len > SSIZE_MAX - size) {
            errno = EINVAL;
            return false;
        }
        size += vec[i].iov_len;
    }
    return ready(pack, offset, size);
}

static ssize_t packReadv(int fd, const struct iovec *vec, int n) {
    Pack *pack = lookup(fd);
    if (!pack) return readv(fd, vec, n);
    pthread_mutex_t *lock = cursorLock(pack);
    pthread_mutex_lock(lock);
    ssize_t result = vectors(pack, vec, n, lseek(fd, 0, SEEK_CUR)) ? readv(fd, vec, n) : -1;
    pthread_mutex_unlock(lock);
    return result;
}

static ssize_t packPreadv(int fd, const struct iovec *vec, int n, off_t offset) {
    Pack *pack = lookup(fd);
    if (!pack) return preadv(fd, vec, n, offset);
    if (rangeLock) pthread_mutex_lock(rangeLock);
    ssize_t result = vectors(pack, vec, n, offset) ? preadv(fd, vec, n, offset) : -1;
    if (rangeLock) pthread_mutex_unlock(rangeLock);
    return result;
}

bool DeckPackMap(int fd, off_t offset, size_t size, int protection, int flags) {
    Pack *pack = (flags & MAP_ANON) ? NULL : lookup(fd);
    if (!pack) return true;
    if ((protection & PROT_EXEC) || ((protection & PROT_WRITE) && (flags & MAP_SHARED))) {
        errno = EACCES;
        return false;
    }
    if (rangeLock) pthread_mutex_lock(rangeLock);
    bool ok = ready(pack, offset, size);
    if (rangeLock) pthread_mutex_unlock(rangeLock);
    return ok;
}

void *DeckPackImport(const char *name) {
    if (!count) return NULL;
    if (!strcmp(name, "pread")) return packPread;
    if (!strcmp(name, "read")) return packRead;
    if (!strcmp(name, "readv")) return packReadv;
    if (!strcmp(name, "preadv")) return packPreadv;
    if (!strcmp(name, "fread")) return packFread;
    return NULL;
}
