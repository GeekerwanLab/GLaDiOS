// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

// NSOpenGLPixelFormatAttribute values in the macOS ABI.
enum {
    deckAllRenderers = 1, deckDoubleBuffer = 5, deckAuxBuffers = 7, deckColorBits = 8,
    deckAlphaBits = 11, deckDepthBits = 12, deckStencilBits = 13, deckAccumBits = 14,
    deckMinimum = 51, deckMaximum = 52, deckOffScreen = 53, deckFullScreen = 54,
    deckSampleBuffers = 55, deckSamples = 56, deckColorFloat = 58, deckMultisample = 59,
    deckSupersample = 59, deckSampleAlpha = 60, deckRendererID = 70, deckSingleRenderer = 71,
    deckNoRecovery = 72, deckAccelerated = 73, deckClosest = 74, deckRobust = 75,
    deckBackingStore = 76, deckMPSafe = 78, deckWindow = 80, deckMultiScreen = 81,
    deckCompliant = 83, deckScreenMask = 84, deckAllowOffline = 96,
    deckAcceleratedCompute = 97, deckProfile = 99, deckScreenCount = 128,
    DeckGLLegacy = 0x1000, DeckGLCore = 0x3200, DeckGL41Core = 0x4100
};

// Both validation and attribute queries describe the same RGBA8 + D24S8
// drawable. Do not promise multisample, stereo, accumulation or 4.1 support.
static uint32_t DeckGLWindowValue(uint32_t profile, uint32_t key) {
    switch (key) {
        case deckWindow: case deckDoubleBuffer: case deckAccelerated: case deckScreenCount: return 1;
        case deckColorBits: return 32;
        case deckDepthBits: return 24;
        case deckAlphaBits: case deckStencilBits: return 8;
        case deckProfile: return profile;
        default: return 0;
    }
}
static uint32_t DeckGLWindowProfile(const uint32_t *attributes, size_t count) {
    uint32_t profile = 0;
    bool doubleBuffer = false;
    if (!attributes) return 0;
    for (size_t i = 0; i < count; i++) {
        uint32_t key = attributes[i];
        switch (key) {
            case 0:
                if (!doubleBuffer) return 0;
                return profile ? profile : DeckGLLegacy;
            case deckDoubleBuffer: doubleBuffer = true; break;
            case deckAllRenderers: case deckMinimum: case deckMaximum: case deckNoRecovery:
            case deckAccelerated: case deckClosest: case deckWindow: case deckAllowOffline: break;
            case deckProfile:
                if (++i >= count || profile) return 0;
                profile = attributes[i];
                if (profile != DeckGLLegacy && profile != DeckGLCore) return 0;
                break;
            case deckAuxBuffers: case deckColorBits: case deckAlphaBits: case deckDepthBits:
            case deckStencilBits: case deckAccumBits: case deckSampleBuffers: case deckSamples:
                if (++i >= count || attributes[i] > DeckGLWindowValue(profile, key)) return 0;
                break;
            default: return 0;
        }
    }
    return 0;
}

// Relaxed pixel-format matching for opt-in Desktop OpenGL Compatibility mode.
// Maps macOS 3.2/4.1 core requests to ES 3 core semantics and tolerates
// desktop-only hints (e.g. MSAA, renderer ID, screen mask, omitted double buffer).
static inline uint32_t DeckGLCompatProfile(const uint32_t *attributes, size_t count) {
    uint32_t profile = 0;
    if (!attributes) return 0;
    for (size_t i = 0; i < count; i++) {
        uint32_t key = attributes[i];
        switch (key) {
            case 0:
                return profile ? profile : DeckGLLegacy;
            case deckProfile:
                if (++i >= count) return 0;
                if (attributes[i] == DeckGLCore || attributes[i] == DeckGL41Core) profile = DeckGLCore;
                else if (attributes[i] == DeckGLLegacy) profile = DeckGLLegacy;
                break;
            case deckAuxBuffers: case deckColorBits: case deckAlphaBits: case deckDepthBits:
            case deckStencilBits: case deckAccumBits: case deckSampleBuffers: case deckSamples:
            case deckRendererID: case deckScreenMask: case deckScreenCount:
                if (++i >= count) return 0;
                break;
            default:
                break;
        }
    }
    return 0;
}
