#include <assert.h>
#include "../../Runtime/Graphics/MetalFX/ngx.c"
static int gpu;
static unsigned calls;
static Request last;
static HRESULT call(Request *r){
    assert(r&&r->size==sizeof(*r)&&r->device==42);
    if(r->op==BCD_FX_QUERY){
        if(!gpu)return -1;
        r->iw=772;r->ih=504;r->ow=1158;r->oh=756;r->sw=2316;r->sh=1512;
        return S_OK;
    }
    assert(r->op==BCD_FX_FRAME);
    calls++;
    last=*r;
    return r->iw>r->ow?-1:0;
}
static void *GetProcAddress(HMODULE m,const char *name){
    assert(m==(void*)0x123&&!strcmp(name,"MadeiraD3D12MetalFXV1"));
    return (void*)call;
}
#define K(x) assert((x)==YES)
typedef void (*SI)(Params*,const char*,int32_t);
typedef void (*SF)(Params*,const char*,float);
typedef Result (*GU)(const Params*,const char*,uint32_t*);
typedef Result (*GV)(const Params*,const char*,void **);
typedef void (*RV)(Params*);
int main(void) {
    Params *p=NULL,*q=NULL;
    void *device=(void*)42,*list=(void*)43;
    assert(NVSDK_NGX_D3D12_GetCapabilityParameters(&p)==NOT_READY);
    assert(NVSDK_NGX_D3D12_Init(1,L"unused",device,1)==NO);
    gpu=1;
    K(NVSDK_NGX_D3D12_Init_with_ProjectID("t",1,"4",L"",device,NULL,14));
    K(NVSDK_NGX_D3D12_GetCapabilityParameters(&p));
    K(NVSDK_NGX_D3D12_AllocateParameters(&q));
    unsigned avail=5;
    K(((GU)p->vtable[12])(p,"SuperSampling.Available",&avail));assert(avail==1);
    void *callback=NULL;
    K(((GV)p->vtable[8])(p,"DLSSOptimalSettingsCallback",&callback));assert(callback);
    Result (*cb)(Params *)=callback;
    assert(cb(p)==BAD);
    for(unsigned i=0;i<5000;i++) {
        unsigned x=(i%4000)+502,y=800;
        ((SI)p->vtable[3])(p,"Width",x);
        ((SI)p->vtable[3])(p,"Height",y);
        K(cb(p));
        unsigned actual=u(p,"OutWidth",0);
        assert(actual && actual*2>=x && actual<=x && u(p,"OutHeight",0)==534);
        assert(u(p,"DLSS.Get.Dynamic.Max.Render.Width",0)==actual);
        assert(u(p,"DLSS.Get.Dynamic.Min.Render.Width",0)==actual);
    }
    setu(p,"Width",1158);setu(p,"Height",756);K(cb(p));
    assert(u(p,"OutWidth",0)==772 && u(p,"OutHeight",0)==504);
    setu(q,"Width",772);setu(q,"Height",504);setu(q,"OutWidth",1158);setu(q,"OutHeight",756);
    setu(q,"DLSS.Feature.Create.Flags",10);
    Feature *h=NULL;
    assert(NVSDK_NGX_D3D12_CreateFeature(list,10,q,&h)==NO && !h);
    K(NVSDK_NGX_D3D12_CreateFeature(list,1,q,&h));
    assert(h&&h->id);
    ((RV)q->vtable[16])(q);
    assert(u(q,"Width",0)==0);
    setp(q,"Color",(void*)44);setp(q,"Depth",(void*)45);setp(q,"MotionVectors",(void*)46);setp(q,"Output",(void*)47);
    setp(q,"DLSS.Input.Bias.Current.Color.Mask",(void *)99);
    setu(q,"DLSS.Input.Bias.Current.Color.Subrect.Base.X",17);
    setu(q,"DLSS.Input.MV.Subrect.Base.X",9);setu(q,"DLSS.Output.Subrect.Base.Y",2);
    ((SF)q->vtable[6])(q,"Jitter.Offset.X",-.25f);
    setf(q,"MV.Scale.Y",-504);
    setu(q,"Reset",1);
    K(NVSDK_NGX_D3D12_EvaluateFeature(list,h,q,NULL));
    assert(last.iw==772 && last.ih==504 && last.ow==1158 && last.oh==756);
    assert(last.mask==99 && last.rx==17 && last.ry==0);
    assert(last.flags==10 && last.color==44 && last.depth==45 && last.motion==46 && last.output==47);
    assert(last.reset && last.history==h->id && last.jitter_x==-.25f && last.mx==9 && last.oy==2);
    assert(last.pre_exposure==1 && last.scale_y==-504 && last.scale_x==1);
    setu(q,"DLSS.Render.Subrect.Dimensions.Width",1160);
    assert(NVSDK_NGX_D3D12_EvaluateFeature(list,h,q,NULL)==BAD && calls==2);
    K(NVSDK_NGX_D3D12_ReleaseFeature(h));
    K(NVSDK_NGX_D3D12_DestroyParameters(p));K(NVSDK_NGX_D3D12_DestroyParameters(q));
    K(NVSDK_NGX_D3D12_Shutdown());
    assert(!current().call);
    puts("NGX D3D12 C and vtable ABI, 5000 ratios, lifecycle, actual dimensions, motion, reset and invalid cases PASS");
}
