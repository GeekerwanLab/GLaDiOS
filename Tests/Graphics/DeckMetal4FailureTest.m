// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#define DECK_MTL4_WAIT_MS 80u
#import "DeckMetal4Backend.h"
#include <assert.h>

typedef struct {
    DeckMTL4Queue *q;
    id<MTLBuffer> dst;
    id<MTLSharedEvent> gate, out;
    DeckMTL4CmdFillBuffer fill;
} Fixture;

static Fixture fixture(id<MTLDevice> dev) {
    Fixture f = {
        .q = deck_mtl4_queue_create(dev, nil, 2, 0),
        .dst = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared],
        .gate = [dev newSharedEvent], .out = [dev newSharedEvent],
    };
    assert(f.q && f.dst && f.gate && f.out);
    memset(f.dst.contents, 0x11, 256);
    f.fill = (DeckMTL4CmdFillBuffer){
        .hdr = {.op = DECK_MTL4_OP_FILL_BUFFER, .size = sizeof(f.fill)},
        .buffer = DECK_MTL4_OBJ_HANDLE(f.dst), .length = 256, .value = 0x42,
    };
    return f;
}

static DeckMTL4BatchReq request(Fixture *f, uint32_t flags) {
    return (DeckMTL4BatchReq){
        .cmds_ptr = (uintptr_t)&f->fill, .cmds_bytes = sizeof(f->fill),
        .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY | flags,
        .signal_event_handle = DECK_MTL4_OBJ_HANDLE(f->out), .signal_value = 7,
    };
}

static void check_bytes(Fixture *f, uint8_t value) {
    const uint8_t *p = f->dst.contents;
    for (size_t i = 0; i < 256; i++) assert(p[i] == value);
}

static void isolated(Fixture *f, int reason, uint64_t serial) {
    DeckMTL4FeedbackQuery fb = {0};
    deck_mtl4_queue_get_feedback(f->q, &fb);
    assert(fb.faulted && fb.last_error_code == -reason && fb.last_error_serial == serial);
    assert(!fb.batches_gpu_errors && !fb.batches_gpu_timeouts);
    DeckMTL4BatchReq r = request(f, 0);
    assert(!deck_mtl4_execute_batch(f->q, &r));
    assert(!r.out_completion_serial && r.out_fallback_reason == DECK_MTL4_FB_DISABLED);
}

/* The gate is never signalled until after the host has timed out. The
 * feedback state provides a lifetime witness independent of the detached q. */
static void timeout_after_submit(id<MTLDevice> dev, uint32_t flag) {
    Fixture f = fixture(dev);
    DeckMTL4BatchReq r = request(&f, flag);
    r.wait_event_handle = DECK_MTL4_OBJ_HANDLE(f.gate);
    r.wait_value = 1;
    assert(!deck_mtl4_execute_batch(f.q, &r));
    assert(r.out_completion_serial == 1 && r.out_fallback_reason == DECK_MTL4_FB_WAIT_TIMEOUT);
    assert(!r.out_gpu_start_s && !r.out_gpu_end_s && !f.out.signaledValue);
    assert(f.q->stats.batches_submitted == 1 && !f.q->stats.batches_fallback);
    isolated(&f, DECK_MTL4_FB_WAIT_TIMEOUT, 7);
    DeckMTL4FeedbackState *fb = f.q->fb;
    deck_mtl4_fb_retain(fb);
    deck_mtl4_queue_destroy(f.q);
    assert(atomic_load(&fb->refcount) >= 3 && !f.out.signaledValue); /* queue, pending feedback, test */
    f.gate.signaledValue = 1;
    assert([f.out waitUntilSignaledValue:7 timeoutMS:3000]);
    for (int i = 0; i < 3000 && atomic_load(&fb->refcount) > 1; i++) usleep(1000);
    assert(atomic_load(&fb->refcount) == 1 && atomic_load(&fb->batches_completed) == 1);
    check_bytes(&f, 0x42);
    deck_mtl4_fb_release(fb);
}

