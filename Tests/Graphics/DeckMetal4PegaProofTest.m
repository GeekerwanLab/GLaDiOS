// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

/* Real Apple Silicon GPU hardware proof for PEGA (Per-Queue Event Gate
 * Admission): verifies that [MTL4CommandQueue signalEvent:value:] issued via
 * MadeiraCtl op 62 DECK_MTL4_COMMIT_FLAG_SIGNAL_ONLY strictly orders a
 * delayed M4 producer before an already-committed M3 consumer on 256 KB
 * payloads, alongside mandatory negative controls NC-1, NC-2, NC-6 and NC-7. */

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dispatch/dispatch.h>
#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#import "DeckMetal4Backend.h"

#define PEGA_BUF_BYTES (256u * 1024u)

static int cmp_double(const void *a, const void *b) {
    double da = *(const double *)a, db = *(const double *)b;
    return (da < db) ? -1 : (da > db ? 1 : 0);
}

static size_t count_mismatches(const uint8_t *buf, size_t len, uint8_t expected) {
    size_t bad = 0;
    for (size_t i = 0; i < len; i++)
        if (buf[i] != expected) bad++;
    return bad;
}

static int issue_signal_only(DeckMTL4Queue *q, id<MTLSharedEvent> gate, uint64_t val) {
    DeckMTL4CommitPreparedReq req = {
        .flags = DECK_MTL4_COMMIT_FLAG_SIGNAL_ONLY | DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT,
        .signal_event_handle = DECK_MTL4_OBJ_HANDLE(gate),
        .signal_value = val,
    };
    int rc = deck_mtl4_commit_prepared_ex(q, &req);
    assert((req.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) == 0);
    return rc;
}

/* Proof 1 & NC-1: Delayed M4 writer (delay_ms) -> op 62 SIGNAL_ONLY (or premature CPU signal for NC-1)
 * -> M3 reader copying 256 KB. */
