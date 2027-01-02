// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Use the real generated view and window methods with an offscreen CALayer.
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <assert.h>
#define AKLog(...) ((void)0)

#include "Events.inc"
@class NSWindow;
@interface NSEvent : NSObject
@property NSEventType type;
@property NSPoint locationInWindow;
@property CGFloat deltaX, deltaY;
@property NSInteger buttonNumber, modifierFlags;
@property(weak) NSWindow *window;
@end
@implementation NSEvent @end
@interface NSTrackingArea : NSObject
@property NSUInteger options;
@property(weak) id owner;
@end
@implementation NSTrackingArea @end
@interface NSResponder : NSObject
#include "MouseDeclarations.inc"
#include "ResponderContent.inc"
- (BOOL)acceptsFirstResponder;
- (BOOL)resignFirstResponder;
- (BOOL)becomeFirstResponder;
@end
@implementation NSResponder
#include "MouseMethods.inc"
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)resignFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { return YES; }
@end
@interface NSApplication : NSResponder {
    NSMutableArray<NSEvent *> *_queue;
    NSEvent *_currentEvent;
    BOOL _inRun;
}
@property NSWindow *keyWindow, *modalWindow;
- (void)sendEvent:(NSEvent *)event;
- (void)postEvent:(NSEvent *)event atStart:(BOOL)first;
@end
static NSApplication *NSApp;
@interface NSView : NSResponder {
    NSMutableArray<NSView *> *_subviews;
    NSMutableArray *_cursorRects, *_trackingAreas;
    __weak NSView *_superview;
    BOOL _autoresizesSubviews;
}
@property(nonatomic, weak) NSWindow *window;
@property(nonatomic) CGFloat alphaValue;
@property(nonatomic, getter=isFlipped) BOOL flipped;
@property(nonatomic, getter=isHidden) BOOL hidden;
@property(nonatomic, readonly) NSArray<NSTrackingArea *> *trackingAreas;
- (BOOL)ak_inWindow;
- (BOOL)ak_effectivelyHidden;
@property(nonatomic, strong) CALayer *layer;
@property(nonatomic) BOOL wantsLayer, needsLayout;
@property(nonatomic) NSUInteger autoresizingMask;
@property(nonatomic) NSRect frame, bounds;
@property(readonly) NSView *superview;
@property(readonly) NSArray<NSView *> *subviews;
- (instancetype)initWithFrame:(NSRect)frame;
- (void)ak_geometryChanged;
- (void)ak_placeLayerOfSubview:(NSView *)view;
- (void)addSubview:(NSView *)view;
- (void)addSubview:(NSView *)view positioned:(NSInteger)position relativeTo:(NSView *)other;
- (void)removeFromSuperview;
@end

@interface FixtureHost : NSObject
@property(strong) CALayer *layer;
@property(nonatomic) CGRect bounds;
@end
@implementation FixtureHost
- (CGRect)bounds { assert(NSThread.isMainThread); return _bounds; }
@end

@interface NSWindow : NSResponder {
    FixtureHost *_host;
    NSRect _contentRect;
    NSUInteger _styleMask;
    NSInteger _windowNumber;
    BOOL _opaque;
    size_t _processSlot;
    NSResponder *_firstResponder;
    BOOL _processExited;
}
@property(nonatomic, strong) NSView *contentView;
@property(readonly) NSResponder *firstResponder;
@property NSUInteger attachments;
@property(weak) id delegate;
@property(readonly) NSRect frame;
@property BOOL acceptsMouseMovedEvents;
- (void)sendEvent:(NSEvent *)event;
- (void)ak_hostBoundsChanged:(CGRect)bounds;
- (void)ak_contentLayerChanged;
- (void)ak_attach;
+ (BOOL)ak_hasExited:(NSWindow *)window;
@end

#include "WindowRoot.inc"
#include "ViewLogic.inc"
#if defined(TEST_CONTENT_EVENTS) && __has_include("DeckContentEvents.inc")
#include "DeckContentEvents.inc"
#endif
@implementation NSView
#include "ViewContent.inc"
@end
@implementation NSWindow
+ (BOOL)ak_hasExited:(NSWindow *)window { return window && window->_processExited; }
- (void)ak_applyWindowAppearance {}
- (void)ak_hostBoundsChanged:(CGRect)bounds {
    ++_attachments;
    _contentView.frame = bounds;
}
#include "WindowContent.inc"
#include "WindowEvents.inc"
@end

