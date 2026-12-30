// SPDX-License-Identifier: GPL-3.0-only
// macOS-only APIs. An iOS app cannot enumerate Mac keychains or desktop
// trust settings. Report unavailability. Do not emulate successful access.
#import <syslog.h>
static OSStatus DeckUnavailableSettings(SecCertificateRef cert, uint32_t domain, CFArrayRef *out) {
    if (out) *out = NULL;
    return errSecUnimplemented;
}
static OSStatus DeckUnavailableSearch(CFTypeRef chain, uint32_t type, void *attrs, CFTypeRef *out) {
    if (out) *out = NULL;
    return errSecUnimplemented;
}
static OSStatus DeckUnavailableNext(CFTypeRef query, CFTypeRef *out) {
    if (out) *out = NULL;
    return errSecUnimplemented;
}
static OSStatus DeckUnavailableItem(CFTypeRef item, uint32_t *type, void *attrs, uint32_t *length, void **out) {
    if (length) *length = 0;
    if (out) *out = NULL;
    return errSecUnimplemented;
}
static OSStatus DeckUnavailableFree(void *attrs, void *data) { return errSecUnimplemented; }
static CFDictionaryRef DeckUnavailableCertificate(SecCertificateRef cert, CFArrayRef keys, CFErrorRef *error) {
    if (error) *error = CFErrorCreate(NULL, kCFErrorDomainOSStatus, errSecUnimplemented, NULL);
    return NULL;
}
static OSStatus DeckUnavailableData(SecCertificateRef cert, void *out) { return errSecUnimplemented; }
static OSStatus DeckUnavailableAnchors(CFArrayRef *out) {
    if (out) *out = NULL;
    return errSecUnimplemented;
}
static const CFStringRef deckIssuer = CFSTR("kSecOIDX509V1IssuerName");
static const CFStringRef deckSubject = CFSTR("kSecOIDX509V1SubjectName");
#include "DeckGLBuffer.h"
static void *DeckMapGLBuffer(uint32_t target, uint32_t access) {
    static DeckGLQuery query;
    static DeckGLMapRange map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *es = dlopen("/System/Library/Frameworks/OpenGLES.framework/OpenGLES", RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
        if (es) {
            query = (DeckGLQuery)dlsym(es, "glGetBufferParameteriv");
            map = (DeckGLMapRange)dlsym(es, "glMapBufferRange");
        }
    });
    return DeckMapBufferRange(query, map, target, access);
}

#include "DeckDisplayProfile.inc"
#include "DeckRunnerBinding.h"
static void *DeckLegacyAPI(const char *name) {
    void *device = DeckDesktopDeviceAPI(name);
    if (device) return device;
    if (!strcmp(name, "OBJC_CLASS_$_NSFont")) return (__bridge void *)NSClassFromString(@"UIFont");
    if (!strcmp(name, "glMapBuffer")) return (void *)DeckMapGLBuffer;
    if (!strcmp(name, "SecTrustCopyAnchorCertificates")) return (void *)DeckUnavailableAnchors;
    if (!strcmp(name, "syslog$DARWIN_EXTSN")) return (void *)syslog;
    if (!strcmp(name, "SecCertificateCopyValues")) return (void *)DeckUnavailableCertificate;
    if (!strcmp(name, "SecCertificateGetData")) return (void *)DeckUnavailableData;
    if (!strcmp(name, "SecTrustSettingsCopyTrustSettings")) return (void *)DeckUnavailableSettings;
    if (!strcmp(name, "SecKeychainItemCopyContent")) return (void *)DeckUnavailableItem;
    if (!strcmp(name, "SecKeychainItemFreeContent")) return (void *)DeckUnavailableFree;
    if (!strcmp(name, "SecKeychainSearchCopyNext")) return (void *)DeckUnavailableNext;
    if (!strcmp(name, "SecKeychainSearchCreateFromAttributes")) return (void *)DeckUnavailableSearch;
    if (!strcmp(name, "kSecOIDX509V1IssuerName")) return (void *)&deckIssuer;
    if (!strcmp(name, "kSecOIDX509V1SubjectName")) return (void *)&deckSubject;
    return NULL;
}