static void run_delayed_m4_to_m3(id<MTLDevice> dev, const char *label,
                                 unsigned delay_ms, int cycles, int premature_cpu_nc) {
    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, nil, 4, 0);
    id<MTLCommandQueue> q3 = [dev newCommandQueue];
    id<MTLSharedEvent> gate = [dev newSharedEvent];
    id<MTLSharedEvent> delayEv = [dev newSharedEvent];
    id<MTLBuffer> sharedBuf = [dev newBufferWithLength:PEGA_BUF_BYTES options:MTLResourceStorageModeShared];
    id<MTLBuffer> readbackBuf = [dev newBufferWithLength:PEGA_BUF_BYTES options:MTLResourceStorageModeShared];
    assert(q4 && q3 && gate && delayEv && sharedBuf && readbackBuf);

    double *lat_ms = (double *)calloc((size_t)cycles, sizeof(double));
    assert(lat_ms);

    int stale_cycles = 0;
    uint64_t total_stale_bytes = 0;
    uint64_t gate_val = 0;
    uint64_t delay_val = 0;
    uint64_t m3_errors = 0;

    for (int c = 0; c < cycles; c++) {
        @autoreleasepool {
            uint8_t oldPat = (uint8_t)(0x10u + ((unsigned)c & 0x3fu));
            uint8_t newPat = (uint8_t)(0xA0u + ((unsigned)c & 0x3fu));
            memset(sharedBuf.contents, oldPat, PEGA_BUF_BYTES);
            memset(readbackBuf.contents, 0xEE, PEGA_BUF_BYTES);

            delay_val++;
            gate_val++;
            uint64_t this_delay = delay_val;

            /* 1. Submit delayed M4 256 KB writer WITHOUT signal_event_handle on the batch */
            DeckMTL4CmdFillBuffer fill = {
                .hdr = {.op = DECK_MTL4_OP_FILL_BUFFER, .size = sizeof(fill)},
                .buffer = DECK_MTL4_OBJ_HANDLE(sharedBuf),
                .offset = 0,
                .length = PEGA_BUF_BYTES,
                .value = newPat,
            };
            DeckMTL4BatchReq wr = {
                .cmds_ptr = (uintptr_t)&fill,
                .cmds_bytes = sizeof(fill),
                .wait_event_handle = DECK_MTL4_OBJ_HANDLE(delayEv),
                .wait_value = this_delay,
                .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY,
            };
            assert(deck_mtl4_execute_batch(q4, &wr) == 1);
            assert(q4->next_serial == (uint64_t)(c + 1));

            /* 2. Signal PEGA gate: real GPU SIGNAL_ONLY vs NC-1 premature CPU signal */
            if (premature_cpu_nc) {
                gate.signaledValue = gate_val;
            } else {
                assert(issue_signal_only(q4, gate, gate_val) == 1);
                /* Confirm SIGNAL_ONLY did not allocate a CB or bump next_serial */
                assert(q4->next_serial == (uint64_t)(c + 1));
            }

            /* 3. Submit M3 reader waiting on PEGA gate */
            id<MTLCommandBuffer> cb = [q3 commandBuffer];
            assert(cb);
            [cb encodeWaitForEvent:gate value:gate_val];
            id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
            [blit copyFromBuffer:sharedBuf sourceOffset:0 toBuffer:readbackBuf destinationOffset:0 size:PEGA_BUF_BYTES];
            [blit endEncoding];

            uint64_t t0 = deck_mtl4_now_ns();
            [cb commit];

            /* 4. Unblock M4 writer asynchronously after delay_ms */
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)delay_ms * (int64_t)NSEC_PER_MSEC),
                           dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                delayEv.signaledValue = this_delay;
            });

            [cb waitUntilCompleted];
            uint64_t t1 = deck_mtl4_now_ns();
            lat_ms[c] = (double)(t1 - t0) / 1e6;
            if (cb.error) m3_errors++;

            size_t bad = count_mismatches((const uint8_t *)readbackBuf.contents, PEGA_BUF_BYTES, newPat);
            if (bad > 0) {
                stale_cycles++;
                total_stale_bytes += bad;
            }

            /* Always wait for M4 writer to finish before next cycle reuses sharedBuf */
            assert(deck_mtl4_queue_wait_idle(q4, 5000) == 1);
            assert(count_mismatches((const uint8_t *)sharedBuf.contents, PEGA_BUF_BYTES, newPat) == 0);
        }
    }

    assert(deck_mtl4_queue_drain_feedback(q4, 5000, 3000));
    DeckMTL4FeedbackQuery fb = {0};
    deck_mtl4_queue_get_feedback(q4, &fb);
    assert(m3_errors == 0 && !fb.faulted && fb.batches_gpu_errors == 0);
    /* SIGNAL_ONLY must add 0 feedback entries: completed == cycles */
    assert(fb.batches_completed == (uint64_t)cycles);

    qsort(lat_ms, (size_t)cycles, sizeof(double), cmp_double);
    double p50 = lat_ms[cycles / 2];
    double p95 = lat_ms[(cycles * 95) / 100];
    double maxv = lat_ms[cycles - 1];
    printf("PEGA %s delay=%ums cycles=%d stale_cycles=%d stale_bytes=%llu m3_err=%llu fb_done=%llu p50=%.2fms p95=%.2fms max=%.2fms\n",
           label, delay_ms, cycles, stale_cycles, (unsigned long long)total_stale_bytes,
           (unsigned long long)m3_errors, (unsigned long long)fb.batches_completed, p50, p95, maxv);

    if (premature_cpu_nc) {
        assert(stale_cycles == cycles);
        assert(total_stale_bytes == (uint64_t)cycles * PEGA_BUF_BYTES);
    } else {
        assert(stale_cycles == 0 && total_stale_bytes == 0);
    }

    free(lat_ms);
    deck_mtl4_queue_destroy(q4);
    DECK_MTL4_LOCAL_RELEASE(readbackBuf);
    DECK_MTL4_LOCAL_RELEASE(sharedBuf);
    DECK_MTL4_LOCAL_RELEASE(delayEv);
    DECK_MTL4_LOCAL_RELEASE(gate);
    DECK_MTL4_LOCAL_RELEASE(q3);
}

