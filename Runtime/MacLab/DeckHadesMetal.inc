// SPDX-License-Identifier: GPL-3.0-only
// The Forge passes standalone .frag and .vert libraries as dispatch data.
// Only Hades II gets this entry point. Validate the container and its AIR
// digests using the same adapter that handles BG3's file-based libraries.
static dispatch_data_t DeckShaderData(const void *bytes, size_t count, dispatch_queue_t queue,
                                      dispatch_block_t destructor) __attribute__((ns_returns_retained));
static dispatch_data_t DeckShaderData(const void *bytes, size_t count, dispatch_queue_t queue,
                                      dispatch_block_t destructor) {
    dispatch_data_t original = dispatch_data_create(bytes, count, queue, destructor);
    if (!original || !bytes || count < 88 || count > 16 * 1024 * 1024 ||
        memcmp(bytes, "MTLB\1\200\2\0", 8)) return original;
    NSData *(*convert)(NSData *) = dlsym(RTLD_DEFAULT, "AKLocalMetalLibraryData");
    if (!convert) return original;
    NSData *source = [NSData dataWithBytesNoCopy:(void *)bytes length:count freeWhenDone:NO];
    NSData *local = convert(source);
    if (local.length != count) return original;
    // Preserve the caller's destructor and its queue, including the
    // special FREE and DEFAULT cases. Retain both objects until Metal
    // releases the last view of this data. Never write to a Steam file.
    return dispatch_data_create(local.bytes, count, NULL, ^{
        (void)original;
        (void)local;
    }) ?: original;
}
