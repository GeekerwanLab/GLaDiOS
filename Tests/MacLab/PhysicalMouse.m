// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import <Foundation/Foundation.h>
#import <os/lock.h>
#include <assert.h>

// Exercise the generated handler registrations, including the real handoff
// from the serial GameController queue. No mouse or UIKit device is required.
#define AKLog(...) ((void)0)
enum { UITouchTypeIndirectPointer, UITouchPhaseBegan, UITouchPhaseEnded, UITouchPhaseCancelled,
       UITouchPhaseMoved, UITouchTypeDirect, UIEventButtonMaskSecondary=2 };
typedef NS_ENUM(NSUInteger, NSEventType) { NSEventTypeLeftMouseDown=1, NSEventTypeLeftMouseUp, NSEventTypeRightMouseDown,
       NSEventTypeRightMouseUp, NSEventTypeMouseMoved, NSEventTypeLeftMouseDragged,
       NSEventTypeRightMouseDragged, NSEventTypeScrollWheel=22,
       NSEventTypeOtherMouseDown=25, NSEventTypeOtherMouseUp };
@interface UITouch : NSObject
@property int type, phase;
@property CGPoint position;
@end
@implementation UITouch
- (CGPoint)locationInView:(id)view { (void)view; return _position; }
@end
@interface UIEvent : NSObject
@property int modifierFlags, buttonMask;
@end
@implementation UIEvent @end
#define AKMouseIsCaptured() NO
#define AKMods(x) (x)
#define DeckModalTouch(w) NO
@interface GCMouse : NSObject
@property (strong) dispatch_queue_t handlerQueue;
@property (strong) GCMouse *leftButton, *rightButton, *scroll;
@property (copy) void (^mouseMovedHandler)(GCMouse *, float, float);
@property (copy) void (^pressedChangedHandler)(GCMouse *, float, BOOL);
@property (copy) void (^valueChangedHandler)(GCMouse *, float, float);
@end
typedef GCMouse GCMouseInput, GCControllerButtonInput, GCControllerDirectionPad;
static NSArray<GCMouse *> *mice;
static NSString *const UIWindowDidBecomeKeyNotification = @"became", *const UIWindowDidResignKeyNotification = @"resigned";
@implementation GCMouse
+ (NSArray *)mice { return mice; }
- (GCMouse *)mouseInput { return self; }
@end
@interface NSEvent : NSObject
@property (weak) id window;
@property NSInteger type, modifierFlags;
@property CGPoint locationInWindow;
@property double deltaX, deltaY, scrollingDeltaX, scrollingDeltaY, timestamp;
@end
@implementation NSEvent @end

@class AKHostView;
static AKHostView *NSApp;
@interface AKHostView : NSObject {
@public
#include "PhysicalMouseState.inc"
    AKHostView *_touchControls;
    unsigned _fastPending, _lastTouchButton;
    NSInteger _touchClickCount;
    NSTimeInterval _lastTouchClickTime;
    CGPoint _lastTouchClickPoint;
    BOOL _pressedLeft, _pressedRight, _fastDraw;
    CGPoint _last;
    NSInteger _mods;
    os_unfair_lock _fastLock;
}
@property BOOL isKeyWindow, usesRelativeMouse, rawPointerActive, trackpadEnabled, retired;
@property unsigned leftDrags, rightDrags;
@property CGPoint ak_mouseLocation;
@property unsigned moves, scrolls, downs, ups, requests;
@end
@implementation AKHostView
- (instancetype)init {
    if ((self = [super init])) {
#include "MouseWatch.inc"
    }
    return self;
}
- (void)captureChanged:(NSNotification *)note { (void)note; }
- (AKHostView *)window { return self; }
- (AKHostView *)nsWindow { return self.retired ? nil : self; }
- (AKHostView *)rootViewController { return self; }
- (void)setNeedsUpdateOfPrefersPointerLocked { self.requests++; }
- (void)positionCursor { assert(NSThread.isMainThread); }
- (void)rawMouseDrawnX:(CGFloat)x y:(CGFloat)y {
    assert(x == 4 && y == 8);
    os_unfair_lock_lock(&_fastLock);
    _fastPending++;
    os_unfair_lock_unlock(&_fastLock);
}
- (void)rawMouseMovedX:(CGFloat)x y:(CGFloat)y {
    assert(NSThread.isMainThread && x == 4 && y == 8);
    self.moves++;
}
- (void)postEvent:(NSEvent *)event atStart:(BOOL)start {
    assert(NSThread.isMainThread && !start && event.window && event.type == NSEventTypeScrollWheel);
    assert(event.deltaX == -2 && event.deltaY == -3);
    ((AKHostView *)event.window).scrolls++;
}
- (void)postMouse:(int)type at:(CGPoint)p button:(NSInteger)button {
    assert(NSThread.isMainThread && self.nsWindow);
    if (type == NSEventTypeLeftMouseDragged || type == NSEventTypeRightMouseDragged) {
        assert(button == (type == NSEventTypeRightMouseDragged));
        if (button) ++_rightDrags; else ++_leftDrags;
        _last = p;
        return;
    }
    assert(button == (type > 2) && CGPointEqualToPoint(p, _last));
    BOOL *down = button ? &_pressedRight : &_pressedLeft;
    assert(*down != (type & 1));
    *down = type & 1;
    if (*down) self.downs++; else self.ups++;
}
- (BOOL)deckConsumesContact:(id)touches { (void)touches; return NO; }
- (void)processTouches:(id)touches withEvent:(id)event { (void)event; (void)touches; }
- (void)reconcileModifiers:(int)flags { (void)flags; }
- (BOOL)deckSchedulePress:(id)touch { (void)touch; return NO; }
- (void)activateTouchCursor {}
- (void)touchCamera:(BOOL)pressed { (void)pressed; }
- (void)postMouse:(int)type at:(CGPoint)p button:(NSInteger)button clicks:(NSInteger)clicks {
    (void)clicks;
    [self postMouse:type at:p button:button];
}
#include "PhysicalMouse.inc"
@end

