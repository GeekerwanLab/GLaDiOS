// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#define DECK_PSO_FIXTURE
static unsigned compile_ms;
#define mad_new_render_pipeline(...) (tick += compile_ms, build(0))
#include "../Runtime/Pipeline.c"

static void budget(void) {
    const uint64_t m = 1048576;
    struct deck_pso_budget b;
    b = deck_pso_decide(9929*m, 2358*m, 10235*m, 0, 3, 0);
    assert(b.prepare && !b.resume && b.tier == 2);
    b = deck_pso_decide(8200*m, 4087*m, 10235*m, 0, 3, 0);
    assert(b.prepare && b.resume && b.tier == 1);
    b = deck_pso_decide(8000*m, 4287*m, 0, 0, 3, 1);
    assert(!b.prepare && !b.resume && b.tier == 3);
    b = deck_pso_decide(8000*m, 4287*m, 0, 1, 3, 0);
    assert(!b.prepare && !b.resume && b.tier >= 2);
    const uint64_t foot[] = {9000*m, 0, 9000*m, 9000*m, 9000*m, 7000*m, 9000*m, 9000*m};
    const uint64_t left[] = {0, 4096*m, UINT64_MAX, 2000*m, 3000*m, 1192*m, 3000*m, 3000*m};
    const uint64_t cap[] = {0, 0, 0, 8050*m, 9100*m, 0, 0, 0};
    for (unsigned i=0; i<sizeof foot/sizeof *foot; ++i) {
        b = deck_pso_decide(foot[i], left[i], cap[i], i>=6 ? i-4 : 0, 3, 0);
        assert(!b.prepare && !b.resume && b.tier == 3);
    }
    /* Don't relax existing tight-device decisions. Excess above the iOS
     * reserve and remaining task headroom must both cross their thresholds. */
    b = deck_pso_decide(5000*m, 3192*m, 0, 0, 1, 0);
    assert(!b.prepare && !b.resume && b.tier == 1);
    b = deck_pso_decide(9000*m, 1536*m, 0, 0, 0, 0);
    assert(!b.prepare && !b.resume && b.tier == 3);
    b = deck_pso_decide(9000*m, 2048*m, 9192*m, 0, 0, 0);
    assert(!b.prepare && !b.resume && b.tier == 3);
    b = deck_pso_decide(9000*m, 2048*m, 9256*m, 0, 3, 0);
    assert(b.prepare && !b.resume && b.tier == 2);
    b = deck_pso_decide(9000*m, 2048*m-1, 9512*m, 0, 3, 0);
    assert(!b.prepare && !b.resume && b.tier == 2);
    b = deck_pso_decide(9000*m, 2048*m, 9512*m, 0, 3, 0);
    assert(b.prepare && b.resume && b.tier == 2);
    struct deck_selection window = {.demand=UINT32_MAX-20, .attempt=UINT32_MAX-100,
                                    .burst=UINT32_MAX-2000};
    deck_last_stall=UINT32_MAX-30;
    assert(deck_select_reserve(&window, 40));
    window.demand=50;
    assert(!deck_select_reserve(&window, 89));
    assert(deck_select_reserve(&window, 90));
    window.demand=5050;
    assert(!deck_select_reserve(&window, 5100)); /* no recent submission stall */
    deck_last_stall=5100;
    window.queued=128;
    assert(!deck_select_reserve(&window, 5200));
    deck_last_stall=0;
}

static void create(struct mad_pso *p) {
    ready(p,0);
    p->born_tick = tick;
    p->born_present = 2000;
    deck_first_use_created(p);
}

static void dispose(struct mad_pso *p) {
    drained(p);
    deck_first_use_end(p,0);
    assert(!pthread_mutex_destroy(&p->rlock));
}

/* Four observed binds can bridge a quiet interval. Hold off until the
 * previous prediction is used, even if the worker has already finished. */
