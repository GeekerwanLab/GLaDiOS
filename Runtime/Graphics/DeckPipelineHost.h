// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#pragma once

/* WineMetal's existing per-game RAM reserve and notifications apply to
 * speculative work as well. The live task sample covers footprint and
 * available bytes together. Keep manual pressure controls authoritative. */
static struct deck_pso_budget deck_pso_sample(void) {
    if (wmtr_enabled()) return (struct deck_pso_budget){3, 0, 0};
    deck_ext_pressure_install_observer();
    uint32_t warning = atomic_load_explicit(&g_ext_pressure_tier, memory_order_acquire);
    int manual = getenv("MADEIRA_MEM_PRESSURE_OVERRIDE") || getenv("MADEIRA_MEM_PRESSURE_L1_MB") ||
                 getenv("MADEIRA_MEM_PRESSURE_L2_MB") || getenv("MADEIRA_MEM_PRESSURE_L3_MB");
    uint64_t left, foot = deck_arch_read_footprint(&left);
    uint32_t baseline = deck_arch_fixed_pressure(foot >> 20);
    if (atomic_load_explicit(&g_deck_pressure_enabled, memory_order_acquire))
        baseline = deck_arch_pressure_level(NULL);
    return deck_pso_decide(foot, left, madeira_ram_cap(), warning, baseline, manual);
}
