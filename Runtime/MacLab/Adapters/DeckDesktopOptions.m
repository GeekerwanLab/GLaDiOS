// SPDX-License-Identifier: GPL-3.0-only
// Desktop software may import optional facilities even when it renders
// using Metal. Do not access another application's windows or devices.
#import "AppKit.h"
#import "Drawing.h"
#import <CoreGraphics/CoreGraphics.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

NSString *const kTISTypeKeyboardInputMode = @"TISTypeKeyboardInputMode";
NSString *const kCAContextCIFilterBehavior = @"kCAContextCIFilterBehavior";
NSString *const NSDeviceSize = @"NSDeviceSize";
NSString *const NSDeviceResolution = @"NSDeviceResolution";
NSString *const NSPasteboardTypeFileURL = @"public.file-url";
NSString *const NSPasteboardTypePNG = @"public.png";
NSString *const NSPasteboardTypeTIFF = @"public.tiff";
NSString *const NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification =
    @"NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification";

int32_t TransformProcessType(const void *process, uint32_t mode) {
    // There is no Mac foreground/menu-bar process model on iOS.
    return -4;
}
int32_t CGSMainConnectionID(void) { return 0; }
bool CGPreflightScreenCaptureAccess(void) { return false; }
bool CGRequestScreenCaptureAccess(void) { return false; }
CFArrayRef CGWindowListCreate(uint32_t option, uint32_t relative) {
    // CGWindowListCreate returns raw integer window IDs, not NSNumbers.
    CFMutableArrayRef ids = CFArrayCreateMutable(NULL, 0, NULL);
    if (ids && NSThread.isMainThread && AKGuestBundlePath()) {
        for (NSWindow *window in NSApp.windows.reverseObjectEnumerator) {
            if (!window.visible || ((option & 8) && window.windowNumber != relative)) continue;
            CFArrayAppendValue(ids, (const void *)(uintptr_t)window.windowNumber);
        }
    }
    return ids;
}
CGImageRef CGWindowListCreateImageFromArray(CGRect bounds, CFArrayRef windows, uint32_t options) {
    return NULL;
}

// This source describes only the keyboard and pointer state maintained
// by the guest view. No global taps or system event suppression.
CFTypeRef CGEventSourceCreate(int32_t source) {
    return CFBridgingRetain(@(source));
}
void CGEventSourceSetLocalEventsSuppressionInterval(CFTypeRef source, double seconds) {
    (void)source;
    (void)seconds;
}

// macOS Force Feedback requires an IOHID device. iOS controller vibration
// uses GameController instead. Never claim a device or effect was created.
enum { DeckFFNotImplemented = (int32_t)0x80004001 };
int32_t FFIsForceFeedback(uint32_t device) { return DeckFFNotImplemented; }
int32_t FFCreateDevice(uint32_t device, void **result) {
    if (result) *result = NULL;
    return DeckFFNotImplemented;
}
int32_t FFReleaseDevice(void *device) { return DeckFFNotImplemented; }
int32_t FFDeviceCreateEffect(void *device, CFUUIDRef kind, void *effect, void **result) {
    if (result) *result = NULL;
    return DeckFFNotImplemented;
}
int32_t FFDeviceGetForceFeedbackCapabilities(void *d, void *caps) { return DeckFFNotImplemented; }
int32_t FFDeviceGetForceFeedbackProperty(void *d, uint32_t key, void *out, size_t size) { return DeckFFNotImplemented; }
int32_t FFDeviceReleaseEffect(void *d, void *effect) { return DeckFFNotImplemented; }
int32_t FFDeviceSendForceFeedbackCommand(void *d, uint32_t flags) { return DeckFFNotImplemented; }
int32_t FFDeviceSetForceFeedbackProperty(void *d, uint32_t key, void *value) { return DeckFFNotImplemented; }
int32_t FFEffectGetEffectStatus(void *effect, uint32_t *status) {
    if (status) *status = 0;
    return DeckFFNotImplemented;
}
int32_t FFEffectSetParameters(void *effect, void *definition, uint32_t flags) { return DeckFFNotImplemented; }
int32_t FFEffectStart(void *effect, uint32_t iterations, uint32_t flags) { return DeckFFNotImplemented; }
int32_t FFEffectStop(void *effect) { return DeckFFNotImplemented; }

