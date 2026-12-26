// SPDX-License-Identifier: GPL-3.0-only
// Mobile Unity Mono is built without a dynamic compiler. The precompiled
// open-source framework and interpreter are signed components of the app.
// The guest's Steam installation, including its own BCL, remains untouched.
#import <Foundation/Foundation.h>
#include <unistd.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <stdio.h>

extern bool DeckBindMonoLibraries(void *runtime);
extern bool DeckMacDigestMatches(const char *, FILE *, NSString *);
extern void DeckMacRuntimeIssue(int32_t, int32_t);

static void *mobile;
static NSString *desktopMono, *mobileCore, *gameManaged;
static void (*registerCore)(void *);
static void (*setPaths)(const char *);
static void (*setMode)(int);
static void *(*startDomain)(const char *, const char *);
static void **coreInfo;
enum { DeckMonoInterpAOT = 5 }; // MONO_AOT_MODE_INTERP, mono/mini/jit.h

int DeckMonoConfigure(NSString *program, NSDictionary *hashes, NSDictionary *managed) {
    if (mobile || ![managed isKindOfClass:NSDictionary.class] ||
        !managed.count || managed.count > 512) return 4;
    NSString *contents = program.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    NSString *folder = [contents stringByAppendingPathComponent:@"Resources/Data/Managed"];
    NSString *library = [contents stringByAppendingPathComponent:@"Frameworks/libmonobdwgc-2.0.dylib"];
    if (!hashes[library] || !hashes[[contents stringByAppendingPathComponent:@"Frameworks/UnityPlayer.dylib"]] ||
        !managed[[folder stringByAppendingPathComponent:@"mscorlib.dll"]] ||
        !managed[[folder stringByAppendingPathComponent:@"UnityEngine.CoreModule.dll"]]) return 7;
    NSMutableSet *names = [NSMutableSet set];
    for (NSString *path in managed) {
        if (![path isKindOfClass:NSString.class] || ![managed[path] isKindOfClass:NSString.class] ||
            [managed[path] length] != 64 || [path.lastPathComponent hasPrefix:@"."] ||
            ![path.pathExtension.lowercaseString isEqual:@"dll"] ||
            ![folder isEqual:path.stringByDeletingLastPathComponent] || [names containsObject:path.lowercaseString])
            return 7;
        [names addObject:path.lowercaseString];
        int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
        if (fd < 0) return 7;
        FILE *file = fdopen(fd, "rb");
        if (!file) { close(fd); return 7; }
        bool valid = DeckMacDigestMatches(path.fileSystemRepresentation, file, managed[path]);
        fclose(file);
        if (!valid) return 7;
    }
    NSBundle *host = NSBundle.mainBundle;
    NSString *image = [host.privateFrameworksPath stringByAppendingPathComponent:@"libGLaDiOSMono.dylib"];
    NSString *sdk = [host.resourcePath stringByAppendingPathComponent:@"MonoRuntime"];
    if (!image || !sdk || ![NSFileManager.defaultManager fileExistsAtPath:[sdk stringByAppendingPathComponent:@"mscorlib.dll"]])
        return 4;
    void *handle = dlopen(image.fileSystemRepresentation, RTLD_FIRST | RTLD_NOW | RTLD_LOCAL);
    if (!handle) return 4;
    coreInfo = dlsym(handle, "mono_aot_module_mscorlib_info");
    registerCore = dlsym(handle, "mono_aot_register_module");
    setPaths = dlsym(handle, "mono_set_assemblies_path_null_separated");
    setMode = dlsym(handle, "mono_jit_set_aot_mode");
    startDomain = dlsym(handle, "mono_jit_init_version");
    if (!coreInfo || !*coreInfo || !registerCore || !setPaths || !setMode || !startDomain ||
        !dlsym(handle, "mono_unity_set_embeddinghostname") || !dlsym(handle, "mono_ee_interp_init")) return 4;
    mobileCore = sdk;
    gameManaged = folder;
    desktopMono = library;
    mobile = handle;
    DeckMacRuntimeIssue(11, 1);
    return 0;
}

static void *startUnityDomain(const char *domain, const char *version) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *sdk = mobileCore.fileSystemRepresentation;
        const char *source = gameManaged.fileSystemRepresentation;
        size_t a = strlen(sdk) + 1, b = strlen(source) + 1;
        NSMutableData *paths = [NSMutableData dataWithLength:a + b + 1];
        memcpy(paths.mutableBytes, sdk, a);
        memcpy((char *)paths.mutableBytes + a, source, b);
        setPaths(paths.bytes);
        registerCore(*coreInfo);
        setMode(DeckMonoInterpAOT);
        if (!DeckBindMonoLibraries(mobile)) DeckMacRuntimeIssue(11, -5);
        DeckMacRuntimeIssue(11, 3);
    });
    void *result = startDomain(domain, version);
    DeckMacRuntimeIssue(11, result ? 4 : -4);
    return result;
}

void *DeckMonoImport(const char *path, const char *name, void *original) {
    if (!mobile || !path || strcmp(path, desktopMono.fileSystemRepresentation)) return original;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ DeckMacRuntimeIssue(11, 2); });
    if (!strcmp(name, "mono_jit_init_version")) return (void *)startUnityDomain;
    // Never pass handles from one runtime to a second runtime.
    void *value = dlsym(mobile, name);
    if (!value) DeckMacRuntimeIssue(11, -2);
    return value;
}
