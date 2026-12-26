// SPDX-License-Identifier: GPL-3.0-only
// Godot's self-contained macOS export uses hostfxr, while its iOS entry
// loads the same game assembly through coreclr_create_delegate. Use the
// signed iOS runtime and the mobile entry for complete managed exports.
// No extra JIT mapping or change to the installed game is required.
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <mach-o/loader.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

extern const void *DeckCLRNative(const char *, const char *);
extern bool DeckMacDigestMatches(const char *, FILE *, NSString *);
extern void DeckMacRuntimeIssue(int32_t, int32_t);

typedef int32_t (*ManagedInit)(const char *, const char *, int32_t, const char **, const char **, void **, uint32_t *);
typedef int32_t (*ManagedDelegate)(void *, uint32_t, const char *, const char *, const char *, void **);

// ABI of Microsoft's .NET 11 host_runtime_contract, SDK tag v11.0.1.
// src/native/corehost/host_runtime_contract.h in dotnet/runtime (MIT).
typedef struct {
    size_t size;
    const char *assembly, *owner;
} DeckNativeRequest;
typedef struct {
    size_t size;
    void *header;
    size_t length;
    void *base;
} DeckNativeImage;
typedef struct {
    size_t size;
    void *context;
    size_t (*property)(const char *, char *, size_t, void *);
    bool (*bundle)(const char *, int64_t *, int64_t *, int64_t *);
    const void *(*pinvoke)(const char *, const char *);
    bool (*assembly)(const char *, void **, int64_t *);
    bool (*native)(const DeckNativeRequest *, DeckNativeImage *);
} DeckRuntimeContract;

static const char *const compositeName = "Microsoft.NETCore.App.r2r.dylib";
static NSString *deckCLRFolder, *deckCLRSDK, *deckCLREntry, *deckCLRType;
static NSString *deckCLRFrameworks, *deckCLRProgram, *deckCLRLibraries;
static NSDictionary<NSString *, NSString *> *deckCLRFiles;
static void *mobileRuntime, *managedInstance;
static uint32_t managedDomain;
static ManagedInit mobileStart;
static ManagedDelegate mobileDelegate;
static DeckNativeImage composite;

static bool samePath(const char *path, NSString *target) {
    char actual[PATH_MAX], expected[PATH_MAX];
    return path && target && realpath(path, actual) && realpath(target.fileSystemRepresentation, expected) &&
           !strcmp(actual, expected);
}

// The iOS CoreLib and the other framework assemblies live under Resources,
// separate from the signed dylibs. Only the bundled SDK supplies native code.
static size_t sdkProperty(const char *name, char *buffer, size_t available, void *context) {
    (void)context;
    if (!name || strcmp(name, "SYSTEM_CORELIB_DIRECTORY")) return SIZE_MAX;
    const char *value = deckCLRSDK.fileSystemRepresentation;
    size_t length = strlen(value) + 1;
    if (buffer && available >= length) memcpy(buffer, value, length);
    return length;
}

static bool nativeImage(const DeckNativeRequest *request, DeckNativeImage *result) {
    if (!request || request->size < sizeof *request || !result || result->size < sizeof *result ||
        !request->owner || strcmp(request->owner, compositeName) || !request->assembly || !composite.length) return false;
    NSString *path = [NSString stringWithUTF8String:request->assembly];
    if (![path.pathExtension isEqual:@"dll"] ||
        !samePath(path.stringByDeletingLastPathComponent.fileSystemRepresentation, deckCLRSDK)) return false;
    *result = composite;
    return true;
}

static const DeckRuntimeContract contract = {
    .size = sizeof(DeckRuntimeContract), .property = sdkProperty, .pinvoke = DeckCLRNative, .native = nativeImage
};

static void *loadLibrary(NSString *frameworks, NSString *name) {
    NSString *path = [frameworks stringByAppendingPathComponent:name];
    return dlopen(path.fileSystemRepresentation, RTLD_FIRST | RTLD_NOW | RTLD_LOCAL);
}

