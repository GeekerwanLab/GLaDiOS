// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#import "DeckMetal4Backend.h"
#include <assert.h>

/* Only the delayed writer (M3 or an independent M4 queue) signals 'producer'.
 * A completed M4 copy containing the old pattern is therefore observable
 * even if all event values have advanced by the time we inspect the bytes. */
static int delayed_producer(id<MTLDevice> dev, unsigned delay_ms, int prepared, int verify, int m4) {
    id<MTLCommandQueue> q3 = m4 ? nil : [dev newCommandQueue];
    DeckMTL4Queue *writer = m4 ? deck_mtl4_queue_create(dev, nil, 2, 0) : NULL;
    DeckMTL4Queue *q = deck_mtl4_queue_create(dev, nil, 2, 0);
    id<MTLSharedEvent> out = [dev newSharedEvent];
    id<MTLSharedEvent> shared = verify >= 3 ? out : (verify == 2 ? nil : [dev newSharedEvent]);
    id<MTLEvent> producer = verify >= 2 && verify != 5 ? [dev newEvent] : shared;
    id<MTLBuffer> src = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    id<MTLBuffer> dst = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    assert((m4 ? writer != NULL : q3 != nil) && q && producer && out && src && dst);
    id<MTLSharedEvent> internal = DECK_MTL4_BORROW(q->internal_event);
    memset(src.contents, 0x31, 256);
    memset(dst.contents, 0x77, 256);
    id<MTLCommandBuffer> cb = [q3 commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    if (!m4) assert(cb && blit);
    [blit fillBuffer:src range:NSMakeRange(0, 256) value:0xaa];
    [blit endEncoding];
    if (verify == 3 || verify == 4) [cb encodeSignalEvent:shared value:1];
    [cb encodeSignalEvent:producer value:1];
    DeckMTL4CmdCopyB2B copy = {
        .hdr = {.op = DECK_MTL4_OP_COPY_BUFFER_TO_BUFFER, .size = sizeof(copy)},
        .src_buffer = DECK_MTL4_OBJ_HANDLE(src), .dst_buffer = DECK_MTL4_OBJ_HANDLE(dst), .size = 256,
    };
    DeckMTL4BatchReq req = {
        .cmds_ptr = (uintptr_t)&copy, .cmds_bytes = sizeof(copy),
        .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_MEASURE_GPU,
        .wait_event_handle = DECK_MTL4_OBJ_HANDLE(producer), .wait_value = 1,
        .signal_event_handle = DECK_MTL4_OBJ_HANDLE(out), .signal_value = 2,
    };
    DeckMTL4CommitPreparedReq cr = {
        .wait_event_handle = req.wait_event_handle, .wait_value = 1,
        .signal_event_handle = req.signal_event_handle, .signal_value = 2,
    };
    if (verify == 1) {
        req.flags |= DECK_MTL4_BATCH_FLAG_VERIFY_PRODUCER;
        cr.flags = DECK_MTL4_COMMIT_FLAG_VERIFY_PRODUCER;
    }
    if (prepared) assert(deck_mtl4_execute_batch_impl(q, &req, &cr.prepared_token) && cr.prepared_token);
    dispatch_semaphore_t receipt = verify >= 4 ? deck_mtl4_track_m3(cb) : nil;
    uint64_t start = deck_mtl4_now_ns();
    __block uint64_t producer_ns = 0;
    dispatch_group_t g = dispatch_group_create();
    dispatch_group_async(g, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        usleep(delay_ms * 1000u);
        producer_ns = deck_mtl4_now_ns();
        if (m4) {
            DeckMTL4CmdFillBuffer fill = {
                .hdr = {.op = DECK_MTL4_OP_FILL_BUFFER, .size = sizeof(fill)},
                .buffer = DECK_MTL4_OBJ_HANDLE(src), .length = 256, .value = 0xaa,
            };
            DeckMTL4BatchReq wr = {
                .cmds_ptr = (uintptr_t)&fill, .cmds_bytes = sizeof(fill),
                .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE,
                .signal_event_handle = DECK_MTL4_OBJ_HANDLE(producer), .signal_value = 1,
            };
            assert(deck_mtl4_execute_batch(writer, &wr));
        } else {
            [cb commit];
            [cb waitUntilCompleted];
        }
    });
    int rc;
    if (prepared) {
        if (verify >= 4) assert(deck_mtl4_commit_after_m3(q, &cr, cb, receipt, shared, 10000));
        else assert(deck_mtl4_commit_prepared(q, &cr));
        rc = deck_mtl4_queue_wait_idle(q, 10000);
    } else {
        rc = deck_mtl4_execute_batch(q, &req);
    }
    uint64_t returned = deck_mtl4_now_ns(), seen = shared.signaledValue;
    uint64_t done = internal.signaledValue, external = out.signaledValue;
    assert(!dispatch_group_wait(g, dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC)));
    assert(m4 || cb.status == MTLCommandBufferStatusCompleted);
    assert(!shared || shared.signaledValue >= 1);
    assert(internal.signaledValue == 1 && [out waitUntilSignaledValue:2 timeoutMS:2000] && out.signaledValue == 2);
    assert(deck_mtl4_queue_drain_feedback(q, 2000, 2000));
    DeckMTL4FeedbackQuery fb = {.lookup_serial = 2};
    deck_mtl4_queue_get_feedback(q, &fb);
    int old = 0, bad = 0;
    for (int i = 0; i < 256; i++) {
        assert(((uint8_t *)src.contents)[i] == 0xaa);
        old += ((uint8_t *)dst.contents)[i] == 0x31;
        bad += ((uint8_t *)dst.contents)[i] != 0xaa;
    }
    int unsafe = bad || (done && (returned < producer_ns || (shared && !seen)));
    assert(fb.lookup_found && fb.batches_completed == 1 && !fb.batches_gpu_errors);
    int detected = fb.faulted && fb.last_error_code == -(int)DECK_MTL4_FB_UNMET_WAIT &&
        fb.lookup_error_code == fb.last_error_code &&
        (prepared ? rc : (!rc && req.out_fallback_reason == DECK_MTL4_FB_QUEUE_FAULTED && req.out_completion_serial));
    if (writer) deck_mtl4_queue_destroy(writer);
    printf("GATE delay=%u prepared=%d verify=%d shared=%d producer_ms=%.3f return_ms=%.3f rc=%d reason=%u "
           "seen=%llu internal=%llu external=%llu later=%llu/%llu/%llu old=%d bad=%d "
           "timed=%llu stalls=%llu errors=%llu fault=%u code=%d lookup=%d detected=%d writer=M%d\n",
           delay_ms, prepared, verify, producer == shared, (producer_ns-start)/1e6, (returned-start)/1e6, rc, req.out_fallback_reason,
           seen, done, external, shared.signaledValue, internal.signaledValue, out.signaledValue,
           old, bad, fb.batches_gpu_timed, fb.batches_silent_stalls, fb.batches_gpu_errors,
           fb.faulted, fb.last_error_code, fb.lookup_error_code, detected, m4 ? 4 : 3);
    deck_mtl4_queue_destroy(q);
    DECK_MTL4_LOCAL_RELEASE(g);
    DECK_MTL4_LOCAL_RELEASE(receipt);
    DECK_MTL4_LOCAL_RELEASE(q3);
    DECK_MTL4_LOCAL_RELEASE(src);
    DECK_MTL4_LOCAL_RELEASE(dst);
    if (verify < 2) DECK_MTL4_LOCAL_RELEASE(shared);
    else if (verify != 5) DECK_MTL4_LOCAL_RELEASE(producer);
    DECK_MTL4_LOCAL_RELEASE(out);
    if (verify || delay_ms < 4000) return unsafe || !rc || fb.faulted || fb.batches_gpu_errors;
    return unsafe ? (detected ? 0 : 1) : (!rc || fb.faulted || fb.batches_gpu_errors);
}

