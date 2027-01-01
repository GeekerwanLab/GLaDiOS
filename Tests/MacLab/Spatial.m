// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import "Adapters/DeckMacSpatial.m"
#include <assert.h>

// Exercise the shipping encoder with real drawable textures. No window,
// screenshot, game, network or user content is needed to verify its output.
static void testSurface(id<MTLDevice> gpu, BOOL framebufferOnly, MTLPixelFormat format) {
    CAMetalLayer *input = [CAMetalLayer layer];
    input.device = gpu;
    input.pixelFormat = format;
    input.framebufferOnly = framebufferOnly;
    input.frame = CGRectMake(0, 0, 640, 360);
    input.drawableSize = CGSizeMake(320, 180);
    id<MTLCommandQueue> queue = [gpu newCommandQueue];
    Class cls = object_getClass(queue.commandBuffer);
    IMP initial = class_getMethodImplementation(cls, @selector(commit));
    assert(![DeckMacSpatialPresenter sourceForLayer:input outputSize:input.drawableSize]);
    assert(![DeckMacSpatialPresenter sourceForLayer:input outputSize:CGSizeMake(960, 540)]);
    assert(input.framebufferOnly == framebufferOnly && input.sublayers.count == 0);
    DeckMacSpatialPresenter *session = [DeckMacSpatialPresenter sourceForLayer:input outputSize:input.frame.size];
    assert(session && input.sublayers.count == 1 && !input.framebufferOnly);
    assert(CGSizeEqualToSize(input.drawableSize, CGSizeMake(320, 180)));
    assert(class_getMethodImplementation(cls, @selector(commit)) != initial);

    for (int repeat = 0; repeat < 3; ++repeat) @autoreleasepool {
        id<MTLCommandBuffer> command = repeat != 1 ? [queue commandBufferWithUnretainedReferences] : queue.commandBuffer;
        id<CAMetalDrawable> original = input.nextDrawable;
        assert(original);
        BOOL red = repeat == 0, gray = repeat == 2;
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = original.texture;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.colorAttachments[0].clearColor = gray ? MTLClearColorMake(.25, .25, .25, 1) : MTLClearColorMake(red, 0, !red, 1);
        [[command renderCommandEncoderWithDescriptor:pass] endEncoding];
        id<CAMetalDrawable> scaled = [session encode:original command:command];
        assert(scaled && scaled.layer == input.sublayers.firstObject);
        assert(scaled.texture.width == 640 && scaled.texture.height == 360);
        NSUInteger bytes = format == MTLPixelFormatRGBA16Float ? 8 : 4;
        NSUInteger pitch = 640 * bytes;
        id<MTLBuffer> pixels = [gpu newBufferWithLength:pitch * 360 options:MTLResourceStorageModeShared];
        id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
        [blit copyFromTexture:scaled.texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
            sourceSize:MTLSizeMake(640, 360, 1) toBuffer:pixels destinationOffset:0
            destinationBytesPerRow:pitch destinationBytesPerImage:pitch * 360];
        [blit endEncoding];
        [command commit];
        [command waitUntilCompleted];
        assert(command.status == MTLCommandBufferStatusCompleted && !session.failure);
        for (int y = 4; y < 360; y += 50) for (int x = 4; x < 640; x += 77) {
            void *p = (uint8_t *)pixels.contents + y * pitch + x * bytes;
            if (bytes == 4) {
                uint8_t *bgra = p;
                if (gray) {
                    // The stored quarter-intensity midtone differs in sRGB.
                    int expected = format == MTLPixelFormatBGRA8Unorm_sRGB ? 137 : 64;
                    for (int i = 0; i < 3; ++i) assert(abs(bgra[i] - expected) < 6);
                } else assert(bgra[red ? 2 : 0] > 245 && bgra[1] < 10 && bgra[red ? 0 : 2] < 10);
            } else {
                __fp16 *rgba = p;
                if (gray) {
                    for (int i = 0; i < 3; ++i) assert(fabs(rgba[i] - .25) < .02);
                } else assert(rgba[red ? 0 : 2] > .9 && rgba[1] < .1 && rgba[red ? 2 : 0] < .1);
            }
        }
    }
    // The clock and window server report presentation independently of
    // submission. An offscreen GPU pass alone must not set "Active".
    [session presented:0];
    [session presented:NAN];
    assert(!session.presentedFrames);
    CFTimeInterval now = CACurrentMediaTime();
    [session presented:now];
    assert(session.presentedFrames == 1 && [session refreshAtTime:now]);
    assert(![session refreshAtTime:now + 5] && input.sublayers.firstObject.hidden);
    [session stop];
    assert(input.framebufferOnly == framebufferOnly && !input.sublayers.count);
    assert(class_getMethodImplementation(cls, @selector(commit)) == initial);
    DeckMacSpatialPresenter *next = [DeckMacSpatialPresenter sourceForLayer:input outputSize:input.frame.size];
    [session presented:now + 6];
    [session stop];
    assert(next && !next.presentedFrames && session.presentedFrames == 1 && input.sublayers.count == 1);
    [next stop];
    assert(input.framebufferOnly == framebufferOnly && !input.sublayers.count);
}