static GCMouse *install(AKHostView *view) {
    GCMouse *mouse = [GCMouse new];
    mouse.leftButton = [GCMouse new];
    mouse.rightButton = [GCMouse new];
    mouse.scroll = [GCMouse new];
    view.isKeyWindow = view.usesRelativeMouse = YES;
    [view installMouse:mouse];
    return mouse;
}

static void send(GCMouse *mouse, BOOL pressed) {
    dispatch_block_t input = ^{
        mouse.mouseMovedHandler(mouse, 4, 8);
        mouse.leftButton.pressedChangedHandler(mouse.leftButton, pressed, pressed);
        mouse.rightButton.pressedChangedHandler(mouse.rightButton, pressed, pressed);
        mouse.scroll.valueChangedHandler(mouse.scroll, 2, 3);
    };
    if (mouse.handlerQueue == dispatch_get_main_queue()) { input(); return; }
    dispatch_group_t work = dispatch_group_create();
    dispatch_group_async(work, mouse.handlerQueue, ^{
        assert(!NSThread.isMainThread);
        input();
    });
    assert(!dispatch_group_wait(work, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)));
}

static void drain(void) {
    __block BOOL done = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ done = YES; });
    while (!done) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
}

static void setKey(AKHostView *view, BOOL key) {
    view.isKeyWindow = key;
    NSString *event = key ? UIWindowDidBecomeKeyNotification : UIWindowDidResignKeyNotification;
    [NSNotificationCenter.defaultCenter postNotificationName:event object:view];
}

static void testFocus(void) {
    AKHostView *first = NSApp = [AKHostView new];
    GCMouse *mouse = install(first);
    mice = @[mouse];
    setKey(first, YES);
    AKHostView *other = [AKHostView new];
    other.usesRelativeMouse = YES;
    send(mouse, YES);
    send(mouse, NO);
    drain();
    assert(first.downs == 2 && first.ups == 2 && first.scrolls == 2 && !other.scrolls);
    [other mouseConnected:[NSNotification notificationWithName:@"connected" object:mouse]];
    send(mouse, YES);
    drain();
    assert(first.downs == 4 && first.moves == 3);
    setKey(first, NO);
    setKey(other, YES);
    assert(!first->_pressedLeft && !first->_pressedRight && first.ups == 2);
    send(mouse, NO);
    send(mouse, YES);
    send(mouse, NO);
    drain();
    assert(other.downs == 2 && other.ups == 2 && other.moves == 3 && other.scrolls == 3);
    setKey(other, NO);
    setKey(first, YES);
    send(mouse, YES);
    send(mouse, NO);
    drain();
    assert(first.downs == 6 && first.ups == 4 && first.moves == 5 && first.scrolls == 5);
    if (mouse.handlerQueue != dispatch_get_main_queue()) {
        send(mouse, YES);
        setKey(first, NO);
        setKey(other, YES);
        setKey(other, NO);
        setKey(first, YES);
        drain();
        assert(!first->_fastPending && first.downs == 6 && first.moves == 5 && first.scrolls == 5);
    }
    [first deckPauseMouse:YES];
    setKey(first, NO);
    setKey(other, YES);
    setKey(other, NO);
    setKey(first, YES);
    send(mouse, YES);
    drain();
    assert(first.downs == 6 && first.moves == 5 && first.scrolls == 5);
    [first deckPauseMouse:NO];
    send(mouse, YES);
    send(mouse, NO);
    drain();
    assert(first.downs == 8 && first.ups == 6 && first.moves == 7 && first.scrolls == 7);
    mice = nil;
    NSApp = nil;
    puts("PASS: key window changes, late mouse connections, held buttons and pending callbacks");
}