static BOOL consumed;
#define AKWindowInputDiagnostics() NO
#define DeckObserveInput(e) ((void)0)
#define AKEventMonitorRun(e, t) (consumed ? nil : (e))
@implementation NSApplication
- (instancetype)init {
    if ((self = [super init])) { _queue = [NSMutableArray new]; _inRun = YES; }
    return self;
}
#include "ApplicationEvents.inc"
@end

// On macOS the setter runs during super.init, including for deferred windows.
static unsigned initMode;
@interface GuestWindow : NSWindow
@property BOOL ready;
@property unsigned assignments, beforeReady;
@end
@implementation GuestWindow
- (instancetype)initWithContentRect:(NSRect)r styleMask:(NSUInteger)m backing:(NSUInteger)b defer:(BOOL)d {
    self = [super initWithContentRect:r styleMask:m backing:b defer:d];
    if (self) _ready = YES;
    return self;
}
- (void)setContentView:(NSView *)content {
    ++_assignments;
    if (!_ready) {
        ++_beforeReady;
        if (initMode == 1) return;
        if (initMode == 2) content = [[NSView alloc] initWithFrame:CGRectZero];
    }
    [super setContentView:content];
    if (initMode == 3 && _assignments == 1) self.contentView = [[NSView alloc] initWithFrame:CGRectZero];
}
- (void)retire { _processExited = YES; }
@end

static void check(BOOL defer, BOOL attachFirst, NSUInteger style) {
    @autoreleasepool {
        NSRect rect = NSMakeRect(14, 24, 512, 364);
        GuestWindow *window = [[GuestWindow alloc] initWithContentRect:rect styleMask:style
                                                            backing:2 defer:defer screen:nil];
        NSView *root = window.contentView;
        assert(root && root.window == window && root.nextResponder == window);
        assert(window.firstResponder == window && window.assignments == 1 && window.beforeReady == 1);
        assert(CGRectEqualToRect(root.frame, (CGRect){CGPointZero, rect.size}));
        assert(CGRectEqualToRect(root.bounds, root.frame));
        assert(!root.layer && !root.wantsLayer && !window.attachments);
        FixtureHost *host = [FixtureHost new];
        host.layer = [CALayer layer];
        host.bounds = root.bounds;
        if (attachFirst) [window attachHost:host];
        NSView *game = [[NSView alloc] initWithFrame:root.bounds];
        [root addSubview:game];
        assert(game.window == window && game.superview == root && game.nextResponder == root);
        assert(game.layer && game.layer.superlayer == root.layer);
        if (!attachFirst) [window attachHost:host];
        assert(window.attachments == 1 && root.layer.superlayer == host.layer);
        NSView *replacement = [[NSView alloc] initWithFrame:CGRectZero];
        window.contentView = replacement;
        assert(window.assignments == 2 && replacement.window == window);
        assert(replacement.nextResponder == window && window.firstResponder == replacement);
        assert(!root.window && !game.window && !root.nextResponder && !root.layer.superlayer);
        assert(CGRectEqualToRect(replacement.frame, host.bounds));
        assert(window.attachments == 2 && replacement.layer.superlayer == host.layer);
        window.contentView = nil;
        assert(!window.contentView && !replacement.window && !replacement.layer.superlayer);
        assert(!replacement.nextResponder && window.firstResponder == window);
        assert(window.attachments == 2 && !host.layer.sublayers.count);
    }
}

static char moves[64];
static unsigned count;
@interface TrackedView : NSView
@property char name;
@property NSRect atAttachment;
@end
@implementation TrackedView
- (BOOL)acceptsFirstResponder { return YES; }
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    assert(count + 1 < sizeof(moves));
    moves[count++] = self.window ? _name : (char)(_name + ('a' - 'A'));
    if (self.window.contentView == self) _atAttachment = self.frame;
}
@end

static void expect(const char *order) {
    moves[count] = 0;
    assert(!strcmp(moves, order));
    count = 0;
}

static GuestWindow *makeWindow(void) {
    return [[GuestWindow alloc] initWithContentRect:NSMakeRect(12, 18, 410, 310) styleMask:0 backing:2 defer:YES];
}

@interface SizeView : NSView
@property CGSize workerSize;
@property NSView *replacement;
@end
@implementation SizeView
- (void)setFrameSize:(NSSize)size {
    if (!NSThread.isMainThread) { self.workerSize = size; return; }
    [super setFrameSize:size];
    if (_replacement) self.window.contentView = _replacement;
}
@end

