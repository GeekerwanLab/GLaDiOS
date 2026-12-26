// The largest desktop shader library is 280 MiB. Change only the platform
// fields in a private mapping. Keep the original file and AIR modules intact.
extern BOOL DeckPrepareLibrary(void *base, size_t length);
typedef id<MTLLibrary> (*DeckFileLoader)(id, SEL, NSString *, NSError *__autoreleasing *)
    __attribute__((ns_returns_retained));
static DeckFileLoader deckFileLoader;

static NSString *DeckShaderFile(NSString *path) {
    const char *guest = AKGuestBundlePath();
    if (!guest || !path.length) return nil;
    NSString *root = [@(guest) stringByAppendingPathComponent:@"Contents"];
    NSString *actual = path.stringByStandardizingPath;
    if (!actual.isAbsolutePath)
        actual = [[NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:actual]
            stringByStandardizingPath];
    for (NSString *name in @[@"Data/Shaders/Metal/Core.metallib", @"Data/Shaders/Metal/Materials.metallib",
                              @"Resources/granite.metallib"]) {
        NSString *expected = [root stringByAppendingPathComponent:name];
        if ([actual caseInsensitiveCompare:expected] == NSOrderedSame &&
            [expected.stringByResolvingSymlinksInPath isEqual:expected]) return expected;
    }
    return nil;
}

static dispatch_data_t DeckShaderMapping(NSString *file) {
    int fd = open(file.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW);
    if (fd < 0) return nil;
    struct stat info;
    if (fstat(fd, &info) || !S_ISREG(info.st_mode) || info.st_size < 88 || info.st_size > 320 * 1024 * 1024) {
        close(fd);
        return nil;
    }
    size_t size = (size_t)info.st_size;
    void *base = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 0);
    close(fd);
    if (base == MAP_FAILED) return nil;
    if (!DeckPrepareLibrary(base, size) || mprotect(base, size, PROT_READ)) {
        munmap(base, size);
        return nil;
    }
    return dispatch_data_create(base, size, NULL, ^{ munmap(base, size); });
}

static id<MTLLibrary> DeckLoadFile(id device, SEL cmd, NSString *path, NSError *__autoreleasing *error)
    __attribute__((ns_returns_retained));
static id<MTLLibrary> DeckLoadFile(id device, SEL cmd, NSString *path, NSError *__autoreleasing *error) {
    NSString *file = DeckShaderFile(path);
    dispatch_data_t input = file ? DeckShaderMapping(file) : nil;
    NSError *reason = nil;
    id<MTLLibrary> library = input ? originalLibraryLoader(device, @selector(newLibraryWithData:error:), input, &reason)
                                  : deckFileLoader(device, cmd, path, &reason);
    if (error) *error = reason;
    AKLog(@"Metal file %@ (%@): %@, error=%@/%ld", file.lastPathComponent ?: @"other",
          input ? @"mapped" : @"native", library ? @"loaded" : @"failed", reason.domain, (long)reason.code);
    if (input && !library && reason.localizedDescription.length)
        AKLog(@"Metal library error: %@", [reason.localizedDescription substringToIndex:
            MIN((NSUInteger)200, reason.localizedDescription.length)]);
    if (library) AKTraceMetalLibrary(library);
    return library;
}

static void DeckInstallLibraryFiles(Class cls) {
    SEL selector = NSSelectorFromString(@"newLibraryWithFile:error:");
    Method method = class_getInstanceMethod(cls, selector);
    if (!method || !originalLibraryLoader) return;
    deckFileLoader = (DeckFileLoader)method_getImplementation(method);
    class_replaceMethod(cls, selector, (IMP)DeckLoadFile, method_getTypeEncoding(method));
}

// macOS lets an application ask the driver to maximize shader compilation
// concurrency. iOS schedules the same compilation itself. Only supply the
// absent hint. A platform-provided implementation always takes precedence.
static void DeckCompilationHint(id device, SEL cmd, BOOL requested) {
    (void)device;
    (void)cmd;
    (void)requested;
}
static BOOL DeckHasCompilationHint(id device, SEL cmd) {
    (void)device;
    (void)cmd;
    return NO;
}
static void DeckInstallCompilationHint(Class cls) {
    SEL setter = NSSelectorFromString(@"setShouldMaximizeConcurrentCompilation:");
    SEL getter = NSSelectorFromString(@"shouldMaximizeConcurrentCompilation");
    if (!class_getInstanceMethod(cls, setter)) class_addMethod(cls, setter, (IMP)DeckCompilationHint, "v@:B");
    if (!class_getInstanceMethod(cls, getter)) class_addMethod(cls, getter, (IMP)DeckHasCompilationHint, "B@:");
}
