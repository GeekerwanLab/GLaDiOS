// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
// The included fragments come from the restored app, its Wine tree and the
// verified GLaDiOS overlays. No Windows program or user settings are opened.
#import <Foundation/Foundation.h>
#include <cassert>
#include <cstring>
#include <initializer_list>
#include <sys/stat.h>

#include "filter.inc"
#include "locked.inc"

#include "controls.inc"

extern "C" void gladios_request_fex_defaults();

static void loadSettings() {
    NSString *docs = NSFileManager.defaultManager.currentDirectoryPath;
    BOOL swapFileArmedByApp = NO;
#define LOG(...) ((void)0)
#define MADEIRA_CFG_FILE "bcd.cfg"
#define madeira_cfg_present() [NSFileManager.defaultManager fileExistsAtPath:@"bcd.cfg"]
// The Objective-C reader also passes nil to an NSError**. Use the C++
// spelling in this test and keep the per-line launch diagnostics quiet.
#pragma push_macro("nil")
#undef nil
#define nil nullptr
#define fprintf(...) ((void)0)
#include "load.inc"
#undef fprintf
#pragma pop_macro("nil")
}

extern "C" void gl_test_restore_fex_environment();
extern "C" void gl_test_game_overrides(void (*load)());

static void endSession() {
    gl_test_restore_fex_environment();
    for (auto key : names) assert(!getenv(key));
}

static void checkExports(unsigned mask) {
    unsigned bit = 1;
    for (auto key : names) {
        const char* value = getenv(key);
        assert(value && !strcmp(value, (mask & bit) ? "1" : "0"));
        bit <<= 1;
    }
}

#ifdef CHECK_STANDARD_FEX
// Supply the CPU and debugger inputs normally provided by the Windows modules.
static bool validation, debug, symbols, step, fullCheck;
namespace FEXCore::Config {
    static bool Get_ENABLECODECACHEVALIDATION() { return validation; }
    static bool Get_GDBSERVER() { return debug; }
    static bool Get_GDBSYMBOLS() { return symbols; }
    static bool Get_SINGLESTEP() { return step; }
    static bool Get_SMCCHECKS() { return fullCheck; }
    constexpr bool CONFIG_SMC_FULL = true;
}
namespace GuestWindow { static bool Base = true; }
struct Features {
    bool SupportsAFP{}, avx{};
    struct { bool SupportsSVE128{}, SupportsSVE256{}; } ProcessFeatures;
    bool SupportsAVX() const { return avx; }
    bool SupportsSVE() const { return ProcessFeatures.SupportsSVE128 || ProcessFeatures.SupportsSVE256; }
    bool FoldScalarInserts{}, FoldBitfields{}, FoldSIMD{}, FoldLEA{}, FoldBranchMoves{}, FoldSetCC{}, FoldRIPLoads{};
    bool FoldMovmskps{}, FoldBlendMask{}, FoldWow64Absolute{};
    unsigned mask() const {
        return FoldScalarInserts + 2 * FoldBitfields + 4 * FoldSIMD +
               8 * FoldLEA + 16 * FoldBranchMoves + 32 * FoldSetCC + 64 * FoldRIPLoads +
               128 * FoldMovmskps + 256 * FoldBlendMask + 512 * FoldWow64Absolute;
    }
};

static unsigned ec(Features HostFeatures = {}, bool BcdCommon = true) {
#include "ec.inc"
    return HostFeatures.mask();
}

static unsigned wow(Features HostFeatures = {}, bool active = true) {
#include "wow.inc"
    return HostFeatures.mask();
}

#endif

static void writeSettings(const char *path, unsigned mask, unsigned keys) {
    FILE *file = fopen(path, "w");
    assert(file);
    unsigned bit = 1;
    for (auto name : names) {
        if (keys & bit) {
            fprintf(file, "env.%s = %d\n", name, !(mask & bit));
            fprintf(file, "env.%s = %d\n", name, !!(mask & bit));
        }
        bit <<= 1;
    }
    assert(!fclose(file));
}