/* NC-2: CPU-overtake control.
 * CB_m3 #1 bridges gate=g1 to a 120ms delayed M4 writer; CB_m3 #2 commits
 * immediately with NO new M4 work and advances gate=g2.
 * - guard_on == 0: CB_m3 #2 CPU-signals gate=g2 -> monotonic event unblocks CB_m3 #1 early -> 32/32 stale!
 * - guard_on == 1: m4_gate_gpu_pending forces GPU SIGNAL_ONLY for gate=g2 -> 0/32 stale! */
static void run_nc2_cpu_overtake(id<MTLDevice> dev, int guard_on, int cycles) {
    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, nil, 4, 0);
    id<MTLCommandQueue> q3 = [dev newCommandQueue];
    id<MTLSharedEvent> gate = [dev newSharedEvent];
    id<MTLSharedEvent> delayEv = [dev newSharedEvent];
    id<MTLBuffer> sharedBuf = [dev newBufferWithLength:PEGA_BUF_BYTES options:MTLResourceStorageModeShared];
    id<MTLBuffer> rb1 = [dev newBufferWithLength:PEGA_BUF_BYTES options:MTLResourceStorageModeShared];
    id<MTLBuffer> rb2 = [dev newBufferWithLength:4096 options:MTLResourceStorageModeShared];
    assert(q4 && q3 && gate && delayEv && sharedBuf && rb1 && rb2);

    int stale_cycles = 0;
    uint64_t total_stale_bytes = 0;
    uint64_t gate_val = 0;
    uint64_t delay_val = 0;
    uint64_t gpu_pending_val = 0;

    for (int c = 0; c < cycles; c++) {
        @autoreleasepool {
            uint8_t oldPat = (uint8_t)(0x20u + ((unsigned)c & 0x3fu));
            uint8_t newPat = (uint8_t)(0xC0u + ((unsigned)c & 0x3fu));
            memset(sharedBuf.contents, oldPat, PEGA_BUF_BYTES);
            memset(rb1.contents, 0xEE, PEGA_BUF_BYTES);
            memset(rb2.contents, 0xDD, 4096);

            delay_val++;
            uint64_t this_delay = delay_val;
            uint64_t g1 = ++gate_val;

            /* Delayed M4 writer for CB_m3 #1 */
            DeckMTL4CmdFillBuffer fill = {
                .hdr = {.op = DECK_MTL4_OP_FILL_BUFFER, .size = sizeof(fill)},
                .buffer = DECK_MTL4_OBJ_HANDLE(sharedBuf), .length = PEGA_BUF_BYTES, .value = newPat,
            };
            DeckMTL4BatchReq wr = {
                .cmds_ptr = (uintptr_t)&fill, .cmds_bytes = sizeof(fill),
                .wait_event_handle = DECK_MTL4_OBJ_HANDLE(delayEv), .wait_value = this_delay,
                .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY,
            };
            assert(deck_mtl4_execute_batch(q4, &wr) == 1);

            /* Open CB_m3 #1 waiting on gate=g1, then bridge with GPU SIGNAL_ONLY */
            id<MTLCommandBuffer> cb1 = [q3 commandBuffer];
            [cb1 encodeWaitForEvent:gate value:g1];
            id<MTLBlitCommandEncoder> b1 = [cb1 blitCommandEncoder];
            [b1 copyFromBuffer:sharedBuf sourceOffset:0 toBuffer:rb1 destinationOffset:0 size:PEGA_BUF_BYTES];
            [b1 endEncoding];
            assert(issue_signal_only(q4, gate, g1) == 1);
            gpu_pending_val = g1;
            [cb1 commit];

            /* CB_m3 #2 opens and commits IMMEDIATELY with NO new M4 work! */
            uint64_t g2 = ++gate_val;
            id<MTLCommandBuffer> cb2 = [q3 commandBuffer];
            [cb2 encodeWaitForEvent:gate value:g2];
            id<MTLBlitCommandEncoder> b2 = [cb2 blitCommandEncoder];
            [b2 fillBuffer:rb2 range:NSMakeRange(0, 4096) value:0x55];
            [b2 endEncoding];
            if (guard_on && gate.signaledValue < gpu_pending_val) {
                /* Guard ON: never overtake an in-flight GPU gate signal from CPU;
                 * queue g2 via GPU SIGNAL_ONLY behind g1 on q4. */
                assert(issue_signal_only(q4, gate, g2) == 1);
                gpu_pending_val = g2;
            } else {
                /* Guard OFF (NC-2 negative control): premature CPU advance overtakes g1! */
                gate.signaledValue = g2;
            }
            [cb2 commit];

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120LL * (int64_t)NSEC_PER_MSEC),
                           dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                delayEv.signaledValue = this_delay;
            });

            [cb1 waitUntilCompleted];
            [cb2 waitUntilCompleted];
            assert(!cb1.error && !cb2.error);
            assert(((uint8_t *)rb2.contents)[0] == 0x55);

            size_t bad = count_mismatches((const uint8_t *)rb1.contents, PEGA_BUF_BYTES, newPat);
            if (bad > 0) {
                stale_cycles++;
                total_stale_bytes += bad;
            }
            assert(deck_mtl4_queue_wait_idle(q4, 5000) == 1);
        }
    }

    assert(deck_mtl4_queue_drain_feedback(q4, 5000, 3000));
    printf("PEGA NC-2 guard=%d cycles=%d stale_cycles=%d stale_bytes=%llu\n",
           guard_on, cycles, stale_cycles, (unsigned long long)total_stale_bytes);
    if (guard_on) {
        assert(stale_cycles == 0 && total_stale_bytes == 0);
    } else {
        assert(stale_cycles == cycles && total_stale_bytes == (uint64_t)cycles * PEGA_BUF_BYTES);
    }

    deck_mtl4_queue_destroy(q4);
    DECK_MTL4_LOCAL_RELEASE(rb2);
    DECK_MTL4_LOCAL_RELEASE(rb1);
    DECK_MTL4_LOCAL_RELEASE(sharedBuf);
    DECK_MTL4_LOCAL_RELEASE(delayEv);
    DECK_MTL4_LOCAL_RELEASE(gate);
    DECK_MTL4_LOCAL_RELEASE(q3);
}

