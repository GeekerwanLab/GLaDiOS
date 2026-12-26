/* SPDX-License-Identifier: GPL-3.0-only
 * Compare the two recording layouts, subviews, reset/snapshot ownership,
 * mixed allocation, bundle copy and OOM. Independent of private inputs.
 */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef uint32_t UINT;
struct mad_resource { uint64_t id; };
struct mad_rtvp { uint16_t level,slice,layers,plane; };
struct bcd_fx_frame { uint64_t test[18]; };
enum mad_ck { MC_DRAW, MC_PSO, MC_ROOT, MC_RTS, MC_BCD_FX };
static long space,limit=-1;
static void *allocate(size_t n) {
    if(limit==0) return NULL;
    if(limit>0) --limit;
    void *p=malloc(n);
    if(p) space+=(long)n;
    return p;
}
#define malloc allocate
#include "../../Runtime/Graphics/DeckCommands.h"
#undef malloc

struct original_rts {
    struct mad_resource *rt[8];
    UINT n;
    struct mad_resource *depth;
    struct mad_rtvp v[8],dv;
};
struct before {
    enum mad_ck kind;
    union { struct original_rts rts; struct bcd_fx_frame fx; uint64_t data[11]; } u;
};
struct after {
    enum mad_ck kind;
    UINT nrt;
    union { struct ideck_targets rts; struct bcd_fx_frame *fx; uint64_t data[11]; } u;
};
_Static_assert(sizeof(struct before)==160 && sizeof(struct after)==96,"hot record ABI");

static struct mad_resource resources[9];
static void pool_tests(void) {
    struct ideck_cmd_pool a={0},b={0};
    struct ideck_targets p[5000]={0},q[5000]={0};
    assert(!ideck_cmd_append(&a,4097));
    assert(!ideck_cmd_targets(&a,p,9));
    for (unsigned i=0;i<5000;i++) {
        unsigned n=i%9;
        if (n>4 && (!a.page || a.page->cap-a.next<64)) {
            limit=0;
            struct ideck_cmd_page *old=a.page;
            unsigned pos=a.next;
            assert(!ideck_cmd_targets(&a,&p[i],n) && old==a.page && pos==a.next);
            limit=-1;
        }
        assert(ideck_cmd_targets(&a,&p[i],n));
        for (unsigned j=0;j<n;j++) {
            IDECK_RT_SLOT(p[i],j)=&resources[j];
            IDECK_RT_PART(p[i],j)=(struct mad_rtvp){i,j,1,j%2};
        }
        if (i%10==0) {
            struct bcd_fx_frame *fx=ideck_cmd_append(&a,144);
            assert(fx && (uintptr_t)fx%8==0);
            memset(fx,0xCD,sizeof *fx);
        }
    }
    ideck_cmd_exchange(&b,&a);
    for (unsigned i=0;i<5000;i++) {
        q[i]=p[i];
        assert(ideck_cmd_clone_targets(&a,&q[i]));
        assert(!p[i].other || p[i].other!=q[i].other);
    }
    ideck_cmd_rewind(&b);
    limit=0;
    for (unsigned i=0;i<5000;i++) {
        unsigned n=i%9;
        assert(ideck_cmd_targets(&b,&p[i],n));
        if(i%10==0) {
            void *fx=ideck_cmd_append(&b,144);
            assert(fx);
            memset(fx,0,144);
        }
        struct mad_resource *rt[8]={0};
        struct mad_rtvp v[8];
        memset(rt,0xFD,sizeof rt); memset(v,0xFD,sizeof v);
        ideck_cmd_load(&q[i],rt,v);
        for(unsigned j=0;j<8;j++) {
            assert(rt[j]==(j<n ? &resources[j] : NULL));
            assert(v[j].level==(j<n ? i : 0));
            assert(v[j].slice==(j<n ? j : 0));
            assert(v[j].layers==(j<n ? 1 : 0));
            assert(v[j].plane==(j<n ? j%2 : 0));
        }
    }
    limit=-1;
    ideck_cmd_destroy(&a); ideck_cmd_destroy(&b);
    assert(!a.page && !a.head && !b.page && !b.head);
    ideck_cmd_destroy(&a);
    puts("5000 commands, all 0-8 target counts, allocation failure, deep copy, snapshot exchange, reuse and free OK");
}

