#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#include <assert.h>
#include <math.h>
static id<MTLTexture> texture(id<MTLDevice> d, NSUInteger w, NSUInteger h, MTLPixelFormat f, MTLTextureUsage u) {
    MTLTextureDescriptor *td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
    td.storageMode=(u & (MTLTextureUsageShaderWrite|MTLTextureUsageRenderTarget))?MTLStorageModePrivate:MTLStorageModeShared;
    td.usage=u|MTLTextureUsageShaderRead;
    id<MTLTexture> t=[d newTextureWithDescriptor:td];assert(t);
    return t;
}
static int check(id<MTLDevice> d,id<MTLCommandQueue> q,int highres,int jittered,MTLPixelFormat fmt,MTLPixelFormat mask,int automatic) {
    @autoreleasepool {
    const NSUInteger w=772,h=504,mw=1158,mh=756,ow=2316,oh=1512;
    MTLFXTemporalScalerDescriptor *td=[MTLFXTemporalScalerDescriptor new];
    td.inputWidth=w;td.inputHeight=h;td.outputWidth=mw;td.outputHeight=mh;
    td.colorTextureFormat=fmt;td.depthTextureFormat=MTLPixelFormatR32Float;
    td.motionTextureFormat=MTLPixelFormatRG16Float;td.outputTextureFormat=fmt;
    td.autoExposureEnabled=automatic;
    if(mask) {
        td.reactiveMaskTextureEnabled=YES;
        td.reactiveMaskTextureFormat=mask;
    }
    td.inputContentPropertiesEnabled=YES;
    td.inputContentMinScale=1;td.inputContentMaxScale=2;
    td.requiresSynchronousInitialization=YES;
    if (@available(macOS 27.0,iOS 27.0,*)) {
        td.outputResolutionMotionVectorsEnabled=highres;
        td.jitteredMotionVectorsEnabled=jittered;
    }
    id<MTLFXTemporalScaler> t=[td newTemporalScalerWithDevice:d];
    MTLFXSpatialScalerDescriptor *sd=[MTLFXSpatialScalerDescriptor new];
    sd.inputWidth=mw;sd.inputHeight=mh;sd.outputWidth=ow;sd.outputHeight=oh;
    sd.colorTextureFormat=fmt;sd.outputTextureFormat=fmt;
    id<MTLFXSpatialScaler> s=[sd newSpatialScalerWithDevice:d];
    if (!t || !s) {printf("unsupported fmt=%lu temporal=%d spatial=%d\n",fmt,t!=nil,s!=nil);return 1;}
    printf("fmt=%lu mv=%d jittered=%d usages=%lu,%lu,%lu,%lu spatial=%lu,%lu\n",
           fmt,highres,jittered,t.colorTextureUsage,t.depthTextureUsage,t.motionTextureUsage,t.outputTextureUsage,
           s.colorTextureUsage,s.outputTextureUsage);
    id<MTLTexture> c=texture(d,w,h,fmt,t.colorTextureUsage);
    id<MTLTexture> z=texture(d,w,h,td.depthTextureFormat,t.depthTextureUsage);
    id<MTLTexture> v=texture(d,highres?mw:w,highres?mh:h,td.motionTextureFormat,t.motionTextureUsage);
    id<MTLTexture> m=texture(d,mw,mh,fmt,t.outputTextureUsage|s.colorTextureUsage);
    id<MTLTexture> o=texture(d,ow,oh,fmt,s.outputTextureUsage);
    t.colorTexture=c;t.depthTexture=z;t.motionTexture=v;t.outputTexture=m;
    t.motionVectorScaleX=1;t.motionVectorScaleY=1;t.depthReversed=YES;
    t.preExposure=1;t.inputContentWidth=w;t.inputContentHeight=h;
    s.colorTexture=m;s.outputTexture=o;
    uint32_t *pixels=calloc(mw*mh,4);
    if(mask) {
        t.reactiveMaskTexture=texture(d,w,h,mask,t.reactiveMaskTextureUsage);
        [t.reactiveMaskTexture replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:pixels bytesPerRow:4*w];
        printf("mask=%lu automatic=%d maskUsage=%lu\n",mask,automatic,t.reactiveMaskTextureUsage);
    }
    [v replaceRegion:MTLRegionMake2D(0,0,v.width,v.height) mipmapLevel:0 withBytes:pixels bytesPerRow:4*v.width];
    for (unsigned i=0;i<w*h;i++)pixels[i]=0x3f000000;
    [z replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:pixels bytesPerRow:4*w];
    for (unsigned i=0;i<w*h;i++)pixels[i]=i%w<w/2?0xff2020e0:0xffe02020;
    [c replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:pixels bytesPerRow:4*w];
    double total=0;
    for (unsigned i=0;i<14;i++) {
        id<MTLCommandBuffer> cb=[q commandBuffer];
        t.reset=(i==0);
        t.jitterOffsetX=i%2?.25:-.25;
        t.jitterOffsetY=i%2?-.25:.25;
        [t encodeToCommandBuffer:cb];[s encodeToCommandBuffer:cb];
        [cb commit];[cb waitUntilCompleted];
        if(cb.status!=MTLCommandBufferStatusCompleted) {NSLog(@"error %@",cb.error);abort();}
        if(i>=4)total+=1000.*(cb.GPUEndTime-cb.GPUStartTime);
    }
    int bad=0;
    for (id<MTLTexture> stage in @[m,o]) {
        NSUInteger width=stage.width, height=stage.height;
        id<MTLBuffer> buf=[d newBufferWithLength:width*height*4 options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> copy=[q commandBuffer];
        id<MTLBlitCommandEncoder> blit=[copy blitCommandEncoder];
        [blit copyFromTexture:stage sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                sourceSize:MTLSizeMake(width,height,1) toBuffer:buf destinationOffset:0
                destinationBytesPerRow:width*4 destinationBytesPerImage:width*height*4];
        [blit endEncoding];[copy commit];[copy waitUntilCompleted];
        assert(copy.status==MTLCommandBufferStatusCompleted);
        for (int k=0;k<9;k++) {
            memcpy(pixels,(uint32_t *)buf.contents+((k+1)*height/10)*width,width*4);
            for (int x=16;x<(int)width-16;x++){
                if (abs(x-(int)width/2)<16) continue;
                int r=pixels[x]&255,b=(pixels[x]>>16)&255;
                if ((x<width/2?r-b:b-r)<65) bad++;
            }
        }
    }
    free(pixels);
    printf("result bad=%d GPU_ms=%.4f\n",bad,total/10.);
    return bad?2:0;
    }
}
int main(void) { @autoreleasepool {
    setbuf(stdout,NULL);
    id<MTLDevice> d=MTLCreateSystemDefaultDevice();
    id<MTLCommandQueue> q=[d newCommandQueue];
    printf("device=%s OS=%s min=%.2f max=%.2f MTLFX=%d/%d MTL4FX=%d/%d\n",
            d.name.UTF8String,NSProcessInfo.processInfo.operatingSystemVersionString.UTF8String,
            [MTLFXTemporalScalerDescriptor supportedInputContentMinScaleForDevice:d],
            [MTLFXTemporalScalerDescriptor supportedInputContentMaxScaleForDevice:d],
            [MTLFXTemporalScalerDescriptor supportsDevice:d],[MTLFXSpatialScalerDescriptor supportsDevice:d],
            [MTLFXTemporalScalerDescriptor supportsMetal4FX:d],[MTLFXSpatialScalerDescriptor supportsMetal4FX:d]);
    int r=check(d,q,0,0,MTLPixelFormatBGRA8Unorm,0,1);
    r|=check(d,q,1,1,MTLPixelFormatBGRA8Unorm,0,1);
    r|=check(d,q,0,0,MTLPixelFormatRGBA8Unorm,0,1);
    r|=check(d,q,1,1,MTLPixelFormatBGRA8Unorm,MTLPixelFormatR8Unorm,1);
    r|=check(d,q,0,0,MTLPixelFormatBGRA8Unorm,MTLPixelFormatR16Float,0);
    r|=check(d,q,0,0,MTLPixelFormatBGRA8Unorm,MTLPixelFormatR32Float,0);
    return r;
}}
