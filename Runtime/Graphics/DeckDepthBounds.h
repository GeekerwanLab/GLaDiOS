// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#pragma once

/* Local PE -> WineMetal only. Leave the upstream enum, including its three
 * reserved command numbers, untouched. Old hosts return zero to the probe. */
enum { DeckProbeDepthBounds = 0x47444231, DeckSetDepthBounds = 0x4742 };
struct deck_depth_range { float lo, hi; };
struct deck_depth_command {
    struct wmtcmd_base base;
    struct deck_depth_range range;
};
_Static_assert(sizeof(struct deck_depth_command) == 24, "depth bounds packet ABI");

static inline float deck_depth_limit(float v) {
    return v < 0.0f ? 0.0f : v > 1.0f ? 1.0f : v;
}

static inline struct deck_depth_range deck_depth_range(float lo, float hi) {
    /* D3D12 treats each NaN as zero. Preserve inversions even if both
     * endpoints would clamp to the same representable Metal value. */
    if (lo != lo) lo = 0;
    if (hi != hi) hi = 0;
    if (lo > hi) return (struct deck_depth_range){1, 0};
    return (struct deck_depth_range){deck_depth_limit(lo), deck_depth_limit(hi)};
}

static inline int deck_depth_reject(struct deck_depth_range r) {
    return r.lo > r.hi;
}

static inline int deck_depth_active(struct deck_depth_range r) {
    return !deck_depth_reject(r) && (r.lo != 0.0f || r.hi != 1.0f);
}

static inline struct deck_depth_command deck_depth_packet(struct deck_depth_range r) {
    return (struct deck_depth_command){.base.type = DeckSetDepthBounds, .range = r};
}

#ifdef __OBJC__
static inline int deck_depth_api(void) {
#if !TARGET_OS_SIMULATOR && (defined(__IPHONE_26_0) || defined(__MAC_26_0))
    if (@available(iOS 26, macOS 26, *)) return 1;
#endif
    return 0;
}

static inline void deck_encode_depth(id<MTLRenderCommandEncoder> encoder,
                                     const struct deck_depth_command *cmd) {
#if !TARGET_OS_SIMULATOR && (defined(__IPHONE_26_0) || defined(__MAC_26_0))
    if (@available(iOS 26, macOS 26, *))
        [encoder setDepthTestMinBound:cmd->range.lo maxBound:cmd->range.hi];
#endif
}
#endif
