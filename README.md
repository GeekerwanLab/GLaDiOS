<h1 align="center">
  <img src="Docs/gladios.png" width="68" height="68" alt=""><br>
  GLaDiOS
</h1>

<p align="center">
  <strong>Play PC games on iPhone and iPad</strong><br>
  Download compatible Windows games from your Steam library and run them locally. Free and open source.
</p>

<p align="center">
  <img src="Docs/geekerwan.jpg" width="16" height="16" alt="" align="center">
  <sub>Made by Geekerwan with GPT and Gemini</sub>
</p>

<p align="center">
  <a href="README.zh-CN.md">简体中文</a> ·
  <a href="https://www.gladios.org/">Website</a> ·
  <strong><a href="https://www.gladios.org/#install">Install prompts</a></strong> ·
  <a href="https://www.gladios.org/#faq">FAQ</a>
</p>

## Install with an AI agent

The app requires iOS or iPadOS 18 or later. The built-in JIT helper requires 26 or later.

1. Connect your iPhone or iPad to a **Mac or Windows PC** over USB. Unlock it and tap **Trust**.
2. Open an AI agent with internet and local terminal access, such as Codex, Antigravity or Kimi Code.
3. **For a first install with a free Apple Account**, send the prompt below. The agent will verify the download and help you sign and install the app.

```text
Follow https://www.gladios.org/AGENTS.md to sign and install GLaDiOS.
Check for existing installations without making changes. If you find one,
stop and ask whether I want to update or renew. Do not uninstall it.
Keep my signing identity, games, saves, settings, pairing and permissions.
For a new install only, use my free Apple Account (Personal Team) and
download the latest stable release for this computer. Verify its SHA-256
and use the bundled tools. Request and keep Increased Memory Limit for
the main app at first signing. Keep both the JIT and Memory helpers.
Ask before registering devices, creating IDs or refreshing profiles.
I will sign in and approve system prompts locally. Verify both helpers
and runtime.memoryLimit=true on the startup receipt. Help me repair
missing entitlements. Never reduce permissions without my consent.
```

Using a developer account, updating or renewing? **[Copy the matching prompt on the website →](https://www.gladios.org/#install)**

Free accounts usually need renewal every 7 days. Before updating or renewing, back up your saves, quit games and let downloads and sync finish. Use the original account, signing tool, team and bundle ID.

Keep passwords, verification codes and pairing files on your device. Never send them to the agent.

### First launch

- **Check the installation.** Open **Settings › About GLaDiOS › Installation Check**. Verify both the JIT and Memory helpers and Increased Memory Limit. If the entitlement is missing, [copy the repair prompt](https://www.gladios.org/#memory).
- **[Pair your device and enable local JIT](https://www.gladios.org/#jit).** Once setup is complete, you can unplug and play. Downloads, ownership checks and cloud saves may still need internet access.

## Explore your Steam library

<p align="center">
  <img src="Docs/iphone.webp" width="520" alt="Illustration of a racing game with touch controls on an iPhone in landscape"><br>
  <sub>Illustration of the landscape touch controls</sub>
</p>

- **Find a game.** Search by name or Steam App ID, filter your library and manage downloads. Compatibility depends on the game version, device memory and graphics support. MacLab also has experimental support for [Apple silicon Mac games](Docs/Mac游戏.md).
- **Adjust graphics and controls.** Connect a controller or customize your touch layout. Compatible games can use MetalFX upscaling, frame generation, HDR and spatial audio.
- **[Set up touch controls](Docs/触控方案.md#touch-profiles).** Drag to select units in an RTS, move the camera in a CRPG or turn pages in a visual novel. Customize shortcuts and switch back to the controller from the floating bar.
- **[Manage game files](Docs/游戏文件.md).** Extract archives, import patches or mods and undo changes on your device.

## Contributing

[Development and performance](https://www.gladios.org/#develop) · [Performance diagnostics skill](https://www.gladios.org/#agent-skill) · [Build from source (中文)](Docs/Mac构建.md) · [Contributing guide](https://github.com/GeekerwanLab/.github/blob/main/CONTRIBUTING.md) · [Changelog](CHANGELOG.md)

Use [Issues in this repository](https://github.com/GeekerwanLab/GLaDiOS/issues) for game compatibility reports, app bugs and feature requests.

<details>
<summary>Source layout, dependencies and repositories</summary>

GLaDiOS (Games Launcher and Desktop games on iOS) keeps the app, build tools and deployment scripts in this repository. [GeekerwanLab](https://github.com/GeekerwanLab) maintains runtime components in separate forks pinned in [`deps.lock.json`](deps.lock.json). Work on App or Core requires no dependency checkouts.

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

</details>

<details>
<summary>Tests, builds and releases</summary>

### Host Unit Tests & Compliance Checks

Swift tests require full Xcode. The first command selects it even when `xcode-select` points to Command Line Tools.

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test -c release
python3 -B -m unittest discover -s Tests/Deployment -p 'test_*.py'
python3 -B scripts/sync.py --verify
```

### Building a Device / Universal IPA on macOS

Install full Xcode and the Metal Toolchain as described in the [macOS build guide (中文)](Docs/Mac构建.md). Choose an unused build number.

```sh
python3 -B Tools/Build/device.py --build dev01 --windows-kit
```

### Versioning & Releases

GLaDiOS tracks semantic versions (`MAJOR.MINOR.PATCH`) in [`VERSION`](VERSION). Leave the version unchanged in pull requests. Maintainers run these commands for planned releases after merging into `main`.

```sh
python3 -B scripts/release.py --show
python3 -B scripts/release.py --bump minor --dry-run   # preview next version & CHANGELOG entry
python3 -B scripts/release.py --bump minor --tag       # bump VERSION, update CHANGELOG.md & tag vX.Y.Z
git push origin main --follow-tags
```

GitHub Release Notes are automatically grouped by PR labels via [`.github/release.yml`](.github/release.yml).

</details>

<details>
<summary>Manual installation (optional)</summary>

Choose your platform in the [manual installation guide](https://www.gladios.org/#manual) to download and verify the package. Detailed guides in Chinese cover [macOS](Docs/部署.md), [Windows](Tools/Deploy/gladios-deploy/references/windows.md) and [local JIT troubleshooting](Tools/Deploy/gladios-deploy/references/jit.md).

</details>

## Provenance & Licensing

> Includes work from BCD by thebcd69 (https://github.com/thebcd69/bcd-games)

GLaDiOS is licensed under [GNU GPL v3.0](LICENSE). The [license directory](legal/README.md) includes [additional terms and exceptions](legal/LICENSE-EXCEPTION.md), the [BCD license](legal/LICENSE-BCD.md) and third-party licenses. See also the [modification log](MODIFICATIONS.md) and [third-party notices](THIRD-PARTY-NOTICES.md).

The optional [built-in JIT tunnel](Extensions/JITTunnel/) incorporates code from [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN) under the [SideStore Team / StosVPN license](Extensions/JITTunnel/LocalDevVPN-LICENSE.txt).
