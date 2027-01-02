// SPDX-License-Identifier: GPL-3.0-only
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// The host and the guest AppKit adapter are separate Mach-O images.
// Only send events to the view that owns this particular overlay.
NS_SWIFT_UI_ACTOR
@protocol DeckInputTarget <NSObject>
- (BOOL)deckCanRequestQuit NS_SWIFT_NAME(canRequestQuit());
- (void)deckRequestQuit NS_SWIFT_NAME(requestQuit());
- (void)deckControllerActive:(BOOL)active NS_SWIFT_NAME(setControllerActive(_:));
- (BOOL)deckCanPoint NS_SWIFT_NAME(canPoint());
- (void)touchPointAt:(CGPoint)point NS_SWIFT_NAME(point(at:));
- (void)touchKey:(unsigned short)code characters:(NSString *)characters pressed:(BOOL)down;
- (void)touchModifier:(unsigned)usage pressed:(BOOL)down;
- (void)touchButton:(unsigned)button pressed:(BOOL)down;
- (void)touchScrollBy:(CGPoint)delta NS_SWIFT_NAME(scroll(_:));
- (void)touchMoveBy:(CGPoint)delta NS_SWIFT_NAME(move(_:));
- (void)touchInsertText:(NSString *)text;
@optional
// A controller owns fingers only. A menu also owns the physical mouse.
- (void)deckPauseMouse:(BOOL)paused NS_SWIFT_NAME(setMousePaused(_:));
@end

// Presentation timestamps for the focused game layer only. A separate
// object for each window prevents late frames entering the next sample.
NS_SWIFT_UI_ACTOR
@protocol DeckMacFrameSource <NSObject>
+ (instancetype)sourceForLayer:(CALayer *)layer NS_SWIFT_NAME(source(for:));
- (NSArray<NSNumber *> *)drain;
- (void)stop;
@optional
// New hosts can sort a drained batch directly. Only use the writable
// snapshot inside the callback. Older adapters still supply drain.
- (void)drainTimes:(void (NS_NOESCAPE ^)(double *times, NSInteger count))consume;
@end

// The Metal adapter owns the presentation resources. The menu keeps the
// selected surface scoped to the visible game window, independently of FPS.
NS_SWIFT_UI_ACTOR
@protocol DeckMacSpatialSource <NSObject>
+ (nullable instancetype)sourceForLayer:(CALayer *)layer outputSize:(CGSize)size
    NS_SWIFT_NAME(source(for:output:));
// A loading pause must not permanently disable a saved request.
- (BOOL)refreshAtTime:(CFTimeInterval)now NS_SWIFT_NAME(refresh(at:));
@property(nonatomic, readonly) NSUInteger presentedFrames;
@property(nonatomic, readonly) NSInteger failure;
- (void)stop;
@end

// No input target exists before the first window. Only the loaded Mac
// application can tell whether its delegate accepts a quit request.
NS_SWIFT_UI_ACTOR
@protocol DeckWaitingApplication <NSObject>
+ (BOOL)canAskToQuit;
+ (void)askToQuit;
@end

NS_SWIFT_UI_ACTOR
@protocol DeckSessionBridge <NSObject>
@property(class, nonatomic, readonly) BOOL usesPlayerMenu;
@property(class, nonatomic, readonly) BOOL separatesTouchHover;
+ (BOOL)prepareGamepadForGame:(uint32_t)game NS_SWIFT_NAME(prepareGamepad(for:));
+ (void)runtimeIssue:(int32_t)kind code:(int32_t)code;
+ (CGSize)modeForPanel:(CGSize)panel pixelLimit:(NSInteger)limit NS_SWIFT_NAME(mode(panel:pixelLimit:));
+ (void)attachTo:(UIViewController *)parent input:(UIView<DeckInputTarget> *)view
    NS_SWIFT_NAME(attach(to:input:));
@optional
@property(class, nonatomic, readonly, nullable) UIWindowScene *deckLaunchScene;
@property(class, nonatomic, readonly) BOOL usesUnrealReads;
@property(class, nonatomic, readonly) BOOL usesLegacyGL;
@end

// Naming MetalFX here hides that framework from the guest. Keep Tolkara's
// initializer workaround scoped to Cyberpunk. GLaDiOS can still upscale the
// final surface independently of the guest's own MetalFX and input route.
static inline const char *DeckMacAdapterNames(uint32_t game, BOOL isolateControllers) {
    if (game != 1091500) return isolateControllers ? "GameController" : "";
    return isolateControllers ? "GameController:MetalFX" : "MetalFX";
}

// Both desktop mapping and the single Xbox profile isolate iOS discovery.
static inline const char *DeckMacAdapters(Class<DeckSessionBridge> host, uint32_t game) {
    return DeckMacAdapterNames(game, [host prepareGamepadForGame:game]);
}

NS_ASSUME_NONNULL_END
