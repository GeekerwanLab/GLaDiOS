// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Host unit tests for Runtime/MacLab/DeckReexec.inc (compiled with -DDECK_REEXEC_TEST).
#import <Foundation/Foundation.h>
#include <assert.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static char testSelfPath[PATH_MAX];
static int stopCalls;
static int pendingFlagCalls;
static bool lastPendingFlag;

const char *deckReexecTestSelfPath(void) { return testSelfPath; }
bool deckReexecTestInside(const void *addr, size_t size) {
    (void)addr;
    (void)size;
    return false;
}
void deckReexecTestNotifyStop(void) { ++stopCalls; }
void deckReexecTestSetPendingFlag(bool pending) {
    ++pendingFlagCalls;
    lastPendingFlag = pending;
}

#define DECK_REEXEC_TEST 1
#include "DeckReexec.inc"

// Non-ObjC test globals stored inside a synthetic dylib loaded via dlopen so
// snapshot/restore verifies real Mach-O __DATA/__data, __common, __bss while
// leaving __objc_* metadata and symbol pointers untouched.
static pthread_mutex_t waitMutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t waitCond = PTHREAD_COND_INITIALIZER;
static atomic_int workersReady;
static int atexitHits;

static void atexitCounter(void *arg) {
    (void)arg;
    ++atexitHits;
}

static void *sleepWorker(void *arg) {
    (void)arg;
    atomic_fetch_add(&workersReady, 1);
    deckReexecUsleep(500000);
    return (void *)1;
}

static void *nanoWorker(void *arg) {
    (void)arg;
    atomic_fetch_add(&workersReady, 1);
    struct timespec req = {.tv_sec = 0, .tv_nsec = 500000000L};
    deckReexecNanosleep(&req, NULL);
    return (void *)1;
}

static void *condWorker(void *arg) {
    (void)arg;
    pthread_mutex_lock(&waitMutex);
    atomic_fetch_add(&workersReady, 1);
    deckReexecCondWait(&waitCond, &waitMutex);
    pthread_mutex_unlock(&waitMutex);
    return (void *)1;
}

static void *pollWorker(void *arg) {
    int fd = *(int *)arg;
    struct pollfd pfd = {.fd = fd, .events = POLLIN};
    atomic_fetch_add(&workersReady, 1);
    deckReexecPoll(&pfd, 1, 5000);
    return (void *)1;
}

static void testSnapshotRestore(const char *dylibPath) {
    void *handle = dlopen(dylibPath, RTLD_NOW | RTLD_LOCAL);
    assert(handle);
    int *(*getData)(void) = dlsym(handle, "reexec_fixture_data");
    int *(*getBss)(void) = dlsym(handle, "reexec_fixture_bss");
    int *(*getCommon)(void) = dlsym(handle, "reexec_fixture_common");
    const char *(*getObjcClassName)(void) = dlsym(handle, "reexec_fixture_objc_class");
    assert(getData && getBss && getCommon && getObjcClassName);

    const struct mach_header_64 *header = NULL;
    intptr_t slide = 0;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, "reexec-fixture.dylib")) {
            header = (const struct mach_header_64 *)_dyld_get_image_header(i);
            slide = _dyld_get_image_vmaddr_slide(i);
            break;
        }
    }
    assert(header);
    deckReexecDiscardSnapshots();
    assert(deckReexecCaptureHeader(header, (uint64_t)slide));
    deckReexecSnapshotsReady = true;

    assert(*getData() == 42);
    assert(*getBss() == 0);
    assert(*getCommon() == 0);
    assert(!strcmp(getObjcClassName(), "ReexecFixtureObj"));

    *getData() = 999;
    *getBss() = 777;
    *getCommon() = 555;
    deckReexecRestoreSections();
    assert(*getData() == 42);
    assert(*getBss() == 0);
    assert(*getCommon() == 0);
    assert(!strcmp(getObjcClassName(), "ReexecFixtureObj"));
}