static UITouch *beginPointer(AKHostView *view, BOOL right) {
    UITouch *pointer = [UITouch new];
    pointer.type = UITouchTypeIndirectPointer;
    pointer.phase = UITouchPhaseBegan;
    UIEvent *event = [UIEvent new];
    if (right) event.buttonMask = UIEventButtonMaskSecondary;
    [view touchesBegan:[NSSet setWithObject:pointer] withEvent:event];
    return pointer;
}

static void endPointer(AKHostView *view, UITouch *pointer, BOOL cancel) {
    pointer.phase = cancel ? UITouchPhaseCancelled : UITouchPhaseEnded;
    NSSet *touches = [NSSet setWithObject:pointer];
    if (cancel) [view touchesCancelled:touches withEvent:nil];
    else [view touchesEnded:touches withEvent:nil];
}

// One touch/controller latch and one physical pointer can own the same
// button. Exercise both orders, both buttons and both gesture backends.
static void testSharedHold(void) {
    for (unsigned flags = 0; flags < 32; ++flags) {
        BOOL right = flags & 1, raw = !!(flags & 2), mappedFirst = !!(flags & 4);
        BOOL mappedEnds = !!(flags & 8), pause = !!(flags & 16);
        AKHostView *view = [AKHostView new];
        view.isKeyWindow = YES;
        view.rawPointerActive = view.usesRelativeMouse = raw;
        UITouch *pointer = nil;
        if (mappedFirst) [view touchButton:right pressed:YES];
        if (raw) [view rawButton:right pressed:YES];
        else pointer = beginPointer(view, right);
        if (!mappedFirst) [view touchButton:right pressed:YES];
        assert(view.downs == 1 && view.ups == 0);
        if (mappedEnds) [view touchButton:right pressed:NO];
        if (pause) [view deckPauseMouse:YES];
        else if (raw) [view rawButton:right pressed:NO];
        else endPointer(view, pointer, NO);
        if (!mappedEnds) {
            assert(!view.ups && (right ? view->_pressedRight : view->_pressedLeft));
            [view touchButton:right pressed:NO];
        }
        if (pause) {
            [view deckPauseMouse:NO];
            if (raw) [view rawButton:right pressed:NO];
            else endPointer(view, pointer, NO);
        }
        assert(view.downs == 1 && view.ups == 1 && !view->_pressedLeft && !view->_pressedRight);
        [view touchButton:right pressed:YES];
        [view touchButton:right pressed:NO];
        assert(view.downs == 2 && view.ups == 2);
    }
    puts("PASS: one down and one up across physical and mapped holds");
}