/* Hold only the feedback group open after actual GPU completion. */
static void timeout_feedback(id<MTLDevice> dev) {
    Fixture f = fixture(dev);
    DeckMTL4BatchReq r = request(&f, 0);
    assert(deck_mtl4_execute_batch(f.q, &r));
    assert(deck_mtl4_queue_drain_feedback(f.q, 3000, 3000));
    dispatch_group_t pending = dispatch_group_create();
    dispatch_group_enter(pending);
    r.flags |= DECK_MTL4_BATCH_FLAG_MEASURE_GPU;
    pthread_mutex_lock(&f.q->lock);
    assert(!deck_mtl4_finish_batch_locked(f.q, &r, 1, 1, 0, pending));
    dispatch_group_leave(pending);
    assert(r.out_completion_serial == 1 && r.out_fallback_reason == DECK_MTL4_FB_FEEDBACK_TIMEOUT);
    assert(!r.out_gpu_start_s && !r.out_gpu_end_s);
    isolated(&f, DECK_MTL4_FB_FEEDBACK_TIMEOUT, 7);
    check_bytes(&f, 0x42);
    deck_mtl4_queue_destroy(f.q);
}

static void timeout_before_submit(id<MTLDevice> dev, int prepared) {
    Fixture f = fixture(dev);
    DeckMTL4BatchReq r = request(&f, DECK_MTL4_BATCH_FLAG_VERIFY_PRODUCER);
    r.wait_event_handle = DECK_MTL4_OBJ_HANDLE(f.gate);
    r.wait_value = 1;
    if (prepared) {
        DeckMTL4CommitPreparedReq c = {
            .flags = DECK_MTL4_COMMIT_FLAG_VERIFY_PRODUCER,
            .wait_event_handle = r.wait_event_handle, .wait_value = r.wait_value,
            .signal_event_handle = r.signal_event_handle, .signal_value = r.signal_value,
        };
        assert(deck_mtl4_execute_batch_impl(f.q, &r, &c.prepared_token) && c.prepared_token);
        assert(!deck_mtl4_commit_prepared_ex(f.q, &c));
        assert((c.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) != 0);
        /* Double-consume after pre-commit rejection MUST leave REJECTED_PRECOMMIT clear. */
        assert(!deck_mtl4_commit_prepared_ex(f.q, &c));
        assert((c.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) == 0);
        c.flags = DECK_MTL4_COMMIT_FLAG_CANCEL;
        assert(!deck_mtl4_commit_prepared_ex(f.q, &c));
        assert((c.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) == 0);
        for (unsigned i = 0; i < f.q->slot_count; i++) assert(!f.q->slots[i].in_flight_serial);
    } else {
        assert(!deck_mtl4_execute_batch(f.q, &r));
        assert(r.out_fallback_reason == DECK_MTL4_FB_PRODUCER_TIMEOUT);
    }
    assert(f.q->stats.last_fallback_reason == DECK_MTL4_FB_PRODUCER_TIMEOUT);
    assert(!r.out_completion_serial && !f.q->next_serial && !f.out.signaledValue);
    assert(!f.q->stats.batches_submitted && !atomic_load(&f.q->fb->faulted));
    check_bytes(&f, 0x11);
    f.gate.signaledValue = 1;
    assert(deck_mtl4_execute_batch(f.q, &r) && r.out_completion_serial == 1);
    assert([f.out waitUntilSignaledValue:7 timeoutMS:3000]);
    check_bytes(&f, 0x42);
    deck_mtl4_queue_destroy(f.q);
}

static int handoff(void *ctx, void *event, uint64_t wait, uint64_t signal) {
    if (!ctx) return 0;
    Fixture *f = ctx;
    id<MTLCommandQueue> q = [f->dst.device newCommandQueue];
    id<MTLCommandBuffer> cb = [q commandBuffer];
    assert(cb);
    [cb encodeWaitForEvent:(__bridge id<MTLEvent>)event value:wait];
    [cb encodeWaitForEvent:f->gate value:1];
    [cb encodeSignalEvent:(__bridge id<MTLEvent>)event value:signal];
    [cb commit];
    return 1;
}