static void testVirtualForkAndExec(void) {
    stopCalls = 0;
    pendingFlagCalls = 0;
    lastPendingFlag = false;
    int fds[2];
    assert(pipe(fds) == 0);
    char pipeEnv[32];
    snprintf(pipeEnv, sizeof(pipeEnv), "%d", fds[1]);
    unsetenv("GAMEMAKER_EXEC_NOTIFY_PIPE");

    // 1. GameMaker-style fork() + close() + setenv() + execl(self, "-game", pathWithSpaces)
    const char *gameArg = "/tmp/Program Files (x86)/DELTARUNE/chapter1_mac/game.ios";
    pid_t pid = deckReexecFork();
    if (pid == 0) {
        assert(deckReexecClose(fds[0]) == 0);
        setenv("GAMEMAKER_EXEC_NOTIFY_PIPE", pipeEnv, 1);
        setenv("GAMEMAKER_INITIAL_WINDOW_WIDTH", "1280", 1);
        deckReexecExecl(testSelfPath, testSelfPath, "-game", gameArg, NULL);
        assert(0 && "unreachable");
    }
    assert(pid == -1 && errno == EPERM);
    assert(getenv("GAMEMAKER_EXEC_NOTIFY_PIPE") == NULL);
    assert(strcmp(getenv("GAMEMAKER_INITIAL_WINDOW_WIDTH"), "1280") == 0);
    // Deferred close must have left fds[0] valid for parent cleanup.
    assert(fcntl(fds[0], F_GETFD) != -1);
    assert(close(fds[0]) == 0);
    assert(close(fds[1]) == 0);
    assert(stopCalls == 1 && pendingFlagCalls == 1 && lastPendingFlag == true);

    int argc = 0;
    char **argv = NULL;
    char **envp = NULL;
    assert(deckReexecTakePending(&argc, &argv, &envp));
    assert(argc == 3);
    assert(!strcmp(argv[0], testSelfPath));
    assert(!strcmp(argv[1], "-game"));
    assert(!strcmp(argv[2], gameArg));
    assert(envp == NULL);
    deckFreeStringArray(argv);
    unsetenv("GAMEMAKER_INITIAL_WINDOW_WIDTH");

    // 2. Non-self exec inside virtual fork aborts and restores environ and caller stack.
    unsetenv("TEMP_CHILD_VAR");
    stopCalls = 0;
    volatile int localProbe = 11;
    pid = deckReexecFork();
    if (pid == 0) {
        localProbe = 99;
        setenv("TEMP_CHILD_VAR", "dirty", 1);
        deckReexecExecl("/usr/bin/false", "/usr/bin/false", NULL);
        assert(0 && "unreachable");
    }
    assert(pid == -1 && errno == EPERM);
    assert(localProbe == 11);
    assert(getenv("TEMP_CHILD_VAR") == NULL);
    assert(!deckReexecIsPending());
    assert(stopCalls == 0);

    // 3. Abort / _Exit inside virtual fork does not terminate the host.
    pid = deckReexecFork();
    if (pid == 0) {
        setenv("TEMP_CHILD_VAR", "dirty2", 1);
        deckReexecAbortVirtualFork();
        assert(0 && "unreachable");
    }
    assert(pid == -1 && errno == EPERM);
    assert(getenv("TEMP_CHILD_VAR") == NULL);
    assert(!deckReexecIsPending());

    // 4. dup2 inside virtual fork aborts cleanly without touching FDs.
    int dummyPipe[2];
    assert(pipe(dummyPipe) == 0);
    pid = deckReexecFork();
    if (pid == 0) {
        deckReexecDup2(dummyPipe[0], dummyPipe[1]);
        assert(0 && "unreachable");
    }
    assert(pid == -1 && errno == EPERM);
    assert(close(dummyPipe[0]) == 0);
    assert(close(dummyPipe[1]) == 0);

    // 5. posix_spawn(self) succeeds, non-self posix_spawn returns ENOSYS.
    stopCalls = 0;
    pid_t spawned = 0;
    char *spawnArgs[] = {testSelfPath, "--chapter", "2", NULL};
    assert(deckReexecPosixSpawn(&spawned, testSelfPath, NULL, NULL, spawnArgs, NULL) == 0);
    assert(spawned == getpid() && stopCalls == 1);
    assert(deckReexecTakePending(&argc, &argv, &envp));
    assert(argc == 3 && !strcmp(argv[2], "2"));
    deckFreeStringArray(argv);
    char *badArgs[] = {"/bin/sh", NULL};
    assert(deckReexecPosixSpawn(&spawned, "/bin/sh", NULL, NULL, badArgs, NULL) == ENOSYS);

    // 6. execve(self) captures custom env and strips GAMEMAKER_EXEC_NOTIFY_PIPE.
    char *execArgs[] = {testSelfPath, "-game", "ch3", NULL};
    char *execEnv[] = {"CUSTOM_KEY=val3", "GAMEMAKER_EXEC_NOTIFY_PIPE=99", NULL};
    assert(deckReexecExecve(testSelfPath, execArgs, execEnv) == -1 && errno == EAGAIN);
    assert(deckReexecTakePending(&argc, &argv, &envp));
    assert(argc == 3 && !strcmp(argv[2], "ch3"));
    assert(envp != NULL && envp[0] && !strcmp(envp[0], "CUSTOM_KEY=val3") && envp[1] == NULL);
    deckFreeStringArray(argv);
    deckFreeStringArray(envp);

    // 7. Bundle relaunch helper and hook dispatch table.
    assert(deckReexecScheduleBundle(@[@"-game", @"ch4"], @{@"BUNDLE_VAR": @"ok"}));
    assert(deckReexecTakePending(&argc, &argv, &envp));
    assert(argc == 3 && !strcmp(argv[2], "ch4"));
    bool foundVar = false;
    for (size_t i = 0; envp && envp[i]; i++) {
        if (!strcmp(envp[i], "BUNDLE_VAR=ok")) foundVar = true;
    }
    assert(foundVar);
    deckFreeStringArray(argv);
    deckFreeStringArray(envp);
    assert(DeckReexecHook("fork") == (void *)&deckReexecFork);
    assert(DeckReexecHook("execl") == (void *)&deckReexecExecl);
    assert(DeckReexecHook("posix_spawn") == (void *)&deckReexecPosixSpawn);
    assert(DeckReexecHook("exit") == NULL);
    deckReexecInstallTimerHooks();
    deckReexecInvalidateTimers();
}

