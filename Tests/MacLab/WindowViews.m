// Only the geometry and event operations needed by DeckViews. This runs
// without UIKit, an application session, or a guest executable.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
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

@interface ImageLayer : NSObject
@property CGFloat contentsScale;
@property(copy) NSString *contentsGravity;
@property(strong) id contents;
@end
@implementation ImageLayer @end
@interface NSView : NSObject
@property BOOL wantsLayer;
@property(strong) ImageLayer *layer;
@property CGRect frame, bounds;
@property BOOL flipped, hidden;
@property NSUInteger autoresizingMask;
@property CGFloat alphaValue;
@property(weak) NSView *superview;
@property(weak) NSWindow *window;
@property(copy) NSArray<NSView *> *subviews;
@end
@implementation NSView
- (void)mouseDown:(NSEvent *)event { (void)event; }
- (void)mouseUp:(NSEvent *)event { (void)event; }
@end
@interface AKNativeView : NSView
@property NSUInteger nativePlacements;
@end
@implementation AKNativeView
- (void)ak_place { ++_nativePlacements; }
@end
@interface NSControl : AKNativeView
@property NSInteger tag;
@property(nonatomic, strong) id objectValue;
@end
@implementation NSControl @end
@interface Button : NSControl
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

#include "NibArchive.h"
#include "TagReader.inc"
static void restoreTag(AKNibReader *nib, NSUInteger index, NSView *view) {
#include "TagRestore.inc"
}

// The image is presented by its layer, without another hit-testable UIKit view.
static NSString *const kCAGravityResize = @"resize", *const kCAGravityCenter = @"center",
                      *const kCAGravityResizeAspect = @"aspect";
@interface NSImage : NSObject
@property CGSize size;
@property CGImageRef pixels;
@end
@implementation NSImage
- (CGImageRef)CGImageForProposedRect:(CGRect *)rect context:(id)context hints:(NSDictionary *)hints {
    (void)rect; (void)context; (void)hints;
    return _pixels;
}
@end
#include "ImageControl.inc"

static void testImageTag(void) {
    NSView *root = [NSView new];
    NSImageView *image = [NSImageView new];
    image.layer = [ImageLayer new];
    root.subviews = @[image];
    AKNibReader *reader = [AKNibReader new];
    reader.objects = @[@{@"class": @"NSImageView", @"values": @[@[@"NSTag", @(-37)], @[@"NSvFlags", @0x80000021]]}];
    assert([root viewWithTag:0] == image);
    restoreTag(reader, 0, image);
    assert([root viewWithTag:-37] == image && ![root viewWithTag:0] && image.hidden);
    assert([image isKindOfClass:NSControl.class]);
    NSControl *control = (NSControl *)image;
    [control ak_place];
    assert(control.nativePlacements == 0);

    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef bitmap = CGBitmapContextCreate(NULL, 8, 8, 8, 32, rgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGImageRef pixels = CGBitmapContextCreateImage(bitmap);
    assert(pixels);
    NSImage *sample = [NSImage new];
    sample.size = CGSizeMake(4, 4);
    sample.pixels = pixels;
    image.image = sample;
    assert(control.objectValue == sample && image.layer.contents == (__bridge id)pixels);
    assert(image.wantsLayer && image.layer.contentsScale == 2);
    image.imageScaling = 2;
    assert(image.layer.contentsGravity == kCAGravityCenter);
    control.objectValue = nil;
    assert(!image.image && !image.layer.contents);
    control.objectValue = sample;
    assert(image.image == sample && image.layer.contents == (__bridge id)pixels);
    BOOL rejected = NO;
    @try { control.objectValue = @"not an image"; }
    @catch (NSException *error) { rejected = [error.name isEqual:NSInvalidArgumentException]; }
    assert(rejected && image.image == sample && [root viewWithTag:-37] == image);
    image.image = nil;
    CGImageRelease(pixels);
    CGContextRelease(bitmap);
    CGColorSpaceRelease(rgb);
    puts("PASS: image control tag, layer placement and image value");
}

static void testTags(void) {
    NSView *root = [NSView new];
    Button *first = [Button new], *nested = [Button new], *last = [Button new];
    root.subviews = @[first, last];
    first.subviews = @[nested];
    assert(root.tag == -1 && ![root respondsToSelector:@selector(setTag:)]);
    assert(first.tag == 0 && [root viewWithTag:0] == first);
    nested.tag = first.tag = last.tag = -1;
    assert([root viewWithTag:-1] == root && [first viewWithTag:-1] == first);
    first.tag = 0;
    nested.tag = last.tag = -42;
    first.hidden = YES;
    assert([root viewWithTag:-42] == nested && ![root viewWithTag:123]);
    assert([last viewWithTag:-42] == last);
    nested.subviews = @[root];
    last.tag = NSIntegerMax;
    assert([root viewWithTag:NSIntegerMax] == last && ![root viewWithTag:NSIntegerMin]);
    nested.subviews = nil;

    AKNibReader *reader = [AKNibReader new];
    reader.objects = @[
        @{@"values": @[@[@"NSvFlags", @0x80000021], @[@"NSTag", @(-37)]]},
        @{@"values": @[@[@"NSTag", @{@"ref": @2}]]},
        @{@"class": @"NSNumber", @"values": @[@[@"NS.intval", @421]]},
        @{@"values": @[@[@"NSvFlags", @256]]},
        @{@"values": @[@[@"NSTag", @0]]}
    ];
    restoreTag(reader, 0, root);
    assert(root.tag == -1 && root.hidden && root.autoresizingMask == 0x21);
    restoreTag(reader, 0, first);
    assert(first.tag == -37 && [root viewWithTag:-37] == first);
    restoreTag(reader, 1, last);
    assert(last.tag == 421 && [root viewWithTag:421] == last);
    restoreTag(reader, 3, last);
    assert(last.tag == 421);
    restoreTag(reader, 4, last);
    assert(!last.tag && [root viewWithTag:0] == last);

    NSMutableArray<NSView *> *chain = [NSMutableArray arrayWithObject:root];
    for (int i = 0; i < 16384; ++i) {
        NSView *next = [NSView new];
        chain.lastObject.subviews = @[next];
        [chain addObject:next];
    }
    chain.lastObject.subviews = @[last];
    assert([root viewWithTag:0] == last && ![root viewWithTag:17]);
    for (NSView *node in chain) node.subviews = nil;
    puts("PASS: AppKit tag defaults, signed NIB tags, receiver, subtree order, hidden, deep and cyclic views");
}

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
        testTags();
        testImageTag();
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
