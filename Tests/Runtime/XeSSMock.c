/* Exercise the x64 XeSS entry points on the host, including the public
 * numeric flags, result codes and values handed to the MetalFX bridge. */
#include <assert.h>
#include <stdio.h>
#include <windows.h>
#define E_INVALIDARG (-9)
#define E_NOTIMPL (-10)
#define InitializeSRWLock(p) assert(!pthread_rwlock_init((p),NULL))
#define InterlockedExchange(p,v) __atomic_exchange_n(p,v,__ATOMIC_SEQ_CST)
typedef struct { unsigned refs; } IUnknown;
#define IUnknown_AddRef(p) (++(p)->refs)
#define IUnknown_Release(p) (--(p)->refs)
#include "../../Runtime/XeSS/xess.c"

static IUnknown device={1};
static HRESULT result;
static unsigned calls, init_logs, submit_logs, error_logs, callbacks, query_logs, pipeline_logs;
static struct bcd_fx_request last;

static HRESULT record(struct bcd_fx_request *r) {
    assert(r && r->size==168 && r->device==(uintptr_t)&device);
    if (r->op==BCD_FX_QUERY) {
        assert(r->history==0x80000000u && !r->list);
        return result;
    }
    assert((r->history & 0x80000000u) && (r->history & 0x7fffffffu));
    assert(r->op==BCD_FX_FRAME && r->history && r->list==43);
    ++calls;
    last=*r;
    return result;
}
static int output(const char *s) {
    if (strstr(s,"[fx-xess] init output=")==s) ++init_logs;
    else if (!strcmp(s,"[fx-xess] first submit\n")) ++submit_logs;
    else if (!strcmp(s,"[fx-xess] pipelines flags=101\n")) ++pipeline_logs;
    else if (!strcmp(s,"[fx-xess] resolution query output=16384x16384 quality=100 input=8192x8192\n")) ++query_logs;
    else ++error_logs;
    return 0;
}
static void *GetProcAddress(HMODULE module, const char *name) {
    if (!strcmp(name,"__wine_dbg_output")) return (void *)output;
    assert(module==(void *)0x123 && !strcmp(name,"MadeiraD3D12MetalFXV1"));
    return (void *)record;
}
static void log_message(const char *s, int level) {
    assert(strstr(s,"MetalFX") && level==1);
    ++callbacks;
}

static void check_sizes(void *a, void *b) {
    Size out={1700,850}, in, lo, hi;
    assert(xessGetInputResolution(a,&out,99,&in)==-4);
    assert(xessGetInputResolution(a,&out,107,&in)==-4);
    assert(!xessForceLegacyScaleFactors(b,true));
    assert(!xessGetInputResolution(b,&out,103,&in) && in.x==1133 && in.y==567);
    assert(!xessGetInputResolution(a,&out,103,&in) && in.x==1000 && in.y==500);
    for (int q=100; q<=106; ++q) {
        for (unsigned w=1; w<=8192; ++w) {
            out=(Size){w,8193-w};
            assert(!xessGetOptimalInputResolution(a,&out,q,&in,&lo,&hi));
            assert(in.x==lo.x && in.y==lo.y && in.x<=hi.x && in.y<=hi.y);
            assert(lo.x>=(out.x+1)/2 && lo.y>=(out.y+1)/2 && hi.x==out.x && hi.y==out.y);
            if (q==106) assert(in.x==out.x && in.y==out.y);
        }
    }
}

/* UE creates a throwaway context to derive the ratios of every quality
 * setting before configuring any real view or allocating a render target. */
static void check_unreal_probe(void) {
    void *probe=NULL;
    Size out={16384,16384}, in, lo, hi;
    assert(!xessD3D12CreateContext(&device,&probe));
    assert(!xessD3D12BuildPipelines(probe,NULL,true,257));
    for (int q=100; q<=106; ++q) {
        assert(!xessGetOptimalInputResolution(probe,&out,q,&in,&lo,&hi));
        assert(lo.x>=8192 && lo.y==lo.x && hi.x==16384 && hi.y==16384);
        assert(in.x==in.y && in.x==lo.x && in.x<=hi.x);
    }
    assert(!xessGetInputResolution(probe,&out,106,&in) && in.x==16384);
    Init init={.out=out,.quality=103,.flags=257};
    assert(xessD3D12Init(probe,&init)==-4);
    out.x++;
    assert(xessGetOptimalInputResolution(probe,&out,103,&in,&lo,&hi)==-4);
    assert(!xessDestroyContext(probe));
    assert(query_logs==1 && pipeline_logs==1 && init_logs==0 && calls==0);
}