enum { count=32768 };
static struct before ref[count];
static struct after opt[count];
static enum mad_ck kinds[count];
static unsigned mrt=2;
static struct ideck_cmd_pool pool;
static uint64_t tick(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
static int cmp(const void *x,const void *y) {
    uint64_t a=*(const uint64_t *)x,b=*(const uint64_t *)y;
    return a>b?1:a<b?-1:0;
}
__attribute__((noinline))
static uint64_t before(void) {
    for (UINT i=0;i<count;i++) {
        struct before *c=ref+i;
        memset(c,0,sizeof *c);
        c->kind=kinds[i];
        if(c->kind==MC_RTS) {
            c->u.rts.n=mrt;
            for(UINT j=0;j<mrt;j++) {
                c->u.rts.rt[j]=&resources[j];
                c->u.rts.v[j].level=i;
            }
        } else if(c->kind==MC_BCD_FX) {
            memset(&c->u.fx,0x23,144);
        } else c->u.data[0]=i;
    }
    __asm__ volatile("":::"memory");
    uint64_t result=0;
    for(UINT i=0;i<count;i++) {
        struct before *c=ref+i;
        result+=c->kind==MC_RTS ? c->u.rts.n+c->u.rts.v[mrt-1].level :
                c->kind==MC_BCD_FX ? c->u.fx.test[0] : c->u.data[0];
    }
    return result;
}
__attribute__((noinline))
static uint64_t after(void) {
    ideck_cmd_rewind(&pool);
    for(UINT i=0;i<count;i++) {
        struct after *c=opt+i;
        memset(c,0,sizeof *c);
        c->kind=kinds[i];
        if(c->kind==MC_RTS) {
            c->nrt=mrt;
            assert(ideck_cmd_targets(&pool,&c->u.rts,mrt));
            for(UINT j=0;j<mrt;j++) {
                IDECK_RT_SLOT(c->u.rts,j)=&resources[j];
                IDECK_RT_PART(c->u.rts,j).level=i;
            }
        } else if(c->kind==MC_BCD_FX) {
            c->u.fx=ideck_cmd_append(&pool,144);
            assert(c->u.fx);
            memset(c->u.fx,0x23,sizeof(*c->u.fx));
        } else c->u.data[0]=i;
    }
    __asm__ volatile("":::"memory");
    uint64_t result=0;
    for(UINT i=0;i<count;i++) {
        struct after *c=opt+i;
        result+=c->kind==MC_RTS ? c->nrt + IDECK_RT_PART(c->u.rts,mrt-1).level :
                c->kind==MC_BCD_FX ? c->u.fx->test[0] : c->u.data[0];
    }
    return result;
}
int main(void) {
    pool_tests();
    static const int rates[]={0,1,4,10,25,50,100};
    for(mrt=2;mrt<=8;mrt*=2) for(int idx=0;idx<7;idx++) {
        int rate=rates[idx];
        space=0;
        uint32_t x=2316;
        for(int i=0;i<count;i++) {
            x=1664525*x+1013904223;
            kinds[i]=((x>>16)%100)<(unsigned)rate ? MC_RTS : (enum mad_ck)((x>>8)%3);
        }
        kinds[123]=MC_BCD_FX;
        uint64_t a[41],b[41];
        for(int n=-4;n<41;n++) {
            uint64_t t=tick(),ra=(n&1)?before():after(),u=tick(),rb=(n&1)?after():before(),v=tick();
            assert(ra==rb);
            if(n>=0) {a[n]=n&1?u-t:v-u; b[n]=n&1?v-u:u-t;}
        }
        for(UINT i=0;i<count;i++) {
            assert(ref[i].kind==opt[i].kind);
            if(kinds[i]==MC_RTS) {
                struct mad_resource *rt[8];
                struct mad_rtvp v[8];
                ideck_cmd_load(&opt[i].u.rts,rt,v);
                assert(!memcmp(rt,ref[i].u.rts.rt,sizeof rt));
                assert(!memcmp(v,ref[i].u.rts.v,sizeof v));
            }
            else if(kinds[i]==MC_BCD_FX) assert(!memcmp(&ref[i].u.fx,opt[i].u.fx,sizeof ref[i].u.fx));
            else assert(!memcmp(ref[i].u.data,opt[i].u.data,sizeof opt[i].u.data));
        }
        qsort(a,41,sizeof a[0],cmp);
        qsort(b,41,sizeof b[0],cmp);
        printf("mrt=%d rts=%d%% rows=%d bytes=%zu/%zu median_us=%.2f/%.2f p95_us=%.2f/%.2f\n",
            mrt,rate,count,sizeof ref,sizeof opt+space,a[20]*.001,b[20]*.001,a[38]*.001,b[38]*.001);
        ideck_cmd_destroy(&pool);
    }
}
