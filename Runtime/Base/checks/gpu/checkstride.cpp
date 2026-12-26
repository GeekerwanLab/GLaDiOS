// SPDX-License-Identifier: GPL-3.0-only
// Run the exact hot lookup and key builder with a deterministic Metal double.
#include <algorithm>
#include <cassert>
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>
#include <thread>
#include <random>
#include <mutex>
#include <map>
#include <atomic>
#include <memory>
using UINT=uint32_t;
using DWORD=uint32_t;
using obj_handle_t=uint64_t;
struct Layout{UINT stride,step_function,step_rate;bool operator==(const Layout&)const=default;};
struct WMTVertexDescriptorInfo {std::array<Layout,22> layouts{};bool operator==(const WMTVertexDescriptorInfo&) const=default;};
struct mad_pso {
    UINT vb_mask=0;
    UINT vb_stride[16]={};
    obj_handle_t rps=1,device_handle=1;
    int rp=0;
    unsigned bcd_stride_flags=0,bcd_anchor_ready=0;
    std::mutex var_lock;
    WMTVertexDescriptorInfo vd;
    struct {UINT strides[16];obj_handle_t rps;} var[8]{};
    unsigned nvar=0;
};
struct replay {
    struct mad_pso *pso;
    struct {UINT res;UINT stride;} vb[16];
};
void EnterCriticalSection(std::mutex *m){m->lock();}
void LeaveCriticalSection(std::mutex *m){m->unlock();}
static std::mutex guard;
static std::map<obj_handle_t,WMTVertexDescriptorInfo> live;
static uint64_t current=2,deleted=0;
static int fail_count;
template<class... T>static void mad_log_nserror(T...) {}
template<class... T>static void d3d12_log(T...) {}
static obj_handle_t MTLDevice_newRenderPipelineStateVD(obj_handle_t,int*,const WMTVertexDescriptorInfo*v,obj_handle_t*) {
    if(fail_count>0){--fail_count;return 0;}
    std::lock_guard g(guard);auto n=current++;
    assert(live.emplace(n,*v).second);return n;
}
static void NSObject_release(obj_handle_t h){
    std::lock_guard g(guard);
    assert(live.erase(h)==1);++deleted;
}
static bool validate(obj_handle_t h, const WMTVertexDescriptorInfo& v){
    std::lock_guard g(guard);
    return live.contains(h) && live.at(h)==v;
}
#include "actual.h"
static WMTVertexDescriptorInfo descriptor(const replay &e){
    auto p=e.pso;
    auto vd=p->vd;
    for(unsigned i=0;i<16;i++)if((p->vb_mask>>i)%2 && e.vb[i].res){
        Layout &q=vd.layouts[6+i];
        if(!e.vb[i].stride)q.step_rate=q.step_function=0;
        else q.stride=e.vb[i].stride;
    }
    return vd;
}
static void setup(mad_pso &p,unsigned mode,unsigned mask){
    p.vb_mask=mask;p.bcd_stride_flags=mode;
    for(unsigned i=0;i<16;i++){
        p.vb_stride[i]=8+4*i;
        p.vd.layouts[i+6]={p.vb_stride[i],1,1};
    }
}
static void finish(mad_pso&p){
    assert(p.nvar<=8);
    for(unsigned k=0;k<p.nvar;k++)NSObject_release(p.var[k].rps);
    assert(live.empty()&&current==deleted+2);
}
static void single(unsigned mode,unsigned mask){
    mad_pso p{};
    setup(p,mode,mask);
    replay e{&p,{}};
    std::minstd_rand rng(47+mask);
    uint64_t held=0;WMTVertexDescriptorInfo initial{};
    for(int round=0;round<35000;++round){
        for(int j=0;j<16;j++){
            e.vb[j].res=(round%5!=0) && (rng()%3u);
            e.vb[j].stride=round%7==0 ? 0 : (rng()%10u)*4u;
        }
        int stable=-1;
        auto h=call(&e,&stable);
        const auto exp=descriptor(e);
        if(h==p.rps)assert(exp==p.vd && !stable);
        else assert(validate(h,exp));
        if(stable) {
            assert((mode&2) && h==p.var[0].rps);
            if(!held){held=h;initial=exp;}
            assert(held==h&&validate(held,initial));
        }
        if(held)assert(validate(held,initial));
        assert(p.nvar<=8 && live.size()==p.nvar);
    }
    finish(p);
}
static void contended(unsigned mode){
    mad_pso p{};setup(p,mode,1);
    std::atomic<bool> go{false};
    std::vector<std::thread> pool;
    int stable=-1;
    replay a{&p,{}};a.vb[0]={1,0};
    for(int i=0;i<3;++i){
        fail_count=2;
        assert(call(&a,&stable)==p.rps && stable==0 && !p.nvar && !p.bcd_anchor_ready);
    }
    auto held=call(&a,&stable);
    assert(held&&stable==1);
    auto initial=descriptor(a);
    for(unsigned j=0;j<6;j++)pool.emplace_back([&,j](){
        replay e{&p,{}};
        while(!go.load(std::memory_order_acquire))std::this_thread::yield();
        for(unsigned i=0;i<36000;i++){
            e.vb[0]={1,(i%4==0)?(12u+4u*((i*73u+7u*j)%509u)):0u};
            e.vb[9]={1,(mode&1)?i:0};
            if(!(mode&1))e.vb[9].res=0;
            int ok=-1;auto r=call(&e,&ok);
            if(ok){
                assert(r==held&&descriptor(e)==initial&&validate(r,initial));
            }else assert(i%4==0);
        }
    });
    go.store(true,std::memory_order_release);
    for(auto &t:pool)t.join();
    assert(validate(held,initial)&&p.nvar==8);
    finish(p);
}
int main(){
    for(auto mode:{0u,1u,2u,3u,6u,7u}) {
        for(auto mask:{0u,0x40u,0x8000u,0xffffu,0x55aau})single(mode,mask);
        if(mode&2)contended(mode);
    }
    std::printf("Stride variants PASS. 1,050,000 differential keys + 864,000 contended lookups. %llu releases.\n",(unsigned long long)deleted);
}
