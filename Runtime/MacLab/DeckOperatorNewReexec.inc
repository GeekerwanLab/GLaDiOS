// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
//
// Generation-scoped tracking and re-exec quiescing for GuestOperatorNew.cpp.
// Pure C++17 with no libc++ runtime dependency.
//
// When a guest executable overrides global operator new/delete and supports
// in-process self-re-exec, surviving host objects (e.g. Metal/AGX allocations)
// created in an earlier generation must not be handed back to the guest's
// operator delete after __DATA/__bss has been reset, because the guest's
// allocator metadata (e.g. GameMaker's globalPageList) has been wiped.
// Host images other than libc++.1.dylib also keep libc++abi's operator new
// so new host allocations do not enter the guest's resettable slab pool.

#include <atomic>
#include <dlfcn.h>
#include <mach-o/loader.h>
#include <os/lock.h>
#include <sched.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

static std::atomic<bool> deck_op_track_generations{false};
static std::atomic<uint32_t> deck_op_gen{1};
static std::atomic<int> deck_op_paused{0};
static std::atomic<int> deck_op_in_flight{0};

static const void *deck_libcxx_header = nullptr;

static void deck_resolve_cxx_headers(void) {
    void *libcxx = dlopen("/usr/lib/libc++.1.dylib", RTLD_NOLOAD | RTLD_LAZY);
    if (!libcxx) libcxx = dlopen("/usr/lib/libc++.1.dylib", RTLD_LAZY);
    if (!libcxx) return;
    void *sym = dlsym(libcxx, "_ZNSt3__112basic_stringIcNS_11char_traitsIcEENS_9allocatorIcEEED1Ev");
    if (!sym) sym = dlsym(libcxx, "_ZNSt3__15mutex4lockEv");
    if (!sym) return;
    Dl_info info = {};
    if (dladdr(sym, &info) && info.dli_fbase) deck_libcxx_header = info.dli_fbase;
}

static bool deck_is_cxx_runtime_image(const struct mach_header *header) {
    if (!header) return false;
    if (deck_libcxx_header && (const void *)header == deck_libcxx_header) return true;
    Dl_info info = {};
    if (dladdr((const void *)header, &info) && info.dli_fname) {
        const char *slash = strrchr(info.dli_fname, '/');
        const char *leaf = slash ? slash + 1 : info.dli_fname;
        if (!strcmp(leaf, "libc++.1.dylib")) return true;
    }
    return false;
}

enum { DECK_OP_SHARDS = 16 };

typedef struct {
    uintptr_t key;
    uint32_t gen;
    uint32_t pad;
} DeckOpSlot;

typedef struct {
    os_unfair_lock lock;
    DeckOpSlot *slots;
    size_t capacity;
    size_t count;
} DeckOpShard;

static DeckOpShard deck_op_shards[DECK_OP_SHARDS];

static inline uint64_t deck_op_hash(uintptr_t key) {
    return ((uint64_t)key >> 4) * 11400714819323198485ULL;
}

static void deck_op_record_alloc(void *ptr, uint32_t gen) {
    if (!ptr) return;
    uintptr_t key = (uintptr_t)ptr;
    uint64_t h = deck_op_hash(key);
    DeckOpShard *s = &deck_op_shards[(size_t)(h >> 60)];
    os_unfair_lock_lock(&s->lock);
    if ((s->count + 1) * 10 >= s->capacity * 7) {
        size_t new_cap = s->capacity ? s->capacity * 2 : 256;
        DeckOpSlot *new_slots = (DeckOpSlot *)calloc(new_cap, sizeof(DeckOpSlot));
        if (!new_slots) {
            os_unfair_lock_unlock(&s->lock);
            return;
        }
        size_t new_mask = new_cap - 1;
        for (size_t i = 0; i < s->capacity; i++) {
            if (s->slots[i].key == 0) continue;
            size_t idx = (size_t)(deck_op_hash(s->slots[i].key) & new_mask);
            while (new_slots[idx].key != 0) idx = (idx + 1) & new_mask;
            new_slots[idx] = s->slots[i];
        }
        free(s->slots);
        s->slots = new_slots;
        s->capacity = new_cap;
    }
    size_t mask = s->capacity - 1;
    size_t idx = (size_t)(h & mask);
    while (s->slots[idx].key != 0) {
        if (s->slots[idx].key == key) {
            s->slots[idx].gen = gen;
            os_unfair_lock_unlock(&s->lock);
            return;
        }
        idx = (idx + 1) & mask;
    }
    s->slots[idx].key = key;
    s->slots[idx].gen = gen;
    s->slots[idx].pad = 0;
    s->count++;
    os_unfair_lock_unlock(&s->lock);
}

static bool deck_op_consume_is_retired(void *ptr, uint32_t current_gen) {
    if (!ptr) return false;
    uintptr_t key = (uintptr_t)ptr;
    uint64_t h = deck_op_hash(key);
    DeckOpShard *s = &deck_op_shards[(size_t)(h >> 60)];
    os_unfair_lock_lock(&s->lock);
    if (!s->slots || !s->count) {
        os_unfair_lock_unlock(&s->lock);
        return false;
    }
    size_t mask = s->capacity - 1;
    size_t idx = (size_t)(h & mask);
    while (s->slots[idx].key != 0) {
        if (s->slots[idx].key == key) {
            bool retired = (s->slots[idx].gen < current_gen);
            size_t hole = idx;
            size_t scan = (hole + 1) & mask;
            while (s->slots[scan].key != 0) {
                size_t natural = (size_t)(deck_op_hash(s->slots[scan].key) & mask);
                if (((scan - hole) & mask) <= ((scan - natural) & mask)) {
                    s->slots[hole] = s->slots[scan];
                    hole = scan;
                }
                scan = (scan + 1) & mask;
            }
            s->slots[hole].key = 0;
            s->slots[hole].gen = 0;
            s->slots[hole].pad = 0;
            s->count--;
            os_unfair_lock_unlock(&s->lock);
            return retired;
        }
        idx = (idx + 1) & mask;
    }
    os_unfair_lock_unlock(&s->lock);
    return false;
}

static inline bool deck_op_try_enter(uint32_t *out_gen) {
    if (deck_op_paused.load(std::memory_order_acquire) != 0) return false;
    deck_op_in_flight.fetch_add(1, std::memory_order_seq_cst);
    if (deck_op_paused.load(std::memory_order_seq_cst) != 0) {
        deck_op_in_flight.fetch_sub(1, std::memory_order_release);
        return false;
    }
    if (out_gen) *out_gen = deck_op_gen.load(std::memory_order_acquire);
    return true;
}

static inline void deck_op_leave(void) {
    deck_op_in_flight.fetch_sub(1, std::memory_order_release);
}

extern "C" void ng_operator_new_enable_reexec_tracking(void) {
    deck_op_track_generations.store(true, std::memory_order_release);
}

extern "C" void ng_operator_new_begin_reexec(void) {
    deck_op_paused.store(1, std::memory_order_seq_cst);
    while (deck_op_in_flight.load(std::memory_order_seq_cst) > 0) sched_yield();
    deck_op_gen.fetch_add(1, std::memory_order_acq_rel);
}

extern "C" void ng_operator_new_end_reexec(void) {
    deck_op_paused.store(0, std::memory_order_release);
}
