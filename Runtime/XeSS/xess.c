/* GLaDiOS x64 XeSS-SR D3D12 API adapter. Implements the public C interface
 * documented in intel/xess inc/xess/{xess,xess_d3d12}.h and the SR 2.0
 * developer guide. Only Madeira's temporal MetalFX path supplies frames. */
#define WIN32_LEAN_AND_MEAN
#define COBJMACROS
#include <windows.h>
#ifdef _WIN32
#include <unknwn.h>
#endif
#include <stdbool.h>
#include <math.h>
#include <stddef.h>
#include <stdio.h>
#include "bcd_fx_abi.h"

#define API __declspec(dllexport) int
enum { OK=0, NO_DEVICE=-1, UNINITIALIZED=-3, INVALID=-4, OOM=-5, DEVICE_ERROR=-6,
       BAD_CONTEXT=-8, UNSUPPORTED=-10, ORDER=-12 };
/* The private D3D12 bridge reserves the history high bit for XeSS.
 * An NGX query has zero history, even when both DLLs are present. */
#define XESS_HISTORY 0x80000000u
enum { HIGH_MV=1, REVERSED=2, EXPOSURE_TEXTURE=4, RESPONSIVE=8, NDC=16,
       EXTERNAL_HEAP=32, LDR=64, JITTERED_MV=128, AUTO_EXPOSURE=256 };
typedef struct { uint16_t major, minor, patch, reserved; } Version;
typedef struct { uint32_t x, y; } Size;
typedef struct { uint32_t descriptors; uint64_t buffer, texture; } Properties;
typedef struct {
    Size out;
    int quality;
    uint32_t flags, creation_node, visible_node;
    void *buffer;
    uint64_t buffer_offset;
    void *texture;
    uint64_t texture_offset;
    void *library;
} Init;
typedef struct {
    void *color, *motion, *depth, *exposure, *mask, *output;
    float jx, jy, exposure_scale;
    uint32_t reset, width, height;
    Size c, m, d, r, reserved, o;
    void *heap;
    uint32_t offset;
} Execute;
_Static_assert(sizeof(Version)==8 && sizeof(Properties)==24, "XeSS query layout");
_Static_assert(sizeof(Init)==64 && offsetof(Init,library)==56, "XeSS init layout");
_Static_assert(sizeof(Execute)==136 && offsetof(Execute,o)==112 && offsetof(Execute,offset)==128,
               "XeSS execute layout");

typedef void (*Log)(const char *, int);
typedef struct Context {
    struct Context *next;
    void *handle;
    SRWLOCK lock;
    IUnknown *device;
    bcd_fx_call call;
    bool legacy, built, ready, reset;
    uint32_t history;
    Init init;
    float jx, jy, vx, vy, multiplier;
    Log logger;
    int level;
} Context;

static SRWLOCK registry=SRWLOCK_INIT;
static Context *contexts;
static uintptr_t sequence;
static LONG initialized, submitted, errors, queried, pipelines;

static void trace(const char *text) {
    typedef int (__cdecl *Output)(const char *);
    Output fn=(Output)(uintptr_t)GetProcAddress(GetModuleHandleA("ntdll.dll"),"__wine_dbg_output");
    if (fn) fn(text);
}
static int reject(int status, const char *reason) {
    if (InterlockedIncrement(&errors)<=6) trace(reason);
    return status;
}

/* Never dereference opaque caller handles. Destroy unlinks first and waits
 * for in-flight operations on that context. Different devices can submit
 * independently and no application callbacks run under either lock. */
static Context *lookup(void *handle) {
    AcquireSRWLockShared(&registry);
    Context *c=contexts;
    while (c && c->handle!=handle) c=c->next;
    if (c) AcquireSRWLockExclusive(&c->lock);
    ReleaseSRWLockShared(&registry);
    return c;
}
static int finish(Context *c, int status) {
    ReleaseSRWLockExclusive(&c->lock);
    return status;
}
#define CONTEXT() Context *c=lookup(handle); if (!c) return BAD_CONTEXT