/* NC-6: Two open gated M3 queues A & B interleaved out-of-order:
 * CB_A open -> M4_1 (120ms delayed) -> CB_B open -> M4_2 -> CB_B flush -> CB_A flush. */
static void run_nc6_two_queue_interleave(id<MTLDevice> dev, int cycles) {
    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, nil, 8, 0);
    id<MTLCommandQueue> q3A = [dev newCommandQueue];
    id<MTLCommandQueue> q3B = [dev newCommandQueue];
    id<MTLSharedEvent> gateA = [dev newSharedEvent];
    id<MTLSharedEvent> gateB = [dev newSharedEvent];
    id<MTLSharedEvent> delayEv = [dev newSharedEvent];
    id<MTLBuffer> bufA = [dev newBufferWithLength:PEGA_BUF_BYTES options:MTLResourceStorageModeShared];
    id<MTLBuffer> bufB = [dev newBufferWithLength:PEGA_BUF_BYTES options:MTLResourceStorageModeShared];
    id<MTLBuffer> rbA  = [dev newBufferWithLength:PEGA_BUF_BYTES options:MTLResourceStorageModeShared];
    id<MTLBuffer> rbB  = [dev newBufferWithLength:PEGA_BUF_BYTES options:MTLResourceStorageModeShared];
    assert(q4 && q3A && q3B && gateA && gateB && delayEv && bufA && bufB && rbA && rbB);

    int staleA = 0, staleB = 0;
    for (int c = 0; c < cycles; c++) {
        @autoreleasepool {
            uint64_t v = (uint64_t)(c + 1);
            uint8_t oldA = (uint8_t)(0x10u + ((unsigned)c & 0x1fu));
            uint8_t oldB = (uint8_t)(0x30u + ((unsigned)c & 0x1fu));
            uint8_t newA = (uint8_t)(0x90u + ((unsigned)c & 0x1fu));
            uint8_t newB = (uint8_t)(0xB0u + ((unsigned)c & 0x1fu));
            memset(bufA.contents, oldA, PEGA_BUF_BYTES);
            memset(bufB.contents, oldB, PEGA_BUF_BYTES);
            memset(rbA.contents, 0xEE, PEGA_BUF_BYTES);
            memset(rbB.contents, 0xEE, PEGA_BUF_BYTES);

            /* 1. CB_A open (pre-encoded wait on gateA=v) */
            id<MTLCommandBuffer> cbA = [q3A commandBuffer];
            [cbA encodeWaitForEvent:gateA value:v];
            id<MTLBlitCommandEncoder> blA = [cbA blitCommandEncoder];
            [blA copyFromBuffer:bufA sourceOffset:0 toBuffer:rbA destinationOffset:0 size:PEGA_BUF_BYTES];
            [blA endEncoding];

            /* 2. M4_1 (120ms delayed) writes bufA, then SIGNAL_ONLY gateA=v */
            DeckMTL4CmdFillBuffer fillA = {
                .hdr = {.op = DECK_MTL4_OP_FILL_BUFFER, .size = sizeof(fillA)},
                .buffer = DECK_MTL4_OBJ_HANDLE(bufA), .length = PEGA_BUF_BYTES, .value = newA,
            };
            DeckMTL4BatchReq rA = {
                .cmds_ptr = (uintptr_t)&fillA, .cmds_bytes = sizeof(fillA),
                .wait_event_handle = DECK_MTL4_OBJ_HANDLE(delayEv), .wait_value = v,
                .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY,
            };
            assert(deck_mtl4_execute_batch(q4, &rA) == 1);
            assert(issue_signal_only(q4, gateA, v) == 1);

            /* 3. CB_B open (pre-encoded wait on gateB=v) */
            id<MTLCommandBuffer> cbB = [q3B commandBuffer];
            [cbB encodeWaitForEvent:gateB value:v];
            id<MTLBlitCommandEncoder> blB = [cbB blitCommandEncoder];
            [blB copyFromBuffer:bufB sourceOffset:0 toBuffer:rbB destinationOffset:0 size:PEGA_BUF_BYTES];
            [blB endEncoding];

            /* 4. M4_2 writes bufB, then SIGNAL_ONLY gateB=v */
            DeckMTL4CmdFillBuffer fillB = {
                .hdr = {.op = DECK_MTL4_OP_FILL_BUFFER, .size = sizeof(fillB)},
                .buffer = DECK_MTL4_OBJ_HANDLE(bufB), .length = PEGA_BUF_BYTES, .value = newB,
            };
            DeckMTL4BatchReq rB = {
                .cmds_ptr = (uintptr_t)&fillB, .cmds_bytes = sizeof(fillB),
                .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY,
            };
            assert(deck_mtl4_execute_batch(q4, &rB) == 1);
            assert(issue_signal_only(q4, gateB, v) == 1);

            /* 5. Commit CB_B FIRST (out of open order!), then CB_A SECOND */
            [cbB commit];
            [cbA commit];

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120LL * (int64_t)NSEC_PER_MSEC),
                           dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                delayEv.signaledValue = v;
            });

            [cbB waitUntilCompleted];
            [cbA waitUntilCompleted];
            assert(!cbA.error && !cbB.error);
            if (count_mismatches((const uint8_t *)rbA.contents, PEGA_BUF_BYTES, newA) > 0) staleA++;
            if (count_mismatches((const uint8_t *)rbB.contents, PEGA_BUF_BYTES, newB) > 0) staleB++;
            assert(deck_mtl4_queue_wait_idle(q4, 5000) == 1);
        }
    }

    assert(deck_mtl4_queue_drain_feedback(q4, 5000, 3000));
    DeckMTL4FeedbackQuery fb = {0};
    deck_mtl4_queue_get_feedback(q4, &fb);
    assert(!fb.faulted && fb.batches_gpu_errors == 0 && fb.batches_completed == (uint64_t)(cycles * 2));
    assert(staleA == 0 && staleB == 0);
    printf("PEGA NC-6 2-queue out-of-order cycles=%d staleA=%d staleB=%d fb_done=%llu\n",
           cycles, staleA, staleB, (unsigned long long)fb.batches_completed);

    deck_mtl4_queue_destroy(q4);
    DECK_MTL4_LOCAL_RELEASE(rbB);
    DECK_MTL4_LOCAL_RELEASE(rbA);
    DECK_MTL4_LOCAL_RELEASE(bufB);
    DECK_MTL4_LOCAL_RELEASE(bufA);
    DECK_MTL4_LOCAL_RELEASE(delayEv);
    DECK_MTL4_LOCAL_RELEASE(gateB);
    DECK_MTL4_LOCAL_RELEASE(gateA);
    DECK_MTL4_LOCAL_RELEASE(q3B);
    DECK_MTL4_LOCAL_RELEASE(q3A);
}

