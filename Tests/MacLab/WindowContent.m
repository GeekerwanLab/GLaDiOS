// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Use the real generated view and window methods with an offscreen CALayer.
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <assert.h>
#define AKLog(...) ((void)0)

@interface NSResponder : NSObject
#include "ResponderContent.inc"
- (BOOL)acceptsFirstResponder;
- (BOOL)resignFirstResponder;
- (BOOL)becomeFirstResponder;
@end
@implementation NSResponder
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)resignFirstResponder { return YES; }
- (BOOL)becomeFirstResponder { return YES; }
@end
static NSResponder *NSApp;
@class NSWindow;
@interface NSView : NSResponder {
    NSMutableArray<NSView *> *_subviews;
    NSMutableArray *_cursorRects, *_trackingAreas;
    __weak NSView *_superview;
    BOOL _autoresizesSubviews, _hidden;
}
@property(nonatomic, weak) NSWindow *window;
@property(nonatomic, strong) CALayer *layer;
@property(nonatomic) BOOL wantsLayer;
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
@property CGRect bounds;
@end
@implementation FixtureHost @end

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
- (void)ak_hostBoundsChanged:(CGRect)bounds;
- (void)ak_contentLayerChanged;
- (void)ak_attach;
+ (BOOL)ak_hasExited:(NSWindow *)window;
@end

#include "WindowRoot.inc"
#define DeckLayerFrame(view) ((view).frame)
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

int main(void) {
    for (unsigned flags = 0; flags < 8; ++flags) check(flags & 1, !!(flags & 2), flags >> 2);
    @autoreleasepool { checkMoves(); checkNestedMove(); }
    puts("PASS: window initialization, layer attachment, content moves, responder and retirement");
}