static void after_gap(void) {
    struct mad_pso p;
    struct mad_list l={0};
    struct mad_pso other;
    tick+=16000;
    deck_last_stall=tick;
    deck_select.demand=tick;
    for (int i=0;i<4;i++) {
        tick+=100;
        create(&p);
        drained(&p);
        assert(p.rps && (p.deck_ticket&3)==DECK_RESERVED);
        tick+=16;
        list_SetPipelineState(&l,&p);
        dispose(&p);
        assert(deck_select.consecutive==(unsigned)i+1);
        if (i==2) {
            struct deck_selection partial=deck_select;
            assert(!deck_select_reserve(&partial,tick+6000));
        }
    }
    struct deck_selection prior=deck_select, s=prior;
    assert(!deck_select_reserve(&s,deck_last_stall+15001));
    s=prior;
    s.demand=tick-10000;
    assert(!deck_select_reserve(&s,tick+5001));
    s=prior;
    assert(deck_select_reserve(&s,deck_last_stall+15000));
    s=prior;
    s.reserved=1;
    assert(!deck_select_reserve(&s,tick+6000));
    s=prior;
    s.epoch=tick+6000;
    s.created=12;
    assert(!deck_select_reserve(&s,tick+6000) && !s.consecutive);
    tick+=6000;
    create(&p);
    drained(&p);
    assert(p.rps && (p.deck_ticket&3)==DECK_RESERVED);
    assert(deck_select.extended==prior.extended+1);
    tick+=100;
    create(&other);
    assert(!other.async_q);
    dispose(&other);
    list_SetPipelineState(&l,&p);
    dispose(&p);
    tick+=100;
    create(&p);
    drained(&p);
    assert(p.rps && deck_select.extended==prior.extended+2);
    dispose(&p);
    assert(!deck_select.consecutive && !deck_select.reserved);
    tick+=100;
    create(&p);
    assert(!p.async_q);
    dispose(&p);

    deck_select=prior;
    create(&p);
    drained(&p);
    assert(p.rps);
    list_SetPipelineState(&l,&p);  /* Immediate bind ends the extension. */
    dispose(&p);
    assert(!deck_select.consecutive && !deck_select.demand);

    deck_select=prior;
    permit=0;
    create(&p);
    assert(!p.async_q && !deck_select.consecutive);
    assert(deck_select.extended==prior.extended+1);
    dispose(&p);
    permit=1;
    tick+=100;
    create(&p);
    assert(!p.async_q);
    dispose(&p);
}

/* Hold every worker inside a real build, then exercise replacement with
 * no race over which PSOs have already started. */
static void overwritten(void) {
    struct mad_pso busy[2], p[35];
    struct mad_list l={0}, other={0};
    LONG before=read_atomic(&deck_replaced);
    for (int i=0;i<option;i++) {
        ready(busy+i,0);
        AcquireSRWLockExclusive(&busy[i].rlock);
        list_SetPipelineState(&l,busy+i);
        mad_list_push(&l,MC_DRAW);
    }
    for (int i=0;;i++) {
        AcquireSRWLockExclusive(&g_pa_lock);
        int started=g_pa_head==g_pa_tail;
        ReleaseSRWLockExclusive(&g_pa_lock);
        if (started) break;
        assert(i<5000);
        usleep(500);
    }
    for (int i=0;i<35;i++) ready(p+i,i==3);
    list_SetPipelineState(&l,p);
    list_SetPipelineState(&l,p+1);
    assert(!p[0].async_q && p[0].refs==1 && p[1].async_q);
    mad_list_push(&l,MC_DRAW_INDEXED_INDIRECT);
    list_SetPipelineState(&l,p+2);
    list_SetPipelineState(&l,p+3);
    list_SetPipelineState(&l,p+4);
    list_SetPipelineState(&other,p+4);
    list_SetPipelineState(&other,p+5);
    assert(read_atomic(&deck_replaced)==before+1);
    for (int i=6;i<=32;i++) {
        mad_list_push(&other,MC_DRAW);
        list_SetPipelineState(&other,p+i);
    }
    /* A replacement needs neither a new slot nor a new wakeup. */
    list_SetPipelineState(&other,p+33);
    assert(!p[32].async_q && p[33].async_q && read_atomic(&deck_replaced)==before+2);
    mad_list_push(&other,MC_DRAW);
    list_SetPipelineState(&other,p+34);
    assert(!p[34].async_q);
    for (int i=0;i<option;i++) {
        ReleaseSRWLockExclusive(&busy[i].rlock);
        dispose(busy+i);
    }
    for (int i=0;i<35;i++) drained(p+i);
    assert(!p[0].rps && !p[32].rps && !p[34].rps);
    for (int i=1;i<=33;i++) if (i!=32) assert(p[i].rps || p[i].cps);
    list_SetPipelineState(&other,p);
    drained(p);
    assert(p->rps);
    for (int i=0;i<35;i++) dispose(p+i);
}

/* Isolate the blocking batch from ordinary speculative queue traffic. */
static void demand(void) {
    struct mad_pso p[6];
    struct mad_list l = {.flags=MAD_LIST_HAS_LAZY_PSO}, *list = &l;
    for (int i=0; i<6; ++i) ready(p+i,i&1);
    for (int i=0; i<4; ++i) mad_list_push(&l,MC_PSO)->u.pso = p+i;
    mad_list_push(&l,MC_DRAW_INDEXED_INDIRECT);
    mad_list_push(&l,MC_DISPATCH);
    mad_list_push(&l,MC_PSO)->u.pso = p+4;
    mad_list_push(&l,MC_PSO)->u.pso = p+5;
    l.closed=1;
    mad_prebuild_lists(1,&list);
    assert(!p[0].rps && !p[1].cps && p[2].rps && p[3].cps && !p[4].rps && !p[5].cps);
    l.closed=0;
    mad_list_push(&l,MC_DRAW_INDIRECT);
    mad_list_push(&l,MC_DISPATCH_INDIRECT);
    l.closed=1;
    mad_prebuild_lists(1,&list);
    assert(p[4].rps && p[5].cps && !p[0].rps && !p[1].cps);
    for (int i=0; i<6; ++i) dispose(p+i);
}