API xessGetVersion(Version *version) {
    if (!version) return INVALID;
    *version=(Version){2,0,0,0}; /* Implemented SR interface version. */
    return OK;
}
API xessD3D12CreateContext(IUnknown *device, void **out) {
    if (!out) return INVALID;
    *out=NULL;
    if (!device) return INVALID;
    const char *modules[]={"d3d12.dll","madeira_d3d12.dll"};
    bcd_fx_call call=NULL;
    for (unsigned i=0; i<2; ++i) {
        HMODULE dll=GetModuleHandleA(modules[i]);
        if (!dll) continue;
        bcd_fx_call fn=(bcd_fx_call)(uintptr_t)GetProcAddress(dll,"MadeiraD3D12MetalFXV1");
        struct bcd_fx_request q={.size=sizeof q,.op=BCD_FX_QUERY,.history=XESS_HISTORY,.device=(uintptr_t)device};
        if (fn && fn(&q)==S_OK) { call=fn; break; }
    }
    if (!call) return reject(NO_DEVICE,"[fx-xess] temporal unavailable\n");
    Context *c=HeapAlloc(GetProcessHeap(),HEAP_ZERO_MEMORY,sizeof *c);
    if (!c) return OOM;
    InitializeSRWLock(&c->lock);
    IUnknown_AddRef(device);
    c->device=device;
    c->call=call;
    c->jx=c->jy=c->vx=c->vy=c->multiplier=1.f;
    AcquireSRWLockExclusive(&registry);
    c->handle=(void *)(++sequence);
    c->history=XESS_HISTORY | (uint32_t)sequence;
    c->next=contexts;
    contexts=c;
    *out=c->handle;
    ReleaseSRWLockExclusive(&registry);
    return OK;
}
API xessDestroyContext(void *handle) {
    AcquireSRWLockExclusive(&registry);
    Context **link=&contexts;
    while (*link && (*link)->handle!=handle) link=&(*link)->next;
    Context *c=*link;
    if (c) *link=c->next;
    ReleaseSRWLockExclusive(&registry);
    if (!c) return BAD_CONTEXT;
    AcquireSRWLockExclusive(&c->lock);
    ReleaseSRWLockExclusive(&c->lock);
    IUnknown_Release(c->device);
    HeapFree(GetProcessHeap(),0,c);
    return OK;
}
API xessGetIntelXeFXVersion(void *handle, Version *version) {
    CONTEXT();
    if (version) *version=(Version){0}; /* No Intel driver runtime. */
    return finish(c,version ? OK : INVALID);
}
API xessIsOptimalDriver(void *handle) {
    CONTEXT();
    return finish(c,OK); /* CreateContext already checked the temporal device. */
}
API xessSetLoggingCallback(void *handle, int level, Log callback) {
    CONTEXT();
    if ((unsigned)level>3) return finish(c,INVALID);
    c->level=level;
    c->logger=callback;
    return finish(c,OK);
}
static bool valid(const Size *s, uint32_t max_side) {
    return s && s->x && s->y && s->x<=max_side && s->y<=max_side;
}
API xessGetProperties(void *handle, const Size *out, Properties *props) {
    CONTEXT();
    if (!props || !valid(out,8192)) return finish(c,INVALID);
    *props=(Properties){0}; /* No guest descriptors or temporary heaps needed. */
    return finish(c,OK);
}
API xessForceLegacyScaleFactors(void *handle, bool legacy) {
    CONTEXT();
    c->legacy=legacy;
    return finish(c,OK);
}
static int resolution(void *handle, const Size *out, int quality, Size *in, Size *lo, Size *hi) {
    /* SR 1.3+ and legacy factors in tenths. Cap at the 2x limit enforced by
     * fx_record.h. Dynamic resolution runs from the preset up to native. */
    static const unsigned factors[2][7]={{30,23,20,17,15,13,10},{30,20,17,15,13,13,10}};
    CONTEXT();
    /* Unreal queries ratios at the D3D12 maximum texture size before it
     * has a view. This is arithmetic only. Keep actual targets at 8192. */
    if (!in || !valid(out,16384) || quality<100 || quality>106)
        return finish(c,reject(INVALID,"[fx-xess] resolution query rejected\n"));
    unsigned k=factors[c->legacy][quality-100];
    if (k>20) k=20;
    Size target=*out;
    *in=(Size){(10*target.x+k/2)/k,(10*target.y+k/2)/k};
    if (lo) *lo=*in;
    if (hi) *hi=target;
    if (!InterlockedExchange(&queried,1)) {
        char note[112];
        snprintf(note,sizeof note,"[fx-xess] resolution query output=%ux%u quality=%d input=%ux%u\n",
                 target.x,target.y,quality,in->x,in->y);
        trace(note);
    }
    return finish(c,OK);
}
API xessGetOptimalInputResolution(void *handle, const Size *out, int quality, Size *in, Size *lo, Size *hi) {
    return resolution(handle,out,quality,in,lo,hi);
}
API xessGetInputResolution(void *handle, const Size *out, int quality, Size *in) {
    return resolution(handle,out,quality,in,NULL,NULL);
}
API xessSetVelocityScale(void *handle, float x, float y) {
    CONTEXT();
    if (!isfinite(x) || !isfinite(y) || !x || !y) return finish(c,INVALID);
    c->vx=x; c->vy=y;
    return finish(c,OK);
}
API xessGetVelocityScale(void *handle, float *x, float *y) {
    CONTEXT();
    if (!x || !y) return finish(c,INVALID);
    *x=c->vx; *y=c->vy;
    return finish(c,OK);
}
API xessSetJitterScale(void *handle, float x, float y) {
    CONTEXT();
    if (!isfinite(x) || !isfinite(y)) return finish(c,INVALID);
    c->jx=x; c->jy=y;
    return finish(c,OK);
}
API xessGetJitterScale(void *handle, float *x, float *y) {
    CONTEXT();
    if (!x || !y) return finish(c,INVALID);
    *x=c->jx; *y=c->jy;
    return finish(c,OK);
}
API xessSetExposureMultiplier(void *handle, float scale) {
    CONTEXT();
    if (!isfinite(scale) || scale<=0) return finish(c,INVALID);
    c->multiplier=scale;
    return finish(c,OK);
}
API xessGetExposureMultiplier(void *handle, float *scale) {
    CONTEXT();
    if (!scale) return finish(c,INVALID);
    *scale=c->multiplier;
    return finish(c,OK);
}
API xessSetMaxResponsiveMaskValue(void *handle, float limit) {
    CONTEXT();
    if (!(limit>=0 && limit<=1)) return finish(c,INVALID);
    return finish(c,limit==1 ? OK : UNSUPPORTED);
}
API xessGetMaxResponsiveMaskValue(void *handle, float *limit) {
    CONTEXT();
    if (!limit) return finish(c,INVALID);
    *limit=1.f; /* The MetalFX reactive mask is passed through unclipped. */
    return finish(c,OK);
}
API xessD3D12BuildPipelines(void *handle, void *library, bool blocking, uint32_t flags) {
    CONTEXT();
    (void)blocking; /* MetalFX needs no D3D12 pipelines. */
    if (c->ready || c->built) return finish(c,reject(ORDER,"[fx-xess] pipeline order invalid\n"));
    if (flags & ~511u) return finish(c,reject(UNSUPPORTED,"[fx-xess] pipeline flags unsupported\n"));
    if (!InterlockedExchange(&pipelines,1)) {
        char note[64];
        snprintf(note,sizeof note,"[fx-xess] pipelines flags=%x\n",flags);
        trace(note);
    }
    c->built=true;
    c->init.library=library;
    c->init.flags=flags;
    return finish(c,OK);
}
API xessGetPipelineBuildStatus(void *handle) {
    CONTEXT();
    return finish(c,c->built ? OK : ORDER);
}
API xessD3D12Init(void *handle, const Init *p) {
    CONTEXT();
    if (!p || !valid(&p->out,8192) || p->quality<100 || p->quality>106 ||
        (c->built && (p->flags!=c->init.flags || p->library!=c->init.library)))
        return finish(c,reject(INVALID,"[fx-xess] incompatible init parameters\n"));
    if ((p->flags & ~511u) || p->creation_node>1 || p->visible_node>1)
        return finish(c,reject(UNSUPPORTED,"[fx-xess] unsupported init flags or nodes\n"));
    c->init=*p;
    c->ready=true;
    c->built=false;
    c->reset=true;
    Log log=c->level<=1 ? c->logger : NULL;
    finish(c,OK);
    if (!InterlockedExchange(&initialized,1)) {
        char note[112];
        snprintf(note,sizeof note,"[fx-xess] init output=%ux%u quality=%d flags=%x\n",
                 p->out.x,p->out.y,p->quality,p->flags);
        trace(note);
    }
    if (log) log("GLaDiOS MetalFX temporal SR adapter initialized",1);
    return OK;
}
API xessD3D12GetInitParams(void *handle, Init *p) {
    CONTEXT();
    if (!p) return finish(c,INVALID);
    if (!c->ready) return finish(c,UNINITIALIZED);
    *p=c->init;
    return finish(c,OK);
}
static int submit(Context *c, void *list, const Execute *p) {
    const uint32_t f=c->init.flags;
    if (!list || !p || !p->color || !p->motion || !p->output ||
        ((f & RESPONSIVE) && !p->mask) || ((f & EXTERNAL_HEAP) && !p->heap))
        return INVALID;
    /* A high-resolution MV prepass may have bound the actual depth on
     * this list. Only the recorder can prove that resource relationship. */
    if (!p->depth && !(f & HIGH_MV)) return INVALID;
    struct bcd_fx_request r={.size=sizeof r,.op=BCD_FX_FRAME,.history=c->history};
    r.ow=c->init.out.x; r.oh=c->init.out.y;
    r.iw=p->width; r.ih=p->height;
    if (r.iw<(r.ow+1)/2 || r.ih<(r.oh+1)/2 || r.iw>r.ow || r.ih>r.oh) return INVALID;
    r.device=(uintptr_t)c->device; r.list=(uintptr_t)list;
    r.color=(uintptr_t)p->color; r.motion=(uintptr_t)p->motion;
    r.depth=(uintptr_t)p->depth; r.output=(uintptr_t)p->output;
    r.cx=p->c.x; r.cy=p->c.y; r.mx=p->m.x; r.my=p->m.y;
    r.dx=p->d.x; r.dy=p->d.y; r.ox=p->o.x; r.oy=p->o.y;
    if (f & RESPONSIVE) { r.mask=(uintptr_t)p->mask; r.rx=p->r.x; r.ry=p->r.y; }
    r.flags=((f & LDR) ? 0 : 1) | ((f & HIGH_MV) ? 0 : 2) |
            ((f & JITTERED_MV) ? 4 : 0) | ((f & REVERSED) ? 8 : 0);
    /* The supported Unreal velocity prepass requires inverted Z. The
     * recorder rejects unrecognized producers instead of inventing depth. */
    if (!p->depth) r.flags|=8;
    r.jitter_x=p->jx*c->jx; r.jitter_y=p->jy*c->jy;
    if (!(fabsf(r.jitter_x)<=.5f && fabsf(r.jitter_y)<=.5f)) return INVALID;
    r.scale_x=c->vx; r.scale_y=c->vy;
    if (f & NDC) {
        r.scale_x*=.5f*((f & HIGH_MV) ? r.ow : r.iw);
        r.scale_y*=-.5f*((f & HIGH_MV) ? r.oh : r.ih);
    }
    /* XeSS applies the multiplier after selecting auto > texture > scalar.
     * MetalFX divides by pre-exposure. */
    float scale=c->multiplier;
    if (f & AUTO_EXPOSURE) r.flags|=64;
    else if (f & EXPOSURE_TEXTURE) {
        if (!p->exposure) return INVALID;
        r.exposure=(uintptr_t)p->exposure;
    } else if (p->exposure_scale!=0.f) {
        /* Optional scalar defaults to 1 for zero-initialized execute params. */
        scale*=p->exposure_scale;
    }
    if (!isfinite(scale) || scale<=0) return INVALID;
    r.pre_exposure=1.f/scale;
    if (!isfinite(r.pre_exposure) || !isfinite(r.scale_x) || !isfinite(r.scale_y)) return INVALID;
    r.reset=c->reset || p->reset;
    HRESULT hr=c->call(&r);
    if (hr==S_OK) return OK;
    if (hr==E_INVALIDARG) return INVALID;
    if (hr==E_OUTOFMEMORY) return OOM;
    if (hr==E_NOTIMPL) return UNSUPPORTED;
    return DEVICE_ERROR;
}
API xessD3D12Execute(void *handle, void *list, const Execute *p) {
    CONTEXT();
    if (!c->ready) return finish(c,UNINITIALIZED);
    int status=submit(c,list,p);
    c->reset=status!=OK;
    finish(c,status);
    if (status!=OK) {
        if (InterlockedIncrement(&errors)<=6) {
            char note[160];
            snprintf(note,sizeof note,"[fx-xess] submit rejected status=%d input=%ux%u color=%d motion=%d depth=%d exposure=%d mask=%d output=%d\n",
                     status,p?p->width:0,p?p->height:0,p&&p->color,p&&p->motion,p&&p->depth,p&&p->exposure,p&&p->mask,p&&p->output);
            trace(note);
        }
        return status;
    }
    if (!InterlockedExchange(&submitted,1)) trace("[fx-xess] first submit\n");
    return status;
}
