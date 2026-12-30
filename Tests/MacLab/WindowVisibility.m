// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Host stand-ins fail fast on any worker-thread scene, view or collection read.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <assert.h>

typedef NS_ENUM(NSInteger, UISceneActivationState) {
    UISceneActivationStateUnattached = -1, UISceneActivationStateForegroundActive,
    UISceneActivationStateForegroundInactive, UISceneActivationStateBackground
};
#define NOTE(name) static NSString *const name = @#name
NOTE(UISceneDidActivateNotification);
NOTE(UISceneWillEnterForegroundNotification);
NOTE(UISceneDidEnterBackgroundNotification);
NOTE(UISceneDidDisconnectNotification);
NOTE(UIWindowDidBecomeVisibleNotification);
NOTE(UIWindowDidBecomeHiddenNotification);

@interface UIWindowScene : NSObject
@property UISceneActivationState activationState;
@end
@implementation UIWindowScene
@end

@interface AKGuestUIWindow : NSObject
@property BOOL hidden;
@property CGFloat alpha;
@property(strong) UIWindowScene *windowScene;
@property(readonly) AKGuestUIWindow *window;
- (void)makeKeyAndVisible;
@end
@implementation AKGuestUIWindow
- (void)makeKeyAndVisible { self.hidden = NO; }
- (AKGuestUIWindow *)window { assert(NSThread.isMainThread); return self; }
@end

@interface NSWindow : NSObject {
    size_t _processSlot;
    BOOL _processExited;
}
@property BOOL minimized, retired, rejectGuestQueries;
@property size_t processSlot;
@property(strong) AKGuestUIWindow *uiWindow;
- (void)show;
- (void)order;
- (void)hide;
+ (void)retire:(size_t)slot;
@property(readonly, getter=isVisible) BOOL visible;
@property(readonly, getter=isMiniaturized) BOOL miniaturized;
@property(readonly) AKGuestUIWindow *ak_hostView;
@property(readonly) NSUInteger occlusionState;
+ (BOOL)ak_hasExited:(NSWindow *)window;
@end
@interface NSApplication : NSObject {
    NSMutableArray<NSWindow *> *_windows;
}
@property(readonly) NSMutableArray<NSWindow *> *windows;
@property(readonly) NSWindow *mainWindow;
@end
static NSApplication *NSApp;

#include "DeckWindowVisibility.inc"

@implementation NSWindow
@synthesize retired = _processExited, processSlot = _processSlot;
+ (BOOL)ak_hasExited:(NSWindow *)window { assert(NSThread.isMainThread); return window.retired; }
- (BOOL)isVisible {
    assert(NSThread.isMainThread && !self.retired && !self.rejectGuestQueries);
    return _uiWindow && !_uiWindow.hidden;
}
- (BOOL)isMiniaturized { assert(NSThread.isMainThread && !self.retired); return self.minimized; }
- (AKGuestUIWindow *)ak_hostView { assert(NSThread.isMainThread && !self.retired); return _uiWindow; }
#include "DeckWindowAlpha.inc"
#include "VisibilityWindow.inc"
@end
@interface GameWindow : NSWindow
@end
@implementation GameWindow
- (BOOL)isVisible {
    (void)[NSApp occlusionState]; // A guest override may query visibility during an update.
    return [super isVisible];
}
@end

@implementation NSApplication
- (NSMutableArray *)windows { assert(NSThread.isMainThread); return _windows; }
#include "VisibilityMain.inc"
@end

static void expect(NSWindow *window, BOOL main, NSUInteger state, NSUInteger app) {
    // Do the worker read first while the main queue is blocked.
    void (^check)(void) = ^{
        assert([window isMainWindow] == main);
        assert((NSApp.mainWindow == window) == main);
        assert(window.occlusionState == state);
        assert([NSApp occlusionState] == app);
    };
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        assert(!NSThread.isMainThread);
        check();
        dispatch_semaphore_signal(done);
    });
    assert(!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)));
    check();
}

static void post(NSString *name, id object) {
    [NSNotificationCenter.defaultCenter postNotificationName:name object:object];
}

static void stress(NSWindow *first, NSWindow *second) {
    dispatch_group_t readers = dispatch_group_create();
    for (int i = 0; i < 4; i++) {
        dispatch_group_async(readers, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            for (int j = 0; j < 1024; j++) @autoreleasepool {
                NSWindow *main = NSApp.mainWindow;
                assert(main == first || main == second);
                assert([NSApp occlusionState] == 2);
                NSUInteger state = second.occlusionState;
                assert(state == 0 || state == 2);
                (void)[second isMainWindow];
            }
        });
    }
    for (int i = 0; i < 256; i++) {
        [second hide];
        [second order];
    }
    assert(!dispatch_group_wait(readers, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)));
}

