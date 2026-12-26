// SPDX-License-Identifier: GPL-3.0-only
// A macOS blit can explicitly synchronize Managed storage for a CPU read.
// The iOS adapter converts Managed to Shared at creation. The GPU copy,
// encoder boundary and command completion still apply. No second backing
// store needs synchronization for the Shared destination.
static void deckSyncResource(id encoder, SEL selector, id<MTLResource> resource) {
    if (resource && resource.storageMode == MTLStorageModeShared) return;
    IMP next = original(encoder, selector);
    if (next) ((void (*)(id, SEL, id))next)(encoder, selector, resource);
    else [encoder doesNotRecognizeSelector:selector];
}

static void deckSyncTexture(id encoder, SEL selector, id<MTLTexture> texture, NSUInteger slice, NSUInteger level) {
    if (texture && texture.storageMode == MTLStorageModeShared) return;
    IMP next = original(encoder, selector);
    if (next) ((void (*)(id, SEL, id, NSUInteger, NSUInteger))next)(encoder, selector, texture, slice, level);
    else [encoder doesNotRecognizeSelector:selector];
}

static void deckTrackReadback(Class cls) {
    if (!cls) return;
    SEL resource = NSSelectorFromString(@"synchronizeResource:");
    SEL texture = NSSelectorFromString(@"synchronizeTexture:slice:level:");
    if (class_getInstanceMethod(cls, resource)) hook(cls, resource, (IMP)deckSyncResource);
    else class_addMethod(cls, resource, (IMP)deckSyncResource, "v@:@");
    if (class_getInstanceMethod(cls, texture)) hook(cls, texture, (IMP)deckSyncTexture);
    else class_addMethod(cls, texture, (IMP)deckSyncTexture, "v@:@QQ");
}

// Also cover devices which support BC textures and never create the
// optional texture fallback's encoder. No work is submitted to the GPU.
void DeckInstallReadback(id<MTLDevice> device) {
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLCommandBuffer> buffer = [queue commandBuffer];
    id<MTLBlitCommandEncoder> encoder = [buffer blitCommandEncoder];
    deckTrackReadback(object_getClass(encoder));
    [encoder endEncoding];
}
