// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Deterministic freestanding x86 translation workloads. One element per iteration.
// Guest input and destination are disjoint, 1024 entries of 16 floats each.
#ifndef BENCH
#define BENCH 0
#endif
typedef __UINT64_TYPE__ u64;
typedef __UINT32_TYPE__ u32;
#if BENCH == 4 || BENCH == 7
typedef double Real;
#else
typedef float Real;
#endif
#ifdef DECODE
// Compile the pinned Wine texture decoder into both the guest and the reference.
#define BCDEC_STATIC
#define BCDEC_IMPLEMENTATION
#include <bcdec.h>
#endif
#if BENCH == 11
// Classify sixteen signed bytes against per-channel thresholds.
static inline u32 coverage(const float* values, const float* thresholds)
{
    typedef signed char Bytes __attribute__((vector_size(16)));
    Bytes a, b;
    __builtin_memcpy(&a, values, sizeof a);
    __builtin_memcpy(&b, thresholds, sizeof b);
#ifdef HOST
    u32 bits = 0;
    for (unsigned j = 0; j < 16; ++j) bits |= (u32)(a[j] > b[j]) << j;
    return bits;
#else
    return __builtin_ia32_pmovmskb128(a > b);
#endif
}
#endif
#ifdef HOST
void reference(const Real *restrict a, Real *restrict b, u64 seed, u64 count)
#else
__attribute__((noreturn))
void guest(const Real *restrict a, Real *restrict b, u64 seed, u64 count)
#endif
{
    u32 state = seed;
    Real total = 0;
    for (u64 k=0;k<count;k++) {
        // Sweep a bounded working set. Updating 'state' prevents loops being hoisted.
        state=state*1664525u+1013904223u;
        const Real* src=a+((state>>13)&1023)*16;
        Real* dst=b+(k&1023)*16;
#ifdef DECODE
        DECODE(a+((state>>13)&4095)*4, dst, 16);
#elif BENCH == 0
        // Semi-implicit stepping. Clang can pack adjacent coordinates.
        Real x=src[0],y=src[1],z=src[2];
        Real vx=src[3],vy=src[4],vz=src[5];
        const Real dt=src[6];
        vx+=src[7]*dt;vy+=src[8]*dt;vz+=src[9]*dt;
        dst[0]=x+vx*dt;dst[1]=y+vy*dt;dst[2]=z+vz*dt;
        dst[3]=vx;dst[4]=vy;dst[5]=vz;
#elif BENCH == 1
        // Orient a point by a quaternion. No fused operations or fast math.
        Real x=src[0],y=src[1],z=src[2];
        Real u=src[4],v=src[5],w=src[6],r=src[7];
        Real m=v*z-w*y,n=w*x-u*z,p=u*y-v*x;
        dst[0]=x+2*(r*m+(v*p-w*n));
        dst[1]=y+2*(r*n+(w*m-u*p));
        dst[2]=z+2*(r*p+(u*n-v*m));
#elif BENCH == 2
        // Plane bounds and a branchless result.
        Real dx=src[0]-src[4], dy=src[1]-src[5], dz=src[2]-src[6];
        Real d2=dx*dx+dy*dy+dz*dz;
        dst[0]=d2>src[3]*src[3]?d2:0;
#elif BENCH == 3 || BENCH == 4
        // Cubic Hermite interpolation, single and double precision.
        Real t=src[0],x=src[1],y=src[2],u=src[3],v=src[4];
        Real p=2*(x-y)+u+v, q=3*(y-x)-2*u-v;
        dst[0]=((p*t+q)*t+u)*t+x;
        dst[1]=(3*p*t+2*q)*t+u;
#elif BENCH == 5
        // Integer control with one exact conversion.
        state^=state>>7;
        dst[0]=(Real)(state&65535);
#elif BENCH == 6
        // 4x4 transform, output grouped by clang.
        for(unsigned i=0;i<4;i++)
            dst[i]=src[0]*a[16+i]+src[1]*a[20+i]+src[2]*a[24+i]+a[28+i];
#elif BENCH == 7
        Real swept=src[0]*src[4]+src[1]*src[5]+src[2]*src[6]-src[7];
        total += swept;
#elif BENCH == 8
        // Ray/sphere discriminant.
        Real x=src[0]-src[4],y=src[1]-src[5],z=src[2]-src[6];
        Real b0=x*src[8]+y*src[9]+z*src[10];
        Real c=x*x+y*y+z*z-src[7]*src[7];
        dst[0]=b0*b0-c;
#elif BENCH == 9
        // Bilinear sample and channel quantization.
        Real u=src[0], v=src[1];
        Real lo=src[2]+(src[3]-src[2])*u;
        Real hi=src[4]+(src[5]-src[4])*u;
        dst[0]=(Real)(int)((lo+(hi-lo)*v)*255.0f);
#elif BENCH == 10
        // Squared length of a vertex packed into three 10-bit fields.
        u32 p;
        __builtin_memcpy(&p, a+(k&4095), sizeof p);
        u32 x=p&1023, y=p>>10&1023, z=p>>20&1023;
        b[k&4095]=(Real)(x*x+y*y+z*z);
#elif BENCH == 11
        u32 masks[4] = {coverage(src, a + 16), coverage(src + 4, a + 16),
                        coverage(src + 8, a + 16), coverage(src + 12, a + 16)};
        __builtin_memcpy(dst, masks, sizeof masks);
#elif BENCH == 12
        // Four independent vectors scaled by their fourth component.
        typedef float Point __attribute__((vector_size(16)));
        #pragma clang loop unroll(full)
        for (unsigned i = 0; i < 4; ++i) {
            Point v;
            __builtin_memcpy(&v, src + 4*i, sizeof v);
            v *= v[3];
            __builtin_memcpy(dst + 4*i, &v, sizeof v);
        }
#elif BENCH == 13
        // Six interior values of an eight-level intensity ramp.
        u32 bits;
        __builtin_memcpy(&bits, src, sizeof bits);
        u32 x=bits&255, y=bits>>8&255;
        unsigned char ramp[8]={x, y, (6*x+y)/7, (5*x+2*y)/7, (4*x+3*y)/7,
                               (3*x+4*y)/7, (2*x+5*y)/7, (x+6*y)/7};
        __builtin_memcpy(dst, ramp, sizeof ramp);
#elif BENCH == 14
        // Offsets of a 2x2 RGB neighborhood in a 1024-wide, five-row strip.
        u32 bits;
        __builtin_memcpy(&bits, src, sizeof bits);
        u32 x=bits&1023, y=bits>>10&1023;
        u32 pos=(y*5*1024+x)*3;
        u32 offsets[4]={pos, pos+3, pos+3072, pos+3075};
        __builtin_memcpy(dst, offsets, sizeof offsets);
#endif
    }
    b[13]=total;
#ifndef HOST
#ifdef __i386__
    __asm__ volatile("int $0x2e" :: "a"(60),"D"(0):"memory");
#else
    __asm__ volatile("syscall" :: "a"(60),"D"(0):"rcx","r11","memory");
#endif
    __builtin_unreachable();
#endif
}
