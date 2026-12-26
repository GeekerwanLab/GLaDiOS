// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#include <assert.h>
#include "GuestLink.h"
static int absent;
#define ABSENT_LIBRARY ((void *)&absent)
typedef struct {
    const GuestLinkSet *set;
    const GuestImage *image;
    const char *path;
    void *const *host;
} GuestBinder;
#include "DeckCppOperators.inc"

int main(void) {
    static GuestImage client, program;
    static GuestLinkSet set;
    set.executable_image = &program;
    assert(!DeckSharesMainOperators(NULL));
    assert(!DeckSharesMainOperators(set.executable_image));
    program.weak_defines = true;
    assert(DeckSharesMainOperators(set.executable_image));
    program.weak_defines = false;
    int weak = BIND_SPECIAL_DYLIB_WEAK_LOOKUP;
    const char *source = "@rpath/UnityPlayer.dylib";
    const char *runtime = "/usr/lib/libc++.1.dylib";
    void *handles[] = {dlopen(runtime, RTLD_LOCAL | RTLD_NOW)};
    assert(handles[0]);
    client.dylibs[0] = (char *)runtime;
    client.dylib_count = 1;
    GuestBinder bind = {&set, &client, "/game/Frameworks/GameAssembly.dylib", handles};
    const char *operators[] = {"__Znwm", "__Znam", "__ZdlPv", "__ZdaPv", "__ZdlPvm", "__ZnwmRKSt9nothrow_t",
                               "__ZnwmSt11align_val_t", "__ZdaPvmSt11align_val_t"};
    for (size_t i = 0; i < sizeof operators / sizeof *operators; ++i) {
        const char *name = operators[i];
        assert(DeckReplaceableOperator(name));
        assert(DeckLinkedOperator(&bind, weak, source, name) == dlsym(handles[0], name + 1));
        assert(!DeckLinkedOperator(&bind, 1, source, name));
        assert(!DeckLinkedOperator(&bind, weak, "Another.dylib", name));
        assert(!DeckLinkedOperator(&bind, weak, "NotUnityPlayer.dylib", name));
    }
    assert(DeckLinkedOperator(&bind, weak, source, "__Znwm"));
    assert(DeckLinkedOperator(&bind, weak, source, "__ZdlPv"));
    assert(!DeckReplaceableOperator(NULL) && !DeckReplaceableOperator("__ZnwmPv"));
    assert(!DeckReplaceableOperator("__ZdlPvOther") && !DeckReplaceableOperator("_malloc"));
    assert(!DeckReplaceableOperator("__ZNSt3__112basic_string"));
    void *saved = handles[0];
    handles[0] = ABSENT_LIBRARY;
    assert(!DeckLinkedOperator(&bind, weak, source, "__Znwm"));
    handles[0] = saved;
    bind.path = "/game/Frameworks/UnityPlayer.dylib";
    assert(!DeckLinkedOperator(&bind, weak, source, "__Znwm"));
    bind.path = "/game/main"; set.executable_image = &client;
    assert(!DeckLinkedOperator(&bind, weak, source, "__Znwm"));
    dlclose(saved);
    puts("PASS: Unity allocator isolation, original provider, explicit imports, weak pairs and sized deletes");
}
