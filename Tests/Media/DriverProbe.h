/* SPDX-License-Identifier: GPL-3.0-only */
#pragma once
typedef struct {
    int layout, spatial, bypass, pause, consumed, output, stereo, resume, reset;
    double energy[6][2];
} DeckDriverResult;
DeckDriverResult deck_probe_driver(void);
