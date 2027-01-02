# GLaDiOS Modifications & Provenance Log

This repository (`GeekerwanLab/GLaDiOS`) was initialized with a clean commit history on **2026-12-26**
(migrated from internal development history, formerly codenamed `iDeck`).

Per **GPL-3.0 §5(a)** and **`legal/LICENSE-BCD.md` §4(c)(2)**, this document records the major modifications
made by **GeekerwanLab** relative to **BCD 0.1.1023** and upstream projects. All original copyright
headers, `BCD Material` notices, and upstream licenses are preserved intact.

> Includes work from BCD by thebcd69 (`https://github.com/thebcd69/bcd-games`) and Madeira by Will Faust.

## 2027-01-02 · Horizon Zero Dawn Remastered on Steam

- Supply temporary launch defaults for Steam app 2561580 on iPhone 15 Pro Max
  (`iPhone16,2`) covering AVX/F16C reporting, PlayStation PC SDK opt-in DLLs,
  the 544 MiB above-window split pool without a low region, lazy PSO libraries,
  file-backed DEFAULT buffers, DXGI budget trimming, and asynchronous D3D12
  queue submission (`async-submit`/`async-snap`) to resolve the opening
  cross-queue `Queue::Wait` deadlock. See the [tested profile and limitations](Docs/HorizonZeroDawnRemastered.md).

## 2027-01-01 · The Witcher 3 on Steam

- Supply temporary launch defaults for Steam app 292030. Treat a short
  REDprelauncher handoff as a clean exit only when the DX12 game rendered
  and exited successfully and Steam confirmed a clean shutdown.
- Split statically indexed SM5.1 video planes in a private converter input.
  Defer unscheduled compute waits until the queue consumes them.
- Add an opt-in terrain correction for the tested 5.02 DX12 pipelines.
  It draws a near-field grid and adjusts two hull-stage values in a private
  copy. See the [tested profile and limitations](Docs/Witcher3.md).

## 2026-12-28 · Steam RDR2 integration (#127)

- The application writes eight temporary settings for the tested 8 GB profile,
  restores launch variables and bounds the lifetime of log scanner allocations.
- The build checks paired runtime deltas, rebuilds affected objects and the
  game-specific FEX modules, and verifies the resulting package. The dependency
  releases retain their original notices. See [integration notes](Docs/RDR2.md).

## Summary of GeekerwanLab Modifications (2026-12-26)

1. **Application, UI, Core & Localization (`App/`, `Core/`, `Assets/`, `Tools/Localization/`)**:
   - Rebranded application shell, assets, and Chinese/English UI copy to **GLaDiOS** with final orange-eye icon.
   - Added SwiftUI settings, Metal 3/4 experimental backend selector, gamepad/touch overlays, display geometry, and unit-tested `Core/` modules.
2. **Multi-Repository Dependency Split (`deps.lock.json`, `scripts/sync.py`, `legal/`)**:
   - Split modified upstream runtimes into dedicated `GeekerwanLab` repositories:
     - Official GitHub Public Forks: `wine`, `fex`, `dxmt`, `moltenvk`, `dxc-mingw`, `tolkara`, `macos-on-ios-public`, `unity-mono`, `mono-corefx`.
     - Standalone repositories: `bcd-games` (clean-slate based on verified BCD 0.1.1023), `mesa-kosmickrisp` (tracking GitLab Mesa `b39d173ca936` with atomic patches `0001–0053`), and `vendor-archives`.
   - Centralized third-party license texts under `legal/LICENSES/` with deterministic `THIRD-PARTY-NOTICES.md` generation via `scripts/gen_notices.py`.
3. **Graphics & Runtime Optimizations (synced to `GeekerwanLab` forks)**:
   - KosmicKrisp patches `0038–0053` (async archive flush, MRU cache pruning, memoryless/MSAA barriers, small-BO pool, SLC threshold).
   - DXMT & D3D12 / Metal 3 & Metal 4 backend optimizations, XeSS bindings, MetalFX bridge, and commercial-game stabilization with safe Metal 3 defaults.
   - Wine WASAPI / audio / virtual memory hardening and FEX ARM64EC/WoW64 updates.
4. **MacLab Native macOS Runtime (`Runtime/MacLab/`, `Tools/MacLab/`)**:
   - Adapted Tolkara, `macos-on-ios-public`, Unity Mono iOS ARM64 interpreter, Boehm GC roots, and `mono-corefx` BCL path handling.
5. **Deployment & Optional JIT Tunnel (`Tools/Deploy/gladios-deploy/`, `Extensions/JITTunnel/`)**:
   - Unified macOS & Windows signing, memory-limit entitlement verification, and JIT/VPN troubleshooting tooling.
   - Kept `Extensions/JITTunnel/` (derived from `LocalDevVPN`, StosVPN License) isolated as an optional App Extension with original license preserved.

## Wine host changes (2026-12-26 UTC)

GLaDiOS now indexes anonymous JIT mappings, fetches vector registers on demand during Mach exception handling and samples ordinary Wine syscall returns in lean mode. The diagnostics switch can explicitly request full tracing. The source overlays and matching host checks are in `Runtime/Launch/` and `Tests/Runtime/`.

## Optional CPU translator build (2026-12-26 UTC)

GLaDiOS can rebuild the Windows ARM64EC and WoW64 modules from the pinned BCD 0.1.1023 sources. The downstream overlays in the `Yunfei-Geekerwan/GLaDiOS-fex` GLaDiOS 1023 source kit reduce decoder and IR work, isolate corrected guest address metadata, and recycle link storage. Both targets have separately gated scalar, vector and bitfield optimizations. ARM64EC also supports a narrower LEA path, a guarded conditional move transformation and low-byte SETcc simplification. Both modules use guest-address-ordered branch tables and compact repeated page registrations. The default build still uses the verified template modules. See `Docs/CPU转译.md` and `Tests/Runtime/Translation/` for reproduction and rollback.

## Cold compilation follow-up (2026-12-27 UTC)

The optional 1023 translator build accepts two pinned GLaDiOS source manifests. The second adds ordered decoder and entry tables, compact register allocation state and a shorter path for read-only flag operations. It retains the original flag checks and cache layout. The host tests cover both generations, including a compile-only comparison of code, entry points and page registrations. Neither the default template nor the release locks change.

## Optional standard Windows translator candidate (2026-12-27 UTC)

The default continues to use the verified iv template. An explicit `--standard-fex CHECKOUT` accepts the separately pinned GLaDiOS 1023 standard review inputs. The app exposes six independent settings for supported bundles, restores the inherited process environment at Windows session boundaries and retains the two existing experimental input versions. The application repository contains the integration and tests. The review inputs are maintained separately in `Yunfei-Geekerwan/GLaDiOS-fex` under `GLaDiOS/1023/standard/`. The review archive does not change any organization dependency, release asset or lockfile. See `Docs/CPU转译.md` for the approval and release steps required before a default change.

## Optional Windows translator research builds (2026-12-27)

The application accepts two separately pinned local inputs under `GLaDiOS/1023/research/` only when both `--research-fex` and `--variant` are supplied. The [downstream review archive](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/pull/4) is pinned to [the tested input files](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/tree/f4fca07e87911a38bb17d78875772986f24dcfc4/GLaDiOS/1023/research). Each research build carries a distinct profile and series digest. Both retain the existing scalar setting for the cross-block implementation. Only `scalar-rip` exposes the additional ARM64EC addressing setting. The template, standard and earlier experimental choices remain unchanged. This integration contains no dependency source, prebuilt module or release lock update.
