<h1 align="center">
  <img src="Docs/gladios.png" width="68" height="68" alt=""><br>
  GLaDiOS
</h1>

<p align="center">
  <strong>在 iPhone 和 iPad 上玩电脑游戏</strong><br>
  用 GLaDiOS 打开你的 Steam 游戏库，直接在本机运行兼容的 Windows 游戏。<br>
  Apple 芯片版 Mac 游戏也可以试试。
</p>

<p align="center">
  <img src="Docs/geekerwan.jpg" width="16" height="16" alt="" align="center">
  <sub>极客湾 制作 · 使用 GPT 和 Gemini</sub>
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="https://www.gladios.org/">官网</a> ·
  <strong><a href="https://www.gladios.org/#install">安装提示词</a></strong> ·
  <a href="https://www.gladios.org/#faq">常见问题</a> ·
  <a href="https://www.gladios.org/#agent-skill">Agent 调优 Skill</a> ·
  <a href="CHANGELOG.md">修改记录</a>
</p>

---

## 下载与安装

### 用 AI Agent 安装（推荐）

应用需要 iOS 或 iPadOS 18 及以上版本，内置 JIT 助手需要 26 或更高版本。

1. 用数据线把 iPhone 或 iPad 接到 **Mac 或 Windows 电脑**，解锁后点「信任」。
2. 在电脑上打开能联网、能运行本机命令的 AI Agent，例如 Codex、Antigravity 或 Kimi Code。
3. 使用**普通 Apple 账号**时，把下面整段提示词发给 Agent。它会下载并校验安装包，协助你签名和安装。

```text
请按 https://www.gladios.org/AGENTS.md 帮我自签并安装或更新最新版 GLaDiOS。
先检查是否已有 GLaDiOS，包括旧版安装。
自动判断电脑系统是 macOS 还是 Windows，
下载对应的安装包并严格校验 SHA-256。
新装请用我的普通 Apple 账号（标准免费账号，Personal Team）。
更新或续签沿用原签名工具、团队和应用标识，
先核实备份和游戏退出状态，不要卸载。
首次签名为主程序申请并保留「提高内存上限」。
保留 JIT 助手、内存助手、游戏、存档、设置、配对和已有权限。
注册设备、申请标识或更新授权前请先征得我同意。
登录、钥匙串授权和设备信任由我在本机完成。
装完核对两个助手和启动回执 runtime.memoryLimit=true。
未授权请协助修复，未经我同意不要降低权限。
```

使用 Apple 开发者账号，或想更新、续签已有安装？**[到官网复制对应提示词 →](https://www.gladios.org/#install)**

密码、验证码和配对文件请留在本机，不要发给 Agent。装好后可按需[设置 JIT](https://www.gladios.org/#jit) 或[修复内存权限](https://www.gladios.org/#memory)。

### 手动下载安装

从 [Releases](https://github.com/GeekerwanLab/GLaDiOS/releases) 获取通用 IPA（Mac 选 `*.ipa`，Windows 选 `*.Windows.zip`）并用同版 `SHA256SUMS` 校验，再通过本仓库自带的 [`gladios-deploy`](Tools/Deploy/gladios-deploy/SKILL.md) 技能或手动流程完成自签与安装：

| 平台与账号 | 入口 |
| --- | --- |
| **Windows · 普通 Apple 账号** | 解压 `*.Windows.zip` 后打开 `1-Start-Here.Windows.html` 或使用 [通用离线助手](Tools/Deploy/gladios-deploy/Windows.html)，首次签名即申请「提高内存上限」 |
| **Windows x64 · 开发者证书** | 参考 [Windows 部署指南](Tools/Deploy/gladios-deploy/references/windows.md)，使用当前用户证书库与描述文件签名 |
| **macOS · 完整 Xcode** | 参考 [安装与设备适配](Docs/部署.md)，自动匹配团队、描述文件与真机 |
| **仅排查本机 JIT / VPN / 配对** | 直接查阅 [本机 JIT 设置与排障](Tools/Deploy/gladios-deploy/references/jit.md) |

个人重签包仅供本机使用。账号登录、二次验证、钥匙串确认与配对资料始终留在用户本机。装完后请在「设置 › 支持 › 关于 GLaDiOS › 安装自检」核对扩展与 `memoryLimit=true`。

- **[设置触控方案](Docs/触控方案.md)。** 11 套预设覆盖框选、拖动出牌、平移地图、逐格解谜和连续走位等操作。可以复制到「自定义」，为每款游戏单独调整手势、组合键和灵敏度，在试手区验证，随时从悬浮栏切回手柄。

---

## 多仓库架构与可选拉取

GLaDiOS 采用 **主仓 + 独立依赖 Fork 仓** 架构，所有外部引用的源码修改均在 [`GeekerwanLab`](https://github.com/GeekerwanLab) 组织内的独立仓库维护，由主仓 [`deps.lock.json`](deps.lock.json) 统一锁定版本，新用户克隆主仓后可按需选择性拉取：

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

---

## 参与开发与验证

`swift test` 需要完整 Xcode（若系统默认指向 Command Line Tools，请加上 `DEVELOPER_DIR`）：

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test -c release
python3 -B -m unittest discover -s Tests/Deployment -p 'test_*.py'
python3 -B scripts/sync.py --verify
```

在 Mac 上构建真机版 / 通用 IPA（详见 [新 Mac 构建指南](Docs/Mac构建.md)）：

```sh
python3 -B Tools/Build/device.py --build dev01 --windows-kit
```

---

## 版本号与发布规范

本项目采用 **语义化版本号（SemVer `MAJOR.MINOR.PATCH`）**，统一记录在根目录 [`VERSION`](VERSION)。**日常 PR 无需修改版本号**；当一个或多个 PR 合并至 `main` 并计划发版时，由维护者手动执行：

```sh
python3 -B scripts/release.py --show
python3 -B scripts/release.py --bump minor --dry-run   # 预览版本号与自动生成的 CHANGELOG
python3 -B scripts/release.py --bump minor --tag       # 升级 VERSION、写入 CHANGELOG.md 并打 vX.Y.Z 标签
git push origin main --follow-tags
```

在 GitHub 创建 Release 时，[`.github/release.yml`](.github/release.yml) 会自动按 PR 标签分类生成更新日志。

---

## 来源与许可

> Includes work from BCD by thebcd69 (https://github.com/thebcd69/bcd-games)

本项目采用 **GNU GPL v3.0** 开源（见根目录 [`LICENSE`](LICENSE)），附加条款、链接例外与全部第三方组件许可证统一归档于 [`legal/`](legal/README.md)：

- 主许可证：[GNU GPL v3.0 (`LICENSE`)](LICENSE)
- 附加条款与例外：[`legal/LICENSE-EXCEPTION.md`](legal/LICENSE-EXCEPTION.md) · [`legal/LICENSE-BCD.md`](legal/LICENSE-BCD.md)
- 修改记录与第三方声明：[`MODIFICATIONS.md`](MODIFICATIONS.md) · [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md)
- 可选内置 JIT 通道（[`Extensions/JITTunnel/`](Extensions/JITTunnel/)）含 [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN) 代码，完整保留 [SideStore Team 许可](Extensions/JITTunnel/LocalDevVPN-LICENSE.txt)。