static void checkContentSize(void) {
    GuestWindow *w = makeWindow();
    CGRect area = CGRectMake(0, 0, 1024, 768), large = CGRectMake(0, 0, 2048, 1536);
    SizeView *root = [[SizeView alloc] initWithFrame:CGRectZero];
    w.contentView = root;
    [w setContentSize:large.size];
    assert(CGSizeEqualToSize(w.frame.size, large.size) && CGRectEqualToRect(root.frame, large));

    FixtureHost *host = [FixtureHost new];
    host.layer = [CALayer layer];
    [w attachHost:host];
    [w setContentSize:area.size];
    assert(CGRectEqualToRect(root.frame, area));
    host.bounds = host.layer.frame = area;
    [w setFrame:large display:NO];
    assert(CGRectEqualToRect(w.frame, area) && CGRectEqualToRect(root.frame, area));

    NSView *game = [[NSView alloc] initWithFrame:area];
    game.layer = [CAMetalLayer layer];
    [root addSubview:game];
    NSUInteger layouts = w.attachments;
    [w setContentSize:large.size];
    assert(CGRectEqualToRect(root.frame, w.frame));
    assert(game.layer.superlayer == root.layer && root.layer.superlayer == host.layer);
    assert(CGRectEqualToRect([game.layer convertRect:game.layer.bounds toLayer:host.layer], area));
    // A content request must not re-enter the host's resize and scale callbacks.
    [w setContentSize:CGSizeMake(640, 360)];
    assert(w.attachments == layouts && CGRectEqualToRect(root.frame, area));
    [w setContentSize:CGSizeZero];
    assert(CGSizeEqualToSize(root.frame.size, CGSizeZero));

    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        [w setContentSize:large.size];
        dispatch_semaphore_signal(done);
    });
    assert(!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)));
    assert(CGSizeEqualToSize(root.workerSize, large.size));

    // A subclass may change the root before the setter returns.
    root.replacement = [[NSView alloc] initWithFrame:CGRectZero];
    [w setContentSize:large.size];
    assert(w.contentView == root.replacement && !root.window && CGRectEqualToRect(w.contentView.frame, area));
    w.contentView = nil;
    [w setContentSize:large.size];
    assert(!w.contentView && !host.layer.sublayers.count);
    w.contentView = root.replacement;
    [w retire];
    [w setContentSize:CGSizeZero];
    assert(CGRectEqualToRect(w.contentView.frame, area));
}

static void checkMoves(void) {
    CGRect bounds = CGRectMake(0, 0, 410, 310);
    for (initMode = 1; initMode <= 3; ++initMode) {
        GuestWindow *w = makeWindow();
        assert(w.beforeReady == (initMode == 3 ? 2 : 1));
        if (initMode == 1) assert(!w.contentView);
        else assert(w.contentView.window == w && CGRectEqualToRect(w.contentView.frame, bounds));
    }
    initMode = 0;
    GuestWindow *w = makeWindow(), *other = makeWindow();
    TrackedView *a = [[TrackedView alloc] initWithFrame:CGRectZero];
    TrackedView *b = [[TrackedView alloc] initWithFrame:CGRectZero];
    TrackedView *c = [[TrackedView alloc] initWithFrame:CGRectZero];
    a.name = 'A'; b.name = 'B'; c.name = 'C';
    w.contentView = a;
    [a addSubview:c];
    expect("AC");
    assert(CGRectEqualToRect(a.atAttachment, bounds) && [w makeFirstResponder:c]);
    w.contentView = a;
    expect("");
    assert(w.firstResponder == c && c.nextResponder == a);
    w.contentView = b;
    expect("caB");
    assert(!c.window && c.superview == a && w.firstResponder == b);
    [b addSubview:c];
    w.contentView = c;
    expect("CcbC");
    assert(c.window == w && !c.superview && c.nextResponder == w && !b.subviews.count);
    [c removeFromSuperview];
    [c removeFromSuperview];
    expect("c");
    assert(!w.contentView && !c.nextResponder && !c.layer.superlayer && w.firstResponder == w);

    w.contentView = a;
    [a addSubview:b];
    [b addSubview:c];
    [a addSubview:c positioned:-1 relativeTo:b];
    [a addSubview:c positioned:1 relativeTo:b];
    expect("ABCC");
    assert(a.subviews.lastObject == c && a.layer.sublayers.lastObject == c.layer);
    assert([w makeFirstResponder:c]);
    __weak NSView *old = other.contentView;
    @autoreleasepool {
        [other.contentView addSubview:c];
        assert(w.firstResponder == a && c.window == other);
        other.contentView = a;
    }
    expect("CcBA");
    assert(!old && !c.nextResponder && !w.contentView && a.window == other && b.window == other);
    [w setContentView:c];
    [c addSubview:a];
    expect("CBA");
    assert(!other.contentView && a.superview == c && b.window == w);
    [a removeFromSuperview];
    [a removeFromSuperview];
    expect("ba");
    assert(!a.superview && !a.nextResponder && !a.window && !b.window);
    other.contentView = a;
    expect("BA");
    [other retire];
    other.contentView = nil;
    [b removeFromSuperview];
    [c addSubview:b];
    w.contentView = a;
    expect("");
    assert(other.contentView == a && b.superview == a && w.contentView == c);
}

