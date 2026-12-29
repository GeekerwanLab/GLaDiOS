// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <CoreGraphics/CoreGraphics.h>
#include <assert.h>
enum { UITouchTypeDirect, UITouchTypePencil, Indirect };
enum { UITouchPhaseBegan, UITouchPhaseMoved, UITouchPhaseEnded, UITouchPhaseCancelled };
enum { NSEventTypeLeftMouseDown, NSEventTypeLeftMouseUp };
static BOOL captured, relativeMode, modal, delayed;
static BOOL AKMouseIsCaptured(void) { return captured; }
static BOOL DeckModalTouch(id window) { return window && modal; }
@interface TestApp : NSObject
@property (weak) id delegate;
@property NSUInteger requests;
@end
@implementation TestApp
- (void)terminate:(id)sender { ++_requests; }
- (NSUInteger)applicationShouldTerminate:(id)sender { return 0; }
@end
static TestApp *NSApp;
@protocol DeckSessionBridge <NSObject>
+ (BOOL)separatesTouchHover;
@end
@interface DeckMacSession : NSObject<DeckSessionBridge>
@end
@implementation DeckMacSession
+ (BOOL)separatesTouchHover { return delayed; }
@end
@interface UITouch : NSObject
@property int type, phase;
@end
@implementation UITouch
@end
@interface TouchTest : NSObject {
@public
    BOOL _deckControllerActive, _pressedLeft, _pressedRight;
    __weak UITouch *_deckFinger;
    NSTimer *_deckPressTimer;
    CGPoint _deckPressAt, _last;
    unsigned downs, ups;
}
@property BOOL isKeyWindow;
@end
@implementation TouchTest
- (TouchTest *)window { return self; }
- (id)nsWindow { return self; }
- (BOOL)usesRelativeMouse { return relativeMode; }
- (void)postMouse:(int)action at:(CGPoint)p button:(int)b {
    assert(!b && CGPointEqualToPoint(p, _last));
    if (action == NSEventTypeLeftMouseDown) { assert(!_pressedLeft); ++downs; _pressedLeft = YES; }
    else { assert(_pressedLeft); ++ups; _pressedLeft = NO; }
}
#include "DirectTouch.inc"
@end

// Count the focus checks, including the one that must never reach the delegate.
@interface QuitProbe : TouchTest
@property NSUInteger deliveries;
@property NSUInteger observed;
@end

@implementation QuitProbe
- (void)deckSendQuit {
    [super deckSendQuit];
    self.deliveries++;
    // Watch for late duplicate sends before changing focus or finishing the check.
    [self performSelector:@selector(finishObservation) withObject:nil afterDelay:0.01];
}
- (void)finishObservation { self.observed++; }
@end

static void waitForQuitCheck(QuitProbe *view, NSUInteger expected) {
    assert(view.deliveries + 1 == expected);
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:1];
    while (view.observed < expected && deadline.timeIntervalSinceNow > 0) {
        if (![NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]]) break;
    }
    assert(view.deliveries == expected);
    assert(view.observed == expected);
}

int main(void) {
    @autoreleasepool {
        QuitProbe *v = [QuitProbe new];
        v.isKeyWindow = YES;
        NSApp = [TestApp new];
        assert([v deckCanPoint]);
        assert(![v deckCanRequestQuit]);
        NSApp.delegate = NSApp;
        assert([v deckCanRequestQuit]);
        modal = YES;
        assert(![v deckCanPoint]);
        assert(![v deckCanRequestQuit]);
        modal = NO;
        [v deckRequestQuit];
        assert(NSApp.requests == 0);
        v.isKeyWindow = NO;
        assert(![v deckCanPoint]);
        waitForQuitCheck(v, 1);
        assert(NSApp.requests == 0);
        v.isKeyWindow = YES;
        [v deckRequestQuit];
        assert(v.deliveries == 1);
        waitForQuitCheck(v, 2);
        assert(NSApp.requests == 1);
        UITouch *finger = [UITouch new];
        NSSet *t = [NSSet setWithObject:finger];
        assert(![v deckConsumesContact:t]);
        assert(![v deckSchedulePress:finger]);
        delayed = YES;
        captured = YES;
        assert(![v deckCanPoint]);
        assert(![v deckSchedulePress:finger]);
        captured = NO;
        relativeMode = YES;
        assert(![v deckCanPoint]);
        assert(![v deckSchedulePress:finger]);
        relativeMode = NO;
        assert([v deckCanPoint]);
        assert([v deckSchedulePress:finger]);
        assert(!v->downs);
        UITouch *other = [UITouch new];
        assert([v deckConsumesContact:[NSSet setWithObject:other]]);
        [v->_deckPressTimer fire];
        assert(v->downs == 1 && !v->_deckPressTimer);
        [v deckControllerActive:YES];
        assert(!v->_deckFinger && v->ups == 1);
        [v deckControllerActive:NO];
        // The timer must recheck eligibility after the initial hover.
        BOOL *interruptions[] = { &relativeMode, &modal, &captured };
        for (unsigned i = 0; i < sizeof(interruptions) / sizeof(*interruptions); ++i) {
            assert(![v deckConsumesContact:t] && [v deckSchedulePress:finger]);
            *interruptions[i] = YES;
            [v->_deckPressTimer fire];
            *interruptions[i] = NO;
            assert(!v->_deckFinger && !v->_deckPressTimer && v->downs == 1 && v->ups == 1);
            finger.phase = UITouchPhaseEnded;
            assert([v deckConsumesContact:t]);
            finger.phase = UITouchPhaseBegan;
        }
        for (int phase = UITouchPhaseMoved; phase <= UITouchPhaseCancelled; ++phase) {
            finger.phase = UITouchPhaseBegan;
            unsigned before = v->downs;
            assert(![v deckConsumesContact:t] && [v deckSchedulePress:finger]);
            NSTimer *timer = v->_deckPressTimer;
            finger.phase = phase;
            assert([v deckConsumesContact:t] == (phase == UITouchPhaseCancelled));
            assert(!timer.valid);
            [timer fire];
            assert(v->downs == before + (phase != UITouchPhaseCancelled));
            if (v->_pressedLeft) [v postMouse:NSEventTypeLeftMouseUp at:v->_last button:0];
            [v deckControllerActive:YES];
            [v deckControllerActive:NO];
        }
        finger.phase = UITouchPhaseBegan;
        assert(![v deckConsumesContact:t] && [v deckSchedulePress:finger]);
        v.isKeyWindow = NO;
        [v->_deckPressTimer fire];
        assert(!v->_deckFinger && !v->_pressedLeft && v->downs == v->ups);
        finger.type = Indirect;
        assert(![v deckConsumesContact:t] && ![v deckSchedulePress:finger]);
        puts("PASS: deferred quit and focus checks, direct touch hover, single click, drag, cancellation, controller and focus loss");
    }
}
