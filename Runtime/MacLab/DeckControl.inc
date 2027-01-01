// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// DeckRuntime runs a single verified guest on the main thread. Control's
// bundled JavaScriptCore has separate compilers for scripts and regexps.
// Neither can publish code through the host's reserved execution memory.
// Select both interpreters before the library runs its initializers.
static NSString *deckControlCore;
static struct {
    const char *name;
    char *previous;
    bool changed;
} deckControlOptions[] = {{"JSC_useJIT", NULL, false}, {"JSC_useRegExpJIT", NULL, false}};

static bool DeckBeginControl(uint32_t app, NSString *program, NSDictionary *images) {
    if (app != 870780 || ![program hasSuffix:@"/Game.app/Contents/MacOS/Game"] || !images[program])
        return true;
    NSString *folder = program.stringByDeletingLastPathComponent;
    NSString *core = [folder stringByAppendingPathComponent:@"libCoherentGTCore.dylib"];
    NSString *js = [folder stringByAppendingPathComponent:@"libCoherentGTJS.dylib"];
    if (!images[core] || !images[js]) return true;
    deckControlCore = core;
    for (size_t i = 0; i < sizeof deckControlOptions / sizeof *deckControlOptions; ++i) {
        const char *name = deckControlOptions[i].name;
        const char *value = getenv(name);
        if (value && !(deckControlOptions[i].previous = strdup(value))) return false;
        if (setenv(name, "false", 1)) return false;
        deckControlOptions[i].changed = true;
    }
    return true;
}

// Also called on startup errors and exceptions, including a partial setup.
static void DeckEndControl(void) {
    if (!deckControlCore) return;
    deckControlCore = nil;
    for (size_t i = 0; i < sizeof deckControlOptions / sizeof *deckControlOptions; ++i) {
        const char *name = deckControlOptions[i].name;
        char *previous = deckControlOptions[i].previous;
        if (deckControlOptions[i].changed) {
            if (previous) setenv(name, previous, 1);
            else unsetenv(name);
        }
        free(previous);
        deckControlOptions[i].previous = NULL;
        deckControlOptions[i].changed = false;
    }
}

// Coherent GT links the retired macOS Security interfaces even when it
// never requests a client identity. These calls have no iOS equivalent.
// Report the desktop failure, leave caller-owned buffers intact and never
// access the host's credentials or report a successful operation.
enum {
    DeckCSSMUnavailable = -2147418105, // CSSMERR_CSSM_FUNCTION_NOT_IMPLEMENTED
    DeckCSPUnavailable = -2147416057   // CSSMERR_CSP_FUNCTION_NOT_IMPLEMENTED
};

static int32_t DeckSignatureContext(uintptr_t provider, uint32_t algorithm, const void *credentials,
                                    const void *key, uint64_t *out) {
    (void)provider; (void)algorithm; (void)credentials; (void)key;
    if (out) *out = 0;
    return DeckCSPUnavailable;
}

static int32_t DeckModuleMemory(uintptr_t module, void *callbacks) {
    (void)module; (void)callbacks;
    return DeckCSSMUnavailable;
}

static int32_t DeckSignData(uint64_t context, const void *data, uint32_t count,
                           uint32_t algorithm, void *signature) {
    (void)context; (void)data; (void)count; (void)algorithm; (void)signature;
    return DeckCSPUnavailable;
}

static int32_t DeckContextAttributes(uint64_t context, uint32_t count, const void *attributes) {
    (void)context; (void)count; (void)attributes;
    return DeckCSSMUnavailable;
}

static int32_t DeckWrapKey(uint64_t context, const void *credentials, const void *key,
                           const void *description, void *wrapped) {
    (void)context; (void)credentials; (void)key; (void)description; (void)wrapped;
    return DeckCSPUnavailable;
}

static OSStatus DeckAccessList(CFTypeRef access, uint32_t action, CFArrayRef *out) {
    (void)access; (void)action;
    if (out) *out = NULL;
    return errSecUnimplemented;
}

static OSStatus DeckCreatePair(CFTypeRef chain, uint32_t algorithm, uint32_t bits, uint64_t context,
                               uint32_t publicUsage, uint32_t publicAttributes,
                               uint32_t privateUsage, uint32_t privateAttributes,
                               CFTypeRef access, SecKeyRef *publicKey, SecKeyRef *privateKey) {
    (void)chain; (void)algorithm; (void)bits; (void)context; (void)publicUsage; (void)publicAttributes;
    (void)privateUsage; (void)privateAttributes; (void)access;
    if (publicKey) *publicKey = NULL;
    if (privateKey) *privateKey = NULL;
    return errSecUnimplemented;
}

