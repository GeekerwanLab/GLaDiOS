// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Host regression test for NSProcessInfo -arguments hooking across Swift Foundation subclasses.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

static NSArray<NSString *> *guest_arguments;
static uintptr_t guestCodeStart, guestCodeEnd;
static volatile uintptr_t callSink;

#define LOG(...) ((void)0)

static bool inside(const void *address, size_t size) {
    uintptr_t a = (uintptr_t)address;
    return guestCodeStart && a >= guestCodeStart && a < guestCodeEnd && size <= guestCodeEnd - a;
}

#include "ProcessArguments.inc"

__attribute__((noinline)) static NSArray<NSString *> *callAsGuest(void) {
    guestCodeStart = (uintptr_t)&&start;
    guestCodeEnd = (uintptr_t)&&end;
    assert(guestCodeEnd > guestCodeStart);
start:
    __asm__ volatile("" ::: "memory");
    NSArray<NSString *> *args = [NSProcessInfo.processInfo arguments];
    callSink = (uintptr_t)(__bridge const void *)args;
end:
    return args;
}

__attribute__((noinline)) static NSArray<NSString *> *callAsHost(void) {
    NSArray<NSString *> *args = [NSProcessInfo.processInfo arguments];
    callSink = (uintptr_t)(__bridge const void *)args;
    return args;
}

int main(void) {
    @autoreleasepool {
        NSProcessInfo *info = NSProcessInfo.processInfo;
        const char *className = class_getName(object_getClass(info));
        NSArray<NSString *> *hostArgs = [[info arguments] copy];
        assert(hostArgs.count > 0);

        NSArray<NSString *> *gen1 = @[@"/app/Mac_Runner"];
        guest_arguments = [gen1 copy];
        install_process_arguments_hook();

        assert([callAsGuest() isEqualToArray:gen1]);
        assert([callAsHost() isEqualToArray:hostArgs]);

        NSArray<NSString *> *gen2 = @[
            @"/app/Mac_Runner",
            @"-game",
            @"/var/mobile/Program Files (x86)/DELTARUNE.app/Contents/Resources/chapter1_mac/game.ios",
        ];
        guest_arguments = [gen2 copy];
        assert([callAsGuest() isEqualToArray:gen2]);
        assert([callAsHost() isEqualToArray:hostArgs]);

        NSArray<NSString *> *gen3 = @[
            @"/app/Mac_Runner",
            @"-game",
            @"/var/mobile/Program Files (x86)/DELTARUNE.app/Contents/Resources/game.ios",
        ];
        guest_arguments = [gen3 copy];
        assert([callAsGuest() isEqualToArray:gen3]);
        assert([callAsHost() isEqualToArray:hostArgs]);

        // Re-installing must be a no-op so original IMPs are never clobbered.
        install_process_arguments_hook();
        assert([callAsGuest() isEqualToArray:gen3]);
        assert([callAsHost() isEqualToArray:hostArgs]);

        printf("PASS: guest NSProcessInfo arguments hook (class=%s)\n", className);
    }
    return 0;
}
