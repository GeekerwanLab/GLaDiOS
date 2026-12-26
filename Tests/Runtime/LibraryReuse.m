// SPDX-License-Identifier: GPL-3.0-only
// Use the PE's actual sharing and restore functions with a generated macOS
// Metal library. Supply a small stand-in disk format and native handles.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdint.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <unistd.h>
#include <assert.h>
#include <time.h>
#include <os/lock.h>
typedef int32_t LONG;
typedef int64_t LONG64;
typedef uint64_t UINT64;
typedef uint32_t UINT;
typedef size_t SIZE_T;
typedef uintptr_t obj_handle_t;
typedef os_unfair_lock SRWLOCK;
#define SRWLOCK_INIT OS_UNFAIR_LOCK_INIT
#define AcquireSRWLockShared os_unfair_lock_lock
#define AcquireSRWLockExclusive os_unfair_lock_lock
#define ReleaseSRWLockShared os_unfair_lock_unlock
#define ReleaseSRWLockExclusive os_unfair_lock_unlock
#define InterlockedIncrement(p) __atomic_add_fetch(p, 1, __ATOMIC_SEQ_CST)
#define InterlockedExchangeAdd64(p, n) __atomic_fetch_add(p, n, __ATOMIC_SEQ_CST)
#define d3d12_log(...)                                                                                      \
    do {                                                                                                    \
    } while (0)
static int mode;
static int mad_cfg_int_pe(const char *key, int def) {
    if (!strcmp(key, "pso-live-libs"))
        return mode > 0;
    if (!strcmp(key, "pso-share-libs"))
        return mode != 2;
    return def;
}
static LONG g_lzh_check, g_lzh_first, g_lzh_writes, g_lib_count;
static LONG64 g_lib_bytes;
static void NSObject_retain(obj_handle_t obj) { [(id)obj retain]; }
static void NSObject_release(obj_handle_t obj) { [(id)obj release]; }
#define MAD_SC_MAGIC 51
#define MADEIRA_IR_OK 17
struct mad_sc_hdr {
    UINT64 key[2];
    int magic, ret_status;
    size_t hdr_size, ret_len;
};
struct mad_pso {
    obj_handle_t device_handle;
};
static obj_handle_t DispatchData_alloc_init(uint64_t address, uint64_t len) {
    return (obj_handle_t)dispatch_data_create((void *)address, len, dispatch_get_global_queue(0, 0),
                                              DISPATCH_DATA_DESTRUCTOR_DEFAULT);
}
static obj_handle_t MTLDevice_newLibrary(obj_handle_t dev, obj_handle_t bytes, obj_handle_t *error) {
    NSError *e = nil;
    id<MTLLibrary> lib = [(id<MTLDevice>)dev newLibraryWithData:(dispatch_data_t)bytes error:&e];
    if (!lib)
        *error = (obj_handle_t)e;
    return (obj_handle_t)lib;
}
static obj_handle_t MTLLibrary_newFunction(obj_handle_t lib, const char *name) {
    return (obj_handle_t)[(id<MTLLibrary>)lib newFunctionWithName:[NSString stringWithUTF8String:name]];
}
static void mad_log_nserror(const char *s, obj_handle_t obj) { NSLog(@"%@ %s", (id)obj, s); }
static LONG reads, unavailable;
static size_t len;
static int mad_sc_read_file(const UINT64 key[2], unsigned char **blob, SIZE_T *size) {
    InterlockedIncrement(&reads);
    if (unavailable)
        return 0;
    FILE *f = fopen("stage.metallib", "rb");
    assert(f);
    *size = sizeof(struct mad_sc_hdr) + len;
    *blob = malloc(*size);
    assert(*blob);
    struct mad_sc_hdr h = {{11, 29}, MAD_SC_MAGIC, MADEIRA_IR_OK, sizeof h, len};
    memcpy(*blob, &h, sizeof h);
    assert(fread(*blob + sizeof h, 1, len, f) == len);
    fclose(f);
    return 1;
}
#include "libraries.h"

int main(int argc, char **argv) {
    @autoreleasepool {
        assert(argc == 2);
        mode = atoi(argv[1]);
        int n = mode == 2 ? 12 : 2000;
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        assert(dev);
        NSData *data = [NSData dataWithContentsOfFile:@"stage.metallib"];
        len = data.length;
        assert(len > 0);
        UINT64 key[2] = {11, 29}, live[2], other[2];
        mad_libshare_key(data.bytes, len, "calc", live, live + 1);
        mad_libshare_key(data.bytes, len, "other", other, other + 1);
        struct mad_pso p = {(obj_handle_t)dev};
        obj_handle_t lib = 0, fn = 0;
        assert(mad_lzlib_stage(&p, key, live, "calc", &lib, &fn));
        assert(reads == 1 && g_lib_count == 1 && lib && fn);
        NSError *e = nil;
        id<MTLComputePipelineState> ps = [dev newComputePipelineStateWithFunction:(id)fn error:&e];
        assert(ps && !e);
        [ps release];
        obj_handle_t expected = fn;
        NSObject_release(fn);
        NSObject_release(lib);
        for (int i = 0; i < n; ++i) {
            assert(mad_lzlib_stage(&p, key, live, "calc", &lib, &fn));
            assert(fn && lib && (mode == 2 || fn == expected));
            NSObject_release(fn);
            NSObject_release(lib);
        }
        assert(reads == (mode == 1 ? 1 : n + 1));
        assert(g_lib_count == (mode == 2 ? n + 1 : 1));
        printf("PASS Metal mode=%d requests=%d reads=%d builds=%d\n", mode, n + 1, reads, g_lib_count);
        // A nonmatching device or entry must fall back to the reader. Never
        // pass the sentinel device to Metal, even on a miss.
        unavailable = 1;
        struct mad_pso mismatch = {22};
        assert(!mad_lzlib_stage(&p, key, other, "other", &lib, &fn) && !lib && !fn);
        assert(!mad_lzlib_stage(&mismatch, key, live, "calc", &lib, &fn) && !lib && !fn);
        assert(mad_lzlib_stage(&p, key, live, "calc", &lib, &fn) == (mode == 1));
        if (mode == 1) {
            assert(fn == expected);
            NSObject_release(lib);
            NSObject_release(fn);
        }
        for (size_t i = 0; i < g_libshare_cap; ++i)
            if (g_libshare[i].lib) {
                NSObject_release(g_libshare[i].lib);
                NSObject_release(g_libshare[i].fn);
            }
        free(g_libshare);
        [dev release];
    }
    return 0;
}
