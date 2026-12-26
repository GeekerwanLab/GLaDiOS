#import <dlfcn.h>
static void checkMetal(id<MTLDevice> device) {
#if !TARGET_OS_SIMULATOR
    MTLHeapDescriptor *heap = [MTLHeapDescriptor new];
    heap.storageMode = MTLStorageModeShared;
    heap.size = 1 << 20;
    id<MTLHeap> shared = [device newHeapWithDescriptor:heap];
    id<MTLBuffer> buffer = [shared newBufferWithLength:16384 options:MTLResourceStorageModeShared];
    MTLTextureDescriptor *desc =
        [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                              size:16
                                                         mipmapped:NO];
    desc.textureType = MTLTextureTypeCubeArray;
    desc.arrayLength = 2;
    desc.storageMode = MTLStorageModePrivate;
    id<MTLTexture> array = [device newTextureWithDescriptor:desc];
    id<MTLTexture> bc = nil;
    if (device.supportsBCTextureCompression) {
        desc.pixelFormat = MTLPixelFormatBC7_RGBAUnorm;
        bc = [device newTextureWithDescriptor:desc];
    }
    fprintf(report, "[deck] gpu=%s sharedHeap=%d sharedBuffer=%d cubeArray=%d cubeArrayBC7=%d\n",
            device.name.UTF8String, shared != nil, buffer.contents != NULL, array != nil, bc != nil);
#endif
}

// devicectl may report a failed copy if the receiver unlinks a file before
// the sender closes it. Leave the file in place. A valid complete line is
// consumed once and acknowledged by request number in a separate file.
static void enableDiagnosticRequests(void) {
    if (![NSProcessInfo.processInfo.arguments containsObject:@"--deck-diagnostic"]) return;
    NSString *path = [documents stringByAppendingPathComponent:@"Lab.request"];
    NSString *reply = [documents stringByAppendingPathComponent:@"Lab.reply"];
    unlink(path.fileSystemRepresentation);
    unlink(reply.fileSystemRepresentation);
    static dispatch_source_t timer;
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC, 25 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(timer, ^{
        int fd = open(path.fileSystemRepresentation, O_NOFOLLOW | O_RDONLY | O_NONBLOCK);
        if (fd < 0) return;
        char bytes[64] = {0};
        ssize_t count = read(fd, bytes, sizeof(bytes));
        close(fd);
        if (count < 22 || count >= sizeof(bytes) || bytes[19] != ':' || bytes[count - 1] != '\n') return;
        if (strspn(bytes, "0123456789") != 19) return;
        static uint64_t last = 0;
        uint64_t request = strtoull(bytes, NULL, 10);
        if (request <= last) return;
        last = request;
        NSString *action = [[NSString alloc] initWithBytes:bytes + 20 length:count - 21
                                                 encoding:NSASCIIStringEncoding];
        BOOL delivered = NO;
        BOOL active = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
        if (active && action) {
            if ([action isEqualToString:@"frame"]) {
                BOOL (*capture)(uint64_t) = dlsym(RTLD_DEFAULT, "DeckLabFrame");
                delivered = capture && capture(request);
#if DECK_BG3
            } else if ([action isEqualToString:@"window"]) {
                BOOL (*capture)(uint64_t) = dlsym(RTLD_DEFAULT, "DeckLabWindow");
                delivered = capture && capture(request);
            } else if ([action hasPrefix:@"click:"]) {
                BOOL (*click)(NSString *) = dlsym(RTLD_DEFAULT, "DeckLabClick");
                delivered = click && click(action);
#endif
            } else {
                BOOL (*send)(NSString *) = dlsym(RTLD_DEFAULT, "DeckLabPress");
                delivered = send && send(action);
            }
        }
        NSString *result = delivered ? @"ok" : @"unavailable";
#if DECK_BG3
        if (!active) result = @"inactive";
#endif
        NSString *status = [NSString stringWithFormat:@"%llu:%@", (unsigned long long)request, result];
        [status writeToFile:reply atomically:YES encoding:NSASCIIStringEncoding error:NULL];
    });
    dispatch_resume(timer);
}
