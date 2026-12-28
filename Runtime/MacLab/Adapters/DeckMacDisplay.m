// The guest sees only its own window and the one display exposed by the
// AppKit adapter. No WindowServer access, system event posting or gamma edits.
#import "AppKit.h"
#import <CoreVideo/CVBase.h>
#import <CoreVideo/CVReturn.h>

NSString *const kCGDisplayShowDuplicateLowResolutionModes = @"kCGDisplayShowDuplicateLowResolutionModes";
NSString *const kCGWindowOwnerName = @"kCGWindowOwnerName";

// Like all-display capture in the single-screen adapter, these calls only
// address the app's own surface. They never initiate a screen recording.
CGError CGDisplayCapture(uint32_t display) {
    return display == 1 ? kCGErrorSuccess : kCGErrorIllegalArgument;
}
CGError CGDisplayRelease(uint32_t display) {
    return display == 1 ? kCGErrorSuccess : kCGErrorIllegalArgument;
}

int16_t Gestalt(uint32_t selector, int32_t *answer) {
    if (!answer) return -50;
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    switch (selector) {
        case 'sys1': *answer = (int32_t)v.majorVersion; break;
        case 'sys2': *answer = (int32_t)v.minorVersion; break;
        case 'sys3': *answer = (int32_t)v.patchVersion; break;
        case 'sysv':
            *answer = (int32_t)((v.majorVersion / 10 << 12) | (v.majorVersion % 10 << 8) |
                                (MIN(v.minorVersion, 9) << 4) | MIN(v.patchVersion, 9));
            break;
        default: return -5551;  // gestaltUndefSelectorErr
    }
    return 0;
}

CGError CGAcquireDisplayFadeReservation(float interval, uint32_t *token) {
    if (token) *token = 0;
    return kCGErrorNotImplemented;
}
CGError CGReleaseDisplayFadeReservation(uint32_t token) { return kCGErrorNotImplemented; }
CGError CGDisplayFade(uint32_t token, float seconds, float start, float end,
                      float r, float g, float b, boolean_t wait) {
    return kCGErrorNotImplemented;
}
CGError CGGetDisplayTransferByFormula(uint32_t display, float *r0, float *r1, float *rg,
                                     float *g0, float *g1, float *gg, float *b0, float *b1, float *bg) {
    if (display != 1) return kCGErrorIllegalArgument;
    float *values[] = {r0, r1, rg, g0, g1, gg, b0, b1, bg};
    for (size_t i = 0; i < 9; ++i) if (values[i]) *values[i] = i % 3 == 0 ? 0 : 1;
    return kCGErrorNotImplemented;
}
CGError CGSetDisplayTransferByFormula(uint32_t display, float r0, float r1, float rg,
                                     float g0, float g1, float gg, float b0, float b1, float bg) {
    return kCGErrorNotImplemented;
}

CFArrayRef CGWindowListCopyWindowInfo(uint32_t option, uint32_t relative) {
    NSMutableArray *result = [NSMutableArray new];
    const char *path = AKGuestBundlePath();
    if (path && NSThread.isMainThread) {
        NSString *name = @(path).lastPathComponent.stringByDeletingPathExtension;
        for (NSWindow *window in NSApp.windows.reverseObjectEnumerator) {
            if (!window.visible || ((option & 8) && window.windowNumber != relative)) continue;
            [result addObject:@{kCGWindowOwnerName:name, @"kCGWindowNumber":@(window.windowNumber),
                                @"kCGWindowIsOnscreen":@YES}];
        }
    }
    return CFBridgingRetain([result copy]);
}

CGError CGDisplayMoveCursorToPoint(uint32_t display, CGPoint location) {
    if (display != 1) return kCGErrorIllegalArgument;
    if (!AKMouseIsCaptured()) return kCGErrorNotImplemented;
    [NSNotificationCenter.defaultCenter postNotificationName:@"AKMouseAnchorChanged" object:nil
                                                   userInfo:@{@"x":@(location.x), @"y":@(location.y)}];
    return kCGErrorSuccess;
}
uint64_t CGEventSourceFlagsState(int32_t source) { return NSApp.currentEvent.modifierFlags; }
CFTypeRef CGEventCreateMouseEvent(CFTypeRef source, uint32_t type, CGPoint point, uint32_t button) {
    AKQuartzEvent *e = [AKQuartzEvent new];
    e.type = type;
    e.location = point;
    e.flags = CGEventSourceFlagsState(0);
    e.timestamp = (uint64_t)(NSProcessInfo.processInfo.systemUptime * 1e9);
    [e setIntegerValueField:3 value:button];  // kCGMouseEventButtonNumber
    return CFBridgingRetain(e);
}
void CGEventPost(uint32_t tap, CFTypeRef ref) {
    AKQuartzEvent *event = (__bridge AKQuartzEvent *)ref;
    if (![event isKindOfClass:AKQuartzEvent.class]) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *window = NSApp.keyWindow;
        if (!window || !NSApp.active) return;
        uint32_t type = event.type;
        if (!((type >= 1 && type <= 7) || (type >= 25 && type <= 27))) return;
        NSEvent *mouse = [NSEvent new];
        mouse.type = (NSEventType)type;
        mouse.window = window;
        mouse.buttonNumber = [event integerValueField:3];
        mouse.modifierFlags = event.flags;
        mouse.timestamp = (double)event.timestamp / 1e9;
        CGPoint p = event.location;
        p.y = CGRectGetMaxY(NSScreen.mainScreen.frame) - p.y;
        mouse.locationInWindow = [window convertPointFromScreen:p];
        [NSApp postEvent:mouse atStart:NO];
    });
}
