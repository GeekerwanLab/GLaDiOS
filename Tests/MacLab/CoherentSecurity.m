// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import <Foundation/Foundation.h>
#import <Security/SecAsn1Coder.h>
#import <Security/cssmerr.h>
#include <assert.h>
#include "DeckControl.inc"

static const char *module = "/fixture/Game.app/Contents/MacOS/libCoherentGTCore.dylib";
static const char *security = "/System/Library/Frameworks/Security.framework/Versions/A/Security";

// Exercise the same final lookup as the generated loader. Keep host symbols,
// optional imports and libraries with unrelated install names unchanged.
static void *lookup(const char *path, const char *library, const char *name, int ordinal,
                    BOOL weak, void *host, BOOL absent, void *pointer, NSString *native_profile_identifier) {
    struct Image { const char *dylibs[1]; } image = {{library}};
    struct Binder { const char *path; struct Image *image; } input = {path, &image}, *binder = &input;
    bool named = ordinal == 1;
#include "CoherentLookup.inc"
    return pointer;
}

static void imports(void) {
    int token;
    void *host = &token;
    const char *name = "CSSM_CSP_CreateSignatureContext";
    assert(lookup(module, security, name, 1, NO, host, NO, NULL, @"steam-macos") == DeckSignatureContext);
    assert(lookup(module, security, name, 1, NO, host, NO, host, @"steam-macos") == host);
    assert(!lookup(module, security, name, 1, YES, host, NO, NULL, @"steam-macos"));
    assert(!lookup(module, security, name, 1, NO, host, YES, NULL, @"steam-macos"));
    assert(!lookup(module, security, name, 1, NO, NULL, NO, NULL, @"steam-macos"));
    assert(!lookup(module, security, name, -2, NO, host, NO, NULL, @"steam-macos"));
    assert(!lookup(module, security, name, 1, NO, host, NO, NULL, @"other"));
    assert(!DeckCoherentSecurity(NULL, security, name));
    assert(!DeckCoherentSecurity("/Other.dylib", security, name));
    assert(!DeckCoherentSecurity("/mylibCoherentGTCore.dylib", security, name));
    assert(!DeckCoherentSecurity(module, "@rpath/Security.framework/Security", name));
    assert(!DeckCoherentSecurity(module, security, "CSSM_Unknown"));
    assert(!DeckCoherentSecurity(module, security, "SecTrustEvaluateWithError"));
    assert(DeckCoherentSecurity(module, "/System/Library/Frameworks/Security.framework/Security",
                               "CSSM_SignData") == DeckSignData);
}

#define ENTRY(name, function) ((__typeof__(&function))DeckCoherentSecurity(module, security, #name))
static void unavailable(void) {
    _Static_assert((int)DeckCSSMUnavailable == (int)CSSMERR_CSSM_FUNCTION_NOT_IMPLEMENTED, "CSSM status");
    _Static_assert((int)DeckCSPUnavailable == (int)CSSMERR_CSP_FUNCTION_NOT_IMPLEMENTED, "CSP status");
    uint64_t context = 42;
    uintptr_t provider = 42;
    int marker = 42;
    const void *record = &marker;
    CFTypeRef app = kCFBooleanTrue;
    CFArrayRef list = (CFArrayRef)&marker;
    SecKeyRef first = (SecKeyRef)&marker, second = first;
    assert(ENTRY(CSSM_CSP_CreateSignatureContext, DeckSignatureContext)(0, 0, NULL, NULL, &context)
           == DeckCSPUnavailable && !context);
    assert(ENTRY(CSSM_GetAPIMemoryFunctions, DeckModuleMemory)(0, &marker) == DeckCSSMUnavailable);
    assert(ENTRY(CSSM_SignData, DeckSignData)(0, NULL, 0, 0, &marker) == DeckCSPUnavailable);
    assert(ENTRY(CSSM_UpdateContextAttributes, DeckContextAttributes)(0, 0, NULL) == DeckCSSMUnavailable);
    assert(ENTRY(CSSM_WrapKey, DeckWrapKey)(0, NULL, NULL, NULL, &marker) == DeckCSPUnavailable);
    assert(marker == 42);
    assert(ENTRY(SecKeyCreatePair, DeckCreatePair)(NULL, 0, 0, 0, 0, 0, 0, 0, NULL, &first, &second)
           == errSecUnimplemented && !first && !second);
    assert(ENTRY(SecAccessCopySelectedACLList, DeckAccessList)(NULL, 0, &list) == errSecUnimplemented && !list);
    assert(ENTRY(SecTrustedApplicationCreateFromPath, DeckTrustedApplication)(NULL, &app)
           == errSecUnimplemented && !app);
    assert(ENTRY(SecKeyGetCSPHandle, DeckKeyProvider)(NULL, &provider) == errSecUnimplemented && !provider);
    assert(ENTRY(SecKeyGetCSSMKey, DeckKeyRecord)(NULL, &record) == errSecUnimplemented && !record);
    record = &marker;
    assert(ENTRY(SecKeyGetCredentials, DeckKeyCredentials)(NULL, 0, 0, &record) == errSecUnimplemented && !record);
    assert(DeckCreatePair(NULL, 0, 0, 0, 0, 0, 0, 0, NULL, NULL, NULL) == errSecUnimplemented);
}

