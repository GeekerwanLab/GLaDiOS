#pragma once
#import "AppKit.h"

@interface NSView (DeckLayoutRequests)
- (void)setNeedsLayout:(BOOL)needed;
@end

CGRect DeckLayerFrame(NSView *view);
NSPoint DeckWindowOrigin(NSView *view);
NSPoint DeckConvertPoint(NSPoint point, NSView *from, NSView *to);
BOOL DeckModalTouch(NSWindow *window);
BOOL DeckHandlePointer(NSWindow *window, NSEvent *event);
