// Exercise the pinned adapter on real Metal descriptors, without any game
// data, screen access, command buffers or shader compilation.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <assert.h>
#include <stdatomic.h>
#define RETAINED __attribute__((ns_returns_retained))
typedef id (*ViewFormat)(id, SEL, MTLPixelFormat) RETAINED;
typedef id (*ViewRange)(id, SEL, MTLPixelFormat, MTLTextureType, NSRange, NSRange) RETAINED;
@interface AKBCTextureInfo : NSObject
@end
@implementation AKBCTextureInfo
@end
#include "DepthHooks.inc"

int main(void) {
    @autoreleasepool {
        DeckInstallDepthFormats();
        DeckInstallDepthFormats();
        MTLPixelFormat desktop = (MTLPixelFormat)255;
        MTLPixelFormat stencil = (MTLPixelFormat)262;
        MTLPixelFormat combined = MTLPixelFormatDepth32Float_Stencil8;
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:desktop
            width:32 height:32 mipmapped:NO];
        assert(desc.pixelFormat == combined && desc.width == 32 && desc.height == 32);
        desc.pixelFormat = MTLPixelFormatBGRA8Unorm;
        assert(desc.pixelFormat == MTLPixelFormatBGRA8Unorm);
        desc.pixelFormat = desktop;
        assert(desc.pixelFormat == combined);
        MTLRenderPipelineDescriptor *pipeline = [MTLRenderPipelineDescriptor new];
        pipeline.depthAttachmentPixelFormat = desktop;
        pipeline.stencilAttachmentPixelFormat = desktop;
        assert(pipeline.depthAttachmentPixelFormat == combined);
        assert(pipeline.stencilAttachmentPixelFormat == combined);
        pipeline.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        assert(pipeline.depthAttachmentPixelFormat == MTLPixelFormatDepth32Float);
        assert(DeckDepthFormat(stencil) == MTLPixelFormatX32_Stencil8);
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (device && [device supportsFamily:MTLGPUFamilyApple7]) {
            desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
            desc.storageMode = MTLStorageModePrivate;
            id<MTLTexture> texture = [device newTextureWithDescriptor:desc];
            assert(texture);
            DeckTrackDepthTexture(texture);
            id<MTLTexture> view = [texture newTextureViewWithPixelFormat:stencil];
            assert(view.pixelFormat == MTLPixelFormatX32_Stencil8);
            view = [texture newTextureViewWithPixelFormat:stencil textureType:MTLTextureType2D
                levels:NSMakeRange(0, 1) slices:NSMakeRange(0, 1)];
            assert(view.pixelFormat == MTLPixelFormatX32_Stencil8);
            puts("PASS: Metal depth attachment and stencil views");
        }
        puts("PASS: desktop depth, stencil and unchanged color descriptors");
    }
    return 0;
}
