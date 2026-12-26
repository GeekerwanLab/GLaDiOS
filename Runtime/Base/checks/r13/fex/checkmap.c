#define _DARWIN_C_SOURCE 1
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <assert.h>
#include <stdlib.h>
#include <pthread.h>
struct entry { uint64_t pe,jit,size,pad; };
_Static_assert(sizeof(struct entry)==32,"alias table stride");
struct entry IosAliasEntries[1024];
uint32_t IosAliasCount;
typedef struct { uint64_t words[4248/8+128]; } Frame;
typedef uint64_t (*fn)(Frame*,uint64_t);
extern uint64_t linear(Frame*,uint64_t),mapped(Frame*,uint64_t);
static uint64_t inspect(uint64_t v) {
    for(int i=IosAliasCount-1;i>=0;i--){
        struct entry e=IosAliasEntries[i];
        if(v-e.pe<e.size) return e.jit+(v-e.pe);
    }
    return v;
}
static uint64_t mix(uint64_t *s) {
    *s^=(*s<<13); *s^=(*s>>7); *s^=(*s<<17);
    return *s;
}
static void init(unsigned n) {
    assert(n<=1024);
    IosAliasCount=n;
    for(unsigned i=0;i<n;i++){
        IosAliasEntries[i]=(struct entry){0x381400000ull+(i<<20),0x712500000ull+(i<<20),0x81000,0};
    }
}
static void check(Frame *a,Frame *b,uint64_t t) {
    uint64_t ref=inspect(t);
    assert(linear(a,t)==ref);
    assert(mapped(b,t)==ref);
}
static void *stable(void *input) {
    uint64_t s=(uintptr_t)input;
    Frame a={0},b={0};
    for(int i=0;i<35000;i++){
       unsigned j=mix(&s)%IosAliasCount;
       uint64_t t=IosAliasEntries[j].pe+(mix(&s)%0x85000);
       check(&a,&b,t);
    }
    return NULL;
}
static void test(void){
    Frame a={0},b={0};
    init(0);
    check(&a,&b,0);check(&a,&b,UINT64_MAX);
    uint64_t seed=4545;
    for(unsigned n=1;n<=1024;n*=2){
        init(n);
        for(unsigned i=0;i<10000;i++){
            unsigned j=mix(&seed)%n;
            struct entry *e=IosAliasEntries+j;
            uint64_t x=e->pe;
            check(&a,&b,x);check(&a,&b,x-1);
            check(&a,&b,x+e->size-1);check(&a,&b,x+e->size);
            check(&a,&b,e->jit);
            e->size=0;
            check(&a,&b,x);
            e->jit=0x911000000ull+((uint64_t)j<<20)+(mix(&seed)&0xfff);
            e->size=(mix(&seed)&0x3ffff)+0x1000;
            check(&a,&b,x);check(&a,&b,x+e->size);
            check(&a,&b,x+(mix(&seed)&0x7ffff));
            check(&a,&b,mix(&seed));
        }
    }
    pthread_t th[5];
    for(unsigned i=0;i<5;i++)assert(!pthread_create(th+i,NULL,stable,(void*)(uintptr_t)(245+i)));
    for(unsigned i=0;i<5;i++)assert(!pthread_join(th[i],NULL));
    puts("1275002 synthetic lookups agree with the reverse scan, including slot retirement and reuse, 5 readers");
}
static double bench(fn f,uint64_t *seq) {
    Frame c={0};
    uint64_t sum=0;
    for(int j=0;j<4096;j++)sum^=f(&c,seq[j]);
    uint64_t s=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for(int j=0;j<512*1024;j++)sum+=f(&c,seq[j&4095]);
    uint64_t dt=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)-s;
    if(!sum)abort();
    return dt/(double)(512*1024);
}
int main(int argc,char **argv){
    (void)argv;
    test();if(argc!=1)return 0;
    uint64_t t[4096],s=112131;
    init(128);
    for(int mode=0;mode<5;mode++) {
        for(int i=0;i<4096;i++){
            unsigned j=(mode==0)?1:(mode==1?i%3:(mode==2?mix(&s)%8:mix(&s)%128));
            t[i]=IosAliasEntries[j].pe+((j+2)*0x1500ull%0x80000);
            if(mode==4)t[i]=IosAliasEntries[j].jit;
        }
        for(int i=0;i<9;i++){
            double x,y;
            if(i&1){x=bench(linear,t);y=bench(mapped,t);}else{y=bench(mapped,t);x=bench(linear,t);}
            printf("%d %d %.4f %.4f\n",mode,i,x,y);
        }
    }
    return 0;
}
