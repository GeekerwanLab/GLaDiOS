#import "DeckViews.h"

@interface NSApplication (DeckWindowState)
- (NSWindow *)modalWindow;
@end

// AppKit checks the receiver first, then each subtree in subview order.
// NSControl has its own writable tag. An ordinary NSView always reports -1.
@implementation NSView (DeckViewTags)
- (NSInteger)tag { return -1; }
- (NSView *)viewWithTag:(NSInteger)tag {
    NSMutableArray<NSView *> *pending = [NSMutableArray arrayWithObject:self];
    NSHashTable *seen = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
    while (pending.count) {
        NSView *view = pending.lastObject;
        [pending removeLastObject];
        if ([seen containsObject:view]) continue;
        [seen addObject:view];
        if (view.tag == tag) return view;
        for (NSView *child in view.subviews.reverseObjectEnumerator) [pending addObject:child];
    }
    return nil;
}
@end

// Each view chooses its own Y axis. A child's frame belongs to its parent.
// UIKit layers use a top-left origin, while AppKit windows use bottom-left.
CGRect DeckLayerFrame(NSView *view) {
    CGRect frame = view.frame;
    NSView *parent = view.superview;
    if (parent) {
        frame.origin.x -= parent.bounds.origin.x;
        frame.origin.y = parent.flipped ? frame.origin.y - parent.bounds.origin.y :
            CGRectGetMaxY(parent.bounds) - CGRectGetMaxY(frame);
    }
    return frame;
}

NSPoint DeckWindowOrigin(NSView *view) {
    NSPoint origin = CGPointZero;
    for (NSView *node = view; node; node = node.superview) {
        NSView *parent = node.superview;
        CGRect frame = node.frame;
        origin.x += frame.origin.x - parent.bounds.origin.x;
        origin.y += parent.flipped ? CGRectGetMaxY(parent.bounds) - CGRectGetMaxY(frame) :
                                     frame.origin.y - parent.bounds.origin.y;
    }
    return origin;
}

NSPoint DeckConvertPoint(NSPoint point, NSView *from, NSView *to) {
    if (from == to) return point;
    if (from) {
        NSPoint origin = DeckWindowOrigin(from);
        point.x += origin.x - from.bounds.origin.x;
        point.y = origin.y + (from.flipped ? CGRectGetMaxY(from.bounds) - point.y : point.y - from.bounds.origin.y);
    }
    if (to) {
        NSPoint origin = DeckWindowOrigin(to);
        point.x += to.bounds.origin.x - origin.x;
        point.y -= origin.y;
        point.y = to.flipped ? CGRectGetMaxY(to.bounds) - point.y : point.y + to.bounds.origin.y;
    }
    return point;
}

// Custom AppKit controls receive mouse events on the view, not on the
// window's root. Native UIKit controls already handle their own taps.
static NSView *mouseTarget(NSView *view, NSPoint point) {
    if (!view || view.hidden || view.alphaValue < .01 ||
        !CGRectContainsPoint(view.bounds, DeckConvertPoint(point, nil, view))) return nil;
    for (NSView *child in view.subviews.reverseObjectEnumerator) {
        NSView *hit = mouseTarget(child, point);
        if (hit) return hit;
    }
    if ([view methodForSelector:@selector(mouseUp:)] != [NSView instanceMethodForSelector:@selector(mouseUp:)] ||
        [view methodForSelector:@selector(mouseDown:)] != [NSView instanceMethodForSelector:@selector(mouseDown:)])
        return view;
    return nil;
}

// Keep the relative trackpad for gameplay. A launcher button, like its
// neighboring native UIKit controls, should respond directly under a finger.
BOOL DeckModalTouch(NSWindow *window) {
    // The standalone host without the launcher adapters has no modal sessions.
    return window && [NSApp respondsToSelector:@selector(modalWindow)] &&
        window == NSApp.modalWindow && window == NSApp.keyWindow;
}

BOOL DeckHandlePointer(NSWindow *window, NSEvent *event) {
    static __weak NSView *pressed;
    if (!DeckModalTouch(window)) {
        pressed = nil;
        return NO;
    }
    if (event.type == NSEventTypeLeftMouseDown) {
        NSView *hit = mouseTarget(window.contentView, event.locationInWindow);
        pressed = hit;
        if (!hit) return NO;
        [hit mouseDown:event];
        return YES;
    }
    if (event.type == NSEventTypeLeftMouseUp) {
        NSView *target = pressed;
        pressed = nil;
        if (!target || target.window != window) return NO;
        if (target == mouseTarget(window.contentView, event.locationInWindow)) [target mouseUp:event];
        return YES;
    }
    return NO;
}
