<!-- SPDX-License-Identifier: GPL-3.0-only -->
<!-- Copyright (c) 2026 GeekerwanLab. Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md. -->

# Steam 版《巫师 3》· The Witcher 3 on Steam

实测对象为 Steam 292030 的 DX12 版 5.02（Build 26940956）。游戏通过 Steam 从 GLaDiOS 游戏库启动。下列启动默认值以 Steam 游戏编号为条件。只测试过 DX12，未测试 DX11 或其他商店。

These settings target Steam app 292030 launched from the GLaDiOS library. Testing covered the DX12 renderer in 5.02 (build 26940956). Selection is by Steam app ID. DX11 and other stores remain untested.

## 临时默认值 · Launch defaults

只有当前游戏和 Steam 会话匹配时才补充以下缺失项。保留启动参数、单游戏配置和全局配置中的显式值，不回写文件。安装器不使用这组默认值。

The launcher supplies missing keys for a matching game and Steam session. Explicit launch, game and global values take precedence. The defaults do not rewrite profile files or apply during installation.

| 参数 · Key | 默认值 · Value | 用途 · Purpose |
| --- | --- | --- |
| `d3d12-binding-tier` | 3 | 让 DX12 初始化到首帧。Reach the first Present on the tested binding path. |
| `dxbc-static-planes` | 1 | 分开绑定静态索引的视频平面。Split constant-index video planes in a private copy of the SM5.1 shader. |
| `d3d12-defer-compute-wait` | 1 | 允许同一线程先提交信号。Defer a fresh compute fence wait until the next queue submission or signal. |
| `env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT` | 1 | Steam 确认结束后处理正常退出。Allow clean exit handling after Steam confirms shutdown. |

## 威伦实测用的附加设置 · Additional settings used in Velen

以下参数只在这台 iPhone 15 Pro Max 的单游戏配置上测试过。请先备份配置，逐项检查已有值。这些参数没有加入启动默认值。文件支持的内存可能超过 20 GiB，需留意存储空间。

These additional settings were tested in the per-game profile on one iPhone 15 Pro Max. Back up the profile and check for existing keys first. The launcher does not set these automatically. File-backed allocations exceeded 20 GiB in this run. Check available storage.

```ini
swap-mb = 3072
swap-mode = 2
swap-min-mb = 4
pool = 768
pool-above-window = 1
pool-split = 1
pool-split-retry = 1
pool-page-fit = 1
dxil-gs-object-library = 1
pool-window-cut = 1
dxil-tess-max-factor = 0
query-timestamps = 2
dxil-terrain-grid = 1
```

地形修正需要保留游戏的细分上限。在威伦村道使用低地形质量，观察脚下和木栏两侧的路面，再横移一小段检查缺口。将 `dxil-terrain-grid` 改为 0 后重启游戏可单独关闭修正。使用测试存档，游戏可能触发自动存档轮换。

Keep the game's tessellation limit for the opt-in terrain correction. On the Low terrain preset, check the road under the character and beyond the fence, then move sideways and compare. Set `dxil-terrain-grid` to 0 and relaunch to disable the correction. Use a test save because the game can rotate autosaves.

## 复测范围 · Verification scope

- iOS 27.2.1，GLaDiOS 0.7.1 正式版宿主配合重编译的单游戏图形模块和上述参数，输出 1160 × 536。验证了视频、主菜单、读入威伦存档、键盘移动、暂停和手动退出。实玩采样 125.092 秒提交 2,292 帧，平均 18.32 FPS，其中一次连续约 0.90 秒没有新帧。热状态升至 `serious`。未测试战斗或长时间游玩。
- The device ran the 0.7.1 release host on iOS 27.2.1 with the rebuilt per-game graphics module and the settings above. Video, the main menu, loading Velen, keyboard movement, pause and manual exit were exercised at 1160 × 536. The gameplay sample included standing and a short strafe. It measured 2,292 presents over 125.092 seconds (18.32 FPS), including a 0.90-second gap. Thermal state reached `serious`. Combat and sustained play remain untested.
- 正式版手动退出时仍可能将启动器较早的 `0xFFFFFFFF` 归给游戏。新判断已在主机上测试。只有进程记录完整、路径和交接时间匹配、游戏已出画且正常结束、Steam 确认正常关闭时才修正判定。
- The release host can report the launcher's earlier `0xFFFFFFFF` after a manual quit. The revised verdict was tested on the host. It requires a complete process table, matching paths and handoff timing, a rendered game with a clean exit, and confirmation of a clean Steam shutdown.
