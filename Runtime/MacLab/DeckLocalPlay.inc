// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// Select the game's own single-player profile only after the normal Steam
// ownership, manifest, image and managed-assembly checks. Never forward
// arguments from installation data or change a Steam API result.
static void DeckConfigureLocalPlay(uint32_t app, NSString *program, NSDictionary *images, NSDictionary *managed) {
#if GLADIOS_MAC_STEAM_USB
    (void)app; (void)program; (void)images; (void)managed;
#else
    if (app != 2868840 || !program || !images[program] || !managed.count) return;
    NSString *contents = program.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    NSString *folder = [contents stringByAppendingPathComponent:@"Resources/data_sts2_macos_arm64"];
    if (!images[[folder stringByAppendingPathComponent:@"libsteam_api.dylib"]] ||
        !managed[[folder stringByAppendingPathComponent:@"sts2.dll"]]) return;
    const char *args[] = { "--force-steam=off" };
    ng_set_arguments(args, sizeof args / sizeof args[0]);
#endif
}