static bool loadComposite(NSString *frameworks) {
    NSString *name = [NSString stringWithUTF8String:compositeName];
    void *library = loadLibrary(frameworks, name);
    void *header = library ? dlsym(library, "RTR_HEADER") : NULL;
    Dl_info info = {0};
    if (!header || !dladdr(header, &info) || !info.dli_fbase ||
        !samePath(info.dli_fname, [frameworks stringByAppendingPathComponent:name])) return false;
    const struct mach_header_64 *mh = info.dli_fbase;
    if (mh->magic != MH_MAGIC_64 || mh->filetype != MH_DYLIB || mh->sizeofcmds > (1 << 20)) return false;
    const uint8_t *cursor = (const void *)(mh + 1);
    size_t remaining = mh->sizeofcmds, span = 0;
    for (unsigned i = 0; i < mh->ncmds; ++i) {
        if (remaining < sizeof(struct load_command)) return false;
        const struct load_command *lc = (const void *)cursor;
        if (lc->cmdsize < sizeof *lc || lc->cmdsize > remaining) return false;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *segment = (const void *)cursor;
            if (lc->cmdsize < sizeof *segment || segment->vmsize > UINT32_MAX ||
                segment->vmaddr > UINT32_MAX - segment->vmsize) return false;
            span = MAX(span, segment->vmaddr + segment->vmsize);
        }
        cursor += lc->cmdsize;
        remaining -= lc->cmdsize;
    }
    if (remaining || !span || (uintptr_t)header - (uintptr_t)mh >= span) return false;
    composite = (DeckNativeImage){sizeof composite, header, span, info.dli_fbase};
    return true;
}

static bool originalFiles(void) {
    for (NSString *path in deckCLRFiles) {
        int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
        if (fd < 0) return false;
        FILE *file = fdopen(fd, "rb");
        if (!file) { close(fd); return false; }
        bool checked = DeckMacDigestMatches(path.fileSystemRepresentation, file, deckCLRFiles[path]);
        fclose(file);
        if (!checked) return false;
    }
    return true;
}

int DeckCLRConfigure(NSString *program, NSDictionary *hashes, NSDictionary *managed) {
    if (![managed isKindOfClass:NSDictionary.class] || mobileRuntime || managed.count > 384) return 7;
    if (!managed.count) return 0;
    NSString *contents = program.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    NSString *resources = [contents stringByAppendingPathComponent:@"Resources"];
    NSString *folder = nil, *entry = nil;
    NSMutableSet *unique = [NSMutableSet set];
    for (NSString *path in managed) {
        if (![path isKindOfClass:NSString.class] || ![managed[path] isKindOfClass:NSString.class] ||
            [managed[path] length] != 64 || [path containsString:@":"] || hashes[path]) return 7;
        if (!folder) folder = path.stringByDeletingLastPathComponent;
        if (![path.stringByDeletingLastPathComponent isEqual:folder]) return 7;
        NSString *leaf = path.lastPathComponent;
        if ([leaf hasPrefix:@"."] || [unique containsObject:leaf.lowercaseString]) return 7;
        [unique addObject:leaf.lowercaseString];
        if ([leaf hasSuffix:@".runtimeconfig.json"]) {
            if (entry) return 7;
            entry = leaf.stringByDeletingPathExtension.stringByDeletingPathExtension;
        } else if (![leaf hasSuffix:@".dll"] && ![leaf hasSuffix:@".deps.json"]) return 7;
    }
    if (![folder.stringByDeletingLastPathComponent isEqual:resources] ||
        ![folder.lastPathComponent hasPrefix:@"data_"] || ![folder.lastPathComponent hasSuffix:@"_macos_arm64"] ||
        !hashes[[folder stringByAppendingPathComponent:@"libcoreclr.dylib"]] || !entry.length ||
        [entry containsString:@","]) return 7;
    for (NSString *name in @[[entry stringByAppendingString:@".dll"], [entry stringByAppendingString:@".deps.json"],
                             @"GodotSharp.dll", @"System.Private.CoreLib.dll"])
        if (!managed[[folder stringByAppendingPathComponent:name]]) return 7;

    NSBundle *host = NSBundle.mainBundle;
    NSString *sdk = [host.resourcePath stringByAppendingPathComponent:@"ManagedRuntime"];
    NSString *frameworks = host.privateFrameworksPath;
    if (!frameworks || !sdk || [sdk containsString:@":"] || [frameworks containsString:@":"]) return 4;
    NSMutableDictionary<NSString *, NSString *> *dlls = [NSMutableDictionary dictionary];
    for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:sdk error:nil]) {
        if ([file.pathExtension isEqual:@"dll"])
            dlls[file.lowercaseString] = [sdk stringByAppendingPathComponent:file];
    }
    if (dlls.count != 181 || !dlls[@"system.private.corelib.dll"] ||
        dlls[[entry.lowercaseString stringByAppendingString:@".dll"]]) return 4;
    for (NSString *path in managed) {
        if (![path.pathExtension isEqual:@"dll"]) continue;
        NSString *key = path.lastPathComponent.lowercaseString;
        if (!dlls[key]) dlls[key] = path;
    }
    deckCLRFolder = folder;
    deckCLREntry = entry;
    deckCLRType = [@"GodotPlugins.Game.Main, " stringByAppendingString:entry];
    deckCLRSDK = sdk;
    deckCLRFiles = [managed copy];
    deckCLRProgram = host.executablePath;
    deckCLRFrameworks = [frameworks stringByAppendingString:@":"];
    deckCLRLibraries = [[dlls.allValues sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@":"];
    if (!originalFiles()) return 7;
    void *engine = loadLibrary(frameworks, @"libcoreclr.dylib");
    if (!engine || !loadComposite(frameworks)) return 4;
    mobileStart = (ManagedInit)dlsym(engine, "coreclr_initialize");
    mobileDelegate = (ManagedDelegate)dlsym(engine, "coreclr_create_delegate");
    if (!mobileStart || !mobileDelegate) return 4;
    mobileRuntime = engine;
    DeckMacRuntimeIssue(9, 1);
    return 0;
}

