// SPDX-License-Identifier: GPL-3.0-only
// A sandboxed mobile app cannot subscribe to the Mac sleep daemon.
// Desktop players sometimes request a run loop source even when power
// registration returned no port. Leave the failure intact and provide a
// dormant, app-local source for that case. Never synthesize power events.
static void DeckNoPowerEvents(void *context) { (void)context; }

CFRunLoopSourceRef IONotificationPortGetRunLoopSource(IONotificationPortRef port) {
    if (port) {
        REAL(IONotificationPortGetRunLoopSource);
        return real ? real(port) : NULL;
    }
    static CFRunLoopSourceRef dormant;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFRunLoopSourceContext context = { .perform = DeckNoPowerEvents };
        dormant = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context);
    });
    return dormant;
}
