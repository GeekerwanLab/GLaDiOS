<p align="center"><img src="Docs/gladios.png" width="104" height="104" alt="GLaDiOS"></p>

<h1 align="center">GLaDiOS</h1>

<p align="center"><strong>Games Launcher and Desktop games on iOS</strong></p>

<p align="center">Manage your Steam library, run Windows desktop games natively on iPad &amp; iPhone, and launch Apple Silicon macOS games via MacLab.</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="https://www.gladios.org">Official Website (www.gladios.org)</a> ·
  <a href="Docs/部署.md">Installation &amp; Device Setup (zh-CN)</a> ·
  <a href="Docs/Mac构建.md">Build from Source (macOS, zh-CN)</a> ·
  <a href="Tools/Deploy/gladios-deploy/references/jit.md">Local JIT Guide (zh-CN)</a> ·
  <a href="https://www.gladios.org/#agent-skill">Agent Debug Skill</a> ·
  <a href="CHANGELOG.md">Changelog</a> ·
  <a href="LICENSE">License</a>
</p>

---

## Touch controls

Open [Touch Profiles](Docs/触控方案.md#touch-profiles) to set up box selection in strategy games, camera controls in CRPGs or page turns in visual novels. The guide covers custom keys and switching back to your controller.

## Multi-Repository Architecture & Optional Dependency Sync

GLaDiOS uses a **main repository + dedicated upstream fork** architecture across the [`GeekerwanLab`](https://github.com/GeekerwanLab) GitHub organization. All external runtime modifications are tracked cleanly in their respective forks and pinned in [`deps.lock.json`](deps.lock.json). After cloning the main repository, pull only the dependency repositories you need:

```sh
git clone https://github.com/GeekerwanLab/GLaDiOS.git
cd GLaDiOS

# Inspect all 12 locked dependencies and local checkout status
python3 -B scripts/sync.py --list

# 1. Lightweight app development (no dependency source clones required)
python3 -B scripts/sync.py --profile app

# 2. Optional source checkouts by subsystem into vendor/
python3 -B scripts/sync.py --profile graphics    # mesa-kosmickrisp, dxmt, moltenvk, dxc-mingw
python3 -B scripts/sync.py --profile windows-rt  # bcd-games, wine, fex, dxmt
python3 -B scripts/sync.py --profile mac-rt      # tolkara, macos-on-ios-public, unity-mono, mono-corefx
python3 -B scripts/sync.py --profile full        # all 12 repositories

# 3. Check out specific repositories on demand
python3 -B scripts/sync.py --checkout mesa-kosmickrisp,dxmt

# 4. Verify deps.lock.json and THIRD-PARTY-NOTICES.md consistency
python3 -B scripts/sync.py --verify
```

`--verify` checks the HEAD of each local dependency checkout and the third-party notices. Missing optional checkouts are fine. Rerun the sync for any incomplete checkout. Edits under `vendor/` do not automatically enter the default IPA build. [`device.py`](Tools/Build/device.py) uses a verified base archive, the adapters in this repository and the prebuilt components pinned by the [engine lock](Tools/Build/engine.lock.json). Review the [build steps](Docs/构建.md) before changing runtime inputs.

### Organization Repositories

| Group | Repositories | Scope |
| --- | --- | --- |
| **Main App** | [`GeekerwanLab/GLaDiOS`](https://github.com/GeekerwanLab/GLaDiOS) | SwiftUI `App/`, testable `Core/`, build & deployment tooling, `deps.lock.json`, and centralized `legal/` |
| **Windows Runtime** | [`bcd-games`](https://github.com/GeekerwanLab/bcd-games) · [`wine`](https://github.com/GeekerwanLab/wine) · [`fex`](https://github.com/GeekerwanLab/fex) · [`dxmt`](https://github.com/GeekerwanLab/dxmt) | Madeira host, D3D12/MetalFX/XeSS bridge, Wine (LGPL-2.1+), FEX-Emu (ARM64EC/WoW64), DXMT |
| **Graphics & Compiler** | [`mesa-kosmickrisp`](https://github.com/GeekerwanLab/mesa-kosmickrisp) · [`moltenvk`](https://github.com/GeekerwanLab/moltenvk) · [`dxc-mingw`](https://github.com/GeekerwanLab/dxc-mingw) | KosmicKrisp (Vulkan on Metal, tracking GitLab Mesa), MoltenVK, DirectXShaderCompiler |
| **Native Mac Runtime** | [`tolkara`](https://github.com/GeekerwanLab/tolkara) · [`macos-on-ios-public`](https://github.com/GeekerwanLab/macos-on-ios-public) · [`unity-mono`](https://github.com/GeekerwanLab/unity-mono) · [`mono-corefx`](https://github.com/GeekerwanLab/mono-corefx) | MacLab Mach-O guest loader, AppKit/Metal translation, and iOS ARM64 Unity Mono interpreter |
| **Support & Governance** | [`vendor-archives`](https://github.com/GeekerwanLab/vendor-archives) · [`.github`](https://github.com/GeekerwanLab/.github) | Verified read-only third-party archive/toolchain manifest and org-wide Issue/PR templates |

---

## Installation & Sideloading

Download the universal IPA (`*.ipa` for macOS or `*.Windows.zip` for Windows) from [Releases](https://github.com/GeekerwanLab/GLaDiOS/releases), verify against the matching `SHA256SUMS`, and sign with your own Apple account using the bundled [`gladios-deploy`](Tools/Deploy/gladios-deploy/SKILL.md) skill (zh-CN) or manual workflow:

| Platform & Account | Recommended Path |
| --- | --- |
| **Windows · Personal Apple ID** | Extract `*.Windows.zip` and open `1-Start-Here.Windows.html` (or use the [offline helper](Tools/Deploy/gladios-deploy/Windows.html)). Request and retain the *Increased Memory Limit* entitlement on first signing. |
| **Windows x64 · Developer Program** | Follow the [Windows deployment guide (zh-CN)](Tools/Deploy/gladios-deploy/references/windows.md) using your certificate store and Apple provisioning profile. |
| **macOS · Full Xcode** | Follow the [macOS deployment guide (zh-CN)](Docs/部署.md) to automatically match your signing team, profiles, and connected device. |
| **Local JIT / VPN Troubleshooting** | Jump straight to the [Local JIT Guide (zh-CN)](Tools/Deploy/gladios-deploy/references/jit.md) (no re-install required). |

Personal re-signed packages are for your own device only. Apple login, 2FA, keychain approvals, and pairing files stay strictly on your local machine. After installation, verify both helpers and `memoryLimit=true` in **Settings › About GLaDiOS › Installation Check**.

---

## Development & Verification

### Host Unit Tests & Compliance Checks

Requires full Xcode for `swift test` (if `xcode-select` points to Command Line Tools, prefix with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`):

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test -c release
python3 -B -m unittest discover -s Tests/Deployment -p 'test_*.py'
python3 -B scripts/sync.py --verify
```

### Building a Device / Universal IPA on macOS

Requires full Xcode and the Metal Toolchain (see [macOS Build Guide (zh-CN)](Docs/Mac构建.md)):

```sh
python3 -B Tools/Build/device.py --build dev01 --windows-kit
```

Before opening an Issue or Pull Request, please read the organization [Contributing Guide](https://github.com/GeekerwanLab/.github/blob/main/CONTRIBUTING.md). All game compatibility reports, app bugs, and feature RFCs belong in **`GeekerwanLab/GLaDiOS`**.

---

## Versioning & Releases

GLaDiOS follows **Semantic Versioning (`MAJOR.MINOR.PATCH`)** tracked in [`VERSION`](VERSION). **Pull requests do not bump `VERSION`**; after merging one or more PRs into `main`, maintainers cut a planned release using:

```sh
python3 -B scripts/release.py --show
python3 -B scripts/release.py --bump minor --dry-run   # preview next version & CHANGELOG entry
python3 -B scripts/release.py --bump minor --tag       # bump VERSION, update CHANGELOG.md & tag vX.Y.Z
git push origin main --follow-tags
```

GitHub Release Notes are automatically grouped by PR labels via [`.github/release.yml`](.github/release.yml).

---

## Key Capabilities

| Area | Highlights |
| --- | --- |
| **Library & Stores** | Fast search by name or Steam App ID, filters/collections, and direct Steam library download management |
| **Native Mac Games** | Detect and launch Apple Silicon macOS games on iOS/iPadOS via MacLab ([docs (zh-CN)](Docs/Mac游戏.md)) |
| **Graphics & Upscaling** | DXMT (D3D11/D3D9), D3D12 (optimized Metal 3 default + experimental Metal 4 toggle), KosmicKrisp, MoltenVK, automatic MetalFX temporal upscaling (DLSS priority with automatic XeSS fallback), and Frame Generation |
| **Audio, Display & Input** | 5.1 Apple Spatial Audio mixing, DXGI HDR10, hot-plug controllers, customizable touch overlays, adaptive virtual display geometry, and aspect-ratio mod support |
| **Game File Manager** | Import patches, verify/extract archives with rollback, run temporary helper EXEs inside game prefixes, and fix Wine CJK font rendering |

---

## Provenance & Licensing

> Includes work from BCD by thebcd69 (https://github.com/thebcd69/bcd-games)

GLaDiOS is licensed under **GNU GPL v3.0** (see root [`LICENSE`](LICENSE)).
Additional GPL-3.0 §7 permissions/terms and third-party license texts are organized cleanly under [`legal/`](legal/README.md):

- Primary License: [GNU GPL v3.0 (`LICENSE`)](LICENSE)
- Additional Terms & Exceptions: [`legal/LICENSE-EXCEPTION.md`](legal/LICENSE-EXCEPTION.md) · [`legal/LICENSE-BCD.md`](legal/LICENSE-BCD.md)
- Modification Log & Third-Party Notices: [`MODIFICATIONS.md`](MODIFICATIONS.md) · [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md)
- Optional Built-in JIT Tunnel ([`Extensions/JITTunnel/`](Extensions/JITTunnel/)) incorporates code from [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN) under the [SideStore Team / StosVPN license](Extensions/JITTunnel/LocalDevVPN-LICENSE.txt).