static void partial_submit(id<MTLDevice> dev, int accept, uint32_t flags) {
    Fixture f = fixture(dev);
    struct {
        DeckMTL4CmdFillBuffer first;
        DeckMTL4CmdSyncCallback cb;
        DeckMTL4CmdHeader unsupported;
    } stream = {
        .first = f.fill,
        .cb = {.hdr = {.op = DECK_MTL4_OP_SYNC_CALLBACK, .size = sizeof(stream.cb)},
               .fn_ptr = (uintptr_t)handoff, .ctx_ptr = accept ? (uintptr_t)&f : 0},
        .unsupported = {.op = UINT16_MAX, .size = sizeof(stream.unsupported)},
    };
    DeckMTL4BatchReq r = request(&f, flags | DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE);
    r.cmds_ptr = (uintptr_t)&stream;
    r.cmds_bytes = sizeof(stream);
    assert(!deck_mtl4_execute_batch(f.q, &r));
    assert(r.out_fallback_reason == DECK_MTL4_FB_PARTIAL_SUBMIT && r.out_completion_serial);
    assert(r.out_completion_serial == f.q->next_serial && !f.q->stats.batches_fallback);
    assert(r.out_unsupported_op == (accept ? UINT16_MAX : DECK_MTL4_OP_SYNC_CALLBACK));
    isolated(&f, DECK_MTL4_FB_PARTIAL_SUBMIT, r.out_completion_serial);
    if (accept) {
        assert(!deck_mtl4_queue_wait_idle(f.q, 5));
        f.gate.signaledValue = 1;
    } else {
        assert(r.out_completion_serial == 1);
    }
    assert(deck_mtl4_queue_drain_feedback(f.q, 3000, 3000));
    assert(!f.out.signaledValue && atomic_load(&f.q->fb->batches_completed) == 1);
    check_bytes(&f, 0x42);
    deck_mtl4_queue_destroy(f.q);
}

/* Only A adds the allocation. B must commit residency even if A is never
 * submitted or reaches the GPU later. Distinct patterns prove ordering. */
static void shared_residency(id<MTLDevice> dev, int cancel) {
    Fixture f = fixture(dev);
    DeckMTL4BatchReq r = request(&f, 0);
    DeckMTL4CommitPreparedReq a = {0}, b = {0};
    assert(deck_mtl4_execute_batch_impl(f.q, &r, &a.prepared_token));
    f.fill.value = 0x23;
    assert(deck_mtl4_execute_batch_impl(f.q, &r, &b.prepared_token));
    assert(a.prepared_token != b.prepared_token && f.q->stats.residency_auto_adds == 1);
    if (cancel) {
        a.flags = DECK_MTL4_COMMIT_FLAG_CANCEL;
        assert(deck_mtl4_commit_prepared(f.q, &a));
    }
    assert(f.q->auto_res_dirty && deck_mtl4_commit_prepared(f.q, &b) && !f.q->auto_res_dirty);
    assert(deck_mtl4_queue_drain_feedback(f.q, 3000, 3000));
    check_bytes(&f, 0x23);
    if (!cancel) {
        assert(deck_mtl4_commit_prepared(f.q, &a));
        assert(deck_mtl4_queue_drain_feedback(f.q, 3000, 3000));
        check_bytes(&f, 0x42);
    }
    deck_mtl4_queue_destroy(f.q);
}

static int completed_pass(Fixture *f, uint64_t serial) {
    DeckMTL4FeedbackQuery fb = {.lookup_serial = serial};
    deck_mtl4_queue_get_feedback(f->q, &fb);
    assert(!fb.faulted && !fb.lookup_error_code);
    return fb.lookup_found;
}

/* The last render pass can keep a full-size target alive across a long
 * idle period. Use distinct external and internal serials and share the
 * target across two slots, then visit an old receipt after slot reuse. */
