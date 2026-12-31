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
    bool FoldScalarMask{}, FoldNarrowCompare{}, FoldNarrowShift{}, FoldShiftALU{}, FoldProductALU{};
    unsigned mask() const {
        return FoldScalarInserts + 2 * FoldBitfields + 4 * FoldSIMD +
               8 * FoldLEA + 16 * FoldBranchMoves + 32 * FoldSetCC + 64 * FoldRIPLoads +
               128 * FoldMovmskps + 256 * FoldBlendMask + 512 * FoldWow64Absolute +
               1024 * FoldScalarMask + 2048 * FoldNarrowCompare + 4096 * FoldNarrowShift +
               8192 * FoldShiftALU + 16384 * FoldProductALU;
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

static unsigned expected(unsigned input, unsigned supported, bool afp = false) {
    unsigned mask = input & supported;
    if (afp) mask &= ~1u;
    if (!(mask & 1u)) mask &= ~1024u; // Scalar masks require an effective scalar fold.
    return mask;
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

static void checkCallReturnSessions() {
    constexpr const char *keys[] = {
        "MADEIRA_FEX_CALLRET_ELIDE", "MADEIRA_FEX_CALLRET_RESERVE_KB", "MADEIRA_FEX_CALLRET_LEAN",
        "Madeira_Fex_CallRet_Elide", "WINE_HOST_MADEIRA_FEX_CALLRET_RESERVE_KB",
    };
    auto matches = [&](unsigned index, const char *value) {
        const char *actual = getenv(keys[index]);
        return actual && !strcmp(actual, value);
    };
    for (auto key : keys) unsetenv(key);
    endSession();
    FILE *global = fopen("bcd.cfg", "w");
    assert(global);
    fprintf(global, "env.%s = 256\nenv.%s = 1\n", keys[1], keys[2]);
    assert(!fclose(global));
    FILE *game = fopen("return.cfg", "w");
    assert(game);
    fprintf(game, "env.%s = 0\renv. %s = 64\nenv.%s = 0\nenv.%s = \n", keys[0], keys[1], keys[3], keys[4]);
    assert(!fclose(game));
    setenv("MADEIRA_CFG_GAME", "return.cfg", 1);
    loadSettings();
    assert(matches(0, "0") && matches(1, "64") && matches(2, "1"));
    assert(matches(3, "0") && matches(4, ""));
    unsetenv("MADEIRA_CFG_GAME");
    assert(!remove("return.cfg"));
    endSession();
    for (auto key : keys) assert(!getenv(key));
    loadSettings();
    assert(!getenv(keys[0]) && matches(1, "256") && matches(2, "1"));
    assert(!getenv(keys[3]) && !getenv(keys[4]));
    assert(!remove("bcd.cfg"));
    endSession();
    loadSettings();
    for (auto key : keys) assert(!getenv(key));
    endSession();
}

int main() {
    @autoreleasepool {
        unsetenv("MADEIRA_ENV_LOCKED");
        unsetenv("MADEIRA_CFG_GAME");
        for (auto key : names) unsetenv(key);
        checkCallReturnSessions();
        loadSettings();
        // Check the raw requests too. A stray scalar-mask request with no
        // scalar prerequisite would otherwise disappear in the PE policy.
        unsigned requestedBit = 1;
        for (auto name : names) {
            const char* value = getenv(name);
            if (requests & requestedBit) assert(value && !strcmp(value, "1"));
            else assert(!value);
            requestedBit <<= 1;
        }
#ifdef CHECK_STANDARD_FEX
        assert(ec() == requests && wow() == requests);
        assert(ec({.SupportsAFP=true}) == (requests & ~1u));
        assert(wow({.SupportsAFP=true}) == (requests & ~1u));
        endSession();
        // For three settings, exercise every missing/off/on state at each layer.
        auto checkOverrides = [](unsigned second, unsigned third) {
            struct Overrides {
                unsigned keys{}, enabled{};
                Overrides(unsigned state, unsigned second, unsigned third) {
                    for (unsigned bit : {1u, second, third}) {
                        if (state % 3 != 0) keys |= bit;
                        if (state % 3 == 2) enabled |= bit;
                        state /= 3;
                    }
                }
                unsigned apply(unsigned inherited) const { return (inherited & ~keys) | enabled; }
            };
            for (unsigned i = 0; i < 27; ++i) {
                const Overrides global(i, second, third);
                writeSettings("bcd.cfg", global.enabled, global.keys);
                for (unsigned j = 0; j < 27; ++j) {
                    const Overrides game(j, second, third);
                    writeSettings("game.cfg", game.enabled, game.keys);
                    setenv("MADEIRA_CFG_GAME", "game.cfg", 1);
                    loadSettings();
                    unsigned selected = game.apply(global.apply(requests));
                    if (manualWithSIMD && (selected & 4u) && !((global.keys | game.keys) & 1u)) {
                        selected &= ~1u;
                        assert(!getenv("GLADIOS_FEX_SCALAR"));
                    }
                    // AFP rejects scalar and dependent mask requests. The 32-bit
                    // address option must remain invisible to the 64-bit module.
                    assert(ec() == expected(selected, supportedEC));
                    assert(wow() == expected(selected, supportedWoW));
                    assert(ec({.SupportsAFP=true}) == expected(selected, supportedEC, true));
                    assert(wow({.SupportsAFP=true}) == expected(selected, supportedWoW, true));
                    unsetenv("MADEIRA_CFG_GAME");
                    endSession();
                }
            }
            assert(!remove("game.cfg") && !remove("bcd.cfg"));
        };
        if (requests == (1u | 128u | 256u)) {
            checkOverrides(128u, 256u);
            puts("PASS 729 scalar and vector settings combinations with and without AFP");
        } else if (requests == 1u) {
            // The final SIMD value matters. Writing an explicit scalar always wins.
            for (auto value : {"1", "0", "", "01", "off"}) {
                setenv("GLADIOS_FEX_SIMD", value, 1);
                loadSettings();
                const bool simd = !strcmp(value, "1");
                const unsigned selected = (simd ? 4u : 0u) | ((simd && manualWithSIMD) ? 0u : 1u);
                assert(ec() == selected && wow() == selected);
                assert(!!getenv("GLADIOS_FEX_SCALAR") == !!(selected & 1u));
                endSession();
            }
            unsetenv("GLADIOS_FEX_SIMD");
            setenv("gladios_fex_simd", "1", 1);
            loadSettings();
            assert(!!getenv("GLADIOS_FEX_SCALAR") == !manualWithSIMD);
            endSession();
            unsetenv("gladios_fex_simd");
            loadSettings();
            assert(ec() == 1u && wow() == 1u);
            endSession();
            for (unsigned other : {64u, 512u, 1024u, 2048u, 4096u, 8192u, 16384u}) {
                if ((supportedEC | supportedWoW) & other) {
                    checkOverrides(4u, other);
                    printf("PASS 729 scalar, SIMD and override bit %u combinations with and without AFP\n", other);
                }
            }
        }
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
        for (auto invalid : {"", "0", "01", "+1", "1 ", "true"}) {
            for (auto name : names) setenv(name, invalid, 1);
            assert(!ec() && !wow());
            setenv("GLADIOS_FEX_SCALAR_MASK", "1", 1);
            assert(!ec() && !wow());
            setenv("GLADIOS_FEX_SCALAR_MASK", invalid, 1);
            setenv("GLADIOS_FEX_SCALAR", "1", 1);
            assert(ec() == 1 && wow() == 1);
        }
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
        constexpr unsigned all = (1u << (sizeof(names) / sizeof(*names))) - 1;
        for (unsigned mask : inputs) {
            // Keep the original global/game split for the ten-key matrix.
            const unsigned alternate = mask < 1024 ? 0x2aau :
                ((mask ^ (mask >> 1)) & 1 ? 0xaaaaaaaau : 0x55555555u) & all;
            // Invert alternate global options. A game overrides just those
            // keys, with a duplicate line to check the last value wins.
            writeSettings("bcd.cfg", mask ^ alternate, all);
            writeSettings("game.cfg", mask, alternate);
            setenv("MADEIRA_CFG_GAME", "game.cfg", 1);
            loadSettings();
            checkExports(mask);
#ifdef CHECK_STANDARD_FEX
            assert(ec() == expected(mask, supportedEC) && wow() == expected(mask, supportedWoW));
            assert(ec({.SupportsAFP=true}) == expected(mask, supportedEC, true));
            assert(wow({.SupportsAFP=true}) == expected(mask, supportedWoW, true));
            assert(!ec({}, false) && !wow({}, false) && !wow({.avx=true}));
            Features sve;
            sve.ProcessFeatures.SupportsSVE128 = true;
            assert(!ec(sve) && !wow(sve));
            sve.ProcessFeatures = {false, true};
            assert(!ec(sve) && !wow(sve));
            GuestWindow::Base = false;
            assert(!wow() && ec() == expected(mask, supportedEC));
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
            assert(ec() == expected(mask ^ alternate, supportedEC) && wow() == expected(mask ^ alternate, supportedWoW));
#endif
            endSession();
        }
        printf("PASS %zu FEX option combinations, game overrides, Wine filters and app session cleanup\n",
               sizeof(inputs) / sizeof(*inputs));
#ifdef CHECK_STANDARD_FEX
        puts("PASS ARM64EC and WoW64 feature eligibility");
#endif
    }
}