static void testThreadDrainingAndAtexit(void) {
    int pfd[2];
    assert(pipe(pfd) == 0);
    atomic_store(&workersReady, 0);
    pthread_t t1, t2, t3, t4;
    assert(deckReexecPthreadCreate(&t1, NULL, sleepWorker, NULL) == 0);
    assert(deckReexecPthreadCreate(&t2, NULL, nanoWorker, NULL) == 0);
    assert(deckReexecPthreadCreate(&t3, NULL, condWorker, NULL) == 0);
    assert(deckReexecPthreadCreate(&t4, NULL, pollWorker, &pfd[0]) == 0);
    while (atomic_load(&workersReady) < 4) usleep(1000);

    uint64_t start = deckReexecMonotonicNs();
    assert(deckReexecDrainThreads(atomic_load(&deckReexecGen), 1000));
    uint64_t elapsedMs = (deckReexecMonotonicNs() - start) / 1000000ull;
    assert(elapsedMs < 400);
    assert(atomic_load(&deckReexecLiveThreads) == 0);
    pthread_join(t1, NULL);
    pthread_join(t2, NULL);
    pthread_join(t3, NULL);
    pthread_join(t4, NULL);
    // Verify condWorker unlocked waitMutex before exiting.
    assert(pthread_mutex_trylock(&waitMutex) == 0);
    pthread_mutex_unlock(&waitMutex);
    close(pfd[0]);
    close(pfd[1]);

    // Verify generation-scoped __cxa_atexit clearing.
    atexitHits = 0;
    assert(deckReexecCxaAtexit(atexitCounter, NULL, NULL) == 0);
    deckReexecClearAtexit(atomic_load(&deckReexecGen));
    uint32_t nextGen = deckReexecAdvanceGen();
    assert(nextGen == 2);
    assert(deckAtexitCount == 0);
    assert(deckReexecCxaAtexit(atexitCounter, NULL, NULL) == 0);
    assert(deckAtexitCount == 1);
    assert(deckAtexitEntries[0].gen == 2);
    // Clear our entry before exit so host exit test remains clean.
    deckReexecClearAtexit(nextGen);
}

int main(int argc, char **argv) {
    assert(argc == 2);
    @autoreleasepool {
        strlcpy(testSelfPath, argv[0], sizeof(testSelfPath));
        testSnapshotRestore(argv[1]);
        testVirtualForkAndExec();
        testThreadDrainingAndAtexit();
        puts("PASS: self-re-exec snapshots, virtual fork/exec/spawn, thread drain and atexit");
    }
    return 0;
}
