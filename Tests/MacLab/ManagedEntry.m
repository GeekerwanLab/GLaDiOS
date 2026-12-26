// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#include <assert.h>
#include <errno.h>
#include "GuestLink.h"

static GuestLinkSet carried;
static GuestLibrary testLibrary;
static unsigned notices, calls;
static int32_t answer;
static int32_t initialize(const char *exe, const char *domain, int32_t count,
                          const char **keys, const char **values, void **handle, uint32_t *identifier) {
    assert(!strcmp(exe, "program") && !strcmp(domain, "domain") && count == 1);
    assert(!strcmp(*keys, "key") && !strcmp(*values, "value"));
    *handle = &carried;
    *identifier = 42;
    calls++;
    errno = ERANGE;
    return answer;
}
const GuestLibrary *gl_library_at(const GuestLinkSet *set, uint64_t pc) {
    assert(set == &carried);
    return pc == (uintptr_t)initialize ? &testLibrary : NULL;
}
void DeckMacRuntimeIssue(int32_t kind, int32_t code) {
    assert(kind == 1 && code == answer);
    notices++;
    errno = EINVAL;
}
#include "DeckManaged.inc"

int main(void) {
    const char *symbol = "coreclr_initialize";
    testLibrary.path = "/app/other.dylib";
    assert(DeckManagedEntry(symbol, (void *)initialize) == (void *)initialize);
    assert(DeckManagedEntry(symbol, NULL) == NULL);
    testLibrary.path = "/app/libcoreclr.dylib";
    assert(DeckManagedEntry("other", (void *)initialize) == (void *)initialize);
    DeckCoreInit start = (DeckCoreInit)DeckManagedEntry(symbol, (void *)initialize);
    assert(start && start != initialize);
    for (int trial = 0; trial < 2; trial++) {
        answer = trial ? -27 : 0;
        const char *keys[] = {"key"}, *values[] = {"value"};
        void *handle = NULL;
        uint32_t id = 0;
        assert(start("program", "domain", 1, keys, values, &handle, &id) == answer);
        assert(errno == ERANGE && handle == &carried && id == 42);
    }
    assert(notices == 1 && calls == 2);
    puts("PASS: managed runtime arguments, results, outputs and errno preserved");
}