// On iPadOS Core Animation can run the previous frame's callback while
// addPresentedHandler: waits for its internal lock. Bound the wait so a
// regression is an assertion failure instead of a hung test process.
static void testOverlappingPresentation(id<MTLDevice> gpu) {
    CAMetalLayer *input = [CAMetalLayer layer];
    input.device = gpu;
    input.frame = CGRectMake(0, 0, 640, 360);
    input.drawableSize = CGSizeMake(320, 180);
    DeckMacSpatialPresenter *session = [DeckMacSpatialPresenter sourceForLayer:input outputSize:input.frame.size];
    assert(session);
    id<CAMetalDrawable> frame = input.nextDrawable;
    Class cls = object_getClass(frame);
    SEL selector = @selector(addPresentedHandler:);
    Method method = class_getInstanceMethod(cls, selector);
    IMP initial = method_getImplementation(method);
    __block BOOL finished = NO;
    IMP overlap = imp_implementationWithBlock(^(id<CAMetalDrawable> next, MTLDrawablePresentedHandler handler) {
        if (next.layer == input.sublayers.firstObject) {
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                [session presented:CACurrentMediaTime()];
                dispatch_semaphore_signal(done);
            });
            finished = !dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
        }
        ((void (*)(id, SEL, MTLDrawablePresentedHandler))initial)(next, selector, handler);
    });
    class_replaceMethod(cls, selector, overlap, method_getTypeEncoding(method));
    id<MTLCommandQueue> queue = [gpu newCommandQueue];
    id<MTLCommandBuffer> command = queue.commandBuffer;
    id<CAMetalDrawable> output = [session encode:frame command:command];
    class_replaceMethod(cls, selector, initial, method_getTypeEncoding(method));
    imp_removeBlock(overlap);
    [command commit];
    [command waitUntilCompleted];
    assert(output && finished && session.presentedFrames == 1 && !session.failure);
    [session stop];
}

static void testCommands(id<MTLDevice> gpu) {
    CAMetalLayer *input = [CAMetalLayer layer];
    input.device = gpu;
    input.pixelFormat = MTLPixelFormatBGRA8Unorm_sRGB;
    input.frame = CGRectMake(0, 0, 640, 360);
    input.drawableSize = CGSizeMake(320, 180);
    CAMetalLayer *other = [CAMetalLayer layer];
    other.device = gpu;
    other.drawableSize = CGSizeMake(320, 180);
    DeckMacSpatialPresenter *session = [DeckMacSpatialPresenter sourceForLayer:input outputSize:input.frame.size];
    assert(session);
    id<MTLCommandQueue> queue = [gpu newCommandQueue];
    for (int timing = 0; timing < 5; ++timing) @autoreleasepool {
        id<MTLCommandBuffer> command = timing == 2 ? [queue commandBufferWithUnretainedReferences] : queue.commandBuffer;
        id<CAMetalDrawable> frame = timing == 3 ? other.nextDrawable : input.nextDrawable;
        assert(frame);
        if (timing == 1) [command presentDrawable:frame atTime:CACurrentMediaTime()];
        else if (timing == 2) [command presentDrawable:frame afterMinimumDuration:0.001];
        else [command presentDrawable:frame];
        DeckMacSpatialFrame *ticket = objc_getAssociatedObject(command, &frameKey);
        assert((timing == 3) ? !ticket : ticket.presenter == session && ticket.frame == frame);
        if (timing == 4) {
            [session stop];
            session = [DeckMacSpatialPresenter sourceForLayer:input outputSize:input.frame.size];
            assert(ticket.presenter != session);
        }
        [command commit];
        [command waitUntilCompleted];
        assert(!objc_getAssociatedObject(command, &frameKey) && !session.failure);
        assert(command.status == MTLCommandBufferStatusCompleted);
    }
    [session stop];
}

int main(void) {
    @autoreleasepool {
        id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
        if (!gpu || ![MTLFXSpatialScalerDescriptor supportsDevice:gpu]) {
            puts("SKIP MetalFX spatial scaler unavailable on this host");
            return 0;
        }
        testSurface(gpu, YES, MTLPixelFormatBGRA8Unorm);
        testSurface(gpu, NO, MTLPixelFormatBGRA8Unorm_sRGB);
        testSurface(gpu, YES, MTLPixelFormatRGBA16Float);
        testCommands(gpu);
        testOverlappingPresentation(gpu);
        puts("PASS MetalFX spatial GPU pixels, framebuffer restoration and late callback isolation");
    }
    return 0;
}
