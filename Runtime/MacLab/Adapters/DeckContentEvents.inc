// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

@interface NSView (DeckContentHitTest)
- (NSView *)hitTest:(NSPoint)point;
@end
@implementation NSView (DeckContentHitTest)
// AppKit supplies the point in the superview's coordinates.
- (NSView *)hitTest:(NSPoint)point {
    // AppKit hit-tests a transparent view unless it is hidden. Passing
    // through it can activate a different control underneath.
    if (self.hidden) return nil;
    NSPoint local = DeckConvertPoint(point, self.superview, self);
    if (!CGRectContainsPoint(self.bounds, local)) return nil;
    for (NSView *child in self.subviews.reverseObjectEnumerator) {
        NSView *hit = [child hitTest:local];
        if (hit) return hit;
    }
    return self;
}
@end

@interface NSApplication (DeckContentModal)
- (NSWindow *)modalWindow;
@end

@interface DeckContentPress : NSObject
@property (weak) NSView *view;
@end
@implementation DeckContentPress @end
static const char deckPressKeys[3];

static void DeckForgetContentPress(NSWindow *window, NSView *view) {
    for (unsigned i = 0; i < 3; ++i) {
        DeckContentPress *press = objc_getAssociatedObject(window, &deckPressKeys[i]);
        if (!view || press.view == view) press.view = nil;
    }
}

// Route clicks in the default NSView to its children. An explicit GameView
// still owns its full-window input. Modal launcher controls keep their
// separate click-inside policy in DeckHandlePointer.
static BOOL DeckContentEvent(NSWindow *window, NSView *root, BOOL initial, NSEvent *e) {
    if (!NSThread.isMainThread) return NO;
    int button;
    switch (e.type) {
        case NSEventTypeLeftMouseDown: case NSEventTypeLeftMouseUp: case NSEventTypeLeftMouseDragged: button = 0; break;
        case NSEventTypeRightMouseDown: case NSEventTypeRightMouseUp: case NSEventTypeRightMouseDragged: button = 1; break;
        case NSEventTypeOtherMouseDown: case NSEventTypeOtherMouseUp: case NSEventTypeOtherMouseDragged: button = 2; break;
        case NSEventTypeMouseMoved:
            if (!initial || !window.acceptsMouseMovedEvents || window.firstResponder != window) return NO;
            button = -1;
            break;
        case NSEventTypeScrollWheel: button = -1; break;
        default: return NO;
    }
    if ([NSApp respondsToSelector:@selector(modalWindow)] && NSApp.modalWindow) {
        DeckForgetContentPress(window, nil);
        return NO;
    }
    BOOL down = e.type == NSEventTypeLeftMouseDown || e.type == NSEventTypeRightMouseDown ||
                e.type == NSEventTypeOtherMouseDown;
    BOOL up = e.type == NSEventTypeLeftMouseUp || e.type == NSEventTypeRightMouseUp ||
              e.type == NSEventTypeOtherMouseUp;
    const void *key = button >= 0 ? &deckPressKeys[button] : NULL;
    NSView *target;
    if (key && !down) {
        DeckContentPress *press = objc_getAssociatedObject(window, key);
        if (!press) return NO;
        target = press.view;
        if (up) objc_setAssociatedObject(window, key, nil, OBJC_ASSOCIATION_ASSIGN);
        // Never redirect a drag or release to a replacement view.
        if (!initial || !target || target.window != window || ![target ak_inWindow]) return YES;
    } else {
        if (key) objc_setAssociatedObject(window, key, nil, OBJC_ASSOCIATION_ASSIGN);
        if (!initial || !root) return NO;
        target = [root hitTest:e.locationInWindow];
        if ([NSWindow ak_hasExited:window] || window.contentView != root) return YES;
        if (!target || target == root) return NO;
        if (target.window != window || ![target ak_inWindow]) return YES;
        if (key) {
            DeckContentPress *press = [DeckContentPress new];
            press.view = target;
            objc_setAssociatedObject(window, key, press, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    switch (e.type) {
        case NSEventTypeLeftMouseDown: [target mouseDown:e]; break;
        case NSEventTypeLeftMouseUp: [target mouseUp:e]; break;
        case NSEventTypeLeftMouseDragged: [target mouseDragged:e]; break;
        case NSEventTypeRightMouseDown: [target rightMouseDown:e]; break;
        case NSEventTypeRightMouseUp: [target rightMouseUp:e]; break;
        case NSEventTypeRightMouseDragged: [target rightMouseDragged:e]; break;
        case NSEventTypeOtherMouseDown: [target otherMouseDown:e]; break;
        case NSEventTypeOtherMouseUp: [target otherMouseUp:e]; break;
        case NSEventTypeOtherMouseDragged: [target otherMouseDragged:e]; break;
        case NSEventTypeMouseMoved: [target mouseMoved:e]; break;
        case NSEventTypeScrollWheel: [target scrollWheel:e]; break;
        default: return NO;
    }
    return YES;
}
