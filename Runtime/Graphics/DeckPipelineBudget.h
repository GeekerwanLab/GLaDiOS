// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#pragma once
#include <stdint.h>

/* Private, scalar-only permission query through the existing MadeiraCtl slot.
 * Do not change op 40, which is shared with resource pools and DXMT. */
enum { DeckPSOCanPrepare = 0x47505331 }; /* GPS1 */

struct deck_pso_budget {
    uint32_t tier;
    int prepare, resume;
};

static inline struct deck_pso_budget deck_pso_decide(
    uint64_t footprint, uint64_t remaining, uint64_t cap, uint32_t warning,
    uint32_t baseline, int manual) {
    const uint64_t mb = 1024ull * 1024ull;
    const uint64_t max = 65536 * mb;
    struct deck_pso_budget b = {baseline, 0, 0};
    if (warning >= 2) b.tier = 3;
    if (warning == 1 && b.tier < 2) b.tier = 2;
    if (manual) return b;
    /* The task sample supplies both values together. Reject missing fields
     * and implausible limits before doing any headroom arithmetic. */
    if (!footprint || footprint > max || remaining > max - footprint) return b;
    if (!remaining) {
        b.tier = 3;
        return b;
    }
    uint64_t limit = footprint + remaining;
    if (limit <= 8192 * mb || (cap && cap <= 8192 * mb)) return b;
    uint64_t spare = remaining;
    if (cap && cap < limit) spare = cap > footprint ? cap - footprint : 0;
    if (warning >= 2 || remaining <= 1536 * mb || spare <= 192 * mb) {
        b.tier = 3;
        return b;
    }
    /* Only large budgets may override the fixed footprint thresholds.
     * Keep a single in-flight serializer there. Tier 2 also limits a
     * chunk to 16 captures. Never spend the runtime's iOS reserve. */
    if (b.tier > 1) b.tier = 1;
    b.prepare = !warning && remaining >= 2048 * mb && spare >= 256 * mb;
    b.resume = !warning && remaining >= 2048 * mb && spare >= 512 * mb;
    if ((warning || remaining <= 3072 * mb || spare <= 768 * mb) && b.tier < 2)
        b.tier = 2;
    return b;
}
