// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// Data imports refer to the addresses of these constants. Exporting a
// notification name does not post a workspace event or open a pasteboard.
NSString *const NSApplicationWillTerminateNotification = @"NSApplicationWillTerminateNotification";
NSString *const NSFilenamesPboardType = @"NSFilenamesPboardType";
NSString *const NSWindowDidBecomeMainNotification = @"NSWindowDidBecomeMainNotification";
NSString *const NSWindowDidResignMainNotification = @"NSWindowDidResignMainNotification";
NSString *const NSWindowDidEndSheetNotification = @"NSWindowDidEndSheetNotification";
NSString *const NSWindowWillBeginSheetNotification = @"NSWindowWillBeginSheetNotification";
NSString *const NSWorkspaceDidActivateApplicationNotification = @"NSWorkspaceDidActivateApplicationNotification";
NSString *const NSWorkspaceDidDeactivateApplicationNotification = @"NSWorkspaceDidDeactivateApplicationNotification";
NSString *const NSWorkspaceDidWakeNotification = @"NSWorkspaceDidWakeNotification";
NSString *const NSWorkspaceWillSleepNotification = @"NSWorkspaceWillSleepNotification";
NSString *const kCGWindowBounds = @"kCGWindowBounds";
NSString *const kCGWindowNumber = @"kCGWindowNumber";

CFArrayRef CGWindowListCopyWindowInfo(uint32_t option, uint32_t relative) {
    NSMutableArray *result = [NSMutableArray new];
    const char *path = AKGuestBundlePath();
    if (path && NSThread.isMainThread) {
        NSString *name = @(path).lastPathComponent.stringByDeletingPathExtension;
        for (NSWindow *window in NSApp.windows.reverseObjectEnumerator) {
            if (!window.visible || ((option & 8) && window.windowNumber != relative)) continue;
            NSDictionary *bounds = CFBridgingRelease(CGRectCreateDictionaryRepresentation(window.frame));
            if (!bounds) continue;
            [result addObject:@{kCGWindowOwnerName:name, kCGWindowNumber:@(window.windowNumber),
                                kCGWindowBounds:bounds, @"kCGWindowIsOnscreen":@YES}];
        }
    }
    return CFBridgingRetain([result copy]);
}

// The adapter has one virtual screen. It cannot reconfigure a physical
// display or capture pixels from a desktop window.
CGError CGBeginDisplayConfiguration(void **config) {
    if (config) *config = NULL;
    return kCGErrorNotImplemented;
}
CGError CGConfigureDisplayWithDisplayMode(void *config, uint32_t display, void *mode, CFDictionaryRef options) {
    (void)config; (void)display; (void)mode; (void)options;
    return kCGErrorNotImplemented;
}
CGError CGCompleteDisplayConfiguration(void *config, uint32_t option) {
    (void)config; (void)option;
    return kCGErrorNotImplemented;
}
CGImageRef CGWindowListCreateImage(CGRect bounds, uint32_t list, uint32_t window, uint32_t options) {
    (void)bounds; (void)list; (void)window; (void)options;
    return NULL;
}

// The legacy clock wraps at 32 bits. Convert through an integer wide
// enough to hold the uptime of a device that has crossed that boundary.
uint32_t TickCount(void) {
    return (uint32_t)(uint64_t)(NSProcessInfo.processInfo.systemUptime * 60.0);
}

// Only the macOS window presenter is unavailable. Leave the native
// GameKit classes, account state and authentication flow untouched.
@interface GKDialogController : NSResponder
@property(nonatomic, weak) NSWindow *parentWindow;
@end
@implementation GKDialogController
+ (instancetype)sharedDialogController {
    static GKDialogController *controller;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ controller = [GKDialogController new]; });
    return controller;
}
- (BOOL)presentViewController:(id)controller { return NO; }
- (void)dismiss:(id)sender {}
@end
