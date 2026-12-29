// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// AppKit uses bit 1 for both NSApplication and NSWindow occlusionState.
// Main window identity is independent of key status and application focus.
enum { DeckWindowVisible = 1UL << 1 };
static __weak NSWindow *DeckPublishedMainWindow;
static const char DeckVisibilityKey;

static void DeckStoreVisibility(id object, NSUInteger state) {
    if ([objc_getAssociatedObject(object, &DeckVisibilityKey) unsignedIntegerValue] != state)
        objc_setAssociatedObject(object, &DeckVisibilityKey, @(state), OBJC_ASSOCIATION_RETAIN);
}

static void DeckPublishVisibility(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ DeckPublishVisibility(); });
        return;
    }
    // Guest visibility overrides can themselves ask for occlusionState.
    static BOOL updating;
    if (updating || !NSApp) return;
    updating = YES;
    @try {
        NSUInteger appState = 0;
        NSWindow *main = nil;
        // Match this adapter's mainWindow order: the last shown window is in front.
        NSArray<NSWindow *> *windows = [NSApp.windows copy];
        for (NSWindow *window in windows.reverseObjectEnumerator) {
            NSUInteger state = 0;
            if (![NSWindow ak_hasExited:window] && window.visible && !window.miniaturized) {
                if (!main) main = window;
                UIWindowScene *scene = window.ak_hostView.window.windowScene;
                if (scene && (scene.activationState == UISceneActivationStateForegroundActive ||
                              scene.activationState == UISceneActivationStateForegroundInactive)) {
                    state = DeckWindowVisible;
                    appState = DeckWindowVisible;
                }
            }
            DeckStoreVisibility(window, state);
        }
        DeckPublishedMainWindow = main;
        DeckStoreVisibility(NSApp, appState);
    } @finally {
        updating = NO;
    }
}

// Guest worker threads read only retained scalar snapshots, never UIKit or
// the mutable window list. A window with no published state isn't shown.
static NSUInteger DeckVisibility(id object) {
    if (NSThread.isMainThread) DeckPublishVisibility();
    return [objc_getAssociatedObject(object, &DeckVisibilityKey) unsignedIntegerValue];
}

// ARC's weak load preserves AppKit's non-owning mainWindow relationship.
static NSWindow *DeckMainWindow(void) {
    if (NSThread.isMainThread) DeckPublishVisibility();
    return DeckPublishedMainWindow;
}

@implementation NSWindow (DeckVisibility)
- (BOOL)isMainWindow { return DeckMainWindow() == self; }
@end

@implementation NSApplication (DeckVisibility)
- (NSUInteger)occlusionState { return DeckVisibility(self); }
- (void)deck_updateVisibility:(NSNotification *)notification {
    if (!NSThread.isMainThread) {
        DeckPublishVisibility();
        return;
    }
    if (([notification.name isEqual:UIWindowDidBecomeVisibleNotification] ||
         [notification.name isEqual:UIWindowDidBecomeHiddenNotification]) &&
        ![notification.object isKindOfClass:AKGuestUIWindow.class]) return;
    // The scene may still be in the background during willEnterForeground.
    DeckPublishVisibility();
    if ([notification.name isEqual:UISceneWillEnterForegroundNotification])
        dispatch_async(dispatch_get_main_queue(), ^{ DeckPublishVisibility(); });
}
@end

static void DeckObserveVisibility(NSApplication *app) {
    for (NSString *name in @[UISceneDidActivateNotification, UISceneWillEnterForegroundNotification,
                             UISceneDidEnterBackgroundNotification, UISceneDidDisconnectNotification,
                             UIWindowDidBecomeVisibleNotification, UIWindowDidBecomeHiddenNotification])
        [NSNotificationCenter.defaultCenter addObserver:app selector:@selector(deck_updateVisibility:)
                                                  name:name object:nil];
}