/* A CPU signal may be advanced after an error. It must never substitute
 * for an actual producer completion. Exercise both a missing callback and
 * an unrelated wakeup with an uncommitted producer. */
static void missing_producer(id<MTLDevice> dev, int wake) {
    DeckMTL4Queue *q = deck_mtl4_queue_create(dev, nil, 2, 0);
    id<MTLCommandQueue> q3 = [dev newCommandQueue];
    id<MTLCommandBuffer> cb = [q3 commandBuffer];
    id<MTLEvent> gpu = [dev newEvent];
    id<MTLSharedEvent> cpu = [dev newSharedEvent];
    id<MTLBuffer> dst = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
    assert(q && cb && gpu && cpu && dst);
    memset(dst.contents, 0x31, 256);
    cpu.signaledValue = 1;
    DeckMTL4CmdFillBuffer fill = {
        .hdr = {.op = DECK_MTL4_OP_FILL_BUFFER, .size = sizeof(fill)},
        .buffer = DECK_MTL4_OBJ_HANDLE(dst), .length = 256, .value = 0xaa,
    };
    DeckMTL4BatchReq req = {
        .cmds_ptr = (uintptr_t)&fill, .cmds_bytes = sizeof(fill), .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY,
    };
    DeckMTL4CommitPreparedReq cr = {
        .wait_event_handle = DECK_MTL4_OBJ_HANDLE(gpu), .wait_value = 1,
        .signal_event_handle = DECK_MTL4_OBJ_HANDLE(cpu), .signal_value = 2,
    };
    assert(deck_mtl4_execute_batch_impl(q, &req, &cr.prepared_token));
    dispatch_semaphore_t done = deck_mtl4_track_m3(cb);
    id<MTLSharedEvent> gate = [dev newSharedEvent];
    if (wake == 1) dispatch_semaphore_signal(done);
    if (wake == 2) {
        [cb encodeWaitForEvent:gate value:1];
        [cb encodeSignalEvent:gpu value:1];
        [cb encodeSignalEvent:gate value:2];
        [cb commit];
    }
    uint64_t start = deck_mtl4_now_ns();
    assert(!deck_mtl4_commit_after_m3(q, &cr, cb, done, cpu, 80));
    double ms = (deck_mtl4_now_ns() - start) / 1e6;
    assert((wake == 1 || ms >= 70) && ms < 2000);
    DECK_MTL4_LOCAL_RELEASE(done);
    done = nil;
    if (wake == 2) {
        /* Only the handler still owns the receipt. A late success must not
         * re-submit the cancelled consumer or advance its CPU signal. */
        assert(!gate.signaledValue);
        gate.signaledValue = 1;
        assert([gate waitUntilSignaledValue:2 timeoutMS:3000]);
        [cb waitUntilCompleted];
        assert(cb.status == MTLCommandBufferStatusCompleted && !cb.error);
    }
    cr.flags = DECK_MTL4_COMMIT_FLAG_CANCEL;
    assert(!deck_mtl4_commit_prepared(q, &cr));
    for (unsigned i = 0; i < q->slot_count; ++i) assert(!q->slots[i].in_flight_serial);
    assert(!q->next_serial && !q->stats.batches_submitted && cpu.signaledValue == 1);
    for (int i = 0; i < 256; i++) assert(((uint8_t *)dst.contents)[i] == 0x31);
    printf("MISSING wake=%d timeout_ms=80 elapsed_ms=%.3f submitted=0 cancelled=1 unchanged=256\n", wake, ms);
    deck_mtl4_queue_destroy(q);
    DECK_MTL4_LOCAL_RELEASE(gate);
    DECK_MTL4_LOCAL_RELEASE(q3);
    DECK_MTL4_LOCAL_RELEASE(dst);
    DECK_MTL4_LOCAL_RELEASE(gpu);
    DECK_MTL4_LOCAL_RELEASE(cpu);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        assert(deck_mtl4_available(dev));
        deck_mtl4_set_override_mode(DECK_MTL4_MODE_AUTO);
        if (argc != 2) return 2;
        int smoke = !strcmp(argv[1], "--smoke");
        int receipt = !strcmp(argv[1], "--receipt-gate");
        if (smoke || receipt) {
            missing_producer(dev, 0);
            missing_producer(dev, 1);
            missing_producer(dev, 2);
            if (delayed_producer(dev, smoke ? 30 : 4500, 1, 4, 0)) return 1;
            if (delayed_producer(dev, smoke ? 30 : 4500, 1, 5, 0)) return 1;
            if (receipt) return 0;
        }
        int m4 = !strcmp(argv[1], "--m4-gate");
        int dual = !strcmp(argv[1], "--dual-gate");
        int local = !strcmp(argv[1], "--local-gate");
        if (!smoke && !m4 && !dual && !local && strcmp(argv[1], "--late-gate")) return 2;
        int failures = 0;
        for (int prepared = 0; prepared <= 1; prepared++) {
            if (smoke) {
                for (int writer = 0; writer <= 1; writer++)
                    for (int verify = 0; verify <= (writer ? 2 : 3); verify++)
                        failures += delayed_producer(dev, 30, prepared, verify, writer);
            } else if (dual || local) {
                failures += delayed_producer(dev, 4500, prepared, dual ? 3 : 2, 0);
            } else {
                failures += delayed_producer(dev, 100, prepared, 0, m4);
                for (int verify = 0; verify <= 2; verify++)
                    failures += delayed_producer(dev, 4500, prepared, verify, m4);
            }
        }
        return failures != 0;
    }
}
