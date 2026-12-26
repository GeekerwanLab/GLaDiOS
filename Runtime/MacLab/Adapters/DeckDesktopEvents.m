// SPDX-License-Identifier: GPL-3.0-only
// Desktop facilities used by the macOS Unity player. Scope input to events
// sent to our guest. No APIs here inspect other apps or post system events.
#import "AppKit.h"
#import "DeckLaunchEvent.h"
#import "Images.h"
#import <CoreVideo/CVBase.h>
#import <CoreVideo/CVReturn.h>
#import <mach/mach_time.h>
#import <os/lock.h>

NSString *const NSModalPanelRunLoopMode = @"NSModalPanelRunLoopMode";
NSString *const NSTextInputContextKeyboardSelectionDidChangeNotification =
    @"NSTextInputContextKeyboardSelectionDidChangeNotification";
NSString *const AVCaptureSessionPreset320x240 = @"AVCaptureSessionPreset320x240";
NSString *const AVCaptureSessionPreset960x540 = @"AVCaptureSessionPreset960x540";
const double NSAppKitVersionNumber = 2299; // macOS 13 ABI
@interface NSInputManager : NSObject @end
@implementation NSInputManager
+ (instancetype)currentInputManager { return nil; }
@end
@interface NSOpenGLContext : NSObject @end
@implementation NSOpenGLContext
+ (instancetype)currentContext { return nil; }
+ (void)clearCurrentContext {}
- (instancetype)initWithFormat:(id)fmt shareContext:(id)share {
    DeckObserveService(DeckServiceOpenGL, 1);
    return nil;
}
@end
@interface NSAppleEventManager : NSObject @end
@implementation NSAppleEventManager
+ (instancetype)sharedAppleEventManager { return nil; }
@end
@interface NSRunningApplication : NSObject @end
@implementation NSRunningApplication
+ (instancetype)currentApplication { return [self new]; }
+ (NSArray *)runningApplicationsWithBundleIdentifier:(NSString *)name { return @[]; }
- (pid_t)processIdentifier { return NSProcessInfo.processInfo.processIdentifier; }
- (BOOL)isActive { return NSApp.active; }
- (BOOL)isTerminated { return NO; }
- (BOOL)activateWithOptions:(NSUInteger)options {
    return UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
}
@end

double GetCurrentEventTime(void) { return NSProcessInfo.processInfo.systemUptime; }
int16_t UpdateSystemActivity(uint8_t kind) {
    (void)kind;
    // The enclosing GLaDiOS session keeps the display awake while playing.
    return UIApplication.sharedApplication.isIdleTimerDisabled ? 0 : -4;
}

CGError CGDisplayHideCursor(uint32_t display) {
    if (display != 1) return kCGErrorIllegalArgument;
    [NSCursor hide];
    return kCGErrorSuccess;
}
CGError CGDisplayShowCursor(uint32_t display) {
    if (display != 1) return kCGErrorIllegalArgument;
    [NSCursor unhide];
    return kCGErrorSuccess;
}
static os_unfair_lock stateLock = OS_UNFAIR_LOCK_INIT;
static bool keys[256], buttons[32];
static double dx, dy;

