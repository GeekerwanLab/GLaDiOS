// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Godot 3 Mono embeds its runtime in the main executable. Use that runtime's
// embedding API throughout. Do not pass assemblies or handles to Unity Mono.
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>

extern void *mono_aot_module_mscorlib_info;
extern const unsigned char DeckGodotCorlib[];
extern const uint32_t DeckGodotCorlibSize;

typedef void *(*DeckMonoPreload)(void *, char **, void *);
typedef void (*DeckMonoDomainLoading)(void *, void *);
typedef struct {
    void (*install)(DeckMonoPreload, void *);
    const char *(*name)(void *);
    void *(*open)(char *, uint32_t, int, int *, int, const char *);
    void *(*load)(void *, const char *, int *, int);
    void (*close)(void *);
} DeckGodotCore;

static DeckGodotCore deckGodotCore;
static atomic_bool deckGodotInterpreter;

// Godot installs its own loader before the root domain is created. Supply
// only the public framework matching our static tables at domain creation.
// All other requests stay with Godot, including its packed game scripts.
static void *DeckLoadGodotCore(void *requested, char **paths, void *context) {
    (void)paths;
    DeckGodotCore *core = context;
    const char *name = requested ? core->name(requested) : NULL;
    if (!name || (strcmp(name, "mscorlib.dll") && strcmp(name, "mscorlib"))) return NULL;
    int status = 0;
    void *image = core->open((char *)DeckGodotCorlib, DeckGodotCorlibSize, 1, &status, 0, "mscorlib.dll");
    if (!image) return NULL;
    void *assembly = core->load(image, "mscorlib.dll", &status, 0);
    core->close(image);
    return assembly;
}

static void DeckGodotDomainLoading(void *profiler, void *domain) {
    (void)profiler;
    (void)domain;
    static atomic_bool installed;
    if (!atomic_exchange(&installed, true))
        deckGodotCore.install(DeckLoadGodotCore, &deckGodotCore);
}

static bool DeckStartGodotMono(void *(*lookup)(const char *)) {
    if (!lookup || !mono_aot_module_mscorlib_info || !DeckGodotCorlibSize ||
        atomic_load(&deckGodotInterpreter)) return false;
    char *(*version)(void) = lookup("_mono_get_runtime_build_info");
    void (*release)(void *) = lookup("_mono_free");
    void (*setMode)(int) = lookup("_mono_jit_set_aot_mode");
    void (*registerCore)(void *) = lookup("_mono_aot_register_module");
    void *(*createProfiler)(void *) = lookup("_mono_profiler_create");
    void (*onLoading)(void *, DeckMonoDomainLoading) = lookup("_mono_profiler_set_domain_loading_callback");
    DeckGodotCore core = {
        .install = lookup("_mono_install_assembly_preload_hook"),
        .name = lookup("_mono_assembly_name_get_name"),
        .open = lookup("_mono_image_open_from_data_with_name"),
        .load = lookup("_mono_assembly_load_from_full"),
        .close = lookup("_mono_image_close"),
    };
    if (!version || !release || !setMode || !registerCore || !createProfiler || !onLoading ||
        !core.install || !core.name || !core.open || !core.load || !core.close ||
        !lookup("_mono_ee_interp_init")) return false;

    // AOT file layouts are private to a runtime revision. Only enable the
    // matching Godot SDK (Tools/MacLab/godot_mono.py). Retain Mono's own
    // runtime, module identity and dependency checks.
    char *info = version();
    if (!info) return false;
    bool compatible = !strcmp(info, "6.12.0 (explicit/0cbf0e29)");
    release(info);
    if (!compatible) return false;
    void *profiler = createProfiler(NULL);
    if (!profiler) return false;
    deckGodotCore = core;
    onLoading(profiler, DeckGodotDomainLoading);
    registerCore(mono_aot_module_mscorlib_info);
    setMode(5); // MONO_AOT_MODE_INTERP: full AOT framework, interpreted scripts
    atomic_store(&deckGodotInterpreter, true);
    return true;
}

// This version of Mono for macOS ARM64 adds MAP_JIT even to data-only
// reservations (e.g. its hazard pointer table). Map those as ordinary data.
// Never change executable mappings, protection bits or file-backed requests.
static int DeckGodotMapFlags(int prot, int flags, int fd, off_t offset) {
    if (flags == (MAP_ANON | MAP_PRIVATE | MAP_JIT) && fd == -1 && !offset &&
        !(prot & ~(PROT_READ | PROT_WRITE)) && atomic_load(&deckGodotInterpreter))
        return flags & ~MAP_JIT;
    return flags;
}
