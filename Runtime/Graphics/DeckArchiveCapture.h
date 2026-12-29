// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#pragma once

/* Included by the Metal 4 archive. The host and test fixture each supply
 * one sampler. Leave all Metal 3, pool and op 40 decisions alone. */
static struct deck_pso_budget deck_pso_sample(void);

static struct deck_pso_budget deck_capture_budget(struct deck_pipeline_archive *inst) {
    if (inst->m4_adaptive) return deck_pso_sample();
    return (struct deck_pso_budget){deck_arch_pressure_level(NULL), 0, 0};
}

static int deck_capture_writable(struct deck_pipeline_archive *inst) {
    return inst->chunk_limit && !atomic_load(&inst->closing) &&
           !atomic_load(&inst->disk_cap_reached) &&
           atomic_load(&inst->flushed_bytes) < inst->max_bytes &&
           !atomic_load(&inst->m4_inflight_atomic) && !atomic_load(&inst->pending_count);
}

/* Runs on the archive's serial flush queue, which is drained before the
 * device is released. Never take flush_lock here: op 41 holds it while
 * waiting for this queue. Allocate outside capture_lock and recheck after
 * allocation. An existing compile-only slot can finish on another thread. */
static API_AVAILABLE(ios(26.0), macos(26.0))
int deck_capture_resume(struct deck_pipeline_archive *inst) {
    @autoreleasepool {
        struct deck_arch_m4_comp_slot *fresh = NULL, *old = NULL;
        int installed = 0;
        void *ser = NULL, *comp = NULL;
        if (deck_capture_writable(inst) && deck_capture_budget(inst).resume &&
            deck_arch_m4_make_capture_pair((id<MTLDevice>)DECK_ARCH_LOAD_ID(inst->device_ref),
                                            atomic_load(&inst->next_chunk_idx), &ser, &comp)) {
            fresh = deck_arch_m4_comp_slot_create(ser, comp, 1);
            if (!fresh) {
                DECK_ARCH_RELEASE_VOID(ser);
                DECK_ARCH_RELEASE_VOID(comp);
            }
        }
        if (fresh && deck_capture_budget(inst).resume) {
            pthread_rwlock_wrlock(&inst->capture_lock);
            if (!inst->m4_cap_slot && deck_capture_writable(inst)) {
                old = inst->m4_comp_slot;
                if (old) atomic_store(&old->detached, 1);
                inst->m4_comp_slot = NULL;
                inst->m4_cap_slot = fresh;
                fresh = NULL;
                installed = 1;
                atomic_store(&inst->m4_retry_ns, 0);
                deck_arch_m4_sync_mirrors_locked(inst);
            }
            pthread_rwlock_unlock(&inst->capture_lock);
        }
        deck_arch_m4_comp_slot_destroy_now(fresh);
        deck_arch_m4_comp_slot_wait_and_destroy(old);
        return installed;
    }
}

/* 0: active or permanently read-only. UINT64_MAX: one queued retry.
 * Only a pressure detach can start the cooldown, never a disk cap. */
static API_AVAILABLE(ios(26.0), macos(26.0))
void deck_capture_retry(struct deck_pipeline_archive *inst) {
    uint64_t when = atomic_load(&inst->m4_retry_ns);
    if (!when || when > deck_arch_now_ns() || !deck_capture_writable(inst) ||
        !atomic_compare_exchange_strong(&inst->m4_retry_ns, &when, UINT64_MAX))
        return;
    /* Pair with destroy's closing + warmup_lock barrier so the flush
     * queue cannot be released between the check and dispatch_async. */
    pthread_mutex_lock(&inst->warmup_lock);
    if (!atomic_load(&inst->closing)) {
        dispatch_queue_t q = (dispatch_queue_t)DECK_ARCH_LOAD_ID(inst->m4_flush_q_ref);
        dispatch_async(q, ^{
            if (!deck_capture_resume(inst))
                atomic_store(&inst->m4_retry_ns, deck_arch_now_ns() + 1000000000ull);
        });
    }
    pthread_mutex_unlock(&inst->warmup_lock);
}
