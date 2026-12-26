// SPDX-License-Identifier: GPL-3.0-only
// Hades II loads its desktop SDL2 even when the renderer uses Metal.
// The iOS window does not own the display or a desktop OpenGL context.
#import <CoreVideo/CVReturn.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

@interface DeckSDLNoGLContext : NSObject
@end
@implementation DeckSDLNoGLContext
+ (id)currentContext { return nil; }
+ (void)clearCurrentContext {}
- (id)initWithFormat:(id)format shareContext:(id)other { return nil; }
@end

@interface DeckSDLNoGLFormat : NSObject
@end
@implementation DeckSDLNoGLFormat
- (id)initWithAttributes:(const uint32_t *)attributes { return nil; }
@end

@interface DeckSDLApp : NSObject
@end
@implementation DeckSDLApp
+ (instancetype)currentApplication { return [self new]; }
- (pid_t)processIdentifier { return getpid(); }
- (BOOL)isActive { return UIApplication.sharedApplication.applicationState == UIApplicationStateActive; }
@end

@interface DeckNoAppleEvents : NSObject
@end
@implementation DeckNoAppleEvents
+ (id)sharedAppleEventManager { return nil; }
@end

@interface DeckColorSpace : NSObject
@end
@implementation DeckColorSpace {
    CGColorSpaceRef _space;
}
+ (instancetype)sRGBColorSpace {
    DeckColorSpace *color = [self new];
    color->_space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    return color;
}
+ (instancetype)deviceRGBColorSpace { return [self sRGBColorSpace]; }
+ (instancetype)genericRGBColorSpace { return [self sRGBColorSpace]; }
- (CGColorSpaceRef)CGColorSpace { return _space; }
- (NSData *)ICCProfileData { return _space ? CFBridgingRelease(CGColorSpaceCopyICCData(_space)) : nil; }
- (void)dealloc { if (_space) CGColorSpaceRelease(_space); }
@end

static int32_t DeckDisplayOwnership(uint32_t display) { return 1004; } // kCGErrorCannotComplete
static CVReturn DeckNoActiveGLLink(CFTypeRef *out) {
    if (!out) return kCVReturnInvalidArgument;
    *out = NULL;
    return kCVReturnInvalidDisplay;
}
static CVReturn DeckNoLink(CFTypeRef ref) { return kCVReturnInvalidArgument; }
static CVReturn DeckNoGLScreen(CFTypeRef ref, void *context, void *format) { return kCVReturnInvalidDisplay; }
static CVReturn DeckNoLinkCallback(CFTypeRef ref, void *fn, void *ctx) { return kCVReturnInvalidArgument; }
static int32_t DeckExternalLaunch(CFURLRef url, CFURLRef *out) {
    if (out) *out = NULL;
    return -4; // unimpErr
}

// The macOS ForceFeedback API reports HRESULT. Match its ARM64 parameter
// and return types so SDL can fall back to ordinary controller input.
static const int32_t DeckNoForce = (int32_t)0x80004001u; // FFERR_UNSUPPORTED
static int32_t DeckFFProbe(mach_port_t port) { return DeckNoForce; }
static int32_t DeckFFCreate(mach_port_t port, void **device) {
    if (device) *device = NULL;
    return DeckNoForce;
}
static int32_t DeckFFEffect(void *device, CFUUIDRef type, void *definition, void **effect) {
    if (effect) *effect = NULL;
    return DeckNoForce;
}
static int32_t DeckFFObject(void *object) { return DeckNoForce; }
static int32_t DeckFFPair(void *object, void *value) { return DeckNoForce; }
static int32_t DeckFFCommand(void *device, uint32_t flags) { return DeckNoForce; }
static int32_t DeckFFGet(void *device, uint32_t key, void *value, size_t size) { return DeckNoForce; }
static int32_t DeckFFSet(void *device, uint32_t key, void *value) { return DeckNoForce; }
static int32_t DeckFFParameters(void *effect, void *parameters, uint32_t flags) { return DeckNoForce; }
static int32_t DeckFFStart(void *effect, uint32_t count, uint32_t flags) { return DeckNoForce; }

static void *DeckSDLAPI(const char *name) {
    if (!strcmp(name, "OBJC_METACLASS_$_NSOpenGLContext"))
        return (__bridge void *)object_getClass(DeckSDLNoGLContext.class);
#define DECK_CLASS(desktop, ios) if (!strcmp(name, "OBJC_CLASS_$_" #desktop)) return (__bridge void *)ios.class
    DECK_CLASS(NSOpenGLContext, DeckSDLNoGLContext);
    DECK_CLASS(NSOpenGLPixelFormat, DeckSDLNoGLFormat);
    DECK_CLASS(NSRunningApplication, DeckSDLApp);
    DECK_CLASS(NSFont, UIFont);
    DECK_CLASS(NSAppleEventManager, DeckNoAppleEvents);
    DECK_CLASS(NSColorSpace, DeckColorSpace);
#undef DECK_CLASS
#define DECK_SDL(key, implementation) if (!strcmp(name, #key)) return (void *)&implementation
    DECK_SDL(CGDisplayCapture, DeckDisplayOwnership);
    DECK_SDL(CGDisplayRelease, DeckDisplayOwnership);
    DECK_SDL(CVDisplayLinkCreateWithActiveCGDisplays, DeckNoActiveGLLink);
    DECK_SDL(CVDisplayLinkSetCurrentCGDisplayFromOpenGLContext, DeckNoGLScreen);
    DECK_SDL(CVDisplayLinkStart, DeckNoLink);
    DECK_SDL(CVDisplayLinkSetOutputCallback, DeckNoLinkCallback);
    DECK_SDL(LSOpenCFURLRef, DeckExternalLaunch);
    DECK_SDL(FFIsForceFeedback, DeckFFProbe);
    DECK_SDL(FFCreateDevice, DeckFFCreate);
    DECK_SDL(FFReleaseDevice, DeckFFObject);
    DECK_SDL(FFDeviceCreateEffect, DeckFFEffect);
    DECK_SDL(FFDeviceReleaseEffect, DeckFFPair);
    DECK_SDL(FFDeviceGetForceFeedbackCapabilities, DeckFFPair);
    DECK_SDL(FFDeviceGetForceFeedbackProperty, DeckFFGet);
    DECK_SDL(FFDeviceSetForceFeedbackProperty, DeckFFSet);
    DECK_SDL(FFDeviceSendForceFeedbackCommand, DeckFFCommand);
    DECK_SDL(FFEffectGetEffectStatus, DeckFFPair);
    DECK_SDL(FFEffectSetParameters, DeckFFParameters);
    DECK_SDL(FFEffectStart, DeckFFStart);
    DECK_SDL(FFEffectStop, DeckFFObject);
#undef DECK_SDL
    return NULL;
}
