// Native Metal regression, independent of Wine, game assets and the iOS app.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <QuartzCore/CAMetalLayer.h>
#include <assert.h>
#include <stdlib.h>
#include <stdio.h>
#include <stdint.h>
static BOOL ideck_usage_allows(id<MTLTexture> texture, MTLTextureUsage requested) {
    MTLTextureUsage usage=texture.usage;
    return usage==MTLTextureUsageUnknown || (usage & requested)==requested;
}
static int ideck_encode_spatial(id<MTLCommandBuffer> buffer, id<MTLFXSpatialScaler> scaler,
                                id<MTLTexture> source, id<MTLTexture> dest, id<MTLFence> fence) {
    /* Do not rely on the last layer configuration: a title can have several
     * swap chains, switch HDR formats or resize while previous frames drain. */
    if (!buffer || !scaler || !source || !dest || source==dest ||
        dest.storageMode!=MTLStorageModePrivate || dest.framebufferOnly ||
        dest.textureType!=MTLTextureType2D || dest.sampleCount!=1 ||
        source.textureType!=MTLTextureType2D || source.sampleCount!=1 ||
        source.device!=buffer.device || dest.device!=buffer.device ||
        source.width!=scaler.inputWidth || source.height!=scaler.inputHeight ||
        dest.width!=scaler.outputWidth || dest.height!=scaler.outputHeight ||
        dest.pixelFormat!=scaler.outputTextureFormat || source.pixelFormat!=scaler.colorTextureFormat ||
        !ideck_usage_allows(dest,scaler.outputTextureUsage) ||
        !ideck_usage_allows(source,scaler.colorTextureUsage)) return 0;
    scaler.colorTexture=source;
    scaler.outputTexture=dest;
    scaler.fence=fence;
    [scaler encodeToCommandBuffer:buffer];
    /* Especially important for drawable-backed textures. Do not leave the
     * scaler holding a drawable while an app is backgrounded or resized. */
    scaler.outputTexture=nil;
    scaler.colorTexture=nil;
    return 1;
}


