// Only the geometry and event operations needed by DeckViews. This runs
// without UIKit, an application session, or a guest executable.
#import <Foundation/Foundation.h>
#include <assert.h>

typedef NS_ENUM(NSUInteger, NSEventType) {
    NSEventTypeLeftMouseDown = 1, NSEventTypeLeftMouseUp = 2,
};
@class NSWindow;
@interface NSEvent : NSObject
@property NSEventType type;
@property NSPoint locationInWindow;
@end
@implementation NSEvent
@end

@interface NSView : NSObject
@property CGRect frame, bounds;
@property BOOL flipped, hidden;
@property CGFloat alphaValue;
@property(weak) NSView *superview;
@property(weak) NSWindow *window;
@property(copy) NSArray<NSView *> *subviews;
@end
@implementation NSView
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)mouseUp:(NSEvent *)event { (void)event; }
@end
@interface Button : NSView
@property NSUInteger clicks;
@end
@implementation Button
- (void)mouseUp:(NSEvent *)event { (void)event; _clicks++; }
@end
@interface NSWindow : NSObject
@property(strong) NSView *contentView;
@end
@implementation NSWindow
@end
@interface NSApplication : NSObject
@property(strong) NSWindow *keyWindow, *modalWindow;
@end
@implementation NSApplication
@end
static NSApplication *NSApp;
#include "ViewLogic.inc"

static void attach(NSView *view, NSView *parent, CGRect frame, BOOL flipped) {
    view.superview = parent;
    view.frame = frame;
    view.bounds = (CGRect){CGPointZero, frame.size};
    view.flipped = flipped;
    view.alphaValue = 1;
    view.window = NSApp.keyWindow;
    if (parent) parent.subviews = [(parent.subviews ?: @[]) arrayByAddingObject:view];
}
int main(void) {
    @autoreleasepool {
        NSWindow *window = [NSWindow new];
        NSApp = (NSApplication *)(id)[NSObject new];
        assert(!DeckModalTouch(window));
        NSApp = [NSApplication new];
        NSApp.keyWindow = window;
        NSView *root = [NSView new], *label = [NSView new];
        Button *button = [Button new];
        window.contentView = root;
        attach(root, nil, CGRectMake(0, 0, 638, 402), YES);
        attach(button, root, CGRectMake(249, 226, 240, 50), NO);
        attach(label, button, CGRectMake(30, 10, 210, 13), YES);
        assert(CGRectEqualToRect(DeckLayerFrame(button), button.frame));
        assert(CGRectEqualToRect(DeckLayerFrame(label), CGRectMake(30, 27, 210, 13)));
        NSPoint p = DeckConvertPoint(CGPointMake(10, 4), label, nil);
        assert(CGPointEqualToPoint(p, CGPointMake(289, 145)));
        assert(CGPointEqualToPoint(DeckConvertPoint(p, nil, label), CGPointMake(10, 4)));
        assert(CGPointEqualToPoint(DeckConvertPoint(p, nil, root), CGPointMake(289, 257)));
        NSEvent *event = [NSEvent new];
        event.type = NSEventTypeLeftMouseDown;
        event.locationInWindow = p;
        assert(!DeckHandlePointer(window, event));
        assert(!DeckModalTouch(nil) && !DeckModalTouch(window));
        NSApp.modalWindow = window;
        assert(DeckModalTouch(window) && !DeckModalTouch([NSWindow new]));
        assert(DeckHandlePointer(window, event));
        event.type = NSEventTypeLeftMouseUp;
        assert(DeckHandlePointer(window, event) && button.clicks == 1);
        assert(!DeckHandlePointer(window, event));
        event.type = NSEventTypeLeftMouseDown;
        assert(DeckHandlePointer(window, event));
        event.type = NSEventTypeLeftMouseUp;
        event.locationInWindow = CGPointMake(20, 20);
        assert(DeckHandlePointer(window, event) && button.clicks == 1);
        event.type = NSEventTypeLeftMouseDown;
        event.locationInWindow = p;
        assert(DeckHandlePointer(window, event));
        NSApp.keyWindow = [NSWindow new];
        assert(!DeckModalTouch(window) && !DeckHandlePointer(window, event));
        NSApp.keyWindow = window;
        event.type = NSEventTypeLeftMouseUp;
        assert(!DeckHandlePointer(window, event) && button.clicks == 1);
        event.type = NSEventTypeLeftMouseDown;
        button.hidden = YES;
        assert(!DeckHandlePointer(window, event));
        puts("PASS: mixed Y axes, nested views, modal clicks, release outside and hidden controls");
    }
}