static int32_t startMobile(const char *exe, const char *domain, int32_t count, const char **keys,
                           const char **values, void **handle, uint32_t *domainID) {
    // Never inherit desktop probing paths or host callbacks in the iOS runtime.
    (void)exe; (void)domain; (void)count; (void)keys; (void)values;
    if (!handle || !domainID || managedInstance || !mobileRuntime) return (int32_t)0x80070057;
    static char contractAddress[32];
    snprintf(contractAddress, sizeof contractAddress, "0x%zx", (size_t)&contract);
    const char *names[] = {"HOST_RUNTIME_CONTRACT", "TRUSTED_PLATFORM_ASSEMBLIES", "APP_PATHS",
        "APP_CONTEXT_BASE_DIRECTORY", "NATIVE_DLL_SEARCH_DIRECTORIES", "PLATFORM_RESOURCE_ROOTS"};
    const char *properties[] = {contractAddress, deckCLRLibraries.fileSystemRepresentation,
        deckCLRFolder.fileSystemRepresentation, deckCLRFolder.fileSystemRepresentation,
        deckCLRFrameworks.fileSystemRepresentation, deckCLRFolder.fileSystemRepresentation};
    DeckMacRuntimeIssue(9, 2);
    int32_t hr = mobileStart(deckCLRProgram.fileSystemRepresentation, "Game",
                            sizeof(names) / sizeof(names[0]), names, properties, handle, domainID);
    if (hr >= 0 && *handle) {
        managedInstance = *handle;
        managedDomain = *domainID;
        DeckMacRuntimeIssue(9, 3);
    } else {
        if (hr >= 0) hr = (int32_t)0x80004005;
        DeckMacRuntimeIssue(1, hr);
    }
    return hr;
}

// The desktop ComponentActivator creates an isolated desktop hostpolicy
// context. Use the mobile Godot entry in the default assembly context.
static int32_t gameDelegate(const char *path, const char *type, const char *method,
                            const char *delegateType, void *reserved, void **target) {
    if (target) *target = NULL;
    if (!managedInstance || !path || !type || !method || !target || reserved || delegateType != (const char *)-1 ||
        strcmp(type, deckCLRType.UTF8String) || strcmp(method, "InitializeFromGameProject") ||
        !samePath(path, [deckCLRFolder stringByAppendingPathComponent:[deckCLREntry stringByAppendingString:@".dll"]])) {
        DeckMacRuntimeIssue(9, -4);
        return (int32_t)0x80070057;
    }
    DeckMacRuntimeIssue(9, 5);
    int32_t hr = mobileDelegate(managedInstance, managedDomain, deckCLREntry.UTF8String,
                               "GodotPlugins.Game.Main", method, target);
    DeckMacRuntimeIssue(9, hr < 0 ? hr : 6);
    return hr;
}

static int32_t createMobileDelegate(void *handle, uint32_t domain, const char *assembly, const char *type,
                                    const char *method, void **target) {
    if (!handle || handle != managedInstance || domain != managedDomain || !assembly || !type || !method || !target)
        return (int32_t)0x80070057;
    if (!strcmp(assembly, "System.Private.CoreLib") && !strcmp(type, "Internal.Runtime.InteropServices.ComponentActivator")
        && !strcmp(method, "LoadAssemblyAndGetFunctionPointer")) {
        *target = (void *)gameDelegate;
        DeckMacRuntimeIssue(9, 4);
        return 0;
    }
    return mobileDelegate(handle, domain, assembly, type, method, target);
}

void *DeckCLRImport(const char *path, const char *name) {
    if (!mobileRuntime || !path || !name || strncmp(name, "coreclr_", 8) ||
        !samePath(path, [deckCLRFolder stringByAppendingPathComponent:@"libcoreclr.dylib"])) return NULL;
    if (!strcmp(name, "coreclr_initialize")) return (void *)startMobile;
    if (!strcmp(name, "coreclr_create_delegate")) return (void *)createMobileDelegate;
    return dlsym(mobileRuntime, name);
}