// The first child's callback can synchronously move the entire tree.
@interface MovingChild : NSView
@property(nonatomic, copy) void (^attached)(NSWindow *);
@end
@implementation MovingChild
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.window || !_attached) return;
    void (^callback)(NSWindow *) = _attached;
    _attached = nil;
    callback(self.window);
}
@end

static void checkNestedMove(void) {
    for (unsigned mode = 0; mode < 3; ++mode) {
        NSWindow *window = makeWindow(), *other = makeWindow();
        NSView *root = [[NSView alloc] initWithFrame:CGRectZero];
        NSView *replacement = [[NSView alloc] initWithFrame:CGRectZero];
        MovingChild *first = [[MovingChild alloc] initWithFrame:CGRectZero];
        NSView *sibling = [[NSView alloc] initWithFrame:CGRectZero];
        [root addSubview:first];
        [root addSubview:sibling];
        first.attached = ^(NSWindow *parent) {
            if (mode == 0) parent.contentView = replacement;
            else if (mode == 1) [root removeFromSuperview];
            else other.contentView = root;
        };
        window.contentView = root;
        assert(!first.attached && window.contentView == (mode == 0 ? replacement : nil));
        assert(root.window == (mode == 2 ? other : nil));
        assert(first.superview == root && sibling.superview == root);
        assert(first.window == root.window && sibling.window == root.window);
    }
}

#ifdef TEST_CONTENT_EVENTS
@interface GameInput : NSView
@property unsigned down, up, drag, move, key, right, other, scroll;
@property CGPoint position;
@property BOOL removeOnDown;
@end
@implementation GameInput
- (BOOL)acceptsFirstResponder { return YES; }
- (void)keyDown:(NSEvent *)e { (void)e; ++_key; }
- (void)mouseMoved:(NSEvent *)e { (void)e; ++_move; }
- (void)mouseDown:(NSEvent *)e {
    ++_down;
    _position = DeckConvertPoint(e.locationInWindow, nil, self);
    if (self.removeOnDown) [self removeFromSuperview];
}
- (void)mouseUp:(NSEvent *)e { (void)e; ++_up; }
- (void)mouseDragged:(NSEvent *)e { (void)e; ++_drag; }
- (void)rightMouseDown:(NSEvent *)e { (void)e; ++_right; }
- (void)rightMouseDragged:(NSEvent *)e { (void)e; ++_right; }
- (void)rightMouseUp:(NSEvent *)e { (void)e; ++_right; }
- (void)otherMouseDown:(NSEvent *)e { (void)e; ++_other; }
- (void)otherMouseDragged:(NSEvent *)e { (void)e; ++_other; }
- (void)otherMouseUp:(NSEvent *)e { (void)e; ++_other; }
- (void)scrollWheel:(NSEvent *)e { (void)e; ++_scroll; }
@end

static void post(NSWindow *window, NSEventType type, CGPoint point) {
    NSEvent *event = [NSEvent new];
    event.type = type;
    event.window = window;
    event.locationInWindow = point;
    [NSApp postEvent:event atStart:NO];
}

