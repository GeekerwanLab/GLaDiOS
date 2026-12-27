# GLaDiOS Modifications & Provenance Log

This repository (`GeekerwanLab/GLaDiOS`) was initialized with a clean commit history on **2026-12-26**
(migrated from internal development history, formerly codenamed `iDeck`).

Per **GPL-3.0 §5(a)** and **`legal/LICENSE-BCD.md` §4(c)(2)**, this document records the major modifications
made by **GeekerwanLab** relative to **BCD 0.1.1023** and upstream projects. All original copyright
headers, `BCD Material` notices, and upstream licenses are preserved intact.

> Includes work from BCD by thebcd69 (`https://github.com/thebcd69/bcd-games`) and Madeira by Will Faust.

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

GLaDiOS can rebuild the Windows ARM64EC and WoW64 modules from the pinned BCD 0.1.1023 sources. The downstream overlays in the `Yunfei-Geekerwan/GLaDiOS-fex` GLaDiOS 1023 source kit reduce decoder and IR work, isolate corrected guest address metadata, and recycle link storage. Both targets have separately gated scalar, vector and bitfield optimizations. ARM64EC also supports a narrower LEA path, a guarded conditional move transformation and low-byte SETcc simplification. Both modules use guest-address-ordered branch tables and compact repeated page registrations. This first version retained the verified template modules by default. See `Docs/CPU转译.md` and `Tests/Runtime/Translation/` for reproduction and rollback.

## Cold compilation follow-up (2026-12-27 UTC)

The optional 1023 translator build accepts two pinned GLaDiOS source manifests. The second adds ordered decoder and entry tables, compact register allocation state and a shorter path for read-only flag operations. It retains the original flag checks and cache layout. The host tests cover both generations, including a compile-only comparison of code, entry points and page registrations. The second experimental build also left the default template and release locks unchanged.

## Standard Windows translator build (2026-12-27 UTC)

The default build now compiles the ARM64EC and WoW64 Windows modules from verified 1023 sources using the GLaDiOS deltas in `Runtime/Translation/`. It reduces work during cold translation and retains the original code generation and persistent cache policies. The decoder checks each fetch against the current executable range. The emitter reserves space for guest instruction offsets, records subblocks for symbol naming and discards stale offsets when retrying an in-memory translation. Six instruction rewrites are opt-in from the settings catalog or per-game configuration. The app clears those values at Wine session end. The explicit experimental checkout option and a `--template-fex` rollback remain available. No prebuilt engine archives or dependency locks change.
