// Standalone test. Duplicates no game assets and uses only the Windows UCRT IAT.
static HANDLE out;
static char ln[512];
static unsigned at;
static LARGE_INTEGER hz;
static uint64_t inputs[4096];
static volatile unsigned sink;
static void text(const char *s) {while(*s && at<480)ln[at++]=*s++;}
static void num(const char *s,uint64_t x) {
    text(s);
    char t[22];
    int n=0;
    do{t[n++]='0'+x%10; x/=10;}while(x);
    while(n&&at<505)ln[at++]=t[--n];
}
static void flush(void) {
    DWORD written;
    ln[at++]='\n';
    WriteFile(out, ln, at, &written, 0);
    FlushFileBuffers(out);
    at=0;
}
static uint64_t now(void) {LARGE_INTEGER t; QueryPerformanceCounter(&t); return t.QuadPart;}
#define BENCH(name,T) \
static __attribute__((noinline)) unsigned bench##name(unsigned n){ \
    unsigned result=0; \
    for (unsigned i=0;i<n;++i){ \
        T x={inputs[i&4095]}; \
        result+=candidate##name(x.f); \
    } \
    return result; \
}
BENCH(_finite, Double)
BENCH(_finitef, Single)
BENCH(_isnan, Double)
BENCH(_isnanf, Single)
BENCH(_fpclass, Double)
BENCH(_fpclassf, Single)
static unsigned (*const bench[])(unsigned)={bench_finite,bench_finitef,bench_isnan,bench_isnanf,bench_fpclass,bench_fpclassf};
static const char *const names[]={"_finite","_finitef","_isnan","_isnanf","_fpclass","_fpclassf"};
void entry(void) {
    out=CreateFileA("C:\\MiniTests\\cpu.txt",GENERIC_WRITE,FILE_SHARE_READ|FILE_SHARE_WRITE,0,CREATE_ALWAYS,FILE_ATTRIBUTE_NORMAL,0);
    if(out==INVALID_HANDLE_VALUE)ExitProcess(10);
    HMODULE module=GetModuleHandleA("ucrtbase.dll");
    if(!module || !QueryPerformanceFrequency(&hz))ExitProcess(11);
    uintptr_t funcs[]={(uintptr_t)candidate_finite,(uintptr_t)candidate_finitef,(uintptr_t)candidate_isnan,
        (uintptr_t)candidate_isnanf,(uintptr_t)candidate_fpclass,(uintptr_t)candidate_fpclassf};
    num("frequency=",hz.QuadPart); num(" rva=",funcs[0]-(uintptr_t)module); num(" first=",*(unsigned char*)funcs[0]);flush();
    int code=verify();
    for(unsigned i=0;i<6;i++) {
        text("test ");text(names[i]);num(" patterns=",count[i&1]);num(" errors=",errors[i]);num(" fpdelta=",fpdelta);
        num(" rva=",funcs[i]-(uintptr_t)module);flush();
    }
    if(code){text("FAIL");flush();ExitProcess(12);}
    for(unsigned phase=0;phase<2;phase++) {
        uint64_t x=0x3ef378afb781ff1dULL;
        for(unsigned i=0;i<4096;++i) {
            x=rng(x);
            inputs[i]=phase && ((i&7)==0)?0:x;
        }
        for(unsigned j=0;j<9;j++) for(unsigned k=0;k<6;k++) {
            unsigned i=(j+k)%6,n=1500000;
            uint64_t t=now();
            unsigned checksum=bench[i](n);
            t=now()-t;
            sink=checksum;
            text(names[i]);num(" phase=",phase);num(" round=",j);num(" n=",n);num(" ticks=",t);
            num(" ps=",t*1000000000ULL/hz.QuadPart*1000/n);num(" checksum=",checksum);flush();
        }
    }
    text("DONE PASS");flush();CloseHandle(out);ExitProcess(0);
}