/* NC-7: Zero feedback-ring consumption on normal SIGNAL_ONLY + faulted q4 fail-closed */
static void run_nc7_faulted_and_zero_overhead(id<MTLDevice> dev) {
    DeckMTL4Queue *q4 = deck_mtl4_queue_create(dev, nil, 2, 0);
    id<MTLSharedEvent> gate = [dev newSharedEvent];
    assert(q4 && gate);

    for (uint64_t v = 1; v <= 100; v++) {
        assert(issue_signal_only(q4, gate, v) == 1);
    }
    assert([gate waitUntilSignaledValue:100 timeoutMS:3000] && gate.signaledValue == 100);
    assert(q4->next_serial == 0);
    assert(q4->stats.batches_submitted == 0);
    assert(q4->fb->ring_count == 0);
    DeckMTL4FeedbackQuery fb = {0};
    deck_mtl4_queue_get_feedback(q4, &fb);
    assert(fb.batches_completed == 0 && !fb.faulted);

    /* Fault q4 -> SIGNAL_ONLY MUST return 0 and MUST NOT advance gate */
    deck_mtl4_host_fault(q4->fb, DECK_MTL4_FB_QUEUE_FAULTED, 1);
    assert(issue_signal_only(q4, gate, 999) == 0);
    usleep(20000);
    assert(gate.signaledValue == 100);
    printf("PEGA NC-7 zero-ring-overhead=100/100 next_serial=0 ring_count=0 faulted_reject=1\n");

    deck_mtl4_queue_destroy(q4);
    DECK_MTL4_LOCAL_RELEASE(gate);
}

int main(void) {
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        assert(dev && deck_mtl4_available(dev));
        deck_mtl4_set_override_mode(DECK_MTL4_MODE_ON);
        printf("=== DeckMetal4PegaProofTest on %s (ARC=%d, buf=%uB) ===\n",
               dev.name.UTF8String, DECK_MTL4_ARC, PEGA_BUF_BYTES);
        run_nc7_faulted_and_zero_overhead(dev);
        run_delayed_m4_to_m3(dev, "Proof-1A", 120, 64, 0);
        run_delayed_m4_to_m3(dev, "Proof-1B", 500, 32, 0);
        run_delayed_m4_to_m3(dev, "NC-1-CPU", 120, 32, 1);
        run_nc2_cpu_overtake(dev, 0, 32);
        run_nc2_cpu_overtake(dev, 1, 32);
        run_nc6_two_queue_interleave(dev, 32);
        puts("PASS DeckMetal4PegaProofTest (all proofs and negative controls verified)");
    }
    return 0;
}
