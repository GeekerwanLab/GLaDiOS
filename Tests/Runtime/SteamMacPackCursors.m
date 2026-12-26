// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import "DeckPacks.h"
#include <dispatch/dispatch.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/uio.h>
#include <unistd.h>

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "line %d: %s\n", __LINE__, #test); exit(1); } } while (0)

typedef int (*Supply)(void *, uint32_t, uint64_t, uint64_t);
extern bool DeckBindSteamPacks(void *, Supply, const int *, const int64_t *, size_t);

enum { PackCount = 28 };
typedef enum { Read, Readv, Fread } Method;
typedef struct { dispatch_semaphore_t entered, resume; } Gate;

static dispatch_time_t deadline(int seconds) {
    return dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC);
}

static int supply(void *context, uint32_t file, uint64_t offset, uint64_t length) {
    Gate *gate = context;
    if (file == 0 && offset == 0) {
        CHECK(length == 2);
        dispatch_semaphore_signal(gate->entered);
        CHECK(!dispatch_semaphore_wait(gate->resume, deadline(20)));
    } else if (file == 0) {
        // The dup must request bytes 2..5 only after the first read advances the cursor.
        CHECK((offset == 2 && length == 4) || (offset == 6 && length == 2));
    } else {
        CHECK(file == PackCount - 1 && offset == 0 && length == 2);
    }
    return 0;
}

static void checkRead(Method method, int fd, const char *expected) {
    char bytes[4];
    size_t n = strlen(expected);
    CHECK(n <= sizeof(bytes));
    if (method == Read) {
        ssize_t (*sequential)(int, void *, size_t) = DeckPackImport("read");
        CHECK(sequential && sequential(fd, bytes, n) == (ssize_t)n);
    } else if (method == Readv) {
        ssize_t (*scatter)(int, const struct iovec *, int) = DeckPackImport("readv");
        struct iovec v[] = {{bytes, 1}, {bytes + 1, n - 1}};
        CHECK(scatter && scatter(fd, v, 2) == (ssize_t)n);
    } else {
        size_t (*buffered)(void *, size_t, size_t, FILE *) = DeckPackImport("fread");
        FILE *stream = fdopen(dup(fd), "rb");
        CHECK(stream);
        DeckPackStream(stream);
        CHECK(buffered && buffered(bytes, 2, n / 2, stream) == n / 2);
        CHECK(!fclose(stream));
    }
    CHECK(!memcmp(bytes, expected, n));
}

static void checkPositioned(int fd) {
    ssize_t (*readAt)(int, void *, size_t, off_t) = DeckPackImport("pread");
    ssize_t (*scatterAt)(int, const struct iovec *, int, off_t) = DeckPackImport("preadv");
    char bytes[2];
    CHECK(readAt && readAt(fd, bytes, 2, 6) == 2 && !memcmp(bytes, "gh", 2));
    struct iovec v[] = {{bytes + 1, 1}, {bytes, 1}};
    CHECK(scatterAt && scatterAt(fd, v, 2, 6) == 2 && !memcmp(bytes, "hg", 2));
    CHECK(DeckPackMap(fd, 6, 2, PROT_READ, MAP_PRIVATE));
    CHECK(lseek(fd, 0, SEEK_CUR) == 0);
}

static void checkCursors(Gate *gate, int a, int b, Method first, Method next) {
    CHECK(lseek(a, 0, SEEK_SET) == 0 && lseek(b, 0, SEEK_SET) == 0);
    int alias = dup(a);
    CHECK(alias >= 0);
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    dispatch_group_t readers = dispatch_group_create();
    dispatch_semaphore_t started = dispatch_semaphore_create(0);
    dispatch_semaphore_t positioned = dispatch_semaphore_create(0);
    dispatch_semaphore_t finishedB = dispatch_semaphore_create(0);
    dispatch_group_async(readers, queue, ^{
        checkRead(first, a, "ab");
    });
    CHECK(!dispatch_semaphore_wait(gate->entered, deadline(5)));
    dispatch_group_async(readers, queue, ^{
        dispatch_semaphore_signal(started);
        checkRead(next, alias, "cdef");
    });
    CHECK(!dispatch_semaphore_wait(started, deadline(5)));
    dispatch_group_async(readers, queue, ^{
        checkPositioned(a);
        dispatch_semaphore_signal(positioned);
        checkRead(first, b, "AB");
        dispatch_semaphore_signal(finishedB);
    });
    // A cannot resume until B has returned. Timeouts only bound a failed run.
    CHECK(!dispatch_semaphore_wait(positioned, deadline(5)));
    CHECK(!dispatch_semaphore_wait(finishedB, deadline(5)));
    dispatch_semaphore_signal(gate->resume);
    CHECK(!dispatch_group_wait(readers, deadline(5)));
    CHECK(lseek(a, 0, SEEK_CUR) == 6 && lseek(b, 0, SEEK_CUR) == 2);
    close(alias);
}

int main(void) {
    @autoreleasepool {
        Gate gate = {dispatch_semaphore_create(0), dispatch_semaphore_create(0)};
        int files[PackCount];
        int64_t sizes[PackCount];
        char paths[PackCount][PATH_MAX];
        const char *dir = getenv("TMPDIR");
        if (!dir || !*dir) dir = "/tmp";
        for (int i = 0; i < PackCount; i++) {
            CHECK(snprintf(paths[i], PATH_MAX, "%s/pack.XXXXXX", dir) < PATH_MAX);
            files[i] = mkstemp(paths[i]);
            CHECK(files[i] >= 0);
            sizes[i] = 8;
            CHECK(write(files[i], i ? "ABCDEFGH" : "abcdefgh", 8) == 8);
        }
        sizes[PackCount - 1]--;
        CHECK(!DeckBindSteamPacks(&gate, supply, files, sizes, PackCount));
        CHECK(!DeckPackImport("read"));
        sizes[PackCount - 1]++;
        CHECK(DeckBindSteamPacks(&gate, supply, files, sizes, PackCount));
        for (int i = 0; i < PackCount; i++) CHECK(!unlink(paths[i]));
        checkCursors(&gate, files[0], files[PackCount - 1], Read, Readv);
        checkCursors(&gate, files[0], files[PackCount - 1], Readv, Fread);
        checkCursors(&gate, files[0], files[PackCount - 1], Fread, Read);
        for (int i = 0; i < PackCount; i++) close(files[i]);
    }
    return 0;
}