static void checkPointers(void) {
    NSApp = [NSApplication new];
    GuestWindow *w = makeWindow(), *second = makeWindow();
    NSApp.keyWindow = w;
    w.acceptsMouseMovedEvents = YES;
    NSView *container = [[NSView alloc] initWithFrame:NSMakeRect(50, 20, 340, 260)];
    GameInput *back = [[GameInput alloc] initWithFrame:NSMakeRect(20, 30, 240, 150)];
    GameInput *front = [[GameInput alloc] initWithFrame:NSMakeRect(140, 80, 180, 140)];
    back.flipped = YES;
    [container addSubview:back];
    [container addSubview:front];
    [w.contentView addSubview:container];
    CGPoint left = CGPointMake(80, 130), both = CGPointMake(210, 160), outside = CGPointMake(390, 280);
    assert([w makeFirstResponder:back]);
    post(w, NSEventTypeMouseMoved, both);
    post(w, NSEventTypeLeftMouseDown, left);
    assert(back.down == 1 && back.move == 1 && CGPointEqualToPoint(back.position, CGPointMake(10, 70)));
    post(w, NSEventTypeRightMouseDown, both);
    post(w, NSEventTypeOtherMouseDown, left);
    post(w, NSEventTypeLeftMouseDragged, both);
    post(w, NSEventTypeRightMouseDragged, left);
    post(w, NSEventTypeOtherMouseDragged, both);
    post(w, NSEventTypeLeftMouseUp, outside);
    post(w, NSEventTypeRightMouseUp, outside);
    post(w, NSEventTypeOtherMouseUp, outside);
    assert(back.up == 1 && back.drag == 1 && !front.up && !front.drag);
    assert(front.right == 3 && back.other == 3 && !back.right && !front.other);
    post(w, NSEventTypeLeftMouseDown, both);
    post(w, NSEventTypeLeftMouseUp, both);
    post(w, NSEventTypeScrollWheel, both);
    post(w, NSEventTypeKeyDown, both);
    assert(front.down == 1 && front.up == 1 && front.scroll == 1);
    assert(w.firstResponder == back && back.key == 1 && !front.key && !front.move);
    assert([w makeFirstResponder:nil]);
    post(w, NSEventTypeMouseMoved, both);
    assert(front.move == 1);
    front.hidden = YES;
    post(w, NSEventTypeLeftMouseDown, both);
    post(w, NSEventTypeLeftMouseUp, both);
    assert(back.down == 2 && back.up == 2);
    front.hidden = NO;
    NSView *glass = [[NSView alloc] initWithFrame:container.bounds];
    glass.alphaValue = 0;
    [container addSubview:glass];
    post(w, NSEventTypeLeftMouseDown, both);
    post(w, NSEventTypeLeftMouseUp, both);
    [glass removeFromSuperview];
    assert(back.down == 2 && back.up == 2 && front.down == 1 && front.up == 1);
    consumed = YES;
    post(w, NSEventTypeLeftMouseDown, both);
    consumed = NO;
    post(w, NSEventTypeLeftMouseUp, both);
    assert(front.down == 1 && front.up == 1);
    front.removeOnDown = YES;
    post(w, NSEventTypeLeftMouseDown, both);
    assert(!front.window && front.down == 2);
    [container addSubview:front];
    post(w, NSEventTypeLeftMouseUp, both);
    assert(front.up == 1 && back.up == 2);
    front.removeOnDown = NO;
    post(w, NSEventTypeLeftMouseDown, left);
    NSApp.modalWindow = second;
    post(w, NSEventTypeLeftMouseDragged, both);
    NSApp.modalWindow = nil;
    post(w, NSEventTypeLeftMouseUp, left);
    assert(back.down == 3 && back.up == 2 && back.drag == 1);
    NSApp.modalWindow = w;
    post(w, NSEventTypeLeftMouseDown, both);
    post(w, NSEventTypeLeftMouseUp, outside);
    assert(front.down == 3 && front.up == 1);
    NSApp.modalWindow = nil;
    post(w, NSEventTypeLeftMouseDown, both);
    GameInput *explicitRoot = [[GameInput alloc] initWithFrame:CGRectZero];
    w.contentView = explicitRoot;
    post(w, NSEventTypeLeftMouseUp, both);
    assert(front.down == 4 && front.up == 1 && !explicitRoot.up);
    [explicitRoot addSubview:container];
    post(w, NSEventTypeLeftMouseDown, both);
    post(w, NSEventTypeLeftMouseUp, both);
    assert(explicitRoot.down == 1 && explicitRoot.up == 1 && front.down == 4);
    [second.contentView addSubview:container];
    NSApp.keyWindow = second;
    post(nil, NSEventTypeLeftMouseDown, left);
    [second retire];
    post(second, NSEventTypeLeftMouseUp, left);
    assert(back.down == 4 && back.up == 2);
    NSApp = nil;
    puts("PASS: nested window input, drag ownership, reattachment, modal, explicit root and retirement");
}
#endif

int main(void) {
    for (unsigned flags = 0; flags < 8; ++flags) check(flags & 1, !!(flags & 2), flags >> 2);
    @autoreleasepool { checkMoves(); checkNestedMove(); checkContentSize(); }
#ifdef TEST_CONTENT_EVENTS
    @autoreleasepool { checkPointers(); }
#endif
    puts("PASS: window initialization, layer attachment, content moves, responder and retirement");
}