int main(int argc, char **argv) {
    assert(argc==2);
    budget();
    tick=10000;
    selective=strcmp(argv[1],"off")!=0;
    legacy_warm=!strcmp(argv[1],"warm");
    legacy_async=!strcmp(argv[1],"async");
    no_threads=!strcmp(argv[1],"failed");
    option=!strcmp(argv[1],"disabled") ? 0 : !strcmp(argv[1],"two") ? 2 : 1;
    permit=1;
    struct mad_pso p, other;
    struct mad_list list={0};
    if (!selective || legacy_warm || legacy_async || !option) {
        create(&p);
        assert(!p.deck_ticket && !p.async_q && !deck_selective_enabled());
        dispose(&p);
        return 0;
    }
    for (int i=0; i<42000; ++i) {
        create(&p);
        assert(!p.async_q);
        dispose(&p);
    }
    create(&p);
    tick+=16;
    list_SetPipelineState(&list,&p);
    verify(&p);
    dispose(&p);
    ++tick;
    create(&p);
    assert(!p.async_q);  /* recent bulk creation */
    dispose(&p);
    tick+=1600;
    /* The ordinary worker can completely hide even a slow build. */
    compile_ms=25;
    create(&p);
    assert(mad_pso_realize_try(&p,1));
    verify(&p);
    dispose(&p);
    compile_ms=1;
    create(&p);
    verify(&p);
    assert(!p.async_q && !deck_last_stall);
    dispose(&p);
    compile_ms=4;
    create(&p);
    verify(&p);
    assert(deck_last_stall==tick);
    dispose(&p);
    compile_ms=0;
    for (unsigned i=0;i<6;++i) {
        ready(&p,0);
        p.born_present=i==0 ? 599 : 2000;
        p.tess=i==1;
        p.tess_strip=i==2;
        p.gs_emu=i==3;
        p.has_tess=i==4;
        p.gs_lib=i==5;
        deck_first_use_created(&p);
        assert(!p.deck_ticket && !p.async_q);
        dispose(&p);
    }
    permit=0;
    create(&p);
    assert(!p.async_q && deck_select.pressure==1);
    dispose(&p);
    permit=1;
    tick+=100;
    create(&p);
    drained(&p);
    if (no_threads) {
        assert(!p.async_q && !deck_select.reserved);
        list_SetPipelineState(&list,&p);
        verify(&p);
        dispose(&p);
        return 0;
    }
    assert(p.rps && (p.deck_ticket&3)==DECK_RESERVED && deck_select.reserved==1);
    tick+=16;
    struct mad_pso *shared=&p;
    dispatch_apply(32,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^(size_t i){
        struct mad_list recorder={0};
        list_SetPipelineState(&recorder,shared);
    });
    assert(deck_select.ready==1 && !deck_select.reserved);
    dispose(&p);

    tick+=100;
    InterlockedExchange(&inject,1);
    create(&p);
    drained(&p);
    assert(p.lazy && !p.rps && read_atomic(&fails)==1);
    tick+=16;
    list_SetPipelineState(&list,&p);
    verify(&p);
    assert(deck_select.late==1);
    dispose(&p);

    tick+=100;
    ready(&p,0);
    p.born_tick=tick;
    p.born_present=2000;
    AcquireSRWLockExclusive(&p.rlock);
    deck_first_use_created(&p);
    assert((p.deck_ticket&3)==DECK_RESERVED);
    tick+=100;
    create(&other);
    assert(!other.async_q && (other.deck_ticket&3)==DECK_OBSERVE);
    tick+=16;
    list_SetPipelineState(&list,&other);
    assert(other.async_q);
    ReleaseSRWLockExclusive(&p.rlock);
    dispose(&p);
    verify(&other);
    dispose(&other);

    struct mad_pso unused[5];
    for (int i=0; i<5; ++i) {
        tick+=100;
        create(unused+i);
        drained(unused+i);
        assert(!!unused[i].rps==(i<4));
    }
    assert(deck_select.reserved==4);
    for (int i=0; i<5; ++i) dispose(unused+i);
    assert(!deck_select.reserved && deck_select.unused==5);
    tick+=3100;
    create(&p);
    assert(!p.async_q);
    list_SetPipelineState(&list,&p);
    dispose(&p);
    tick+=100;
    create(&p);
    assert(!p.async_q && !deck_select.demand);
    dispose(&p);
    after_gap();
    overwritten();
    demand();
    for(int i=0;i<5000 && read_atomic(&held);i++) usleep(500);
    assert(!read_atomic(&held) && !read_atomic(&g_pa_skips) && !read_atomic(&g_pso_lazy_failed));
    printf("PASS first bind, pressure, reservation limits, replay and retry, ahead=%d\n",option);
}