static void retire_render_pass(id<MTLDevice> dev) {
    Fixture f = fixture(dev);
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                              width:8 height:8 mipmapped:NO];
    td.storageMode = MTLStorageModeShared;
    td.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> color = [dev newTextureWithDescriptor:td];
    assert(color);
    struct {
        DeckMTL4CmdBeginRenderPass pass;
        DeckMTL4CmdEndPass end;
        DeckMTL4CmdGenMipmaps invalid;
    } cmds = {
        .pass = {
            .hdr = {.op = DECK_MTL4_OP_BEGIN_RENDER_PASS, .size = sizeof(cmds.pass)},
            .colors = {{.texture = DECK_MTL4_OBJ_HANDLE(color), .load_action = MTLLoadActionClear,
                        .store_action = MTLStoreActionStore, .clear_r = 1, .clear_a = 1}},
            .visibility_buffer = DECK_MTL4_OBJ_HANDLE(f.dst),
        },
        .end = {.hdr = {.op = DECK_MTL4_OP_END_RENDER_PASS, .size = sizeof(cmds.end)}},
        .invalid = {.hdr = {.op = DECK_MTL4_OP_GENERATE_MIPMAPS, .size = sizeof(cmds.invalid)}},
    };
    DeckMTL4BatchReq r = {.cmds_ptr = (uintptr_t)&cmds, .cmds_bytes = sizeof(cmds),
                          .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY};
    MTL4RenderPassDescriptor *rp = DECK_MTL4_BORROW(f.q->slots[0].rp_desc);
    MTL4RenderPassDescriptor *other = DECK_MTL4_BORROW(f.q->slots[1].rp_desc);
    /* Reject the final op after encoding the render pass. No receipt will
     * follow, even if the caller falls back to another backend forever. */
    for (unsigned prepared = 0; prepared < 2; ++prepared) {
        uint32_t token = 0;
        assert(!deck_mtl4_execute_batch_impl(f.q, &r, prepared ? &token : NULL));
        assert(!token && !f.q->next_serial && r.out_fallback_reason == DECK_MTL4_FB_INVALID_RESOURCE);
        assert(r.out_unsupported_op == DECK_MTL4_OP_GENERATE_MIPMAPS);
        assert(!rp.colorAttachments[0].texture && !rp.visibilityResultBuffer);
    }
    r.cmds_bytes -= sizeof(cmds.invalid);
    for (unsigned i = 1; i <= 4; i++) {
        DeckMTL4CommitPreparedReq c = {
            .wait_event_handle = DECK_MTL4_OBJ_HANDLE(f.gate), .wait_value = i,
            .signal_event_handle = DECK_MTL4_OBJ_HANDLE(f.out), .signal_value = 100 + i,
        };
        cmds.pass.colors[0].clear_g = i % 2;
        assert(deck_mtl4_execute_batch_impl(f.q, &r, &c.prepared_token));
        if (i == 1) {
            DeckMTL4CommitPreparedReq cancel = {.flags = DECK_MTL4_COMMIT_FLAG_CANCEL};
            assert(deck_mtl4_execute_batch_impl(f.q, &r, &cancel.prepared_token));
            assert(other.colorAttachments[0].texture == color && other.visibilityResultBuffer == f.dst);
            assert(deck_mtl4_commit_prepared(f.q, &cancel));
            assert(!other.colorAttachments[0].texture && !other.visibilityResultBuffer);
        } else if (i == 2) {
            assert(completed_pass(&f, 101)); /* already reserved for the next pass */
        }
        assert(rp.colorAttachments[0].texture == color && rp.visibilityResultBuffer == f.dst);
        assert(deck_mtl4_commit_prepared(f.q, &c));
        assert(!deck_mtl4_queue_wait_idle(f.q, 2));
        if (i > 1) assert(completed_pass(&f, 100 + i - 1));
        assert(!completed_pass(&f, 100 + i));
        assert(rp.colorAttachments[0].texture == color && rp.visibilityResultBuffer == f.dst);
        f.gate.signaledValue = i;
        assert(deck_mtl4_queue_drain_feedback(f.q, 3000, 3000));
        assert(!completed_pass(&f, 0) && !completed_pass(&f, 999));
        assert(rp.colorAttachments[0].texture == color && rp.visibilityResultBuffer == f.dst);
        uint8_t pixel[4] = {0};
        [color getBytes:pixel bytesPerRow:4 fromRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0];
        assert(pixel[0] == 255 && pixel[1] == (i % 2) * 255 && pixel[2] == 0 && pixel[3] == 255);
        if (i == 2) continue; /* delay the first successful 102 lookup until 103 is in flight */
        if (i == 4) {
            /* Without a lookup, a blit must still retire the pass. */
            assert(rp.colorAttachments[0].texture == color);
            DeckMTL4BatchReq copy = request(&f, DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE);
            copy.signal_value = 105;
            assert(deck_mtl4_execute_batch(f.q, &copy));
            check_bytes(&f, 0x42);
        } else {
            /* A one-shot lookup must work even with the producer busy. */
            if (i == 3) pthread_mutex_lock(&f.q->lock);
            assert(completed_pass(&f, 100 + i));
            if (i == 3) pthread_mutex_unlock(&f.q->lock);
        }
        assert(!rp.colorAttachments[0].texture && !rp.visibilityResultBuffer);
    }
    deck_mtl4_queue_destroy(f.q);
}