int main(void) {
    void *a=(void *)42, *b=NULL, *list=(void *)43;
    Version version;
    assert(!xessGetVersion(&version) && version.major==2);
    result=E_NOTIMPL;
    assert(xessD3D12CreateContext(&device,&a)==-1 && !a && device.refs==1);
    result=S_OK;
    check_unreal_probe();
    assert(!xessD3D12CreateContext(&device,&a));
    assert(!xessD3D12CreateContext(&device,&b));
    assert(a && b && a!=b && device.refs==3);
    assert(!xessGetIntelXeFXVersion(a,&version) && !version.major);
    assert(!xessIsOptimalDriver(a));
    check_sizes(a,b);

    Init init={.out={1700,850},.quality=103,.flags=258}, copy;
    Execute p={.color=(void *)44,.depth=(void *)45,.motion=(void *)46,.output=(void *)47,
               .width=1000,.height=500,.jx=.125f,.jy=.25f,
               .c={1,2},.m={3,4},.d={5,6},.r={7,8},.o={9,10}};
    Properties props;
    assert(!xessGetProperties(a,&init.out,&props) && !props.descriptors && !props.buffer && !props.texture);
    assert(xessD3D12GetInitParams(a,&copy)==-3 && xessD3D12Execute(a,list,&p)==-3);
    assert(xessGetPipelineBuildStatus(a)==-12);
    assert(!xessD3D12BuildPipelines(a,NULL,false,258) && !xessGetPipelineBuildStatus(a));
    Init bad=init;
    bad.flags=0;
    assert(xessD3D12Init(a,&bad)==-4);
    assert(!xessSetLoggingCallback(a,1,log_message));
    assert(!xessD3D12Init(a,&init) && callbacks==1);
    assert(!xessD3D12GetInitParams(a,&copy) && copy.out.x==1700 && copy.flags==258);
    assert(xessGetPipelineBuildStatus(a)==-12);
    float x,y;
    assert(!xessSetJitterScale(a,2,-1) && !xessGetJitterScale(a,&x,&y) && x==2 && y==-1);
    assert(!xessSetVelocityScale(a,3,-4) && !xessGetVelocityScale(a,&x,&y) && x==3 && y==-4);
    assert(!xessSetExposureMultiplier(a,2) && !xessGetExposureMultiplier(a,&x) && x==2);
    assert(!xessD3D12Execute(a,list,&p) && calls==1);
    assert(last.iw==1000 && last.ih==500 && last.ow==1700 && last.oh==850);
    assert(last.jitter_x==.25f && last.jitter_y==-.25f && last.scale_x==3 && last.scale_y==-4);
    assert(last.reset && last.flags==75 && last.pre_exposure==.5f && !last.exposure && !last.mask);
    assert(last.color==44 && last.depth==45 && last.motion==46 && last.output==47);
    assert(last.cx==1 && last.cy==2 && last.mx==3 && last.my==4);
    assert(last.dx==5 && last.dy==6 && last.ox==9 && last.oy==10);
    uint32_t first=last.history;
    assert(!xessD3D12Execute(a,list,&p) && !last.reset && last.history==first);
    p.reset=1;
    assert(!xessD3D12Execute(a,list,&p) && last.reset);
    p.reset=0;

    init.flags=1|4|8|16|128;
    assert(!xessD3D12Init(b,&init));
    p.mask=(void *)48;
    p.exposure=(void *)49;
    p.depth=NULL;
    result=E_NOTIMPL;
    assert(xessD3D12Execute(b,list,&p)==-10 && calls==4 && !last.depth && last.flags==13);
    result=S_OK;
    assert(!xessD3D12Execute(b,list,&p) && last.reset && !last.depth && last.flags==13);
    result=E_NOTIMPL;
    assert(xessD3D12Execute(b,list,&p)==-10);
    result=S_OK;
    p.depth=(void *)45;
    assert(!xessD3D12Execute(b,list,&p) && last.history!=first && last.reset);
    assert(last.flags==5 && last.exposure==49 && last.mask==48 && last.rx==7 && last.ry==8);
    assert(last.scale_x==850 && last.scale_y==-425 && last.pre_exposure==1);
    assert(last.jitter_x==.125f && last.jitter_y==.25f);
    assert(xessSetMaxResponsiveMaskValue(b,-1)==-4 && xessSetMaxResponsiveMaskValue(b,.5f)==-10);
    assert(!xessGetMaxResponsiveMaskValue(b,&x) && x==1);
    init.flags=0;
    p.exposure_scale=4;
    p.depth=NULL;
    assert(!xessD3D12Init(b,&init) && xessD3D12Execute(b,list,&p)==-4);
    p.depth=(void *)45;
    assert(!xessD3D12Init(b,&init) && !xessD3D12Execute(b,list,&p) && last.reset);
    assert(last.pre_exposure==.25f && !last.exposure && !last.mask);
    p.exposure_scale=0;
    assert(!xessD3D12Execute(b,list,&p) && last.pre_exposure==1);
    p.exposure_scale=NAN;
    assert(xessD3D12Execute(b,list,&p)==-4);
    p.exposure_scale=1;
    result=E_OUTOFMEMORY;
    assert(xessD3D12Execute(b,list,&p)==-5);
    result=E_INVALIDARG;
    assert(xessD3D12Execute(b,list,&p)==-4);
    result=E_NOTIMPL;
    assert(xessD3D12Execute(b,list,&p)==-10);
    result=-1;
    assert(xessD3D12Execute(b,list,&p)==-6);
    result=S_OK;
    assert(!xessD3D12Execute(b,list,&p) && last.reset);
    assert(!xessDestroyContext(a) && device.refs==2);
    assert(xessD3D12Execute(a,list,&p)==-8 && xessDestroyContext(a)==-8);
    p.width=849;
    for (int i=0;i<16;i++) assert(xessD3D12Execute(b,list,&p)==-4);
    assert(!xessDestroyContext(b) && device.refs==1);
    assert(query_logs==1 && pipeline_logs==1 && init_logs==1 && submit_logs==1 && error_logs<=6);
    puts("XeSS SR D3D12 lifecycle, 7 quality presets, contexts, exposure, motion, reset and rejection PASS");
}