void DeckObserveInput(NSEvent *e) {
    static bool reported;
    bool first = false;
    os_unfair_lock_lock(&stateLock);
    if (!e) {
        memset(keys, 0, sizeof(keys));
        memset(buttons, 0, sizeof(buttons));
        dx = dy = 0;
    } else switch (e.type) {
        case NSEventTypeKeyUp: case NSEventTypeKeyDown:
            if (!reported && e.type == NSEventTypeKeyDown && !e.isARepeat && e.window) first = true;
            if (e.keyCode < 256) keys[e.keyCode] = e.type == NSEventTypeKeyDown;
            break;
        case NSEventTypeLeftMouseDown: case NSEventTypeRightMouseDown: case NSEventTypeOtherMouseDown:
            if (!reported && e.window) first = true;
            if ((NSUInteger)e.buttonNumber < 32) buttons[e.buttonNumber] = true;
            break;
        case NSEventTypeLeftMouseUp: case NSEventTypeRightMouseUp: case NSEventTypeOtherMouseUp:
            if ((NSUInteger)e.buttonNumber < 32) buttons[e.buttonNumber] = false;
            break;
        case NSEventTypeMouseMoved: case NSEventTypeLeftMouseDragged:
        case NSEventTypeRightMouseDragged: case NSEventTypeOtherMouseDragged:
            dx += e.deltaX; dy += e.deltaY; break;
        default: break;
    }
    if (first) reported = true;
    os_unfair_lock_unlock(&stateLock);
    // One presence bit per process. Do not report the key, button, cursor,
    // or any host interaction that did not reach a guest window.
    if (first) DeckObserveService(DeckServiceFirstPress, 1);
}
bool CGEventSourceKeyState(int32_t source, uint16_t key) {
    (void)source;
    os_unfair_lock_lock(&stateLock);
    bool down = key < 256 && keys[key];
    os_unfair_lock_unlock(&stateLock);
    return down;
}
bool CGEventSourceButtonState(int32_t source, uint32_t button) {
    (void)source;
    os_unfair_lock_lock(&stateLock);
    bool down = button < 32 && buttons[button];
    os_unfair_lock_unlock(&stateLock);
    return down;
}
@implementation NSEvent (DeckMouseState)
+ (NSUInteger)pressedMouseButtons {
    NSUInteger result = 0;
    os_unfair_lock_lock(&stateLock);
    for (size_t i = 0; i < 32; i++) if (buttons[i]) result |= (NSUInteger)1 << i;
    os_unfair_lock_unlock(&stateLock);
    return result;
}
@end
void CGGetLastMouseDelta(int32_t *x, int32_t *y) {
    os_unfair_lock_lock(&stateLock);
    int32_t a = lround(fmax(INT32_MIN, fmin(INT32_MAX, dx)));
    int32_t b = lround(fmax(INT32_MIN, fmin(INT32_MAX, dy)));
    if (x) { *x = a; dx -= a; }
    if (y) { *y = b; dy -= b; }
    os_unfair_lock_unlock(&stateLock);
}

// A guest sees a single GLaDiOS presentation surface. Its window is already
// sized in points of the virtual screen with no titlebar or display cutout.
@implementation NSScreen (DeckUnityScreen)
- (UIEdgeInsets)safeAreaInsets { return UIEdgeInsetsZero; }
@end
@implementation NSWindow (DeckUnityWindow)
+ (void)setAllowsAutomaticWindowTabbing:(BOOL)value { (void)value; }
+ (BOOL)allowsAutomaticWindowTabbing { return NO; }
- (void)setFrameTopLeftPoint:(NSPoint)p {
    NSRect frame = self.frame;
    frame.origin = CGPointMake(p.x, p.y - frame.size.height);
    [self setFrame:frame display:YES animate:NO];
}
- (NSRect)convertRectToBacking:(NSRect)r { return [self.screen convertRectToBacking:r]; }
- (NSRect)convertRectFromBacking:(NSRect)r { return [self.screen convertRectFromBacking:r]; }
@end
@implementation NSView (DeckUnityView)
- (void)setBoundsSize:(NSSize)size {
    NSRect bounds = self.bounds;
    bounds.size = size;
    self.bounds = bounds;
}
- (BOOL)inLiveResize { return NO; }
- (BOOL)mouse:(CGPoint)p inRect:(CGRect)r {
    return p.x >= CGRectGetMinX(r) && p.x < CGRectGetMaxX(r) &&
        (self.isFlipped ? (p.y >= CGRectGetMinY(r) && p.y < CGRectGetMaxY(r))
                        : (p.y > CGRectGetMinY(r) && p.y <= CGRectGetMaxY(r)));
}
@end

CFDictionaryRef IODisplayCreateInfoDictionary(uint32_t service, uint32_t options) {
    (void)service; (void)options;
    // There is no IOKit handle for this display. Describe only our surface.
    return CFBridgingRetain(@{@"DisplayProductName": @{@"en_US":@"GLaDiOS"}});
}