static int order(const void *a,const void *b) {
    double x=*(const double*)a,y=*(const double*)b;
    return (x>y)-(x<y);
}
static id<MTLTexture> target(id<MTLDevice> d, NSUInteger w, NSUInteger h, MTLPixelFormat pf,
                             MTLStorageMode storage, MTLTextureUsage usage) {
    MTLTextureDescriptor *t=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pf width:w height:h mipmapped:NO];
    t.storageMode=storage;
    t.usage=usage;
    id<MTLTexture> texture=[d newTextureWithDescriptor:t];
    assert(texture);
    return texture;
}
static void finish(id<MTLCommandBuffer> cb) {
    [cb commit]; [cb waitUntilCompleted];
    if (cb.status!=MTLCommandBufferStatusCompleted) {
        NSLog(@"%@",cb.error); abort();
    }
}
static void compare(id<MTLCommandQueue> q,id<MTLTexture> a,id<MTLTexture> b) {
    size_t width=a.width,height=a.height,stride=(width*4+255)&~255ul,bytes=stride*height;
    id<MTLBuffer> data=[q.device newBufferWithLength:bytes*2 options:MTLResourceStorageModeShared];
    assert(data && width==b.width && height==b.height);
    id<MTLCommandBuffer> c=[q commandBuffer];
    id<MTLBlitCommandEncoder> enc=[c blitCommandEncoder];
    for (int i=0;i<=1;i++) {
        [enc copyFromTexture:i?b:a sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                    sourceSize:MTLSizeMake(width,height,1) toBuffer:data destinationOffset:i*bytes
        destinationBytesPerRow:stride destinationBytesPerImage:bytes];
    }
    [enc endEncoding]; finish(c);
    const uint8_t *p=data.contents;
    size_t sum=0;
    for (size_t y=0;y<height;y++) {
        assert(!memcmp(p+stride*y,p+bytes+stride*y,width*4));
        for (size_t x=0;x<width;x++) sum+=p[y*stride+x*4];
    }
    assert(sum>width*height*4);
    printf("pixels=%zu exact checksum=%zu ",width*height,sum);
}
static void measure(id<MTLDevice> d,id<MTLCommandQueue> q,int w,int h,int W,int H,MTLPixelFormat fmt,int loops) {
    @autoreleasepool {
        MTLFXSpatialScalerDescriptor *cfg=[MTLFXSpatialScalerDescriptor new];
        cfg.inputWidth=w;cfg.inputHeight=h;cfg.outputWidth=W;cfg.outputHeight=H;
        cfg.colorTextureFormat=fmt;cfg.outputTextureFormat=fmt;
        id<MTLFXSpatialScaler> fx=[cfg newSpatialScalerWithDevice:d];assert(fx);
        id<MTLTexture> src=target(d,w,h,fmt,MTLStorageModeShared,MTLTextureUsageShaderRead);
        const MTLTextureUsage usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite|MTLTextureUsageRenderTarget;
        id<MTLTexture> temp=target(d,W,H,fmt,MTLStorageModePrivate,usage);
        id<MTLTexture> ref=target(d,W,H,fmt,MTLStorageModePrivate,usage);
        id<MTLTexture> direct=target(d,W,H,fmt,MTLStorageModePrivate,usage);
        uint32_t *pixels=malloc(w*h*4);
        for(int i=0;i<w*h;i++) {
            int x=i%w,y=i/w;
            pixels[i]=0xff000000u | (((x+y)&255)<<8) | ((((x/3)^(y/2))&255)<<16) | (x>w/2 && x<w/2+8 ? 255 : (y/8&1)*154);
        }
        [src replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:pixels bytesPerRow:w*4];
        free(pixels);
        id<MTLTexture> wrongUsage=target(d,W,H,fmt,MTLStorageModePrivate,MTLTextureUsageShaderRead);
        id<MTLTexture> wrongSize=target(d,W,H-1,fmt,MTLStorageModePrivate,usage);
        id<MTLTexture> shared=target(d,W,H,fmt,MTLStorageModeShared,usage);
        id<MTLTexture> wrongFormat=target(d,W,H,fmt==80?MTLPixelFormatRGBA8Unorm:MTLPixelFormatBGRA8Unorm,MTLStorageModePrivate,usage);
        id<MTLCommandBuffer> bad=[q commandBuffer];
        assert(!ideck_encode_spatial(bad,fx,src,src,nil));
        assert(!ideck_encode_spatial(bad,fx,nil,temp,nil));
        assert(!ideck_encode_spatial(bad,fx,src,wrongSize,nil));
        assert(!ideck_encode_spatial(bad,fx,src,wrongFormat,nil));
        assert(!ideck_encode_spatial(bad,fx,src,shared,nil));
        assert(!ideck_encode_spatial(bad,fx,src,wrongUsage,nil));
        assert(!fx.outputTexture && !fx.colorTexture);
        finish(bad);
        double t[2][128]={{0}};
        for(int r=-6;r<loops;r++)for(int j=0;j<2;j++) @autoreleasepool {
            int i=(r&1)^j;
            id<MTLCommandBuffer> c=[q commandBuffer];
            if(i) {
                assert(ideck_encode_spatial(c,fx,src,direct,nil));
                assert(!fx.outputTexture && !fx.colorTexture);
            } else {
                fx.colorTexture=src;fx.outputTexture=temp;fx.fence=nil;
                [fx encodeToCommandBuffer:c];
                id<MTLBlitCommandEncoder> blit=[c blitCommandEncoder];
                [blit copyFromTexture:temp toTexture:ref];
                [blit endEncoding];
            }
            finish(c);
            if(r>=0) t[i][r]=(c.GPUEndTime-c.GPUStartTime)*1e6;
        }
        compare(q,ref,direct);
        for (int i=0;i<2;i++)qsort(t[i],loops,sizeof(double),order);
        printf("fmt=%lu in=%dx%d out=%dx%d pairs=%d median_us=%.2f/%.2f p90_us=%.2f/%.2f\n",
               (unsigned long)fmt,w,h,W,H,loops,t[0][loops/2],t[1][loops/2],t[0][loops*9/10],t[1][loops*9/10]);
        if(fmt==MTLPixelFormatBGRA8Unorm){
            CAMetalLayer *layer=[CAMetalLayer layer];
            layer.device=d;layer.framebufferOnly=NO;layer.pixelFormat=fmt;layer.drawableSize=CGSizeMake(W,H);
            id<CAMetalDrawable> dr=[layer nextDrawable];
            if(dr){
                id<MTLCommandBuffer> command=[q commandBuffer];
                id<MTLTexture> tex=dr.texture;
                int ok=ideck_encode_spatial(command,fx,src,tex,nil);
                finish(command);
                if(ok) compare(q,ref,tex);
                printf("drawable private=%d usage=%lu direct=%d\n",tex.storageMode==MTLStorageModePrivate,(unsigned long)tex.usage,ok);
            }
        }
    }
}
int main(void) {
    @autoreleasepool {
        id<MTLDevice> device=MTLCreateSystemDefaultDevice();
        assert(device);
        id<MTLCommandQueue> queue=[device newCommandQueue];assert(queue);
        printf("%s\n",device.name.UTF8String);
        measure(device,queue,1158,756,2316,1512,MTLPixelFormatBGRA8Unorm,101);
        measure(device,queue,1440,940,2316,1512,MTLPixelFormatBGRA8Unorm,51);
        measure(device,queue,1448,946,2316,1512,MTLPixelFormatRGBA8Unorm,51);
        measure(device,queue,1280,720,1920,1080,MTLPixelFormatBGRA8Unorm,51);
    }
    return 0;
}
