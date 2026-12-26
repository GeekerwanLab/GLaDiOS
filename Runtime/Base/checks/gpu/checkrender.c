/* SPDX-License-Identifier: GPL-3.0-only
 * Include the real layouts and two packet builders. Use a small fake device
 * producing an ordered fingerprint over every meaningful command byte. */
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <assert.h>
#include <string.h>
#include <time.h>
#include <stdlib.h>
#define DXMT_NATIVE
#include "winemetal.h"
typedef int32_t LONG;
typedef uint64_t UINT64;
typedef uint8_t UINT8;
enum {TEST_N=48,ONE=256,PAYLOAD=96};
static uint64_t fingerprint=0;
static int events,fast_n;
static void take(const void *p,size_t n){
    const uint8_t *a=p;
    for(size_t i=0;i<n;i++) fingerprint=(fingerprint^a[i])*UINT64_C(1099511628211);
}
static int g_dd_on=0;
#include "actual_layout.h"
static int mad_eb_compute_bind(struct mad_eb *b,const struct wmtcmd_base *p,struct wmtcmd_compute_setbufferoffset *o) {
    (void)b;(void)p;(void)o;assert(0);return -1;
}
static void send(obj_handle_t e,int kind,const struct wmtcmd_base *c,struct mad_eb *source) {
    _Alignas(16) unsigned char raw[512];
    for(;c;c=c->next.ptr){
        if(kind==MAD_EB_RENDER && c->type==WMTRenderCommandNop)continue;
        const void *payload=NULL;size_t bytes=0;
        size_t n=mad_eb_size(kind,c,&payload,&bytes);
        if (source) {
            const unsigned char *base=(const unsigned char*)source->arena;
            assert(n && (const unsigned char*)c>=base && (const unsigned char*)c+n<=base+source->used);
            assert(((uintptr_t)c&15u)==0);
            if(bytes)assert(payload && (const unsigned char*)payload>=base && (const unsigned char*)payload+bytes<=base+source->used);
        }
        take(&e,sizeof e);take(&kind,sizeof kind);take(&bytes,sizeof bytes);
        if (!n) n=sizeof *c;
        assert(n<=sizeof raw);
        memcpy(raw,c,n);
        struct wmtcmd_base *dst=(void*)raw;
        dst->next.ptr=NULL;
        if(bytes || (kind==MAD_EB_RENDER && c->type==WMTRenderCommandSetFragmentBytes))mad_eb_repoint(kind,dst,NULL);
        if(bytes && payload)take(payload,bytes);
        take(dst,n);++events;
    }
}
static void mad_eb_flush(struct mad_eb *b, int why) {
    (void)why;
    if(b->head){
        send(b->enc,b->kind,b->head,b);
        b->head=b->tail=NULL;b->used=0;b->enc=0;b->calls++;
    }
}
#include "actual_push.h"
static unsigned rng;
static unsigned next(void){return (rng=rng*1664525u+1013904223u)>>8;}
static const uint16_t opts[]={WMTRenderCommandNop,WMTRenderCommandUseResource,WMTRenderCommandSetFragmentBuffer,
    WMTRenderCommandSetFragmentBytes,WMTRenderCommandSetScissorRects,WMTRenderCommandSetViewports,WMTRenderCommandSetPSO,
    WMTRenderCommandDrawIndexed,WMTRenderCommandDraw,WMTRenderCommandSetFragmentBufferOffset,WMTRenderCommandMemoryBarrier,
    WMTRenderCommandSetBlendFactor,WMTRenderCommandSetVisibilityMode,WMTRenderCommandSetDSSO,WMTRenderCommandSetRasterizerState};
static void frames(unsigned opt,int fallback){
    static struct mad_eb batch;
    memset(&batch,0,sizeof batch);
    batch.bcd_pack=opt;
    _Alignas(16) unsigned char cmd[TEST_N][ONE];
    _Alignas(16) unsigned char pay[TEST_N][PAYLOAD];
    static unsigned char big[67120];
    memset(big,0x59,sizeof big);
    events=fast_n=0;fingerprint=0;rng=16;
    for(int test=0;test<44000;++test){
        const unsigned n=1+next()%TEST_N;
        obj_handle_t enc=1+test/117;
        int kind=(test%191==0)?MAD_EB_BLIT:(test%219==0)?MAD_EB_COMPUTE:MAD_EB_RENDER;
        for(unsigned i=0;i<n;i++) {
            memset(cmd[i],(unsigned char)next(),ONE);
            memset(pay[i],(unsigned char)next(),PAYLOAD);
            struct wmtcmd_base *p=(void*)cmd[i];
            p->next.ptr=(i+1<n)?cmd[i+1]:NULL;
            if(kind!=MAD_EB_RENDER){p->type=kind==MAD_EB_BLIT?WMTBlitCommandFillBuffer:WMTComputeCommandSetPSO;continue;}
            p->type=(test%331==1)?WMTRenderCommandNop:opts[next()%(sizeof(opts)/sizeof(*opts))];
            if(i==n-1){
                if(test%223==0)p->type=65534;
                else if(test%419==0||test%271==0)p->type=WMTRenderCommandSetFragmentBytes;
            }
            if(p->type==WMTRenderCommandSetFragmentBytes){
                struct wmtcmd_render_setbytes *v=(void*)p;
                v->bytes.ptr=pay[i];v->length=next()%97;
                if(test%271==0&&i==n-1){v->bytes.ptr=NULL;v->length=18;}
                if(test%419==0&&i==n-1){v->bytes.ptr=big;v->length=sizeof big;}
            }else if(p->type==WMTRenderCommandSetScissorRects){
                struct wmtcmd_render_setscissorrects *v=(void*)p;v->scissor_rects.ptr=pay[i];v->rect_count=1+next()%2;
            }else if(p->type==WMTRenderCommandSetViewports){
                struct wmtcmd_render_setviewports *v=(void*)p;v->viewports.ptr=pay[i];v->viewport_count=1+next()%2;
            }
            const void *f;size_t b;
            assert(mad_eb_size(kind,p,&f,&b)<=ONE);
        }
        struct wmtcmd_base *chain=(void*)cmd;
        int ok=fallback?base_push(&batch,enc,kind,chain):mad_eb_push(&batch,enc,kind,chain);
        if(!ok)send(enc,kind,chain,NULL);
        assert(batch.used<=MAD_EB_BYTES && (!batch.tail||!batch.tail->next.ptr));
        memset(cmd,0x44,sizeof cmd);memset(pay,0x12,sizeof pay);
    }
    mad_eb_flush(&batch,EBF_END);
    printf("%u/%d packets=%d checks=%llx batches=%d passed\n",opt,fallback,events,(unsigned long long)fingerprint,batch.calls);
}
int main(void) {
    frames(0,1);
    uint64_t verify=fingerprint;int n=events;
    unsigned options[]={0,1,3,4,5,7};
    for(unsigned j=0;j<6;j++) {
        frames(options[j],0);
        assert(events==n&&fingerprint==verify);
    }
    return 0;
}
