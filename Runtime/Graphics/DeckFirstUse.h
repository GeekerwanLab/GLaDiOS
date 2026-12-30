// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#pragma once
#include "DeckPipelineBudget.h"

/* Included next to the D3D12 record-ahead queue. Only the existing queue
 * owns PSO and device references. The low two bits of the otherwise zero
 * ticket distinguish an observation from a reservation. The remaining
 * bits hold the publication time in milliseconds, after shader conversion.
 * We only compare ticket ages of at most three seconds. */
enum { DECK_OBSERVE = 1, DECK_RESERVED = 2 };

static int deck_record_ahead(void);
static int deck_try_queue(struct mad_pso *p, int speculative, const struct mad_list *recording);

static int deck_selective_enabled(void) {
    static _Atomic int enabled = -1;
    int on = enabled;
    if (on < 0) {
        on = mad_cfg_int_pe("pso-selective", 0) == 1 && deck_record_ahead();
        enabled = on;
    }
    return on;
}

static SRWLOCK deck_select_lock = SRWLOCK_INIT;
static _Atomic DWORD deck_last_stall;
static volatile LONG deck_replaced;
static struct deck_selection {
    DWORD epoch, burst, demand, attempt;
    unsigned consecutive, extended;
    unsigned created, reserved, queued, ready, late, unused, pressure, busy;
} deck_select;

/* Only a synchronous caller can establish demand for earlier work. A
 * slow compile that finished before replay cost no submission time. */
static void deck_note_stall(DWORD start) {
    DWORD now = mad_tick_ms();
    if ((DWORD)(now - start) >= 4) deck_last_stall = now;
}

/* A preload can declare many more PSOs than it will bind. Admit at most
 * four not-yet-bound PSOs, even if the compiler drains immediately. Cap
 * lifetime work too, since lazy libraries are restored by a successful job.
 * Unsigned differences are intentional (the millisecond clock wraps). */
static int deck_select_reserve(struct deck_selection *s, DWORD now) {
    if ((DWORD)(now - s->epoch) >= 250) {
        s->epoch = now;
        s->created = 0;
    }
    if (++s->created > 12) {
        s->burst = now;
        s->consecutive = 0;
    }
    DWORD stall = deck_last_stall;
    if (!stall || !s->demand || (DWORD)(now - s->burst) < 1500 ||
        (DWORD)(now - s->attempt) < 50 || s->reserved >= 4 || s->queued >= 128)
        return 0;
    DWORD gap = now - s->demand;
    if ((DWORD)(now - stall) > 5000 || gap > 3000) {
        /* An early build can hide the stall that enabled it. If four
         * predicted PSOs in a row were bound with time to spare,
         * extend both windows to 15 s, one PSO at a time. A miss or a
         * rejected request ends the extension. */
        if (s->consecutive < 4 || s->reserved || gap > 15000 ||
            (DWORD)(now - stall) > 15000)
            return 0;
        ++s->extended;
    }
    s->attempt = now;
    ++s->reserved;
    ++s->queued;
    return 1;
}

/* Called only on successful graphics creation, with the final descriptors
 * and stage keys in place and before the creator's reference is dropped. */
static void deck_first_use_created(struct mad_pso *p) {
    if (!p->lazy || p->rps || !p->device_handle || p->is_compute ||
        p->tess || p->tess_strip || p->gs_emu || p->has_tess || p->gs_lib ||
        !deck_selective_enabled() || p->born_present < 600)
        return;

    AcquireSRWLockExclusive(&deck_select_lock);
    int reserve = deck_select_reserve(&deck_select, mad_tick_ms());
    ReleaseSRWLockExclusive(&deck_select_lock);
    DWORD state = DECK_OBSERVE;
    if (reserve) {
        /* Old hosts, remote rendering and unknown headroom all return zero. */
        struct madeira_ctl_args a = {0};
        a.op = DeckPSOCanPrepare;
        MadeiraCtl(&a);
        if (a.ret == 1 && deck_try_queue(p, 1, NULL)) {
            state = DECK_RESERVED;
        } else {
            AcquireSRWLockExclusive(&deck_select_lock);
            --deck_select.reserved;
            --deck_select.queued;
            deck_select.consecutive = 0;
            if (a.ret != 1) ++deck_select.pressure;
            else ++deck_select.busy;
            ReleaseSRWLockExclusive(&deck_select_lock);
        }
    }
    p->deck_ticket = (LONG)((mad_tick_ms() << 2) | state);
}