static void precommit_flag_and_signal_only(id<MTLDevice> dev) {
    /* 1. Verify capability bits advertised */
    DeckMTL4Caps caps = {0};
    deck_mtl4_query_caps(dev, DECK_MTL4_MODE_ON, &caps);
    assert((caps.feature_flags & DECK_MTL4_FEAT_QUEUE_SIGNAL) != 0);
    assert((caps.feature_flags & DECK_MTL4_FEAT_COMMIT_PRECOMMIT_FLAG) != 0);

    /* 2. SIGNAL_ONLY succeeds with zero CB/serial/feedback overhead & rejects invalid args */
    Fixture f = fixture(dev);
    DeckMTL4CommitPreparedReq sig = {
        .flags = DECK_MTL4_COMMIT_FLAG_SIGNAL_ONLY,
        .signal_event_handle = DECK_MTL4_OBJ_HANDLE(f.out),
        .signal_value = 9,
    };
    assert(deck_mtl4_commit_prepared_ex(f.q, &sig) == 1);
    assert((sig.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) == 0);
    assert([f.out waitUntilSignaledValue:9 timeoutMS:3000] && f.out.signaledValue == 9);
    assert(f.q->next_serial == 0 && f.q->stats.batches_submitted == 0);
    DeckMTL4FeedbackQuery fb = {0};
    deck_mtl4_queue_get_feedback(f.q, &fb);
    assert(fb.batches_completed == 0 && !fb.faulted);

    /* Invalid SIGNAL_ONLY combinations must fail without signaling or setting REJECTED_PRECOMMIT */
    DeckMTL4CommitPreparedReq bad = sig;
    bad.prepared_token = 0x101u;
    bad.flags = DECK_MTL4_COMMIT_FLAG_SIGNAL_ONLY | DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT;
    assert(deck_mtl4_commit_prepared_ex(f.q, &bad) == 0);
    assert((bad.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) == 0);

    bad = sig; bad.wait_value = 1;
    assert(deck_mtl4_commit_prepared_ex(f.q, &bad) == 0);
    bad = sig; bad.signal_value = 0;
    assert(deck_mtl4_commit_prepared_ex(f.q, &bad) == 0);
    bad = sig; bad.flags = DECK_MTL4_COMMIT_FLAG_SIGNAL_ONLY | DECK_MTL4_COMMIT_FLAG_CANCEL;
    assert(deck_mtl4_commit_prepared_ex(f.q, &bad) == 0);

    /* 3. Cancel MUST clear REJECTED_PRECOMMIT; faulted pre-commit MUST set it; double-consume MUST clear it */
    DeckMTL4BatchReq r = request(&f, 0);
    DeckMTL4CommitPreparedReq c1 = {0}, c2 = {0};
    assert(deck_mtl4_execute_batch_impl(f.q, &r, &c1.prepared_token) && c1.prepared_token);
    assert(deck_mtl4_execute_batch_impl(f.q, &r, &c2.prepared_token) && c2.prepared_token);
    c1.flags = DECK_MTL4_COMMIT_FLAG_CANCEL | DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT;
    assert(deck_mtl4_commit_prepared_ex(f.q, &c1) == 1);
    assert((c1.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) == 0);

    /* Fault the queue before committing c2 */
    deck_mtl4_host_fault(f.q->fb, DECK_MTL4_FB_QUEUE_FAULTED, 1);
    assert(deck_mtl4_commit_prepared_ex(f.q, &c2) == 0);
    assert((c2.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) != 0);
    /* Second attempt (double-consume) must leave REJECTED_PRECOMMIT clear */
    assert(deck_mtl4_commit_prepared_ex(f.q, &c2) == 0);
    assert((c2.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) == 0);
    /* Faulted queue MUST reject SIGNAL_ONLY without advancing event */
    sig.signal_value = 10;
    assert(deck_mtl4_commit_prepared_ex(f.q, &sig) == 0);
    assert((sig.flags & DECK_MTL4_COMMIT_OUT_REJECTED_PRECOMMIT) == 0);
    assert(f.out.signaledValue == 9);
    deck_mtl4_queue_destroy(f.q);
}

