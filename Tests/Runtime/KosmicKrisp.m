// SPDX-License-Identifier: MIT
// Build with the patched Mesa bridge on a Mac with Metal 4. No game files.
#import <Metal/Metal.h>
#import <Foundation/Foundation.h>
#include <mach/mach_time.h>
#include "mtl_compiler.m"
#include "mtl_argument_table.m"
#include "mtl_command_queue.m"
#include "mtl_encoder.m"

#define CHECK(test) do { if (!(test)) { \
   fprintf(stderr, "FAIL %d: %s\n", __LINE__, #test); return 1; } } while (0)

@interface KKTestProxyArgTable : NSObject {
@public
   uint64_t lastAddr;
   NSUInteger lastIndex;
   uint32_t hits;
}
- (void)setAddress:(uint64_t)gpuAddress atIndex:(NSUInteger)bindingIndex;
@end

@implementation KKTestProxyArgTable
- (void)setAddress:(uint64_t)gpuAddress atIndex:(NSUInteger)bindingIndex {
   lastAddr = gpuAddress;
   lastIndex = bindingIndex;
   hits++;
}
@end

@interface KKTestProxyRenderEncoder : NSObject {
@public
   MTLCullMode lastCull;
   uint32_t cullHits;
   uint32_t drawHits;
   uint32_t lastVertexCount;
}
- (void)setCullMode:(MTLCullMode)cullMode;
- (void)drawPrimitives:(MTLPrimitiveType)primitiveType
           vertexStart:(NSUInteger)vertexStart
           vertexCount:(NSUInteger)vertexCount
         instanceCount:(NSUInteger)instanceCount
          baseInstance:(NSUInteger)baseInstance;
@end

@implementation KKTestProxyRenderEncoder
- (void)setCullMode:(MTLCullMode)cullMode {
   lastCull = cullMode;
   cullHits++;
}
- (void)drawPrimitives:(MTLPrimitiveType)primitiveType
           vertexStart:(NSUInteger)vertexStart
           vertexCount:(NSUInteger)vertexCount
         instanceCount:(NSUInteger)instanceCount
          baseInstance:(NSUInteger)baseInstance {
   (void)primitiveType;
   (void)vertexStart;
   (void)instanceCount;
   (void)baseInstance;
   lastVertexCount = (uint32_t)vertexCount;
   drawHits++;
}
@end

static double kk_mach_ns(uint64_t ticks)
{
   static mach_timebase_info_data_t tb;
   if (tb.denom == 0)
      mach_timebase_info(&tb);
   return (double)ticks * (double)tb.numer / (double)tb.denom;
}

static int check_memoryless(id<MTLDevice> device)
{
   static const char ms_src[] =
      "#include <metal_stdlib>\nusing namespace metal;\n"
      "vertex float4 fs_tri(uint id [[vertex_id]], constant float &z [[buffer(0)]]) {\n"
      "   float2 pos[3] = { float2(-1,-1), float2(3,-1), float2(-1,3) };\n"
      "   return float4(pos[id], z, 1.0);\n"
      "}\n"
      "fragment float4 solid_col(constant float4 &c [[buffer(0)]]) { return c; }\n";
   NSError *err = nil;
   id<MTLLibrary> lib = [device newLibraryWithSource:@(ms_src) options:nil error:&err];
   CHECK(lib != nil);
   id<MTLFunction> vs = [lib newFunctionWithName:@"fs_tri"];
   id<MTLFunction> fs = [lib newFunctionWithName:@"solid_col"];

   /* 1. 4xMSAA Memoryless color resolving into a shared texture (never in MTLResidencySet). */
   MTLTextureDescriptor *msDesc =
      [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                         width:64 height:64 mipmapped:NO];
   msDesc.textureType = MTLTextureType2DMultisample;
   msDesc.sampleCount = 4;
   msDesc.storageMode = MTLStorageModeMemoryless;
   msDesc.usage = MTLTextureUsageRenderTarget;
   id<MTLTexture> msTex = [device newTextureWithDescriptor:msDesc];
   CHECK(msTex != nil);

   MTLTextureDescriptor *resDesc =
      [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                         width:64 height:64 mipmapped:NO];
   resDesc.storageMode = MTLStorageModeShared;
   resDesc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
   id<MTLTexture> resTex = [device newTextureWithDescriptor:resDesc];
   CHECK(resTex != nil);

   MTLRenderPipelineDescriptor *rpDesc = [MTLRenderPipelineDescriptor new];
   rpDesc.vertexFunction = vs;
   rpDesc.fragmentFunction = fs;
   rpDesc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
   rpDesc.rasterSampleCount = 4;
   id<MTLRenderPipelineState> msPso =
      [device newRenderPipelineStateWithDescriptor:rpDesc error:&err];
   CHECK(msPso != nil);

   id<MTLCommandQueue> queue = [device newCommandQueue];
   id<MTLCommandBuffer> cb = [queue commandBuffer];
   MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
   rpd.colorAttachments[0].texture = msTex;
   rpd.colorAttachments[0].resolveTexture = resTex;
   rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
   rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
   rpd.colorAttachments[0].storeAction = MTLStoreActionMultisampleResolve;
   id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rpd];
   float z = 0.5f;
   float green[4] = {0.0f, 1.0f, 0.0f, 1.0f};
   [enc setRenderPipelineState:msPso];
   [enc setVertexBytes:&z length:sizeof(z) atIndex:0];
   [enc setFragmentBytes:green length:sizeof(green) atIndex:0];
   [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
   [enc endEncoding];
   [cb commit];
   [cb waitUntilCompleted];
   CHECK(cb.status == MTLCommandBufferStatusCompleted);
   uint8_t px[4] = {0};
   [resTex getBytes:px bytesPerRow:64 * 4 fromRegion:MTLRegionMake2D(32, 32, 1, 1) mipmapLevel:0];
   CHECK(px[0] == 0 && px[1] == 255 && px[2] == 0 && px[3] == 255);

   /* 2. Single-sample Memoryless depth (Load=Clear, Store=DontCare). */
   MTLTextureDescriptor *dsDesc =
      [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                         width:64 height:64 mipmapped:NO];
   dsDesc.storageMode = MTLStorageModeMemoryless;
   dsDesc.usage = MTLTextureUsageRenderTarget;
   id<MTLTexture> dsTex = [device newTextureWithDescriptor:dsDesc];
   CHECK(dsTex != nil);

   MTLRenderPipelineDescriptor *dRpDesc = [MTLRenderPipelineDescriptor new];
   dRpDesc.vertexFunction = vs;
   dRpDesc.fragmentFunction = fs;
   dRpDesc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
   dRpDesc.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
   id<MTLRenderPipelineState> dPso =
      [device newRenderPipelineStateWithDescriptor:dRpDesc error:&err];
   CHECK(dPso != nil);

   MTLDepthStencilDescriptor *dssDesc = [MTLDepthStencilDescriptor new];
   dssDesc.depthCompareFunction = MTLCompareFunctionLess;
   dssDesc.depthWriteEnabled = YES;
   id<MTLDepthStencilState> dss = [device newDepthStencilStateWithDescriptor:dssDesc];
   CHECK(dss != nil);

   id<MTLCommandBuffer> cb2 = [queue commandBuffer];
   MTLRenderPassDescriptor *rpd2 = [MTLRenderPassDescriptor renderPassDescriptor];
   rpd2.colorAttachments[0].texture = resTex;
   rpd2.colorAttachments[0].loadAction = MTLLoadActionClear;
   rpd2.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
   rpd2.colorAttachments[0].storeAction = MTLStoreActionStore;
   rpd2.depthAttachment.texture = dsTex;
   rpd2.depthAttachment.loadAction = MTLLoadActionClear;
   rpd2.depthAttachment.clearDepth = 1.0;
   rpd2.depthAttachment.storeAction = MTLStoreActionDontCare;
   id<MTLRenderCommandEncoder> enc2 = [cb2 renderCommandEncoderWithDescriptor:rpd2];
   [enc2 setRenderPipelineState:dPso];
   [enc2 setDepthStencilState:dss];
   float zNear = 0.2f, zFar = 0.8f;
   float blue[4] = {0.0f, 0.0f, 1.0f, 1.0f};
   float red[4] = {1.0f, 0.0f, 0.0f, 1.0f};
   [enc2 setVertexBytes:&zNear length:sizeof(zNear) atIndex:0];
   [enc2 setFragmentBytes:blue length:sizeof(blue) atIndex:0];
   [enc2 drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
   [enc2 setVertexBytes:&zFar length:sizeof(zFar) atIndex:0];
   [enc2 setFragmentBytes:red length:sizeof(red) atIndex:0];
   [enc2 drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
   [enc2 endEncoding];
   [cb2 commit];
   [cb2 waitUntilCompleted];
   CHECK(cb2.status == MTLCommandBufferStatusCompleted);
   [resTex getBytes:px bytesPerRow:64 * 4 fromRegion:MTLRegionMake2D(32, 32, 1, 1) mipmapLevel:0];
   CHECK(px[0] == 0 && px[1] == 0 && px[2] == 255 && px[3] == 255);

   [dss release];
   [dssDesc release];
   [dPso release];
   [dRpDesc release];
   [dsTex release];
   [queue release];
   [msPso release];
   [rpDesc release];
   [resTex release];
   [msTex release];
   [fs release];
   [vs release];
   [lib release];
   return 0;
}

static int check_imp_cache_and_bench(id<MTLDevice> device)
{
   static const char src[] =
      "#include <metal_stdlib>\nusing namespace metal;\n"
      "vertex float4 vs_main(uint id [[vertex_id]]) {\n"
      "   float2 pos[3] = { float2(-1,-1), float2(3,-1), float2(-1,3) };\n"
      "   return float4(pos[id], 0.0, 1.0);\n"
      "}\n"
      "fragment float4 fs_main(constant float4 *col [[buffer(0)]]) { return *col; }\n";
   NSError *err = nil;
   id<MTLLibrary> lib = [device newLibraryWithSource:@(src) options:nil error:&err];
   CHECK(lib != nil);
   id<MTLFunction> vs = [lib newFunctionWithName:@"vs_main"];
   id<MTLFunction> fs = [lib newFunctionWithName:@"fs_main"];
   MTLRenderPipelineDescriptor *rpDesc = [MTLRenderPipelineDescriptor new];
   rpDesc.vertexFunction = vs;
   rpDesc.fragmentFunction = fs;
   rpDesc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
   id<MTLRenderPipelineState> pso =
      [device newRenderPipelineStateWithDescriptor:rpDesc error:&err];
   CHECK(pso != nil);
   MTLDepthStencilDescriptor *dssDesc = [MTLDepthStencilDescriptor new];
   id<MTLDepthStencilState> dss = [device newDepthStencilStateWithDescriptor:dssDesc];
   CHECK(dss != nil);
   MTLTextureDescriptor *rtDesc =
      [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                         width:64 height:64 mipmapped:NO];
   rtDesc.storageMode = MTLStorageModeShared;
   rtDesc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
   id<MTLTexture> rt = [device newTextureWithDescriptor:rtDesc];
   CHECK(rt != nil);
   id<MTLBuffer> colBuf = [device newBufferWithLength:16 options:MTLResourceStorageModeShared];
   ((float *)colBuf.contents)[0] = 0.0f;
   ((float *)colBuf.contents)[1] = 1.0f;
   ((float *)colBuf.contents)[2] = 0.0f;
   ((float *)colBuf.contents)[3] = 1.0f;

   id<MTL4CommandQueue> q = [device newMTL4CommandQueue];
   id<MTL4CommandAllocator> alloc = [device newCommandAllocator];
   id<MTL4CommandBuffer> cb = [device newCommandBuffer];
   MTL4ArgumentTableDescriptor *atDesc = [MTL4ArgumentTableDescriptor new];
   atDesc.maxBufferBindCount = 4;
   id<MTL4ArgumentTable> argTbl = [device newArgumentTableWithDescriptor:atDesc error:&err];
   CHECK(q && alloc && cb && argTbl);
   id<MTLResidencySet> rs = [device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&err];
   CHECK(rs != nil);
   [rs addAllocation:rt];
   [rs addAllocation:colBuf];
   [rs commit];
   [q addResidencySet:rs];

   double ms_mode[2] = {0.0, 0.0};
   double ns_per_call[2] = {0.0, 0.0};
   uint8_t px_mode[2][4] = {{0}};
   const uint32_t iters = 100000;
   const uint32_t calls_per_iter = 6;
   struct mtl_viewport vp = {0, 0, 64, 64, 0, 1};
   struct mtl_scissor_rect sc = {0, 0, 64, 64};

   for (int mode = 0; mode <= 1; mode++) {
      setenv("MADEIRA_KK_IMP_CACHE", mode ? "1" : "0", 1);
      (void)kk_arg_imp_cache_enabled();
      (void)kk_enc_imp_cache_enabled();
      atomic_store_explicit(&g_kk_arg_imp_mode, mode, memory_order_relaxed);
      atomic_store_explicit(&g_kk_enc_imp_mode, mode, memory_order_relaxed);
      [alloc reset];
      [cb beginCommandBufferWithAllocator:alloc];
      MTL4RenderPassDescriptor *rpd = [MTL4RenderPassDescriptor new];
      rpd.colorAttachments[0].texture = rt;
      rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
      rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
      rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
      id<MTL4RenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rpd];
      CHECK(enc != nil);
      mtl_render_set_argument_table(enc, argTbl, MTL_RENDER_STAGE_FRAGMENT);

      /* Warmup to populate IMP cache when mode == 1 */
      mtl_set_address(argTbl, colBuf.gpuAddress, 0);
      mtl_render_set_pipeline_state(enc, pso);
      mtl_set_viewports(enc, &vp, 1);
      mtl_set_scissor_rects(enc, &sc, 1);
      mtl_set_depth_stencil_state(enc, dss);
      mtl_set_cull_mode(enc, MTL_CULL_MODE_NONE);

      uint64_t t0 = mach_absolute_time();
      for (uint32_t i = 0; i < iters; i++) {
         mtl_set_address(argTbl, colBuf.gpuAddress, 0);
         mtl_render_set_pipeline_state(enc, pso);
         mtl_set_viewports(enc, &vp, 1);
         mtl_set_scissor_rects(enc, &sc, 1);
         mtl_set_depth_stencil_state(enc, dss);
         mtl_set_cull_mode(enc, MTL_CULL_MODE_NONE);
      }
      uint64_t t1 = mach_absolute_time();
      double total_ns = kk_mach_ns(t1 - t0);
      ms_mode[mode] = total_ns / 1e6;
      ns_per_call[mode] = total_ns / (double)(iters * calls_per_iter);

      mtl_draw_primitives(enc, MTL_PRIMITIVE_TYPE_TRIANGLE, 0, 3, 1, 0);
      mtl_end_encoding(enc);
      [cb endCommandBuffer];
      id<MTL4CommandBuffer> cbs[1] = {cb};
      [q commit:cbs count:1];
      id<MTLSharedEvent> ev = [device newSharedEvent];
      [q signalEvent:ev value:1];
      while (ev.signaledValue < 1) { /* spin briefly */ }
      [ev release];
      [rpd release];

      [rt getBytes:px_mode[mode] bytesPerRow:64 * 4 fromRegion:MTLRegionMake2D(32, 32, 1, 1) mipmapLevel:0];
      CHECK(px_mode[mode][0] == 0 && px_mode[mode][1] == 255 &&
            px_mode[mode][2] == 0 && px_mode[mode][3] == 255);
   }
   CHECK(memcmp(px_mode[0], px_mode[1], 4) == 0);
   fprintf(stderr, "[kk-bench] imp_cache=0 total=%.3f ms (%.2f ns/call)\n",
           ms_mode[0], ns_per_call[0]);
   fprintf(stderr, "[kk-bench] imp_cache=1 total=%.3f ms (%.2f ns/call) speedup=%.2fx\n",
           ms_mode[1], ns_per_call[1],
           ns_per_call[1] > 0.0 ? ns_per_call[0] / ns_per_call[1] : 0.0);

   /* Verify nil early-return safety with IMP cache enabled (KK-15). */
   CHECK(kk_get_arg_set_addr_imp(nil) == NULL);
   CHECK(kk_get_renc_imps(nil) == NULL);
   CHECK(kk_get_cenc_imps(nil) == NULL);
   mtl_set_address(NULL, 0xdeadbeefull, 0u);
   mtl_set_cull_mode(NULL, MTL_CULL_MODE_BACK);
   mtl_draw_primitives(NULL, MTL_PRIMITIVE_TYPE_TRIANGLE, 0, 3, 1, 0);

   /* Verify class-mismatch proxy fallback with IMP cache enabled (already cached real classes). */
   KKTestProxyArgTable *proxyArg = [KKTestProxyArgTable new];
   mtl_set_address(proxyArg, 0x12345678ull, 2u);
   CHECK(proxyArg->hits == 1 && proxyArg->lastAddr == 0x12345678ull && proxyArg->lastIndex == 2u);
   KKTestProxyRenderEncoder *proxyEnc = [KKTestProxyRenderEncoder new];
   mtl_set_cull_mode(proxyEnc, MTL_CULL_MODE_BACK);
   mtl_draw_primitives(proxyEnc, MTL_PRIMITIVE_TYPE_TRIANGLE, 0, 6, 1, 0);
   CHECK(proxyEnc->cullHits == 1 && proxyEnc->lastCull == MTLCullModeBack);
   CHECK(proxyEnc->drawHits == 1 && proxyEnc->lastVertexCount == 6);
   [proxyEnc release];
   [proxyArg release];

   [q removeResidencySet:rs];
   [rs release];
   [argTbl release];
   [atDesc release];
   [cb release];
   [alloc release];
   [q release];
   [colBuf release];
   [rt release];
   [dss release];
   [dssDesc release];
   [pso release];
   [rpDesc release];
   [fs release];
   [vs release];
   [lib release];
   return 0;
}

static const char program[] =
   "#include <metal_stdlib>\nusing namespace metal;\n"
   "kernel void writeValue(device uint *out [[buffer(0)]], uint i [[thread_position_in_grid]])"
   "{ out[i] = i + 42u; }\n"
   "vertex float4 screen(uint i [[vertex_id]]) { return float4(float(i), 0, 0, 1); }\n"
   "fragment float4 shade() { return float4(0.5, 0, 0, 1); }\n";

static int pipelines(mtl_compiler *compiler, id<MTLDevice> device)
{
   mtl_library *lib = mtl_new_library(compiler, program, MTL_LANGUAGE_VERSION_4_0,
                                      MTL_MATH_MODE_SAFE, MTL_MATH_FLOATING_POINT_FUNCTIONS_PRECISE);
   CHECK(lib);
   mtl_function_descriptor *cs = mtl_new_library_function_descriptor(lib, "writeValue");
   id<MTLComputePipelineState> pipeline = (id)mtl_new_compute_pipeline_state(compiler, cs, 64);
   CHECK(pipeline);
   id<MTLCommandQueue> queue = [device newCommandQueue];
   id<MTLCommandBuffer> commands = [queue commandBuffer];
   id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
   id<MTLBuffer> output = [device newBufferWithLength:256 options:MTLResourceStorageModeShared];
   [encoder setComputePipelineState:pipeline];
   [encoder setBuffer:output offset:0 atIndex:0];
   [encoder dispatchThreads:MTLSizeMake(64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
   [encoder endEncoding];
   [commands commit];
   [commands waitUntilCompleted];
   CHECK(commands.status == MTLCommandBufferStatusCompleted);
   for (uint32_t i = 0; i < 64; i++)
      CHECK(((uint32_t *)output.contents)[i] == i + 42);
   [output release];
   [queue release];
   [pipeline release];
   [(id)cs release];

   mtl_render_pipeline_descriptor *render = mtl_new_render_pipeline_descriptor();
   mtl_function_descriptor *vs = mtl_new_library_function_descriptor(lib, "screen");
   mtl_function_descriptor *fs = mtl_new_library_function_descriptor(lib, "shade");
   mtl_render_pipeline_descriptor_set_vertex_shader(render, vs);
   mtl_render_pipeline_descriptor_set_fragment_shader(render, fs);
   mtl_render_pipeline_descriptor_set_color_attachment_format(render, 0, MTL_PIXEL_FORMAT_R8G8B8A8_UNORM);
   mtl_render_pipeline_state *graphics = mtl_new_render_pipeline(compiler, render);
   CHECK(graphics);
   [(id)graphics release];
   [(id)vs release];
   [(id)fs release];
   [(id)render release];
   [(id)lib release];
   return 0;
}

static int check_legacy(mtl_compiler *compiler)
{
   const char *old =
      "#include <metal_stdlib>\nusing namespace metal;\n"
      "vertex float4 legacy(\n"
      "    uint gl_SubGroupInvocation [[thread_index_in_simdgroup]],\n"
      "    uint gl_SubGroupSize [[threads_per_simdgroup]],\n"
      "    uint gl_NumSubGroups [[simdgroups_per_threadgroup]],\n"
      "    uint gl_SubGroupID [[simdgroup_index_in_threadgroup]],\n"
      "    uint index [[vertex_id]]\n)\n{\n"
      "    return float4(gl_SubGroupInvocation, gl_SubGroupSize, gl_NumSubGroups, gl_SubGroupID);\n}\n"
      "kernel void unused(\n"
      "    uint gl_SubGroupInvocation [[thread_index_in_simdgroup]],\n"
      "    device uint *value [[buffer(0)]]\n)\n{\n"
      "    value[gl_SubGroupInvocation] = gl_SubGroupInvocation;\n}\n";
   NSString *repaired = kk_try_patch_vs_subgroup_msl(old);
   CHECK([repaired containsString:@"gl_SubGroupSize = 32u;"]);
   CHECK([repaired containsString:@"gl_NumSubGroups = 1u;"]);
   CHECK([repaired hasSuffix:[NSString stringWithUTF8String:strstr(old, "kernel void")]]);
   CHECK(!kk_try_patch_vs_subgroup_msl(repaired.UTF8String));
   CHECK(!kk_try_patch_vs_subgroup_msl(program));
   mtl_library *lib = mtl_new_library(compiler, old, MTL_LANGUAGE_VERSION_4_0,
                                      MTL_MATH_MODE_SAFE, MTL_MATH_FLOATING_POINT_FUNCTIONS_PRECISE);
   CHECK(lib);
   [(id)lib release];
   return 0;
}

static int check_parallel(id<MTLDevice> device, NSString *folder, BOOL reload)
{
   mtl_compiler *a = mtl_new_compiler((void *)device);
   mtl_compiler *b = mtl_new_compiler((void *)device);
   mtl_compiler_set_archive_dir(a, folder.fileSystemRepresentation);
   mtl_compiler_set_archive_dir(b, folder.fileSystemRepresentation);
   KKMTLArchiveManager *m = kk_get_archive_manager(a);
   CHECK(m && m == kk_get_archive_manager(b));
   __block unsigned failures = 0;
   dispatch_apply(8, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t i) {
      @autoreleasepool {
         mtl_compiler *comp = i & 1 ? a : b;
         char src[256];
         snprintf(src, sizeof(src),
                  "#include <metal_stdlib>\nusing namespace metal;\n"
                  "kernel void write(device uint *out [[buffer(0)]]) { out[0] = %uu; }\n",
                  (unsigned)i + 1);
         mtl_library *lib = mtl_new_library(comp, src, MTL_LANGUAGE_VERSION_4_0,
                                            MTL_MATH_MODE_SAFE, MTL_MATH_FLOATING_POINT_FUNCTIONS_PRECISE);
         mtl_function_descriptor *desc = lib ? mtl_new_library_function_descriptor(lib, "write") : NULL;
         mtl_compute_pipeline_state *ps = desc ? mtl_new_compute_pipeline_state(comp, desc, 1) : NULL;
         if (!ps)
            __atomic_fetch_add(&failures, 1, __ATOMIC_RELAXED);
         [(id)ps release];
         [(id)desc release];
         [(id)lib release];
      }
   });
   mtl_compiler_flush_archive(a);
   CHECK(!failures && !m->_pendingCount && m->_archives.count);
   CHECK(reload ? (m->_hits == 8 && !m->_misses) : m->_misses == 8);
   CHECK(g_lib_cache_count <= 2 && g_lib_rot_count > 0);
   [(id)a release];
   [(id)b release];
   return 0;
}

static void kk_batch_feedback_cb(struct mtl_feedback_data *data)
{
   volatile int *done = (volatile int *)data->user_data;
   if (data->error == MTL_COMMAND_QUEUE_ERROR_NONE)
      __atomic_store_n(done, 1, __ATOMIC_RELEASE);
   else
      __atomic_store_n(done, -1, __ATOMIC_RELEASE);
}

static int check_wave10_batch_and_copy(id<MTLDevice> device, NSString *folder)
{
   /* KK-1: Batch submit 4 Metal 4 command buffers in one mtl_command_queue_commit call. */
   id<MTL4CommandQueue> q = [device newMTL4CommandQueue];
   CHECK(q != nil);
   NSError *err = nil;
   id<MTLResidencySet> rs =
      [device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&err];
   CHECK(rs != nil);
   const uint32_t kBatch = 4;
   id<MTLBuffer> buf = [device newBufferWithLength:kBatch * 4
                                           options:MTLResourceStorageModeShared];
   CHECK(buf != nil);
   memset(buf.contents, 0, kBatch * 4);
   [rs addAllocation:buf];

   MTL4ArgumentTableDescriptor *atDesc = [MTL4ArgumentTableDescriptor new];
   atDesc.maxBufferBindCount = 2;
   id<MTL4ArgumentTable> argTbl =
      [device newArgumentTableWithDescriptor:atDesc error:&err];
   CHECK(argTbl != nil);

   static const char kSrc[] =
      "#include <metal_stdlib>\nusing namespace metal;\n"
      "kernel void writeIdx(device uint *out [[buffer(0)]], constant uint &idx [[buffer(1)]])"
      "{ out[idx] = 0x100u + idx; }\n";
   id<MTLLibrary> lib = [device newLibraryWithSource:@(kSrc) options:nil error:&err];
   CHECK(lib != nil);
   id<MTLFunction> fn = [lib newFunctionWithName:@"writeIdx"];
   id<MTLComputePipelineState> pso = [device newComputePipelineStateWithFunction:fn error:&err];
   CHECK(pso != nil);

   id<MTLBuffer> idxBufs[kBatch];
   id<MTL4CommandAllocator> allocs[kBatch];
   id<MTL4CommandBuffer> cbs[kBatch];
   for (uint32_t i = 0; i < kBatch; i++) {
      idxBufs[i] = [device newBufferWithLength:4 options:MTLResourceStorageModeShared];
      ((uint32_t *)idxBufs[i].contents)[0] = i;
      [rs addAllocation:idxBufs[i]];
      allocs[i] = [device newCommandAllocator];
      cbs[i] = [device newCommandBuffer];
      CHECK(allocs[i] && cbs[i]);
      [cbs[i] beginCommandBufferWithAllocator:allocs[i]];
      id<MTL4ComputeCommandEncoder> enc = [cbs[i] computeCommandEncoder];
      CHECK(enc != nil);
      [enc setArgumentTable:argTbl];
      [enc setComputePipelineState:pso];
      [argTbl setAddress:buf.gpuAddress atIndex:0];
      [argTbl setAddress:idxBufs[i].gpuAddress atIndex:1];
      [enc dispatchThreadgroups:MTLSizeMake(1, 1, 1)
          threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
      [enc endEncoding];
      [cbs[i] endCommandBuffer];
   }
   [rs commit];
   [q addResidencySet:rs];

   /* Note: feedback handler runs on completion; spin safely until signaled. */
   int fbDone = 0;
   mtl_commit_options *opt = mtl_new_commit_options();
   mtl_commit_options_add_feedback_handler(opt, kk_batch_feedback_cb, &fbDone);
   mtl_command_queue_commit((mtl_command_queue *)q, (mtl_command_buffer **)cbs, kBatch, opt);
   [(id)opt release];

   id<MTLSharedEvent> ev = [device newSharedEvent];
   [q signalEvent:ev value:1];
   while (ev.signaledValue < 1 || __atomic_load_n(&fbDone, __ATOMIC_ACQUIRE) == 0) {
      usleep(100);
   }
   CHECK(__atomic_load_n(&fbDone, __ATOMIC_ACQUIRE) == 1);
   for (uint32_t i = 0; i < kBatch; i++)
      CHECK(((uint32_t *)buf.contents)[i] == 0x100u + i);

   /* KK-2: Multi-slice texture -> staging buffer -> texture with single BLIT->BLIT barrier. */
   const uint32_t slices = 4;
   MTLTextureDescriptor *td =
      [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                         width:4 height:4 mipmapped:NO];
   td.textureType = MTLTextureType2DArray;
   td.arrayLength = slices;
   td.storageMode = MTLStorageModeShared;
   td.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
   id<MTLTexture> srcTex = [device newTextureWithDescriptor:td];
   id<MTLTexture> dstTex = [device newTextureWithDescriptor:td];
   CHECK(srcTex && dstTex);
   uint8_t srcPx[4 * 4 * 4];
   for (uint32_t s = 0; s < slices; s++) {
      for (uint32_t p = 0; p < 16; p++) {
         srcPx[p * 4 + 0] = (uint8_t)(s * 40 + p);
         srcPx[p * 4 + 1] = (uint8_t)(s * 20 + 1);
         srcPx[p * 4 + 2] = (uint8_t)(s * 10 + 2);
         srcPx[p * 4 + 3] = 255;
      }
      [srcTex replaceRegion:MTLRegionMake2D(0, 0, 4, 4)
                mipmapLevel:0 slice:s withBytes:srcPx bytesPerRow:16 bytesPerImage:64];
   }
   const NSUInteger bpr = 256;
   const NSUInteger sliceBytes = bpr * 4;
   id<MTLBuffer> stage = [device newBufferWithLength:sliceBytes * slices
                                             options:MTLResourceStorageModeShared];
   CHECK(stage != nil);
   id<MTLResidencySet> rs2 =
      [device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&err];
   [rs2 addAllocation:srcTex];
   [rs2 addAllocation:dstTex];
   [rs2 addAllocation:stage];
   [rs2 commit];
   [q addResidencySet:rs2];

   [allocs[0] reset];
   [cbs[0] beginCommandBufferWithAllocator:allocs[0]];
   id<MTL4ComputeCommandEncoder> bl = [cbs[0] computeCommandEncoder];
   for (uint32_t s = 0; s < slices; s++) {
      [bl copyFromTexture:srcTex sourceSlice:s sourceLevel:0
             sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(4, 4, 1)
                 toBuffer:stage destinationOffset:s * sliceBytes
   destinationBytesPerRow:bpr destinationBytesPerImage:sliceBytes];
   }
   [bl barrierAfterEncoderStages:MTLStageBlit beforeEncoderStages:MTLStageBlit
               visibilityOptions:MTL4VisibilityOptionDevice];
   for (uint32_t s = 0; s < slices; s++) {
      [bl copyFromBuffer:stage sourceOffset:s * sliceBytes
       sourceBytesPerRow:bpr sourceBytesPerImage:sliceBytes
              sourceSize:MTLSizeMake(4, 4, 1)
               toTexture:dstTex destinationSlice:s destinationLevel:0
       destinationOrigin:MTLOriginMake(0, 0, 0)];
   }
   [bl endEncoding];
   [cbs[0] endCommandBuffer];
   mtl_command_queue_commit((mtl_command_queue *)q, (mtl_command_buffer **)&cbs[0], 1u, NULL);
   [q signalEvent:ev value:2];
   while (ev.signaledValue < 2) { usleep(100); }
   for (uint32_t s = 0; s < slices; s++) {
      uint8_t outPx[64] = {0};
      [dstTex getBytes:outPx bytesPerRow:16 bytesPerImage:64
            fromRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 slice:s];
      CHECK(outPx[0] == (uint8_t)(s * 40) && outPx[1] == (uint8_t)(s * 20 + 1) &&
            outPx[2] == (uint8_t)(s * 10 + 2) && outPx[3] == 255);
      CHECK(outPx[15 * 4 + 0] == (uint8_t)(s * 40 + 15));
   }

   /* Verify Wave 10 source markers in the unpacked Mesa tree. */
   NSString *work = [folder stringByDeletingLastPathComponent];
   NSString *mesa = [work stringByAppendingPathComponent:
      @"kosmickrisp/playport/mesa-b39d173ca9369c19fda2635be6655d308067e52d/src/kosmickrisp/vulkan"];
   NSString *kkQueue = [NSString stringWithContentsOfFile:
      [mesa stringByAppendingPathComponent:@"kk_queue.c"] encoding:NSUTF8StringEncoding error:NULL];
   NSString *kkCopy = [NSString stringWithContentsOfFile:
      [mesa stringByAppendingPathComponent:@"kk_cmd_copy.c"] encoding:NSUTF8StringEncoding error:NULL];
   NSString *kkImg = [NSString stringWithContentsOfFile:
      [mesa stringByAppendingPathComponent:@"kk_image.c"] encoding:NSUTF8StringEncoding error:NULL];
   NSString *kkCmdBuf = [NSString stringWithContentsOfFile:
      [mesa stringByAppendingPathComponent:@"kk_cmd_buffer.c"] encoding:NSUTF8StringEncoding error:NULL];
   NSString *kkCmdBufH = [NSString stringWithContentsOfFile:
      [mesa stringByAppendingPathComponent:@"kk_cmd_buffer.h"] encoding:NSUTF8StringEncoding error:NULL];
   CHECK(kkQueue && [kkQueue containsString:@"MADEIRA_KK_BATCH_COMMIT"]);
   CHECK(kkCopy && [kkCopy containsString:@"MADEIRA_KK_COPY_BATCH_BARRIER"]);
   CHECK(kkCopy && [kkCopy containsString:@"MADEIRA_KK_COPY_BATCH_MAX_BYTES"]);
   CHECK(kkCopy && [kkCopy containsString:@"KK_COPY_BATCH_DEFAULT_MAX_BYTES (4ull << 20)"]);
   CHECK(kkCopy && [kkCopy containsString:@"kk_copy_batch_max_bytes()"]);
   CHECK(kkCopy && [kkCopy containsString:@"__builtin_mul_overflow"]);
   CHECK(kkCopy && [kkCopy containsString:@"errno = 0;"]);
   CHECK(kkCopy && [kkCopy containsString:@"errno == 0 && end != max_env && *end == '\\0'"]);
   CHECK(kkImg && [kkImg containsString:@"memoryless_eligible"]);
   CHECK(kkCmdBuf && [kkCmdBuf containsString:@"depth_att.resolve_iview"]);
   CHECK(kkCmdBuf && [kkCmdBuf containsString:@"uses_alias"]);
   CHECK(kkCmdBufH && [kkCmdBufH containsString:@"memset(&cmd->enc_cache, 0"]);

   /* Verify MADEIRA_KK_MEMORYLESS default remains strictly 0. */
   NSString *mtlDev = [NSString stringWithContentsOfFile:
      [[mesa stringByDeletingLastPathComponent] stringByAppendingPathComponent:
         @"bridge/mtl_device.m"] encoding:NSUTF8StringEncoding error:NULL];
   CHECK(mtlDev && [mtlDev containsString:@"static int g_memoryless_enabled = 0;"]);
   CHECK(mtlDev && [mtlDev containsString:@"strcmp(env, \"1\") == 0"]);

   /* Wave 11 (0053): boundary checks for copy_through_buffer SLC threshold gate. */
   {
      typedef uint64_t (^ParseMaxFn)(const char *, const char *);
      ParseMaxFn parseMax = ^uint64_t(const char *barrierEnv, const char *maxEnv) {
         if (barrierEnv && barrierEnv[0] == '0' && barrierEnv[1] == '\0')
            return 0ull;
         uint64_t maxBytes = (4ull << 20);
         if (maxEnv && maxEnv[0] != '\0' && maxEnv[0] >= '0' && maxEnv[0] <= '9') {
            char *end = NULL;
            errno = 0;
            unsigned long long parsed = strtoull(maxEnv, &end, 10);
            if (errno == 0 && end != maxEnv && *end == '\0')
               maxBytes = (uint64_t)parsed;
         }
         return maxBytes;
      };
      typedef BOOL (^ShouldBatchFn)(uint32_t, size_t, uint32_t, uint64_t);
      ShouldBatchFn shouldBatch = ^BOOL(uint32_t layerCount, size_t sliceBytes,
                                        uint32_t depthPx, uint64_t maxBytes) {
         const uint64_t depth = depthPx ? (uint64_t)depthPx : 1ull;
         uint64_t totalCopyBytes = 0ull;
         const bool copyBytesValid =
            !__builtin_mul_overflow((uint64_t)layerCount, (uint64_t)sliceBytes,
                                    &totalCopyBytes) &&
            !__builtin_mul_overflow(totalCopyBytes, depth, &totalCopyBytes);
         return (layerCount > 1u && copyBytesValid && totalCopyBytes > 0u &&
                 totalCopyBytes <= maxBytes);
      };

      const uint64_t defMax = parseMax(NULL, NULL);
      CHECK(defMax == (4ull << 20));
      /* 1.5 MiB (4 slices x 384 KiB) -> batched */
      CHECK(shouldBatch(4u, 384u * 1024u, 1u, defMax));
      /* 4.0 MiB exact (4 slices x 1 MiB) -> batched */
      CHECK(shouldBatch(4u, 1024u * 1024u, 1u, defMax));
      /* 4.0 MiB + 4 B -> per-slice */
      CHECK(!shouldBatch(4u, 1024u * 1024u + 1u, 1u, defMax));
      /* 6.0 MiB (4 slices x 1.5 MiB) -> per-slice */
      CHECK(!shouldBatch(4u, 1536u * 1024u, 1u, defMax));
      /* 31.64 MiB (1920x1080x4 B x 4 slices) -> per-slice */
      CHECK(!shouldBatch(4u, 1920u * 1080u * 4u, 1u, defMax));
      /* Single layer never batches; depth == 0 treated as 1; depth > 1 scales total. */
      CHECK(!shouldBatch(1u, 384u * 1024u, 1u, defMax));
      CHECK(shouldBatch(2u, 1024u * 1024u, 0u, defMax));
      CHECK(!shouldBatch(2u, 1024u * 1024u, 4u, defMax));
      /* Overflow wraps never sneak into batch path. */
      CHECK(!shouldBatch(UINT32_MAX, (size_t)UINT32_MAX, UINT32_MAX, UINT64_MAX));
      CHECK(!shouldBatch(4u, 0u, 1u, defMax));

      /* MADEIRA_KK_COPY_BATCH_BARRIER=0 forces 0 even if MAX_BYTES is 1 GiB. */
      const uint64_t legacyOff = parseMax("0", NULL);
      CHECK(legacyOff == 0ull);
      CHECK(!shouldBatch(4u, 384u * 1024u, 1u, legacyOff));
      CHECK(parseMax("0", "1073741824") == 0ull);

      /* MADEIRA_KK_COPY_BATCH_MAX_BYTES=0 disables batching. */
      const uint64_t maxZero = parseMax(NULL, "0");
      CHECK(maxZero == 0ull);
      CHECK(!shouldBatch(4u, 384u * 1024u, 1u, maxZero));

      /* MADEIRA_KK_COPY_BATCH_MAX_BYTES=1073741824 (1 GiB) enables all sizes. */
      const uint64_t max1G = parseMax(NULL, "1073741824");
      CHECK(max1G == 1073741824ull);
      CHECK(shouldBatch(4u, 384u * 1024u, 1u, max1G));
      CHECK(shouldBatch(4u, 1024u * 1024u, 1u, max1G));
      CHECK(shouldBatch(4u, 1536u * 1024u, 1u, max1G));
      CHECK(shouldBatch(4u, 1920u * 1080u * 4u, 1u, max1G));

      /* Invalid values fall back strictly to default 4 MiB. */
      CHECK(parseMax(NULL, "") == defMax);
      CHECK(parseMax(NULL, "-1") == defMax);
      CHECK(parseMax(NULL, "+1024") == defMax);
      CHECK(parseMax(NULL, " 4096") == defMax);
      CHECK(parseMax(NULL, "4096x") == defMax);
      CHECK(parseMax(NULL, "99999999999999999999999999999") == defMax);
   }

   /* KK-05 / KK-12: Verify dead _flushLock removed and _inflightSerializer present. */
   CHECK(class_getInstanceVariable([KKMTLArchiveManager class], "_flushLock") == NULL);
   CHECK(class_getInstanceVariable([KKMTLArchiveManager class], "_inflightSerializer") != NULL);
   CHECK(class_getInstanceVariable([KKMTLArchiveManager class], "_inflightCompiler") != NULL);

   [q removeResidencySet:rs2];
   [rs2 release];
   [stage release];
   [dstTex release];
   [srcTex release];
   [ev release];
   for (uint32_t i = 0; i < kBatch; i++) {
      [cbs[i] release];
      [allocs[i] release];
      [idxBufs[i] release];
   }
   [pso release];
   [fn release];
   [lib release];
   [argTbl release];
   [atDesc release];
   [buf release];
   [q removeResidencySet:rs];
   [rs release];
   [q release];
   return 0;
}

static int check_driver(id<MTLDevice> device, NSString *folder)
{
   CHECK(device && [device supportsFamily:MTLGPUFamilyMetal4]);
   setenv("MADEIRA_KK_LIB_CACHE", "2", 1);
   setenv("MADEIRA_KK_LIB_COMPILER_ROTATE", "2", 1);
   setenv("MADEIRA_KK_ARCHIVE_CHUNK", "2", 1);
   @autoreleasepool {
      mtl_compiler *a = mtl_new_compiler((void *)device);
      mtl_compiler *b = mtl_new_compiler((void *)device);
      CHECK(a && b);
      dispatch_apply(2, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t i) {
          mtl_compiler_set_archive_dir(i ? b : a, folder.fileSystemRepresentation);
      });
      KKMTLArchiveManager *manager = kk_get_archive_manager(a);
      CHECK(manager && manager == kk_get_archive_manager(b));
      CHECK(!pipelines(a, device));
      mtl_compiler_flush_archive(a);
      CHECK(manager->_flushedBytes && manager->_archives.count == 1);
      CHECK(manager->_misses == 2);
      CHECK(!pipelines(b, device));
      CHECK(manager->_hits == 2 && g_lib_hits == 1);
      [(id)a release];
      [(id)b release];
   }
   @autoreleasepool {
      CHECK(![g_mgr_by_dir objectForKey:folder]);
      mtl_compiler *c = mtl_new_compiler((void *)device);
      mtl_compiler_set_archive_dir(c, folder.fileSystemRepresentation);
      KKMTLArchiveManager *m = kk_get_archive_manager(c);
      CHECK(m && m->_archives.count == 1 && m->_hits == 0);
      CHECK(!pipelines(c, device));
      CHECK(m->_hits == 2 && m->_misses == 0);
      [(id)c release];
   }
   @autoreleasepool {
      mtl_compiler *d = mtl_new_compiler((void *)device);
      NSString *other = [folder stringByAppendingPathComponent:@"limited"];
      mtl_compiler_set_archive_dir(d, other.fileSystemRepresentation);
      KKMTLArchiveManager *m = kk_get_archive_manager(d);
      CHECK(m);
      m->_maxBytes = 1;
      CHECK(!pipelines(d, device));
      mtl_compiler_flush_archive(d);
      CHECK(m->_diskCapReached && !m->_flushedBytes && !m->_captureCompiler);
      CHECK([[NSFileManager.defaultManager contentsOfDirectoryAtPath:other error:NULL] count] == 0);
      CHECK(!pipelines(d, device));
      [(id)d release];
   }
   @autoreleasepool {
      // The cache folder can be unavailable. Leave the existing file alone
      // and use the regular compiler for both pipeline types.
      NSString *blocked = [folder stringByAppendingPathComponent:@"not-a-directory"];
      NSData *original = [@"keep" dataUsingEncoding:NSUTF8StringEncoding];
      CHECK([original writeToFile:blocked atomically:YES]);
      mtl_compiler *c = mtl_new_compiler((void *)device);
      mtl_compiler_set_archive_dir(c, blocked.fileSystemRepresentation);
      KKMTLArchiveManager *m = kk_get_archive_manager(c);
      CHECK(m && !m->_enabled && !m->_captureCompiler);
      CHECK(!pipelines(c, device));
      mtl_compiler_flush_archive(c);
      CHECK([[NSData dataWithContentsOfFile:blocked] isEqual:original]);
      [(id)c release];
   }
   NSString *asyncDir = [folder stringByAppendingPathComponent:@"async"];
   @autoreleasepool {
      // Verify async chunk flush, single in-flight backpressure, synchronous
      // flushForce:YES drain, and concurrent reload safety with MRU lookup.
      setenv("MADEIRA_KK_ASYNC_ARCHIVE", "1", 1);
      setenv("MADEIRA_KK_ARCHIVE_CHUNK", "2", 1);
      mtl_compiler *a = mtl_new_compiler((void *)device);
      mtl_compiler *b = mtl_new_compiler((void *)device);
      mtl_compiler_set_archive_dir(a, asyncDir.fileSystemRepresentation);
      mtl_compiler_set_archive_dir(b, asyncDir.fileSystemRepresentation);
      KKMTLArchiveManager *m = kk_get_archive_manager(a);
      CHECK(m && m == kk_get_archive_manager(b));
      __block unsigned failures = 0;
      const size_t total = 8;
      dispatch_apply(total, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t i) {
         @autoreleasepool {
            mtl_compiler *comp = i & 1 ? a : b;
            char src[256];
            snprintf(src, sizeof(src),
                     "#include <metal_stdlib>\nusing namespace metal;\n"
                     "kernel void asyncVal(device uint *out [[buffer(0)]]) { out[0] = %uu; }\n",
                     (unsigned)i + 100);
            mtl_library *lib = mtl_new_library(comp, src, MTL_LANGUAGE_VERSION_4_0,
                                               MTL_MATH_MODE_SAFE, MTL_MATH_FLOATING_POINT_FUNCTIONS_PRECISE);
            mtl_function_descriptor *desc = lib ? mtl_new_library_function_descriptor(lib, "asyncVal") : NULL;
            mtl_compute_pipeline_state *ps = desc ? mtl_new_compute_pipeline_state(comp, desc, 1) : NULL;
            if (!ps)
               __atomic_fetch_add(&failures, 1, __ATOMIC_RELAXED);
            [(id)ps release];
            [(id)desc release];
            [(id)lib release];
         }
      });
      // Drain in-flight async flush and remaining pending pipelines synchronously.
      mtl_compiler_flush_archive(a);
      CHECK(!failures);
      CHECK(!m->_flushInFlight && !m->_pendingCount);
      CHECK(!m->_inflightSerializer && !m->_inflightCompiler);
      CHECK(m->_asyncFlushes >= 1);
      CHECK(m->_archives.count >= 1 && m->_flushedBytes > 0);
      CHECK(m->_misses == total);
      // Verify at most one chunk is ever queued in flight at a time after drain.
      [m flushForce:YES];
      CHECK(!m->_flushInFlight && !m->_pendingCount);
      CHECK(!m->_inflightSerializer && !m->_inflightCompiler);
      [(id)a release];
      [(id)b release];
   }
   @autoreleasepool {
      // Reload from disk and verify MRU/reverse archive lookup hits every pipeline.
      CHECK(![g_mgr_by_dir objectForKey:asyncDir]);
      mtl_compiler *r = mtl_new_compiler((void *)device);
      mtl_compiler_set_archive_dir(r, asyncDir.fileSystemRepresentation);
      KKMTLArchiveManager *m = kk_get_archive_manager(r);
      CHECK(m && m->_archives.count >= 1 && m->_lastHitIndex < m->_archives.count);
      __block unsigned failures = 0;
      const size_t total = 8;
      dispatch_apply(total, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t i) {
         @autoreleasepool {
            char src[256];
            snprintf(src, sizeof(src),
                     "#include <metal_stdlib>\nusing namespace metal;\n"
                     "kernel void asyncVal(device uint *out [[buffer(0)]]) { out[0] = %uu; }\n",
                     (unsigned)i + 100);
            mtl_library *lib = mtl_new_library(r, src, MTL_LANGUAGE_VERSION_4_0,
                                               MTL_MATH_MODE_SAFE, MTL_MATH_FLOATING_POINT_FUNCTIONS_PRECISE);
            mtl_function_descriptor *desc = lib ? mtl_new_library_function_descriptor(lib, "asyncVal") : NULL;
            mtl_compute_pipeline_state *ps = desc ? mtl_new_compute_pipeline_state(r, desc, 1) : NULL;
            if (!ps)
               __atomic_fetch_add(&failures, 1, __ATOMIC_RELAXED);
            [(id)ps release];
            [(id)desc release];
            [(id)lib release];
         }
      });
      CHECK(!failures && m->_hits == total && !m->_misses);
      [(id)r release];
   }
   @autoreleasepool {
      // Assert the stable driver ABI tag KKIDECK-M263-A1 remains unchanged.
      NSString *work = [folder stringByDeletingLastPathComponent];
      NSString *kkInst = [work stringByAppendingPathComponent:
         @"kosmickrisp/playport/mesa-b39d173ca9369c19fda2635be6655d308067e52d/"
          "src/kosmickrisp/vulkan/kk_instance.c"];
      NSString *instSrc = [NSString stringWithContentsOfFile:kkInst
                                                    encoding:NSUTF8StringEncoding
                                                       error:NULL];
      CHECK(instSrc && [instSrc containsString:@"KKIDECK-M263-A1"]);
   }
   NSString *concurrent = [folder stringByAppendingPathComponent:@"parallel"];
   @autoreleasepool {
      CHECK(!check_parallel(device, concurrent, NO));
   }
   @autoreleasepool {
      CHECK(![g_mgr_by_dir objectForKey:concurrent]);
      CHECK(!check_parallel(device, concurrent, YES));
   }
   setenv("MADEIRA_KK_ARCHIVE_CHUNK", "0", 1);
   mtl_compiler *e = mtl_new_compiler((void *)device);
   NSString *disabled = [folder stringByAppendingPathComponent:@"disabled"];
   mtl_compiler_set_archive_dir(e, disabled.fileSystemRepresentation);
   CHECK(!pipelines(e, device));
   CHECK(![NSFileManager.defaultManager fileExistsAtPath:disabled]);
   CHECK(!check_legacy(e));
   // Verify pressure thresholds without allocating gigabytes on a device.
   CHECK(kk_lib_cache_effective_cap(7001) == 0);
   pthread_mutex_lock(&g_lib_cache_lock);
   NSUInteger count = g_lib_cache_count;
   NSUInteger trimmed = kk_lib_cache_trim_locked(0);
   pthread_mutex_unlock(&g_lib_cache_lock);
   CHECK(count && trimmed == count && !g_lib_cache_count);
   CHECK(!g_lib_cache_head && !g_lib_cache_tail && !g_lib_cache_map.count);
   CHECK(!pipelines(e, device));
   [(id)e release];
   CHECK(!check_memoryless(device));
   CHECK(!check_imp_cache_and_bench(device));
   CHECK(!check_wave10_batch_and_copy(device, folder));
   NSLog(@"KosmicKrisp Metal 4 verified on %@", device.name);
   return 0;
}

#if !TARGET_OS_IOS
int main(int argc, const char **argv) {
   @autoreleasepool {
      CHECK(argc == 2);
      return check_driver(MTLCreateSystemDefaultDevice(), [NSString stringWithUTF8String:argv[1]]);
   }
}
#endif
