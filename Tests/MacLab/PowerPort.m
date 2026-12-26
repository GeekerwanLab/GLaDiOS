// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#include <assert.h>
#import <IOKit/IOKitLib.h>
struct Port { CFRunLoopSourceRef events; };
static CFRunLoopSourceRef portEvents(IONotificationPortRef port) {
    assert(port);
    return ((struct Port *)port)->events;
}
#define REAL(name) __typeof__(name) *real = portEvents
#include "Adapters/DeckPower.inc"

int main(void) {
    @autoreleasepool {
        CFRunLoopSourceRef source = IONotificationPortGetRunLoopSource(NULL);
        assert(source && CFRunLoopSourceIsValid(source));
        assert(source == IONotificationPortGetRunLoopSource(NULL));
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
        assert(CFRunLoopContainsSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode));
        CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
        CFRunLoopSourceContext info = {.perform = DeckNoPowerEvents};
        struct Port real = { CFRunLoopSourceCreate(NULL, 0, &info) };
        assert(real.events && real.events != source);
        assert(IONotificationPortGetRunLoopSource((IONotificationPortRef)&real) == real.events);
        CFRelease(real.events);
        puts("PASS: absent power port is inert, real notification port is forwarded");
    }
    return 0;
}
