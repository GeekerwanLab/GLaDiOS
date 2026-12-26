// Test the actual exported bytes under macOS or use the Wine IAT under Windows.
#include <stdint.h>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#define DECL(name,T) __declspec(dllimport) extern int candidate##name(T) __asm__(#name)
#else
#include <stdio.h>
#include <errno.h>
#define DECL(name,T) __attribute__((ms_abi)) extern int candidate##name(T)
#endif
#include <xmmintrin.h>
#include "oracle.h"
DECL(_finite,double);
DECL(_finitef,float);
DECL(_isnan,double);
DECL(_isnanf,float);
DECL(_fpclass,double);
DECL(_fpclassf,float);
typedef union {uint32_t u; float f;} Single;
typedef union {uint64_t u; double f;} Double;
static unsigned errors[6], count[2], fpdelta;
static uint64_t rng(uint64_t x){ x^=x<<13; x^=x>>7; x^=x<<17; return x; }
static void check64(uint64_t x) {
    Double d={x};
    errors[0]+=candidate_finite(d.f)!=reference_finite(d.f);
    errors[2]+=candidate_isnan(d.f)!=reference_isnan(d.f);
    errors[4]+=candidate_fpclass(d.f)!=reference_fpclass(d.f);
    count[0]++;
}
static void check32(uint32_t x) {
    Single d={x};
    errors[1]+=candidate_finitef(d.f)!=reference_finitef(d.f);
    errors[3]+=candidate_isnanf(d.f)!=reference_isnanf(d.f);
    errors[5]+=candidate_fpclassf(d.f)!=reference_fpclassf(d.f);
    count[1]++;
}
static int verify(void) {
    static const uint64_t lo[]={0,1,2,0x7fffffffffff,0x800000000000,0xaaaaaaaaaaaa,0x555555555555,0xffffffffffff};
    uint64_t x=0xa2349afc95873e14ULL;
    unsigned original=_mm_getcsr();
#ifndef _WIN32
    errno=EDOM;
#endif
    for (unsigned rounding=0;rounding<4;rounding++) {
        unsigned setting=0x1f80|(rounding<<13)|(rounding==2?0x15:0);
        _mm_setcsr(setting);
        unsigned before=_mm_getcsr();
        for (uint64_t h=0;h<65536;h++) for (unsigned i=0;i<8;i++) {
            check64(h<<48|lo[i]);
            check32((uint32_t)(h<<16)|(uint16_t)(lo[i]>>32));
        }
        fpdelta|=before^_mm_getcsr();
    }
    _mm_setcsr(original);
    for (unsigned i=0;i<1000000;i++) {
        x=rng(x); check64(x); check32((uint32_t)x);
    }
#ifndef _WIN32
    for (uint32_t f=0; f<0x800000; ++f) {
        check32(f); check32(f|0x80000000); check32(f|0x7f800000); check32(f|0xff800000);
    }
    if (errno!=EDOM) return 2;
#endif
    fpdelta|=original^_mm_getcsr();
    _mm_setcsr(original);
    for (int i=0;i<6;i++) if(errors[i]) return 1;
    return fpdelta?3:0;
}
#ifndef _WIN32
int main(void) {
    int status=verify();
    printf("x86_64 ms_abi linked bodies binary64=%u binary32=%u errors=%u,%u,%u,%u,%u,%u MXCSR delta=%x status=%d\n",count[0],count[1],errors[0],errors[1],errors[2],errors[3],errors[4],errors[5],fpdelta,status);
    return status;
}
#else
#include "winbench.h"
#endif