// Application-local desktop objects. Real user-facing import, speech and
// file selection remain unavailable unless a UIKit presenter implements them.
@interface NSAppearance : NSObject
@property (nonatomic, copy) NSString *name;
@end
@implementation NSAppearance
+ (instancetype)appearanceNamed:(NSString *)name {
    NSAppearance *a = [self new]; a.name = name; return a;
}
+ (instancetype)currentAppearance {
    return [self appearanceNamed:UITraitCollection.currentTraitCollection.userInterfaceStyle == UIUserInterfaceStyleDark
        ? @"NSAppearanceNameDarkAqua" : @"NSAppearanceNameAqua"];
}
- (void)performAsCurrentDrawingAppearance:(void (^)(void))block {
    if (!block) return;
    UIUserInterfaceStyle style = [self.name containsString:@"Dark"] ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
    [[UITraitCollection traitCollectionWithUserInterfaceStyle:style] performAsCurrentTraitCollection:block];
}
- (NSString *)bestMatchFromAppearancesWithNames:(NSArray<NSString *> *)names {
    return [names containsObject:self.name] ? self.name : names.firstObject;
}
@end
@implementation NSApplication (DeckStyle)
- (NSAppearance *)effectiveAppearance { return NSAppearance.currentAppearance; }
@end
@implementation NSWindow (DeckStyle)
- (NSAppearance *)effectiveAppearance { return NSAppearance.currentAppearance; }
@end
@interface NSColorSpace : NSObject
@property (nonatomic, readonly) CGColorSpaceRef CGColorSpace;
@end
@implementation NSColorSpace
+ (instancetype)sRGBColorSpace {
    static NSColorSpace *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [NSColorSpace new]; });
    return s;
}
+ (instancetype)genericRGBColorSpace { return self.sRGBColorSpace; }
+ (instancetype)deviceRGBColorSpace { return self.sRGBColorSpace; }
- (CGColorSpaceRef)CGColorSpace {
    static CGColorSpaceRef space;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB); });
    return space;
}
@end
@implementation NSColor (DeckSwatches)
+ (instancetype)controlAccentColor { return [self colorWithCGColor:UIColor.systemBlueColor.CGColor]; }
+ (instancetype)controlColor { return [self colorWithCGColor:UIColor.secondarySystemBackgroundColor.CGColor]; }
- (instancetype)colorUsingColorSpace:(NSColorSpace *)space {
    if (!space) return nil;
    CGColorRef rgb = CGColorCreateCopyByMatchingToColorSpace(space.CGColorSpace, kCGRenderingIntentDefault, self.CGColor, NULL);
    NSColor *color = [NSColor colorWithCGColor:rgb];
    if (rgb) CGColorRelease(rgb);
    return color;
}
@end
// This environment uses reference counting and has no desktop alert
// sound collection. Game audio is provided separately by AudioToolbox.
@interface NSGarbageCollector : NSObject @end
@implementation NSGarbageCollector
+ (id)defaultCollector { return nil; }
@end
@interface NSSound : NSObject @end
@implementation NSSound
+ (id)soundNamed:(NSString *)name { return nil; }
@end

@interface NSOpenGLView : NSView @end
@implementation NSOpenGLView
- (id)openGLContext { return nil; }
- (void)clearGLContext {}
@end
@interface CAOpenGLLayer : CALayer @end
@implementation CAOpenGLLayer
- (void *)copyCGLContextForPixelFormat:(void *)format { return NULL; }
@end
@interface NSGridView : NSView @end
@implementation NSGridView @end
@interface NSPopUpButton : NSView @end
@implementation NSPopUpButton @end
#import "DeckTextInput.inc"
@interface NSSpeechSynthesizer : NSObject @end
@implementation NSSpeechSynthesizer
+ (NSArray *)availableVoices { return @[]; }
+ (NSString *)defaultVoice { return nil; }
- (instancetype)initWithVoice:(NSString *)voice { return nil; }
- (BOOL)startSpeakingString:(NSString *)string { return NO; }
- (BOOL)isSpeaking { return NO; }
- (void)stopSpeaking {}
@end
@interface NSStatusBar : NSObject @end
@implementation NSStatusBar
+ (id)systemStatusBar { return nil; }
@end
@interface NSSavePanel : NSObject @end
@implementation NSSavePanel
+ (id)savePanel { return nil; }
@end
@interface NSOpenPanel : NSSavePanel @end
@implementation NSOpenPanel
+ (id)openPanel { return nil; }
@end

void NSBeep(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
            [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeWarning];
        }
    });
}

// Each notification is a distinct value. Keep the desktop names used by
// -[NSApplication ak_notify:sel:] and by the caller's observer table.
NSString *const NSApplicationWillResignActiveNotification = @"NSApplicationWillResignActiveNotification";
NSString *const NSViewBoundsDidChangeNotification = @"NSViewBoundsDidChangeNotification";
NSString *const NSViewFrameDidChangeNotification = @"NSViewFrameDidChangeNotification";
NSString *const NSWindowDidEndLiveResizeNotification = @"NSWindowDidEndLiveResizeNotification";
NSString *const NSWindowWillMoveNotification = @"NSWindowWillMoveNotification";
NSString *const NSWindowWillStartLiveResizeNotification = @"NSWindowWillStartLiveResizeNotification";
NSString *const NSWorkspaceActiveSpaceDidChangeNotification = @"NSWorkspaceActiveSpaceDidChangeNotification";
NSString *const NSWorkspaceSessionDidBecomeActiveNotification = @"NSWorkspaceSessionDidBecomeActiveNotification";
NSString *const NSWorkspaceSessionDidResignActiveNotification = @"NSWorkspaceSessionDidResignActiveNotification";
NSString *const NSGlyphInfoAttributeName = @"NSGlyphInfo";
NSString *const NSMarkedClauseSegmentAttributeName = @"NSMarkedClauseSegment";

#import "DeckPasteboardItem.inc"