int main(void) {
    @autoreleasepool {
        NSApp = [NSApplication new];
        NSWindow *first = [GameWindow new], *second = [NSWindow new];
        expect(first, NO, 0, 0);
        assert([first alphaValue] == 1);
        [first setAlphaValue:.25];
        assert([first alphaValue] == .25 && [second alphaValue] == 1);
        first.uiWindow = [AKGuestUIWindow new];
        [first ak_applyWindowAlpha];
        assert(first.uiWindow.alpha == .25);
        [first setAlphaValue:-1];
        assert(first.uiWindow.alpha == 0);
        [first setAlphaValue:2];
        [first setAlphaValue:NAN];
        assert(first.uiWindow.alpha == 1 && [first alphaValue] == 1);
        first.uiWindow.windowScene = [UIWindowScene new];
        [NSApp.windows addObject:first];
        first.uiWindow.hidden = YES;
        [first show];
        expect(first, YES, 2, 2);
        assert(first == NSApp.mainWindow);
        first.uiWindow.windowScene.activationState = UISceneActivationStateForegroundInactive;
        post(UISceneWillEnterForegroundNotification, first.uiWindow.windowScene);
        expect(first, YES, 2, 2);
        first.uiWindow.windowScene.activationState = UISceneActivationStateBackground;
        post(UISceneDidEnterBackgroundNotification, first.uiWindow.windowScene);
        expect(first, YES, 0, 0);
        first.uiWindow.windowScene.activationState = UISceneActivationStateForegroundActive;
        post(UISceneDidActivateNotification, first.uiWindow.windowScene);

        second.uiWindow = [AKGuestUIWindow new];
        second.uiWindow.windowScene = [UIWindowScene new];
        [NSApp.windows addObject:second];
        second.uiWindow.hidden = YES;
        [second order];
        expect(first, NO, 2, 2);
        expect(second, YES, 2, 2);
        assert(second == NSApp.mainWindow);
        second.uiWindow.windowScene.activationState = UISceneActivationStateBackground;
        post(UISceneDidEnterBackgroundNotification, second.uiWindow.windowScene);
        expect(second, YES, 0, 2); // The other window is still in the foreground.
        second.uiWindow.windowScene.activationState = UISceneActivationStateForegroundActive;
        [second hide];
        expect(second, NO, 0, 2);
        second.uiWindow.hidden = NO;
        post(UIWindowDidBecomeVisibleNotification, second.uiWindow);
        expect(second, YES, 2, 2);
        stress(first, second);
        [NSApp.windows exchangeObjectAtIndex:0 withObjectAtIndex:1];
        [first show];
        expect(first, YES, 2, 2);
        expect(second, NO, 2, 2);
        first.minimized = YES;
        [second order];
        expect(first, NO, 0, 2);
        expect(second, YES, 2, 2);
        second.uiWindow.windowScene.activationState = UISceneActivationStateUnattached;
        post(UISceneDidDisconnectNotification, second.uiWindow.windowScene);
        expect(second, YES, 0, 0);
        second.uiWindow.windowScene = nil;
        [second order];
        expect(second, YES, 0, 0);
        first.minimized = NO;
        second.uiWindow.hidden = YES;
        post(UIWindowDidBecomeHiddenNotification, second.uiWindow);
        expect(second, NO, 0, 2);
        expect(first, YES, 2, 2);
        // When one process has two windows, hiding the first can publish
        // a second visibility update. Neither may receive a guest call.
        first.processSlot = second.processSlot = 4;
        second.uiWindow.hidden = NO;
        [second order];
        first.rejectGuestQueries = second.rejectGuestQueries = YES;
        [NSWindow retire:4];
        [NSApp.windows removeObjectsInArray:@[first, second]];
        expect(second, NO, 0, 0);
        expect(first, NO, 0, 0);
        __weak NSWindow *released;
        @autoreleasepool {
            NSWindow *temporary = [NSWindow new];
            released = temporary;
            temporary.uiWindow = [AKGuestUIWindow new];
            [NSApp.windows addObject:temporary];
            [temporary show];
            assert([temporary isMainWindow]);
            // Dropping the owner must not leave a strong mainWindow reference.
            [NSApp.windows removeObject:temporary];
        }
        assert(!released);
        puts("PASS: application and window visibility, main order and worker snapshots");
    }
}
