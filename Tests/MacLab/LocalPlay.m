// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#import <Foundation/Foundation.h>
#include <assert.h>
#include <string.h>

static unsigned calls;
void ng_set_arguments(const char *const *args, size_t count) {
    assert(count == 1 && !strcmp(args[0], "--force-steam=off"));
    ++calls;
}
#include "DeckLocalPlay.inc"

int main(void) {
    @autoreleasepool {
        NSString *program = @"/fixture/Game.app/Contents/MacOS/Game";
        NSString *folder = @"/fixture/Game.app/Contents/Resources/data_sts2_macos_arm64";
        NSString *sdk = [folder stringByAppendingPathComponent:@"libsteam_api.dylib"];
        NSString *entry = [folder stringByAppendingPathComponent:@"sts2.dll"];
        NSDictionary *images = @{program: @"verified", sdk: @"verified"};
        NSDictionary *managed = @{entry: @"verified"};
        DeckConfigureLocalPlay(3117820, program, images, managed);
        DeckConfigureLocalPlay(2868840, nil, images, managed);
        DeckConfigureLocalPlay(2868840, program, @{sdk: @"verified"}, managed);
        DeckConfigureLocalPlay(2868840, program, @{program: @"verified"}, managed);
        DeckConfigureLocalPlay(2868840, program, images, nil);
        DeckConfigureLocalPlay(2868840, program, images, @{});
        DeckConfigureLocalPlay(2868840, program, images, @{@"/other/sts2.dll": @"verified"});
        assert(!calls);
        DeckConfigureLocalPlay(2868840, program, images, managed);
        assert(calls == (GLADIOS_MAC_STEAM_USB ? 0 : 1));
        puts("PASS: local single-player arguments scoped to the verified game and ordinary build");
    }
}