static OSStatus DeckKeyProvider(SecKeyRef key, uintptr_t *out) {
    (void)key;
    if (out) *out = 0;
    return errSecUnimplemented;
}

static OSStatus DeckKeyRecord(SecKeyRef key, const void **out) {
    (void)key;
    if (out) *out = NULL;
    return errSecUnimplemented;
}

static OSStatus DeckKeyCredentials(SecKeyRef key, uint32_t op, uint32_t type, const void **out) {
    (void)key; (void)op; (void)type;
    if (out) *out = NULL;
    return errSecUnimplemented;
}

static OSStatus DeckTrustedApplication(const char *path, CFTypeRef *out) {
    (void)path;
    if (out) *out = NULL;
    return errSecUnimplemented;
}

// Data imports, not functions. Use the LP64 layout from SecAsn1Types.h.
// AlgorithmIdentifier contains an OID and optional parameters. The outer
// sequence embeds that structure followed by a bit string.
typedef struct { size_t length; uint8_t *bytes; } DeckASNItem;
typedef struct { DeckASNItem algorithm, parameters; } DeckASNAlgorithm;
typedef struct { DeckASNAlgorithm algorithm; DeckASNItem bits; } DeckASNPublicInfo;
typedef struct {
    uint32_t kind, offset;
    const void *sub;
    uint32_t size;
} DeckASNTemplate;

enum {
    DeckASNSequence = 0x10, DeckASNOID = 0x06, DeckASNBits = 0x03,
    DeckASNOptional = 0x100, DeckASNAny = 0x400, DeckASNInline = 0x800
};
static const DeckASNTemplate deckAlgorithmTemplate[] = {
    {DeckASNSequence, 0, NULL, sizeof(DeckASNAlgorithm)},
    {DeckASNOID, offsetof(DeckASNAlgorithm, algorithm), NULL, 0},
    {DeckASNOptional | DeckASNAny, offsetof(DeckASNAlgorithm, parameters), NULL, 0},
    {0}
};
static const DeckASNTemplate deckPublicInfoTemplate[] = {
    {DeckASNSequence, 0, NULL, sizeof(DeckASNPublicInfo)},
    {DeckASNInline, offsetof(DeckASNPublicInfo, algorithm), deckAlgorithmTemplate, 0},
    {DeckASNBits, offsetof(DeckASNPublicInfo, bits), NULL, 0},
    {0}
};

void *DeckCoherentSecurity(const char *path, const char *library, const char *name) {
    if (!deckControlCore || !path || strcmp(path, deckControlCore.fileSystemRepresentation) || !name || !library ||
        (strcmp(library, "/System/Library/Frameworks/Security.framework/Versions/A/Security") &&
         strcmp(library, "/System/Library/Frameworks/Security.framework/Security"))) return NULL;
    if (!strcmp(name, "CSSM_CSP_CreateSignatureContext")) return (void *)DeckSignatureContext;
    if (!strcmp(name, "CSSM_GetAPIMemoryFunctions")) return (void *)DeckModuleMemory;
    if (!strcmp(name, "CSSM_SignData")) return (void *)DeckSignData;
    if (!strcmp(name, "CSSM_UpdateContextAttributes")) return (void *)DeckContextAttributes;
    if (!strcmp(name, "CSSM_WrapKey")) return (void *)DeckWrapKey;
    if (!strcmp(name, "SecAccessCopySelectedACLList")) return (void *)DeckAccessList;
    if (!strcmp(name, "SecKeyCreatePair")) return (void *)DeckCreatePair;
    if (!strcmp(name, "SecKeyGetCSPHandle")) return (void *)DeckKeyProvider;
    if (!strcmp(name, "SecKeyGetCSSMKey")) return (void *)DeckKeyRecord;
    if (!strcmp(name, "SecKeyGetCredentials")) return (void *)DeckKeyCredentials;
    if (!strcmp(name, "SecTrustedApplicationCreateFromPath")) return (void *)DeckTrustedApplication;
    if (!strcmp(name, "kSecAsn1AlgorithmIDTemplate")) return (void *)deckAlgorithmTemplate;
    if (!strcmp(name, "kSecAsn1SubjectPublicKeyInfoTemplate")) return (void *)deckPublicInfoTemplate;
    return NULL;
}