// Round-trip synthetic ASN.1 records with the platform's desktop codec.
// Both a sequence with optional parameters and an embedded one without.
static void templates(void) {
    _Static_assert(sizeof(DeckASNTemplate) == sizeof(SecAsn1Template), "template ABI");
    _Static_assert(sizeof(DeckASNPublicInfo) == sizeof(SecAsn1PubKeyInfo), "record ABI");
    const SecAsn1Template *alg = DeckCoherentSecurity(module, security, "kSecAsn1AlgorithmIDTemplate");
    const SecAsn1Template *info = DeckCoherentSecurity(module, security, "kSecAsn1SubjectPublicKeyInfoTemplate");
    assert(alg && info && alg != info);
    SecAsn1CoderRef coder = NULL;
    assert(!SecAsn1CoderCreate(&coder) && coder);
    const uint8_t full[] = {0x30, 6, 6, 2, 42, 3, 5, 0};
    const uint8_t nested[] = {0x30, 10, 0x30, 4, 6, 2, 42, 3, 3, 2, 0, 17};
    SecAsn1AlgId a = {0};
    SecAsn1PubKeyInfo b = {0};
    SecAsn1Item result = {0};
    assert(!SecAsn1Decode(coder, full, sizeof full, alg, &a));
    assert(a.algorithm.Length == 2 && a.parameters.Length == 2 && a.parameters.Data[0] == 5);
    assert(!SecAsn1EncodeItem(coder, &a, alg, &result));
    assert(result.Length == sizeof full && !memcmp(result.Data, full, sizeof full));
    assert(!SecAsn1Decode(coder, nested, sizeof nested, info, &b));
    assert(b.algorithm.algorithm.Length == 2 && !b.algorithm.parameters.Length);
    assert(b.subjectPublicKey.Length == 8 && b.subjectPublicKey.Data[0] == 17);
    assert(!SecAsn1EncodeItem(coder, &b, info, &result));
    assert(result.Length == sizeof nested && !memcmp(result.Data, nested, sizeof nested));
    assert(!SecAsn1CoderRelease(coder));
}

static bool optionEquals(const char *key, const char *expected) {
    const char *value = getenv(key);
    return value && !strcmp(value, expected);
}

int main(void) {
    @autoreleasepool {
        NSString *program = @"/fixture/Game.app/Contents/MacOS/Game";
        NSString *core = [NSString stringWithUTF8String:module];
        NSString *js = @"/fixture/Game.app/Contents/MacOS/libCoherentGTJS.dylib";
        NSDictionary *images = @{program: @1, core: @1, js: @1};
        assert(!setenv("JSC_useJIT", "true", 1) && !unsetenv("JSC_useRegExpJIT"));
        assert(DeckBeginControl(1091500, program, images));
        assert(DeckBeginControl(870780, nil, images));
        assert(DeckBeginControl(870780, @"/fixture/Game", @{@"/fixture/Game": @1, core: @1, js: @1}));
        assert(DeckBeginControl(870780, program, @{core: @1, js: @1}));
        assert(DeckBeginControl(870780, program, @{program: @1, core: @1}));
        assert(DeckBeginControl(870780, program, @{program: @1, js: @1}));
        assert(!DeckCoherentSecurity(module, security, "CSSM_SignData"));
        assert(optionEquals("JSC_useJIT", "true") && !getenv("JSC_useRegExpJIT"));
        assert(DeckBeginControl(870780, program, images));
        assert(optionEquals("JSC_useJIT", "false") && optionEquals("JSC_useRegExpJIT", "false"));
        assert(!DeckCoherentSecurity("/other/libCoherentGTCore.dylib", security, "CSSM_SignData"));
        imports();
        unavailable();
        templates();
        DeckEndControl();
        assert(optionEquals("JSC_useJIT", "true") && !getenv("JSC_useRegExpJIT"));
        assert(!DeckCoherentSecurity(module, security, "CSSM_SignData"));
        assert(!unsetenv("JSC_useJIT") && !setenv("JSC_useRegExpJIT", "true", 1));
        assert(DeckBeginControl(870780, program, images));
        assert(optionEquals("JSC_useJIT", "false") && optionEquals("JSC_useRegExpJIT", "false"));
        DeckEndControl();
        assert(!getenv("JSC_useJIT") && optionEquals("JSC_useRegExpJIT", "true"));
        puts("PASS: Control image selection, script and regex interpreters, desktop imports and record layouts");
    }
}