static void out_of_pass_and_null_buffer_offset(id<MTLDevice> dev) {
    Fixture f = fixture(dev);
    /* Out-of-pass RENDER_DRAW must be rejected with INVALID_ARGS */
    DeckMTL4CmdDraw badDraw = {
        .hdr = {.op = DECK_MTL4_OP_RENDER_DRAW, .size = sizeof(badDraw)},
        .primitive_type = MTLPrimitiveTypeTriangle, .vertex_count = 3, .instance_count = 1,
    };
    DeckMTL4BatchReq r = {
        .cmds_ptr = (uintptr_t)&badDraw, .cmds_bytes = sizeof(badDraw),
        .flags = DECK_MTL4_BATCH_FLAG_AUTO_RESIDENCY,
    };
    assert(!deck_mtl4_execute_batch(f.q, &r));
    assert(r.out_fallback_reason == DECK_MTL4_FB_INVALID_ARGS && r.out_unsupported_op == DECK_MTL4_OP_RENDER_DRAW);

    /* Out-of-pass COMPUTE_DISPATCH must be rejected with INVALID_ARGS */
    DeckMTL4CmdDispatch badDisp = {
        .hdr = {.op = DECK_MTL4_OP_COMPUTE_DISPATCH, .size = sizeof(badDisp)},
        .gx = 1, .gy = 1, .gz = 1,
    };
    r.cmds_ptr = (uintptr_t)&badDisp; r.cmds_bytes = sizeof(badDisp);
    assert(!deck_mtl4_execute_batch(f.q, &r));
    assert(r.out_fallback_reason == DECK_MTL4_FB_INVALID_ARGS && r.out_unsupported_op == DECK_MTL4_OP_COMPUTE_DISPATCH);

    /* Null buffer with nonzero offset must bind address 0 cleanly */
    struct {
        DeckMTL4CmdSetBuffer sb;
        DeckMTL4CmdFillBuffer fill;
    } stream = {
        .sb = {.hdr = {.op = DECK_MTL4_OP_COMPUTE_SET_BUFFER, .size = sizeof(stream.sb)},
               .stage = DECK_MTL4_SHADER_COMPUTE, .index = 0, .buffer_handle = 0, .gpu_address = 0, .offset = 4096},
        .fill = f.fill,
    };
    r = request(&f, DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE);
    r.cmds_ptr = (uintptr_t)&stream; r.cmds_bytes = sizeof(stream);
    assert(deck_mtl4_execute_batch(f.q, &r));
    check_bytes(&f, 0x42);
    deck_mtl4_queue_destroy(f.q);
}

int main(void) {
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        assert(deck_mtl4_available(dev));
        deck_mtl4_set_override_mode(DECK_MTL4_MODE_ON);
        assert(deck_mtl4_valid_gpu_time(1, 1.5));
        assert(!deck_mtl4_valid_gpu_time(0, 1) && !deck_mtl4_valid_gpu_time(2, 1));
        assert(!deck_mtl4_valid_gpu_time(NAN, 1) && !deck_mtl4_valid_gpu_time(1, INFINITY));
        assert(!deck_mtl4_valid_gpu_time(1, 0x1p64 / 1e9));
        assert(deck_mtl4_is_silent_stall(0, 1, 2500.0, 10.0));
        assert(deck_mtl4_is_silent_stall(0, 0, 2500.0, -1.0));
        assert(!deck_mtl4_is_silent_stall(0, 0, 1999.0, -1.0));
        assert(!deck_mtl4_is_silent_stall(0, 1, 2500.0, 600.0));
        assert(!deck_mtl4_is_silent_stall(1, 0, 5000.0, -1.0));
        timeout_after_submit(dev, DECK_MTL4_BATCH_FLAG_WAIT_COMPLETE);
        timeout_after_submit(dev, DECK_MTL4_BATCH_FLAG_MEASURE_GPU);
        timeout_feedback(dev);
        for (int i = 0; i < 2; i++) {
            timeout_before_submit(dev, i);
            partial_submit(dev, i, 0);
            partial_submit(dev, i, DECK_MTL4_BATCH_FLAG_LOCAL_HANDOFF);
            shared_residency(dev, i);
        }
        precommit_flag_and_signal_only(dev);
        retire_render_pass(dev);
        out_of_pass_and_null_buffer_offset(dev);
        puts("PASS Metal 4 timeout, deferred release, producer guard, partial submission, residency, precommit/signal-only, pass retirement and timestamps");
    }
    return 0;
}
