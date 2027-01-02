// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#include <assert.h>
#include <errno.h>
#include "GuestLink.h"
#include "DeckLaunchEvent.h"

static GuestLinkSet carried;
static GuestLibrary testLibrary;
static unsigned notices, ready, calls;
static bool withHandle;
static int32_t answer;
static int32_t initialize(const char *exe, const char *domain, int32_t count,
                          const char **keys, const char **values, void **handle, uint32_t *identifier) {
    assert(!strcmp(exe, "program") && !strcmp(domain, "domain") && count == 1);
    assert(!strcmp(*keys, "key") && !strcmp(*values, "value"));
    if (handle) *handle = withHandle ? &carried : NULL;
    *identifier = 42;
    calls++;
    errno = ERANGE;
    return answer;
}
const GuestLibrary *gl_library_at(const GuestLinkSet *set, uint64_t pc) {
    assert(set == &carried);
    return pc == (uintptr_t)initialize ? &testLibrary : NULL;
}
@protocol DeckSessionBridge <NSObject>
+ (void)runtimeIssue:(int32_t)kind code:(int32_t)code;
@end
@interface DeckMacSession : NSObject <DeckSessionBridge> @end
@implementation DeckMacSession
+ (void)runtimeIssue:(int32_t)kind code:(int32_t)code {
    assert(NSThread.isMainThread);
    if (kind == 1) {
        assert(answer < 0 && code == answer);
        notices++;
    } else {
        assert(kind == 9 && code == 3 && answer >= 0 && withHandle);
        ready++;
    }
    errno = EINVAL;
}
@end

@interface DeckMacLaunchObservation : NSObject <DeckLaunchObserver> @end
@implementation DeckMacLaunchObservation
+ (void)observeDesktopService:(int32_t)service result:(int32_t)result {
    assert(!NSThread.isMainThread && service == DeckServiceCoreCLR && result == answer);
    if (result < 0) notices++;
    else ready++;
    errno = EINVAL;
}
@end
#include "RuntimeIssue.inc"
#include "DeckManaged.inc"

static void checkRetry(DeckCoreInit start) {
    notices = ready = calls = 0;
    for (int trial = 0; trial < 4; trial++) {
        answer = trial == 0 ? -27 : 0;
        withHandle = trial != 1;
        const char *keys[] = {"key"}, *values[] = {"value"};
        void *handle = NULL;
        uint32_t id = 0;
        assert(start("program", "domain", 1, keys, values, trial == 2 ? NULL : &handle, &id) == answer);
        assert(errno == ERANGE && id == 42);
        assert(handle == (trial == 0 || trial == 3 ? &carried : NULL));
        assert(notices == 1 && ready == (trial == 3));
    }
    assert(calls == 4);
}

int main(void) {
    const char *symbol = "coreclr_initialize";
    testLibrary.path = "/app/other.dylib";
    assert(DeckManagedEntry(symbol, (void *)initialize) == (void *)initialize);
    assert(DeckManagedEntry(symbol, NULL) == NULL);
    testLibrary.path = "/app/libcoreclr.dylib";
    assert(DeckManagedEntry("other", (void *)initialize) == (void *)initialize);
    DeckCoreInit start = (DeckCoreInit)DeckManagedEntry(symbol, (void *)initialize);
    assert(start && start != initialize);
    checkRetry(start);
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        checkRetry(start);
        DeckMacRuntimeIssue(9, 2);
        DeckMacRuntimeIssue(1, 0);
        assert(notices == 1 && ready == 1);
        dispatch_semaphore_signal(done);
    });
    assert(!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)));
    puts("PASS: managed retries on both threads preserve arguments, results, outputs and errno");
}
