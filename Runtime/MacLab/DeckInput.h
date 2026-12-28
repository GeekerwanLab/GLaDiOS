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
- (void)touchKey:(unsigned short)code characters:(NSString *)characters pressed:(BOOL)down;
- (void)touchModifier:(unsigned)usage pressed:(BOOL)down;
- (void)touchButton:(unsigned)button pressed:(BOOL)down;
- (void)touchScrollBy:(CGPoint)delta NS_SWIFT_NAME(scroll(_:));
- (void)touchMoveBy:(CGPoint)delta NS_SWIFT_NAME(move(_:));
- (void)touchInsertText:(NSString *)text;
@end

// Presentation timestamps for the focused game layer only. A separate
// object for each window prevents late frames entering the next sample.
NS_SWIFT_UI_ACTOR
@protocol DeckMacFrameSource <NSObject>
+ (instancetype)sourceForLayer:(CALayer *)layer NS_SWIFT_NAME(source(for:));
- (NSArray<NSNumber *> *)drain;
- (void)stop;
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
@end

// Only the keyboard/mouse route needs the adapter that hides native pads.
static inline const char *DeckMacAdapters(Class<DeckSessionBridge> host, uint32_t game) {
    return [host prepareGamepadForGame:game] ? "GameController:MetalFX" : "MetalFX";
}

NS_ASSUME_NONNULL_END