/* A single first bind or final Release retires each ticket. A ready PSO
 * still counts as a bind, even if it never reaches the lazy replay path. */
static void deck_first_use_end(struct mad_pso *p, int bound) {
    if (!__atomic_load_n(&p->deck_ticket, __ATOMIC_RELAXED)) return;
    DWORD ticket = (DWORD)InterlockedExchange(&p->deck_ticket, 0);
    if (!ticket) return;
    int reserved = (ticket & 3u) == DECK_RESERVED;
    if (!reserved && !bound) return;
    int ready = bound && p->rps;
    AcquireSRWLockExclusive(&deck_select_lock);
    int useful = 0;
    if (bound) {
        DWORD now = mad_tick_ms();
        DWORD age = (now - (ticket >> 2)) & (UINT32_MAX >> 2);
        if (age < 2) deck_select.demand = 0;
        else if (age <= 3000) {
            deck_select.demand = now;
            useful = reserved && deck_select.reserved == 1;
        }
    }
    if (!useful) deck_select.consecutive = 0;
    else if (deck_select.consecutive < 4) ++deck_select.consecutive;
    if (reserved) {
        --deck_select.reserved;
        if (!bound) ++deck_select.unused;
        else if (ready) ++deck_select.ready;
        else ++deck_select.late;
    }
    ReleaseSRWLockExclusive(&deck_select_lock);
}

/* Report cumulative results with the existing five-second archive census,
 * including periods when no speculative work could be admitted. */
static void deck_first_use_report(void) {
    if (!deck_selective_enabled()) return;
    AcquireSRWLockExclusive(&deck_select_lock);
    struct deck_selection s = deck_select;
    ReleaseSRWLockExclusive(&deck_select_lock);
    d3d12_log("[madeira-d3d12] pso-selective queued=%u ready-at-bind=%u late=%u "
              "unbound-released=%u pending=%u pressure=%u busy=%u extended-attempts=%u replaced=%ld\n",
              s.queued, s.ready, s.late, s.unused, s.reserved, s.pressure, s.busy, s.extended,
              (long)__atomic_load_n(&deck_replaced, __ATOMIC_RELAXED));
}

/* The last queued bind is still waiting for a worker. Only replace it
 * if this recording supersedes that exact graphics bind before any draw.
 * Compare an address, never dereference a previous recording. A moved
 * command buffer or an intervening enqueue just loses the optimization. */
static int deck_overwrites_tail(const struct mad_list *list, uintptr_t last, struct mad_pso *old) {
    if (!last || !old || old->is_compute) return 0;
    unsigned at = list->ncmds - 1;
    for (unsigned i = 0; at && i < 16; ++i) {
        const struct mad_cmd *c = &list->cmds[--at];
        switch (c->kind) {
        case MC_PSO:
            return (uintptr_t)c == last && c->u.pso == old;
        case MC_DRAW: case MC_DRAW_INDEXED: case MC_DRAW_INDIRECT: case MC_DRAW_INDEXED_INDIRECT:
            return 0;
        default:
            break;
        }
    }
    return 0;
}

/* Skip overwritten bindings in the blocking prebuild batch. Replay keeps
 * separate graphics/compute state and remains the final synchronous fallback.
 * A bundle has already been expanded into the list by this point. */
static struct mad_pso *deck_consumed_pso(struct mad_pso *pending[2], const struct mad_cmd *c) {
    unsigned compute;
    switch (c->kind) {
    case MC_PSO:
        pending[c->u.pso && c->u.pso->is_compute] = c->u.pso;
        return NULL;
    case MC_DRAW: case MC_DRAW_INDEXED: case MC_DRAW_INDIRECT: case MC_DRAW_INDEXED_INDIRECT:
        compute = 0;
        break;
    case MC_DISPATCH: case MC_DISPATCH_INDIRECT:
        compute = 1;
        break;
    default:
        return NULL;
    }
    struct mad_pso *p = pending[compute];
    pending[compute] = NULL;
    return p;
}
