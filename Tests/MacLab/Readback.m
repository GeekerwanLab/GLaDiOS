// SPDX-License-Identifier: GPL-3.0-only
// Synthetic resources and encoders only. No Metal devices or GPU commands.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdatomic.h>
#include <assert.h>
@interface AKBCTextureInfo : NSObject
@end
@implementation AKBCTextureInfo
@end
#include "ReadbackHooks.inc"
#include "Adapters/DeckReadback.inc"

@interface TestTexture : NSObject
@property MTLStorageMode storageMode;
@end
@implementation TestTexture
@end

@interface TestBlit : NSObject
@property NSUInteger calls;
@end
@implementation TestBlit
- (void)synchronizeResource:(TestTexture *)resource {
    assert(!resource || resource.storageMode != MTLStorageModeShared);
    ++_calls;
}
- (void)synchronizeTexture:(TestTexture *)texture slice:(NSUInteger)slice level:(NSUInteger)level {
    assert(texture.storageMode != MTLStorageModeShared && slice == 3 && level == 4);
    ++_calls;
}
@end
@interface ChildBlit : TestBlit
@end
@implementation ChildBlit
@end
@interface MobileBlit : NSObject
@end
@implementation MobileBlit
@end

static void synchronize(id encoder, id resource) {
    ((void (*)(id,SEL,id))objc_msgSend)(encoder, NSSelectorFromString(@"synchronizeResource:"), resource);
    ((void (*)(id,SEL,id,NSUInteger,NSUInteger))objc_msgSend)(encoder,
        NSSelectorFromString(@"synchronizeTexture:slice:level:"), resource, 3, 4);
}

int main(void) {
    @autoreleasepool {
        TestTexture *resource = [TestTexture new];
        resource.storageMode = MTLStorageModeShared;
        deckTrackReadback(nil);
        deckTrackReadback(TestBlit.class);
        deckTrackReadback(TestBlit.class);
        deckTrackReadback(ChildBlit.class);
        deckTrackReadback(MobileBlit.class);
        deckTrackReadback(MobileBlit.class);
        TestBlit *real = [TestBlit new], *child = [ChildBlit new];
        synchronize(real, resource);
        synchronize(child, resource);
        synchronize([MobileBlit new], resource);
        assert(!real.calls && !child.calls);
        resource.storageMode = MTLStorageModePrivate;
        synchronize(real, resource);
        synchronize(child, resource);
        assert(real.calls == 2 && child.calls == 2);
        resource.storageMode = (MTLStorageMode)1; // Managed in the macOS guest ABI.
        synchronize(child, resource);
        assert(child.calls == 4);
        ((void (*)(id,SEL,id))objc_msgSend)(real, NSSelectorFromString(@"synchronizeResource:"), nil);
        assert(real.calls == 3);
        puts("PASS: shared GPU readback, inherited and missing methods, retained private/managed behavior");
    }
}