static void testHandoff(void) {
    for (unsigned flags = 0; flags < 8; ++flags) {
        BOOL right = flags & 1, cancel = !!(flags & 2), early = !!(flags & 4);
        AKHostView *view = [AKHostView new];
        view.isKeyWindow = YES;
        UITouch *free = beginPointer(view, right);
        [view rawButton:right pressed:YES];
        view.rawPointerActive = view.usesRelativeMouse = YES;
        if (early) [view rawButton:right pressed:NO];
        endPointer(view, free, cancel);
        if (!early) [view rawButton:right pressed:NO];
        assert(view.downs == 1 && view.ups == 1 && !view->_pressedLeft && !view->_pressedRight);

        // The next click begins locked and ends over the UIKit pointer.
        [view rawButton:right pressed:YES];
        UITouch *locked = beginPointer(view, right);
        view.rawPointerActive = view.usesRelativeMouse = NO;
        if (early) [view rawButton:right pressed:NO];
        endPointer(view, locked, cancel);
        if (!early) [view rawButton:right pressed:NO];
        assert(view.downs == 2 && view.ups == 2 && !view->_pressedLeft && !view->_pressedRight);
    }

    AKHostView *view = [AKHostView new];
    view.isKeyWindow = YES;
    UITouch *left = beginPointer(view, NO);
    UITouch *right = beginPointer(view, YES);
    left.phase = UITouchPhaseMoved;
    left.position = CGPointMake(3, 2);
    [view touchesMoved:[NSSet setWithObject:left] withEvent:nil];
    assert(view.leftDrags == 1 && !view.rightDrags);
    endPointer(view, left, NO);
    assert(view.downs == 2 && view.ups == 1 && view->_pressedRight && !view->_pressedLeft);
    right.position = left.position;
    endPointer(view, right, YES);
    assert(view.ups == 2 && !view->_pressedRight);
    left = beginPointer(view, NO);
    right = beginPointer(view, YES);
    left.phase = right.phase = UITouchPhaseCancelled;
    [view touchesCancelled:[NSSet setWithObjects:left, right, nil] withEvent:nil];
    assert(view.downs == 4 && view.ups == 4 && !view->_pressedRight && !view->_pressedLeft);

    left = beginPointer(view, NO);
    view.usesRelativeMouse = YES;
    [view rawButton:1 pressed:YES];
    [view deckPauseMouse:YES];
    assert(view.downs == 6 && view.ups == 6);
    [view deckPauseMouse:NO];
    [view rawButton:0 pressed:YES];
    endPointer(view, left, NO);
    assert(view->_pressedLeft && !view->_pressedRight);
    [view rawButton:0 pressed:NO];
    assert(view.downs == 7 && view.ups == 7);

    view.usesRelativeMouse = NO;
    left = beginPointer(view, NO);
    view.retired = YES;
    endPointer(view, left, YES);
    assert(view.downs == 8 && view.ups == 7 && !view->_pressedLeft);
    puts("PASS: retained button identity across pointer lock, cancellation, modal pause and retirement");
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        (void)argv;
        if (argc > 1) setenv("TOLKARA_POINTER_MAIN_THREAD", "1", 1);
        else unsetenv("TOLKARA_POINTER_MAIN_THREAD");
        testHandoff();
        testFocus();
        testSharedHold();
        AKHostView *view = NSApp = [AKHostView new], *other = [AKHostView new];
        GCMouse *mouse = install(view), *second = install(other);
        send(mouse, YES);
        drain();
        assert(view.downs == 2 && !view.ups && view.moves == 1 && view.scrolls == 1);
        [view deckPauseMouse:YES];
        [view deckPauseMouse:YES];
        assert(view.ups == 2 && !view->_pressedLeft && !view->_pressedRight && view.requests == 1);
        send(mouse, NO);
        send(mouse, YES);
        send(second, YES);
        send(second, NO);
        [view deckPauseMouse:NO];
        drain();
        assert(view.downs == 2 && view.ups == 2 && view.moves == 1 && view.scrolls == 1);
        assert(other.downs == 2 && other.ups == 2 && other.moves == 2 && other.scrolls == 2);
        assert(!view->_fastPending && !other->_fastPending && view.requests == 2);

        // The mouse was pressed in the menu. Its release after resume must
        // leave a fresh controller hold intact, even in relative mode.
        view->_pressedLeft = YES;
        send(mouse, NO);
        drain();
        assert(view->_pressedLeft && view.ups == 2);
        view->_pressedLeft = NO;
        if (argc == 1) {
            // Queue events before a full pause/resume without draining.
            send(mouse, YES);
            assert(view->_fastPending == 1);
            [view deckPauseMouse:YES];
            [view deckPauseMouse:NO];
            drain();
            assert(!view->_fastPending && view.moves == 2 && view.scrolls == 2 && view.downs == 2);
        }
        send(mouse, YES);
        send(mouse, NO);
        drain();
        assert(view.downs == 4 && view.ups == 4 && view.moves == 4 && view.scrolls == 4);
        view.usesRelativeMouse = NO;
        send(mouse, YES);
        send(mouse, NO);
        drain();
        assert(view.downs == 4 && view.ups == 4 && view.moves == 4 && view.scrolls == 6);

        UITouch *pointer = beginPointer(view, YES);
        assert(view->_pressedRight);
        [view deckPauseMouse:YES];
        assert(view.ups == 5 && !view->_pressedRight && [view deckConsumesPointer:pointer]);
        send(mouse, YES);
        drain();
        assert(view.scrolls == 6);
        [view deckPauseMouse:NO];
        pointer.phase = UITouchPhaseEnded;
        assert([view deckConsumesPointer:pointer]);
        view.isKeyWindow = NO;
        send(mouse, YES);
        drain();
        assert(view.scrolls == 6 && view.downs == 5);
        view.isKeyWindow = view.usesRelativeMouse = YES;
        send(mouse, YES);
        drain();
        assert(view.downs == 7);
        view.retired = YES;
        [view deckPauseMouse:YES];
        [view deckPauseMouse:NO];
        send(mouse, YES);
        drain();
        assert(!view->_pressedLeft && !view->_pressedRight && view.ups == 5);
        assert(view.scrolls == 7 && view.moves == 5 && !view->_fastPending);
    }
    return 0;
}
