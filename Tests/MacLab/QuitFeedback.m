// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// Exercise the prepared AppKit methods on the main run loop without a guest.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <assert.h>

static unsigned ended, willEnd;
static void AKEndProcess(int code) { assert(!code && NSThread.isMainThread); ++ended; }
#define AKLog(...) ((void)0)

@interface NSWindow : NSObject
@property BOOL isKeyWindow;
@end
@implementation NSWindow @end

@interface Application : NSObject {
    BOOL _terminating, _terminationPending, _terminationApproved;
}
@property(weak) id delegate;
@property(strong) NSWindow *modalWindow, *keyWindow;
@end
static Application *NSApp;
@implementation Application
- (void)ak_notify:(NSString *)name sel:(SEL)selector {
    assert([name isEqual:@"NSApplicationWillTerminateNotification"]);
    assert(sel_isEqual(selector, NSSelectorFromString(@"applicationWillTerminate:")));
    ++willEnd;
}
#include "FeedbackTermination.inc"
@end

@interface Game : Application
@property BOOL ignore;
@property unsigned calls;
@end
@implementation Game
- (void)terminate:(id)sender {
    assert(!sender && NSThread.isMainThread);
    ++_calls;
    if (!_ignore) [super terminate:sender];
}
@end

#include "FeedbackModal.inc"
@interface Host : NSObject
@property(strong) NSWindow *window, *nsWindow;
@end
@implementation Host
#include "FeedbackView.inc"
@end

@interface Probe : Host
@property unsigned deliveries;
@end
@implementation Probe
- (void)deckSendQuit {
    [super deckSendQuit];
    ++_deliveries;
}
@end

typedef NS_ENUM(int, Scenario) {
    Deny, Allow, MainNo, MainYes, WorkerNo, WorkerYes, Ignore, Direct, Duplicate,
    LostFocus, NewWindow, NewGuest, NewApp, NewDelegate, Modal,
    LateFocus, LateWindow, LateGuest, LateApp, LateDelegate, LateModal, Count
};

@interface Delegate : NSObject
@property Scenario scenario;
@property unsigned requests;
@property(copy) dispatch_block_t invalidate;
@end
@implementation Delegate
- (NSUInteger)applicationShouldTerminate:(Application *)app {
    assert(app == NSApp && NSThread.isMainThread);
    ++_requests;
    if (_scenario == Allow) return 1;
    if (_scenario == Duplicate) [app terminate:nil];
    if ((_scenario < MainNo || _scenario > WorkerYes) && _scenario < LateFocus) return 0;
    BOOL approve = _scenario == MainYes || _scenario == WorkerYes;
    BOOL worker = _scenario == WorkerYes || _scenario == WorkerNo;
    dispatch_async(worker ? dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0) : dispatch_get_main_queue(), ^{
        assert(NSThread.isMainThread != worker);
        if (self.invalidate) self.invalidate();
        [app replyToApplicationShouldTerminate:approve];
    });
    return 2;
}
@end

static void exercise(Scenario scenario) {
    @autoreleasepool {
        Game *app = [Game new];
        NSApp = app;
        Delegate *delegate = [Delegate new], *other = [Delegate new];
        delegate.scenario = scenario;
        app.delegate = delegate;
        app.ignore = scenario == Ignore;
        Probe *view = [Probe new];
        view.nsWindow = app.keyWindow = [NSWindow new];
        view.window = [NSWindow new];
        view.window.isKeyWindow = YES;
        // Also cover replacement while UIKit and AppKit still own the old windows.
        __attribute__((objc_precise_lifetime)) NSWindow *original = view.window;
        __block unsigned notices = 0;
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        id token = [center addObserverForName:@"GLaDiOSMacQuitDeclined" object:nil queue:nil
                                     usingBlock:^(NSNotification *note) {
            assert(NSThread.isMainThread && note.object == view && !note.userInfo);
            ++notices;
        }];
        ended = willEnd = 0;
        if (scenario == Direct) {
            [app terminate:nil];
        } else {
            void (^invalidate)(void) = ^{
                switch (scenario) {
                    case LostFocus: case LateFocus: view.window.isKeyWindow = NO; break;
                    case NewWindow: case LateWindow:
                        view.window = [NSWindow new];
                        view.window.isKeyWindow = YES;
                        break;
                    case NewGuest: case LateGuest: view.nsWindow = [NSWindow new]; break;
                    case NewApp: case LateApp: NSApp = [Game new]; NSApp.delegate = app.delegate; break;
                    case NewDelegate: case LateDelegate: app.delegate = other; break;
                    case Modal: case LateModal: app.modalWindow = view.nsWindow; break;
                    default: break;
                }
            };
            [view deckRequestQuit];
            if (scenario == Duplicate) [view deckRequestQuit];
            assert(!app.calls && !notices && !view.deliveries);
            if (scenario >= LateFocus) delegate.invalidate = invalidate;
            else invalidate();
            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
            do {
                [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:deadline];
            } while (!view.deliveries && deadline.timeIntervalSinceNow > 0);
            if (scenario == Duplicate)
                [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
            assert(view.deliveries == 1);
        }
        BOOL invalidated = scenario >= LostFocus && scenario < LateFocus;
        assert(delegate.requests == (!invalidated && scenario != Ignore) && !other.requests);
        assert(app.calls == (invalidated ? 0 : scenario == Duplicate ? 2 : 1));
        assert(ended == (scenario == Allow || scenario == MainYes || scenario == WorkerYes));
        assert(willEnd == ended);
        assert(notices == (scenario == Deny || scenario == MainNo || scenario == WorkerNo || scenario == Duplicate));
        // A stale denial or an unrelated direct quit cannot report on the old view.
        [app replyToApplicationShouldTerminate:NO];
        if (scenario == Ignore || scenario == Deny) {
            app.ignore = NO;
            [app terminate:nil];
            assert(notices == (scenario == Deny));
        }
        assert((view.window != original) == (scenario == NewWindow || scenario == LateWindow));
        [center removeObserver:token];
        NSApp = nil;
    }
}

int main(void) {
    for (Scenario scenario = 0; scenario < Count; ++scenario) exercise(scenario);
    puts("PASS: quit feedback requires an actual refusal and the original focused view");
}