int main() {
    @autoreleasepool {
        unsetenv("MADEIRA_ENV_LOCKED");
        unsetenv("MADEIRA_CFG_GAME");
        for (auto key : names) unsetenv(key);
        endSession();
        loadSettings();
#ifdef CHECK_STANDARD_FEX
        assert(ec() == requests && wow() == requests);
        assert(ec({.SupportsAFP=true}) == (requests & ~1u));
        assert(wow({.SupportsAFP=true}) == (requests & ~1u));
        endSession();
        assert(!mkdir("bcd.cfg", 0700));
        loadSettings();
        assert(!ec() && !wow());
        endSession();
        assert(!remove("bcd.cfg"));
        setenv("MADEIRA_CFG_GAME", "missing.cfg", 1);
        loadSettings();
        assert(!ec() && !wow());
        endSession();
        unsetenv("MADEIRA_CFG_GAME");
        // The file itself may assign the same environment variable which
        // identified it. No earlier getenv pointer may outlive that write.
        FILE *redirect = fopen("redirect.cfg", "w");
        assert(redirect && fprintf(redirect, "env.MADEIRA_CFG_GAME = new-name.cfg\n") > 0);
        assert(!fclose(redirect));
        setenv("MADEIRA_CFG_GAME", "redirect.cfg", 1);
        loadSettings();
        assert(ec() == requests && wow() == requests);
        assert(!strcmp(getenv("MADEIRA_CFG_GAME"), "new-name.cfg"));
        unsetenv("MADEIRA_CFG_GAME");
        assert(!remove("redirect.cfg"));
        endSession();
        for (auto flag : {"FEX_SINGLESTEP", "FEX_GDBSERVER", "FEX_GDBSYMBOLS", "FEX_SMCCHECKS"}) {
            setenv(flag, !strcmp(flag, "FEX_SMCCHECKS") ? "full" : "1", 1);
            loadSettings();
            assert(!ec() && !wow());
            unsetenv(flag);
            endSession();
        }
        unsigned bit = 1;
        for (auto name : names) {
            if (bit & requests) {
                for (auto value : {"0", "", "01", "off"}) {
                    setenv(name, value, 1);
                    loadSettings();
                    assert(ec() == (requests ^ bit) && wow() == (requests ^ bit));
                    assert(!strcmp(getenv(name), value));
                    endSession();
                }
                setenv("MADEIRA_ENV_LOCKED", name, 1);
                loadSettings();
                assert(!getenv(name));
                unsetenv("MADEIRA_ENV_LOCKED");
                endSession();
                // The final explicit value wins, even across a standalone CR.
                FILE *file = fopen("bcd.cfg", "w");
                assert(file && fprintf(file, "# test\renv.%s = 1\renv.%s = 0\n", name, name) > 0);
                assert(!fclose(file));
                loadSettings();
                assert(ec() == (requests ^ bit) && wow() == (requests ^ bit));
                endSession();
                writeSettings("game.cfg", bit, bit);
                setenv("MADEIRA_CFG_GAME", "game.cfg", 1);
                loadSettings();
                assert(ec() == requests && wow() == requests);
                endSession();
                unsetenv("MADEIRA_CFG_GAME");
                assert(!remove("bcd.cfg") && !remove("game.cfg"));
            }
            bit <<= 1;
        }
        loadSettings();
        assert(ec() == requests && wow() == requests);
#endif
        for (auto name : names) {
            setenv(name, "01", 1);
            assert(!is_special_env_var(name) && !is_ignored_env_var(name));
        }
#ifdef CHECK_STANDARD_FEX
        assert(!ec() && !wow());
#endif
        endSession();
        gl_test_game_overrides(loadSettings);
        constexpr unsigned count = 1u << (sizeof(names) / sizeof(*names));
        constexpr unsigned alternate = 0x2aa;
        for (unsigned mask = 0; mask < count; ++mask) {
            // Invert alternate global options. A game overrides just those
            // keys, with a duplicate line to check the last value wins.
            writeSettings("bcd.cfg", mask ^ alternate, count - 1);
            writeSettings("game.cfg", mask, alternate);
            setenv("MADEIRA_CFG_GAME", "game.cfg", 1);
            loadSettings();
            checkExports(mask);
#ifdef CHECK_STANDARD_FEX
            assert(ec() == (mask & supportedEC) && wow() == (mask & supportedWoW));
            assert(ec({.SupportsAFP=true}) == (mask & supportedEC & ~1u));
            assert(wow({.SupportsAFP=true}) == (mask & supportedWoW & ~1u));
            assert(!ec({}, false) && !wow({}, false) && !wow({.avx=true}));
            Features sve;
            sve.ProcessFeatures.SupportsSVE128 = true;
            assert(!ec(sve) && !wow(sve));
            sve.ProcessFeatures = {false, true};
            assert(!ec(sve) && !wow(sve));
            GuestWindow::Base = false;
            assert(!wow() && ec() == (mask & supportedEC));
            GuestWindow::Base = true;
            validation = true;
            assert(!ec() && !wow());
            validation = false;
            for (auto* guard : {&debug, &symbols, &step, &fullCheck}) {
                *guard = true;
                assert(ec() == (mask & 15) && wow() == (mask & 7));
                *guard = false;
            }
#endif
            endSession();
            unsetenv("MADEIRA_CFG_GAME");
            loadSettings();
            checkExports(mask ^ alternate);
#ifdef CHECK_STANDARD_FEX
            assert(ec() == ((mask ^ alternate) & supportedEC) && wow() == ((mask ^ alternate) & supportedWoW));
#endif
            endSession();
        }
        printf("PASS %u FEX option combinations, game overrides, Wine filters and app session cleanup\n", count);
#ifdef CHECK_STANDARD_FEX
        puts("PASS ARM64EC and WoW64 feature eligibility");
#endif
    }
}
