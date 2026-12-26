// The game ships all of its own Steam and RED libraries. Link those libraries
// and all other required imports strictly. Tolkara's optional desktop stubs are
// permitted only for these UI types and pointer/display queries.
static bool DeckOptionalDesktopSymbol(const char *name) {
    static const char *const optional[] = {
        "NSBezierPath",
        "NSWorkspace",
        "OBJC_CLASS_$_NSBezierPath",
        "OBJC_CLASS_$_NSWorkspace",
        "CGEventSourceCreate",
        "CGEventSourceSetLocalEventsSuppressionInterval",
        "kCGDisplayShowDuplicateLowResolutionModes",
        "IODisplayCreateInfoDictionary",
        "IODisplayGetFloatParameter",
    };
    for (size_t i = 0; i < sizeof(optional) / sizeof(*optional); i++)
        if (!strcmp(name, optional[i])) return true;
    return false;
}

#import <Security/Security.h>

// A generic zero-returning stub would mean success for OSStatus. Never use
// one for an operation that the iOS framework cannot provide.
static OSStatus DeckIdentityUnavailable(CFTypeRef store, SecCertificateRef cert, SecIdentityRef *out) {
    if (out) *out = NULL;
    return errSecUnimplemented;
}
static OSStatus DeckImportUnavailable(CFDataRef data, CFStringRef path, uint32_t *format, uint32_t *type,
                                      uint32_t flags, const void *params, CFTypeRef store, CFArrayRef *out) {
    if (out) *out = NULL;
    return errSecUnimplemented;
}
static CFStringRef DeckCertificateDescription(CFAllocatorRef allocator, SecCertificateRef cert,
                                              CFErrorRef *error) {
    if (error) *error = NULL;
    return cert ? SecCertificateCopySubjectSummary(cert) : NULL;
}

#if IDECK_RELEASE
#include "DeckHades.inc"
#include "DeckLegacy.inc"
#endif

static void *DeckDesktopFallback(const char *name) {
#if IDECK_RELEASE
    if ([native_profile_identifier isEqualToString:@"steam-macos"]) {
        void *binding = DeckLegacyAPI(name);
        if (binding) return binding;
    }
    if (DeckIsHades()) {
        void *binding = DeckHadesAPI(name);
        if (binding) return binding;
    }
#endif
    if (!strcmp(name, "SecIdentityCreateWithCertificate")) return (void *)DeckIdentityUnavailable;
    if (!strcmp(name, "SecItemImport")) return (void *)DeckImportUnavailable;
    if (!strcmp(name, "SecCertificateCopyLongDescription")) return (void *)DeckCertificateDescription;
    return NULL;
}
