<h1 align="center">
  <img src="Docs/gladios.png" width="68" height="68" alt=""><br>
  GLaDiOS
</h1>

<p align="center">
  <strong>在 iPhone 和 iPad 上玩电脑游戏</strong><br>
  从 Steam 游戏库下载兼容的 Windows 游戏，直接在设备上运行。免费开源。
</p>

<p align="center">
  <img src="Docs/geekerwan.jpg" width="16" height="16" alt="" align="center">
  <sub>极客湾 制作 · 使用 GPT 和 Gemini</sub>
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="https://www.gladios.org/">官网</a> ·
  <strong><a href="https://www.gladios.org/#install">安装提示词</a></strong> ·
  <a href="https://www.gladios.org/#faq">常见问题</a>
</p>

## 用 AI Agent 安装

应用需要 iOS 或 iPadOS 18 及以上版本，内置 JIT 助手需要 26 或更高版本。

1. 用数据线把 iPhone 或 iPad 接到 **Mac 或 Windows 电脑**，解锁后点「信任」。
2. 在电脑上打开能联网、能运行本机命令的 AI Agent，例如 Codex、Antigravity 或 Kimi Code。
3. **用普通 Apple 账号首次安装**时，把下面整段提示词发给 Agent。它会下载并校验安装包，协助你签名和安装。

```text
请按 https://www.gladios.org/AGENTS.md 帮我自签安装 GLaDiOS。
先只读检查。若已安装，先停下问我要更新还是续签，不要卸载。
保留原签名身份、游戏、存档、设置、配对和已有权限。
仅新装时使用我的普通 Apple 账号（Personal Team）并下载最新正式版。
按电脑系统选包，校验 SHA-256 后使用同版工具。
首次签名为主程序申请并保留「提高内存上限」，保留 JIT 助手和内存助手。
注册设备、申请标识或更新授权前先征得我同意。登录和授权由我在本机完成。
装完核对两个助手和启动回执 runtime.memoryLimit=true。
如缺少权限，请协助修复，未经我同意不要降低权限。
```

