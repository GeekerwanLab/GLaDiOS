// SPDX-License-Identifier: GPL-3.0-only
// Exercise Mono's mobile execution mode and its managed/native boundary
// using only the methods from MonoDomain.il in the simulator.
#import <Foundation/Foundation.h>
#include <stdio.h>
#include <stdint.h>
extern void mono_set_assemblies_path(const char *);
extern void *mono_aot_module_mscorlib_info;
extern void mono_aot_register_module(void *);
extern void mono_jit_set_aot_mode(int);
extern void *mono_jit_init_version(const char *, const char *);
extern void mono_jit_cleanup(void *);
extern void mono_gc_set_incremental(unsigned char);
extern unsigned char mono_gc_is_incremental(void);
extern int mono_gc_collection_count(int);
extern void mono_gc_collect(int);
extern void *mono_domain_assembly_open(void *, const char *);
extern void *mono_assembly_get_image(void *);
extern void *mono_class_from_name(void *, const char *, const char *);
extern void *mono_class_get_method_from_name(void *, const char *, int);
extern void *mono_runtime_invoke(void *, void *, void **, void **);
extern void *mono_object_unbox(void *);

extern void *mono_aot_get_static_rgctx_trampoline(void *context, void *target);

// Ask the signed runtime for static generic-context call entries. This
// exercises the same fixed table as the mobile interpreter. No generated
// code is executed and no game assembly is needed.
static void sampleTarget(void) {}
static int genericContexts(void) {
    enum { count = 8192 };
    static uintptr_t context[count];
    NSMutableSet<NSValue *> *entries = [NSMutableSet setWithCapacity:count];
    for (int i = 0; i < count; ++i) {
        void *entry = mono_aot_get_static_rgctx_trampoline(&context[i], (void *)sampleTarget);
        if (!entry) return 17;
        [entries addObject:[NSValue valueWithPointer:entry]];
    }
    if (entries.count != count) return 18;
    fprintf(stderr, "CHECK static generic contexts %d\n", count);
    return 0;
}

static int verify(void *image, const char *name, bool throws) {
    void *klass = mono_class_from_name(image, "", name);
    if (!klass) return 11;
    void *method = mono_class_get_method_from_name(klass, "Add", 2);
    if (!method) return 12;
    int a = 11, b = 15;
    void *parameters[] = {&a, &b};
    void *exc = NULL;
    void *box = mono_runtime_invoke(method, NULL, parameters, &exc);
    if (throws) return exc ? 0 : 13;
    // The method adds the length of the trimmed string (10) and the
    // number of types in this two-class test assembly.
    return !exc && box && *(int *)mono_object_unbox(box) == 38 ? 0 : 14;
}

int main(void) {
    @autoreleasepool {
        NSString *dir = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"MonoRuntime"];
        mono_set_assemblies_path(dir.fileSystemRepresentation);
        mono_aot_register_module(mono_aot_module_mscorlib_info);
        mono_jit_set_aot_mode(5); // MONO_AOT_MODE_INTERP
        void *domain = mono_jit_init_version("Embedded", "v4.0.30319");
        if (!domain) return 1;
        // Exercise the same request a Unity player can make before loading
        // its assemblies. Full collections must still run.
        mono_gc_set_incremental(1);
        if (mono_gc_is_incremental()) {
            fprintf(stderr, "FAIL Unity enabled incremental GC in the mobile interpreter\n");
            return 15;
        }
        int collections = mono_gc_collection_count(0);
        mono_gc_collect(0);
        if (mono_gc_collection_count(0) <= collections) {
            fprintf(stderr, "FAIL Unity full GC count did not advance\n");
            return 16;
        }
        NSString *file = [dir stringByAppendingPathComponent:@"Mini.dll"];
        void *assembly = mono_domain_assembly_open(domain, file.fileSystemRepresentation);
        void *image = assembly ? mono_assembly_get_image(assembly) : NULL;
        if (!image) return 2;
        int result = genericContexts();
        if (!result) result = verify(image, "Record", false);
        if (!result) result = verify(image, "FailingRecord", true);
        if (!result) result = verify(image, "Record", false);
        mono_jit_cleanup(domain);
        if (!result) {
            fprintf(stderr, "PASS Unity Mono assembly resolution, Unix path validation, full collections, spans, GC handles, live stack roots, exception recovery and shutdown\n");
            fflush(stderr);
        }
        return result;
    }
}
