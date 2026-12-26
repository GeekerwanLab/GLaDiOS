// SPDX-License-Identifier: GPL-3.0-only
// Linked into NativeGuest.m in the device product only. Resolve these
// symbols only for the verified Hades II build, inside the guest loader.
#include "DeckSDL.inc"
#include "DeckHadesMetal.inc"

extern bool DeckIsHades(void);

// The desktop display probe expects a readable stream even if the shell
// cannot find system_profiler. Return EOF and an unsuccessful exit status.
// Never spawn a child, inspect the command or expose a shell.
static FILE *DeckDesktopProbe(const char *command, const char *mode) {
    char flags[8];
    mode = gsv_string(mode, flags, sizeof flags);
    if (!command || !mode || strcmp(mode, "r")) {
        errno = ENOSYS;
        return NULL;
    }
    int fd[2];
    if (pipe(fd)) return NULL;
    close(fd[1]);
    FILE *file = fdopen(fd[0], "r");
    if (!file) close(fd[0]);
    return file;
}
static int DeckProbeStatus(FILE *file) {
    if (!file) {
        errno = EINVAL;
        return -1;
    }
    return fclose(file) ? -1 : 127 << 8;
}

static void *DeckHadesImport(const char *name) {
    if (!strcmp(name, "popen")) return (void *)&DeckDesktopProbe;
    if (!strcmp(name, "pclose")) return (void *)&DeckProbeStatus;
    if (!strcmp(name, "dispatch_data_create")) return (void *)&DeckShaderData;
    return NULL;
}

// Match the single virtual display that the window adapter exposes.
static CFDictionaryRef DeckHadesDisplayInfo(mach_port_t port, uint32_t options) {
    NSDictionary *names = @{@"en_US": @"GLaDiOS", @"en": @"GLaDiOS", @"zh_CN": @"GLaDiOS"};
    return CFBridgingRetain(@{@"DisplayProductName": names});
}
static int32_t DeckHadesDisplayParameter(mach_port_t port, uint32_t options, CFStringRef key, float *value) {
    return (int32_t)0xe00002c7u; // kIOReturnUnsupported
}

@protocol DeckImageDrawing
- (CGImageRef)CGImageForProposedRect:(CGRect *)rect context:(id)context hints:(NSDictionary *)hints;
@end
__attribute__((swiftcall)) const void *DeckHadesCopyCGImage(const void *object) {
    id image = (__bridge id)object;
    if (![image respondsToSelector:@selector(CGImageForProposedRect:context:hints:)]) return NULL;
    CGImageRef cg = [(id<DeckImageDrawing>)image CGImageForProposedRect:NULL context:nil hints:nil];
    return cg ? CGImageRetain(cg) : NULL;
}
extern void DeckHadesImage(void);

static void *DeckHadesAPI(const char *name) {
    void *sdl = DeckSDLAPI(name);
    if (sdl) return sdl;
    if (!strcmp(name, "IODisplayCreateInfoDictionary")) return (void *)&DeckHadesDisplayInfo;
    if (!strcmp(name, "IODisplayGetFloatParameter")) return (void *)&DeckHadesDisplayParameter;
    // SwiftUI uses distinct type descriptors for its AppKit and UIKit
    // hosts. Only the two imported operations have equivalent signatures.
    if (!strcmp(name, "$s7SwiftUI5ImageV02nsC0ACSo7NSImageC_tcfC")) return (void *)&DeckHadesImage;
    if (!strcmp(name, "$s7SwiftUI19NSHostingControllerCMn"))
        return dlsym(RTLD_DEFAULT, "$s7SwiftUI19UIHostingControllerCMn");
    if (!strcmp(name, "$s7SwiftUI19NSHostingControllerC8rootViewACyxGx_tcfc"))
        return dlsym(RTLD_DEFAULT, "$s7SwiftUI19UIHostingControllerC8rootViewACyxGx_tcfc");

    static double appKitVersion = 2113.0;
    if (!strcmp(name, "NSAppKitVersionNumber")) return &appKitVersion;
    if (!strcmp(name, "NSModalPanelRunLoopMode")) return (void *)&NSDefaultRunLoopMode;
#define DECK_NAME(symbol) if (!strcmp(name, #symbol)) { static NSString *const value = @#symbol; return (void *)&value; }
    DECK_NAME(NSFilenamesPboardType);
    DECK_NAME(NSBackingPropertyOldScaleFactorKey);
    DECK_NAME(NSApplicationWillResignActiveNotification);
    DECK_NAME(NSApplicationWillTerminateNotification);
    DECK_NAME(NSWindowDidBecomeMainNotification);
    DECK_NAME(NSWindowDidChangeBackingPropertiesNotification);
    DECK_NAME(NSWindowDidChangeScreenNotification);
    DECK_NAME(NSWindowDidChangeScreenProfileNotification);
    DECK_NAME(NSWindowDidDeminiaturizeNotification);
    DECK_NAME(NSWindowDidEndLiveResizeNotification);
    DECK_NAME(NSWindowDidExposeNotification);
    DECK_NAME(NSWindowDidMiniaturizeNotification);
    DECK_NAME(NSWindowDidMoveNotification);
    DECK_NAME(NSWindowDidResignMainNotification);
    DECK_NAME(NSWindowWillStartLiveResizeNotification);
    DECK_NAME(NSWorkspaceDidActivateApplicationNotification);
    DECK_NAME(NSWorkspaceDidDeactivateApplicationNotification);
#undef DECK_NAME
    return NULL;
}