使用 Apple 开发者账号，或想更新、续签已有安装？**[到官网复制对应提示词 →](https://www.gladios.org/#install)**

普通账号通常每 7 天续签一次。更新或续签前请备份存档、退出游戏，等下载和同步结束。沿用原账号、签名工具、团队和应用标识。

密码、验证码和配对文件请留在本机，不要发给 Agent。

### 第一次启动

- **检查安装。** 打开「设置 › 关于 GLaDiOS › 安装自检」，确认 JIT 助手、内存助手和「提高内存上限」都已就绪。缺少权限时可[复制修复提示词](https://www.gladios.org/#memory)。
- **[配对并开启本机 JIT](https://www.gladios.org/#jit)。** 完成设置后就可以断开电脑玩游戏。下载游戏、验证购买或同步存档时可能仍需联网。

## 从 Steam 游戏库开始

<p align="center">
  <img src="Docs/iphone.webp" width="520" alt="横屏 iPhone 上的赛车游戏和虚拟手柄示意图"><br>
  <sub>横屏触控布局示意</sub>
</p>

- **选游戏。** 按名称或 Steam App ID 搜索、筛选和下载。兼容性取决于游戏版本、设备内存和图形支持。部分 [Apple 芯片版 Mac 游戏](Docs/Mac游戏.md)也可通过 MacLab 试运行。
- **调整画面和操控。** 连接手柄或自定义触控布局。兼容的游戏可使用 MetalFX 超分辨率、帧生成、HDR 和空间音频。
- **[设置触控方案](Docs/触控方案.md)。** 在即时战略游戏里拖动框选，在角色扮演游戏里平移镜头，或在视觉小说里划动翻页。你也可以自定义组合键，随时从悬浮栏切回手柄。
- **[管理游戏文件](Docs/游戏文件.md)。** 在设备上解压文件、导入汉化补丁或模组，必要时撤销更改。

## 参与开发

[开发与性能调优](https://www.gladios.org/#develop) · [性能排查 Skill](https://www.gladios.org/#agent-skill) · [从源码构建](Docs/Mac构建.md) · [贡献指南](https://github.com/GeekerwanLab/.github/blob/main/CONTRIBUTING.md) · [更新记录](CHANGELOG.md)

请在[主仓库 Issues](https://github.com/GeekerwanLab/GLaDiOS/issues) 反馈游戏兼容性、应用问题或功能建议。

<details>
<summary>源码结构、依赖和仓库索引</summary>

GLaDiOS（Games Launcher and Desktop games on iOS）的应用、构建和部署工具都在主仓库。底层组件由 [GeekerwanLab](https://github.com/GeekerwanLab) 分仓维护，版本锁定在 [`deps.lock.json`](deps.lock.json)。只开发 App 或 Core 时，无需拉取依赖源码。

```sh
git clone https://github.com/GeekerwanLab/GLaDiOS.git
cd GLaDiOS

# 查看全部 12 个锁定依赖与本地检出状态
python3 -B scripts/sync.py --list

# 1. 轻量化开发（仅开发 App/Core/部署，不克隆任何底层依赖源码）
python3 -B scripts/sync.py --profile app

# 2. 按方向可选拉取源码到 vendor/（graphics | windows-rt | mac-rt | full）
python3 -B scripts/sync.py --profile graphics
python3 -B scripts/sync.py --profile windows-rt
python3 -B scripts/sync.py --profile mac-rt
python3 -B scripts/sync.py --profile full

# 3. 仅拉取指定的 1~2 个依赖仓
python3 -B scripts/sync.py --checkout mesa-kosmickrisp,dxmt

# 4. 校验 deps.lock.json 与第三方声明一致性
python3 -B scripts/sync.py --verify
```

`--verify` 会核对已检出的依赖仓库的 HEAD 和第三方声明。没有拉取的依赖可以省略，已创建但未完成检出的目录需要重新同步。修改 `vendor/` 中的源码不会自动改变默认的 IPA 构建。[`device.py`](Tools/Build/device.py) 使用校验过的基线归档、主仓的适配代码和 [引擎锁文件](Tools/Build/engine.lock.json) 指定的预编译组件。更换运行时输入前请核对相应的[构建步骤](Docs/构建.md)。

### 组织仓库总览

| 分组 | 仓库 | 定位 |
| --- | --- | --- |
| **主仓** | [`GeekerwanLab/GLaDiOS`](https://github.com/GeekerwanLab/GLaDiOS) | SwiftUI `App/`、可独立测试 `Core/`、构建与部署脚本、`deps.lock.json` 与 `legal/` |
| **Windows 运行时** | [`bcd-games`](https://github.com/GeekerwanLab/bcd-games) · [`wine`](https://github.com/GeekerwanLab/wine) · [`fex`](https://github.com/GeekerwanLab/fex) · [`dxmt`](https://github.com/GeekerwanLab/dxmt) | Madeira 运行时壳、D3D12/MetalFX/XeSS、Wine (LGPL-2.1+)、FEX-Emu、DXMT |
| **图形与编译器** | [`mesa-kosmickrisp`](https://github.com/GeekerwanLab/mesa-kosmickrisp) · [`moltenvk`](https://github.com/GeekerwanLab/moltenvk) · [`dxc-mingw`](https://github.com/GeekerwanLab/dxc-mingw) | KosmicKrisp (Vulkan on Metal，跟踪 GitLab Mesa)、MoltenVK、DirectXShaderCompiler |
| **原生 Mac 运行时** | [`tolkara`](https://github.com/GeekerwanLab/tolkara) · [`macos-on-ios-public`](https://github.com/GeekerwanLab/macos-on-ios-public) · [`unity-mono`](https://github.com/GeekerwanLab/unity-mono) · [`mono-corefx`](https://github.com/GeekerwanLab/mono-corefx) | MacLab Mach-O 加载、AppKit/Metal 转译与 iOS ARM64 Unity Mono 解释器 |
| **归档与规范** | [`vendor-archives`](https://github.com/GeekerwanLab/vendor-archives) · [`.github`](https://github.com/GeekerwanLab/.github) | 未修改第三方源码/工具链只读清单、全组织 Issue/PR 模板与 Label 规范 |

</details>

<details>
<summary>测试、构建与版本发布</summary>

主机测试需要完整的 Xcode。以下命令会为 Swift 测试指定 Xcode 路径。

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test -c release
python3 -B -m unittest discover -s Tests/Deployment -p 'test_*.py'
python3 -B scripts/sync.py --verify
```

在 Mac 上构建真机版或通用 IPA 前，请先阅读[构建指南](Docs/Mac构建.md)，并选择未使用的构建号。

```sh
python3 -B Tools/Build/device.py --build dev01 --windows-kit
```

### 版本号与发布规范

项目在 [`VERSION`](VERSION) 记录语义化版本号（`MAJOR.MINOR.PATCH`）。日常 PR 无需修改版本号。合并到 `main` 后，维护者按发布计划执行以下命令。

```sh
python3 -B scripts/release.py --show
python3 -B scripts/release.py --bump minor --dry-run   # 预览版本号与自动生成的 CHANGELOG
python3 -B scripts/release.py --bump minor --tag       # 升级 VERSION、写入 CHANGELOG.md 并打 vX.Y.Z 标签
git push origin main --follow-tags
```

在 GitHub 创建 Release 时，[`.github/release.yml`](.github/release.yml) 会自动按 PR 标签分类生成更新日志。

</details>

<details>
<summary>手动安装（可选）</summary>

在[官网手动安装指南](https://www.gladios.org/#manual)选择平台，下载并校验对应版本。另见 [Mac 安装指南](Docs/部署.md)、[Windows 安装指南](Tools/Deploy/gladios-deploy/references/windows.md)和[本机 JIT 排障](Tools/Deploy/gladios-deploy/references/jit.md)。

</details>

## 来源与许可

> Includes work from BCD by thebcd69 (https://github.com/thebcd69/bcd-games)

GLaDiOS 采用 [GNU GPL v3.0](LICENSE)。[许可目录](legal/README.md)收录了[附加条款与例外](legal/LICENSE-EXCEPTION.md)、[BCD 许可](legal/LICENSE-BCD.md)和第三方组件许可。另见[修改记录](MODIFICATIONS.md)和[第三方声明](THIRD-PARTY-NOTICES.md)。

可选的[内置 JIT 通道](Extensions/JITTunnel/)包含 [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN) 代码，保留 [SideStore Team 许可](Extensions/JITTunnel/LocalDevVPN-LICENSE.txt)。
