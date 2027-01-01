<!-- SPDX-License-Identifier: GPL-3.0-only -->
<!-- Copyright (c) 2026 GeekerwanLab. Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md. -->

# Steam 版《荒野大镖客 2》· Steam RDR2

[主仓 #127](https://github.com/GeekerwanLab/GLaDiOS/pull/127) 跟踪 iPhone 15 Pro Max 上的启动、内存和渲染问题。**只有两个依赖同时锁定并完成实物验收后，才能把新包当作 rdrfix4 的后继版本。** 仅有服务测试通过或更新提交号都不足以交付。

[Main PR #127](https://github.com/GeekerwanLab/GLaDiOS/pull/127) tracks startup, memory and presentation on iPhone 15 Pro Max. **Verify both pinned releases and the actual package before treating a new build as a successor to rdrfix4.** A service test or two updated commit IDs alone cannot establish this.

## 运行范围 · Scope

| 交付 / Delivery | 行为 / Behavior |
| --- | --- |
| [bcd-games #48](https://github.com/GeekerwanLab/bcd-games/pull/48) | Steam Dock 1174180 的指定服务继承宿主核心数和处理器能力，保留已有值。The selected service inherits only missing host settings. |
| [bcd-games #49](https://github.com/GeekerwanLab/bcd-games/pull/49) | 已开启镜像回收时利用空闲表剩余容量。Use spare entries when recycling JIT images. |
| [bcd-games #50](https://github.com/GeekerwanLab/bcd-games/pull/50) | 转译器选择与复位、失败交换区隔离、精简反提交诊断、D3D12 纹理堆回收、回放计时及 Steam 提示。Select and reset translators, quarantine failed swap returns, sample decommits, track retiring heaps, time replay and refine Steam hints. |
| [DXMT #3](https://github.com/GeekerwanLab/dxmt/pull/3) 与 / and #50 | 按进程余量调节资源回收。HUD 和跟踪记录可过滤隐藏窗口，保留原始呈现与暂停计数。Scale resource reclamation with headroom. Filter hidden frames from HUD and traces while preserving raw presents and pause accounting. |
| 主仓 / App | 逐次启动生成临时配置，分块释放日志扫描的临时对象，校验并重编依赖。Apply settings per session, release temporary objects per log chunk and verify the rebuilt components. |

普通构建保留默认优化版 FEX。在配套依赖就绪后，构建工具从[公开的 1023 清单](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/tree/8d3687360b9be21bacbf3a4d67540bf1d2c14d27/GLaDiOS/1023)读取经过校验的补丁，用原工具链重编第二套 DLL。仅 Steam Dock 的 1174180 游戏启动选用第二套。安装器和其他游戏继续使用默认路径。需要对照时可在游戏配置写入 `rdr2-fex = 0`，删除该行恢复自动选择。只加 `--no-fex-lto` 撤销 WoW64 链接优化时，仍会打包并选择这套专用模块。验收回退包时也要给 `verify_rdr2.py` 加 `--no-fex-lto`。显式指定 `--fex-lto`、其他转译器试验或模板时不额外打包。

A normal paired build keeps the optimized FEX modules. The build reads only verified inputs from the [public 1023 manifest](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/tree/8d3687360b9be21bacbf3a4d67540bf1d2c14d27/GLaDiOS/1023) and recompiles a second set. Only Steam Dock game 1174180 selects it. Installers and other games retain the normal route. Set `rdr2-fex = 0` in this game's config to compare with the default and remove the line to restore automatic selection. The `--no-fex-lto` rollback retains the secondary set. Pass the same flag to `verify_rdr2.py` when checking that package. The explicit `--fex-lto` trial, other translator trials and template builds omit the secondary set.

### 停在 Wine 桌面 · Stuck on the Wine desktop

如果日志中反复出现 `SocialClubHelper.exe`，始终没有启动 `RDR2.exe`，先查找 `[sc-cef] layout 2`。若同时出现 `[0x7000000000,+4GB) is not free`，说明游戏库加载期间已有映射占用了 Social Club 需要的地址。在同时安装 Steam 版《影之刃零》的设备上可以复现。

检测到 Steam 的 `appmanifest_1174180.acf` 或 GTA V 增强版的 `appmanifest_3240220.acf` 时，App 在载入游戏库前尝试预留这段 4 GiB 虚拟地址。预留页不可访问，也不覆盖现有映射。启动配置选用布局 2 时，日志会显示 `adopted early libcef hold`。其他布局会在 JIT 分配前归还这段地址。无需改动全局配置或删除其他游戏。

复测时从完全退出的 App 开始，先等待游戏库封面载入，再从游戏详情页启动。确认日志里出现 `RDR2.exe`。如果游戏提示未通过最低内存检查，选择“确定”继续。

在主菜单的“故事”页按回车。若屏幕键盘的回车没有反应，确认游戏窗口在前台，再试试 GLaDiOS 游戏菜单里的“快捷键栏 → 回车”。等到任务提示或已保存的场景出现，按 Esc 检查暂停菜单，再从游戏里正常退出，确认返回游戏库。启动测试和实际游玩帧率应分别记录。

如果确认警告后游戏直接退出，请核对显示模式。Wine 和 DXMT 按桌面总像素数过滤可选模式，1160×536 的列表会漏掉游戏使用的 960×720。Steam 版启用 `env.DXMT_WSI_MODE_TABLE = 1` 时，只有在默认列表缺少这个模式、扩大像素上限能补回它的情况下，启动器才会在本次游戏的临时配置中加入 `env.MADEIRA_EXTENDED_MODES = 1`。桌面分辨率和游戏的 `system.xml` 保持原样。已有的显式设置优先，写入 `env.MADEIRA_EXTENDED_MODES = 0` 可关闭此项。

If `SocialClubHelper.exe` repeatedly starts without reaching `RDR2.exe`, look for `[sc-cef] layout 2` and `[0x7000000000,+4GB) is not free`. Library loading can occupy this range, including on devices with Steam's Phantom Blade Zero installed.

When the Steam manifest for RDR2 (1174180) or GTA V Enhanced (3240220) is present, the app tries to reserve the 4 GiB virtual range before library loading. The reservation is inaccessible and leaves existing mappings alone. Layout 2 logs `adopted early libcef hold` on handoff. Other layouts return the range before JIT allocation. No global changes or game removals are needed.

For a cold launch test, wait for library art to load, start the game from its detail page and check for `RDR2.exe`. Acknowledge the game's minimum RAM warning if shown.

Press Enter on the Story tab. If the on-screen keyboard misses the press, bring the game window to the front and try Key bar → Enter in the GLaDiOS in-game menu. Wait for the first objective or a saved scene, check that Esc opens the pause menu, then quit from the game and verify the library returns. Record gameplay frame rates separately from startup results.

If the game exits just after that warning, check the display modes. Wine and DXMT filter by total desktop pixels, so the 1160×536 list omits the game's 960×720 mode. For Steam profiles with `env.DXMT_WSI_MODE_TABLE = 1`, the launcher adds `env.MADEIRA_EXTENDED_MODES = 1` to the session only when the extended list can restore that missing mode. The desktop size and the game's `system.xml` stay unchanged. Explicit settings take precedence. Set `env.MADEIRA_EXTENDED_MODES = 0` to opt out.

### 8 GB 设备 · 8 GB devices

仅在设备报告 7 至不足 9 GiB 物理内存、命中未编辑的 Steam v17 推荐文件、没有冲突的启动或全局设置时，标准配套构建将以下八项写入临时配置。已有游戏文件、用户设置和已签名的推荐列表保持原样。全局文件无法读取、包含空字节或超过 65,535 字节时跳过预设。显式空值也会阻止预设。编辑过的配置可按需手动选择。交换门槛下降不会扩大系统授予的内存上限。

The standard paired build applies eight temporary settings when the device reports at least 7 and less than 9 GiB of physical memory, the Steam v17 profile is unedited and no conflicting launch or global setting is present. Saved profiles, in-game files and the signed recommendation list are untouched. The preset also skips unreadable global files, embedded NULs, files larger than 65,535 bytes and explicit empty values for the affected keys. Players with custom profiles can select values individually. A lower swap threshold leaves the OS memory limit unchanged.

```ini
env.MADEIRA_POOL_HEAD_RESERVE_MB = 192
env.MADEIRA_BG_QOS_DELAY_S = 60
swap-min-mb = 2
swap-images = 1
adaptive-gpu-pressure = 1
rdr2-visible-frames = 1
env.MADEIRA_ARENA_GUARD = 1
env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT = 1
```

保留 v17 原有的镜像回收、8,192 MiB 交换上限和 30 FPS 选项。分池预算、最小化焦点恢复、扩大纹理堆、AIR 索引和回放分项计时维持可选。原评估在游戏中手动选择 D3D12、960×720、3/4 渲染比例、低纹理和低阴影。更改 HUD 采样口径不能用来证明帧率提升。

The external profile retains image recycling, the 8,192 MiB swap cap and the 30 FPS option. Split-pool budgeting, minimize recovery, larger texture heaps, AIR indexing and detailed replay timing remain opt-in. To reproduce the original benchmark, select D3D12, 960×720, 3/4 resolution scale, low textures and low shadows in the game. Filtering HUD samples cannot establish an FPS improvement.

## 依赖发布后的接入 · Integration after dependency releases

首次下载两仓的 8 个小附件时，如果直连失败，构建会通过 GitHub 公开发行接口重试，无需登录。来自两个入口的文件都要匹配锁定的 SHA-256。若缓存摘要不符，先核实来源，换用空缓存目录重试。离线模式不发起请求。

If a direct transfer fails, the build can retry these eight small files through the public GitHub Releases API without signing in. Both routes enforce the pinned SHA-256. If a cached file differs, check its source and retry with an empty cache. Offline mode makes no requests.

1. 先在依赖仓复审并合入。用实际发布提交导出增量。两个发布目录分别包含已复核的预编译件、`rdr2-runtime.diff`、`rdr2-runtime.json` 和 `SHA256SUMS`。DXMT 还包含 `dynamic-reuse.diff`、`dynamic-reuse.json` 和 `dxmt-pe-1023.zip`。主仓不保存临时补丁。
2. 逐仓核对标签指向的实际提交、下载的发布文件及摘要。将文件放到 `$ASSETS/bcd-games` 与 `$ASSETS/dxmt`。在主仓接入 PR 中生成候选，审查差异后再替换锁。将锁和自动生成的声明一并单独提交，关联对应的依赖 PR 和发行页。
3. 标准构建在还原后核对 36 个 BCD 路径、2 个 WineMetal 路径和 9 个 [DXMT 动态缓冲区复用](DXMT动态缓冲复用.md)路径。BCD 清单包含 [#51](https://github.com/GeekerwanLab/bcd-games/pull/51) 的信号处理源文件和匿名写入测试，[#52](https://github.com/GeekerwanLab/bcd-games/pull/52) 的[高地址处理和主机测试](HighVA.md)，以及 [#53](https://github.com/GeekerwanLab/bcd-games/pull/53) 的 Rockstar 服务、Social Club 代码池策略和相关测试。构建会重编 Wine 的 loader、process、virtual、signal_arm64，重编 WineMetal、呈现器、D3D11 和 D3D12。检查实际对象和最终安装包。这里没有替换缓存引擎或引入两仓全部历史改动。

1. Review and merge the dependency PRs first. Export from the actual release commits. Each release must include its verified prebuilt files, `rdr2-runtime.diff`, `rdr2-runtime.json` and `SHA256SUMS`. DXMT also supplies `dynamic-reuse.diff`, `dynamic-reuse.json` and `dxmt-pe-1023.zip`. Keep deltas in the dependency releases.
2. Verify each release tag, commit and downloaded asset. Place the downloaded files in `$ASSETS/bcd-games` and `$ASSETS/dxmt`. Generate and review the candidate in the main integration PR. Commit the lock and generated notices together in a separate commit. Link the dependency PRs and releases.
3. The default build checks 36 BCD paths, two WineMetal paths and nine DXMT buffer reuse paths after restoration. The BCD manifest includes the signal handler and anonymous store test from [#51](https://github.com/GeekerwanLab/bcd-games/pull/51), the [high-address handlers and host tests](HighVA.md) from [#52](https://github.com/GeekerwanLab/bcd-games/pull/52), and the Rockstar service, Social Club code-buffer policy and tests from [#53](https://github.com/GeekerwanLab/bcd-games/pull/53). The build recompiles Wine loader, process, virtual, signal_arm64, WineMetal, the presenter, D3D11 and D3D12. Check the archive objects and final IPA. The engine cache stays unchanged. Each delta covers only the reviewed paths.

```sh
python3 -B Tools/Build/pin_rdr2.py "$ASSETS" \
  --bcd "$BCD_TAG" "$BCD_COMMIT" --dxmt "$DXMT_TAG" "$DXMT_COMMIT" \
  --output "$T/deps.candidate.json"
diff -u deps.lock.json "$T/deps.candidate.json"
```

审完候选后，在接入分支执行以下命令。构建号和输出目录要未使用过。首次获取依赖后可以离线复验。请按[新 Mac 构建指南](Mac构建.md)准备工具链。

After review, run these commands on the integration branch. Use a fresh build identifier and output directory. The verification step can run offline after the initial fetch. See the [Mac build guide](Mac构建.md) for prerequisites.

```sh
cp "$T/deps.candidate.json" deps.lock.json
python3 -B scripts/gen_notices.py --write
python3 -B scripts/gen_notices.py --check
python3 -B scripts/sync.py --verify
python3 -B Tools/Build/device.py --build rdrcheck1 --windows-kit --out "$T/check"
python3 -B Tools/Build/verify_rdr2.py "$T/check/GLaDiOS-1023-rdrcheck1.ipa" --offline
```

### 复验 · Acceptance

- 运行[服务回归](构建.md)和两个依赖 PR 的配套测试。在同一个锁定分支还原后运行 `bash Tools/Build/check.sh "$T/src"`。核对新包的两套转译器、主机服务、镜像回收和 D3D12 标记。不能用旧缓存中的 `process.o` 代替新对象。
- 在原 8 GB 手机核实内存授权、两项助手及 JIT。分别检查中英文首次选择、手动切换、重启和布局。对照 Steam 登录、Rockstar 服务握手、进程创建、最低内存提示、首次可见帧、五段评估和退出回库。保留玩家对云存档的选择。记录每轮内存余量、退出码和评估完成情况，区分启动失败、渲染中断和完整成绩。再启动其他游戏，检查链接和会话环境已恢复。
- Run the [service regression](构建.md) and both dependency test sets. Run `bash Tools/Build/check.sh "$T/src"` against a restored tree from the same lock branch. Verify both translator sets, the service, image recycling and D3D12 in the built IPA. Confirm that the new `process.o` replaced the cache member.
- On the original 8 GB phone, verify the memory entitlement, both helpers and JIT. Check automatic and manual language selection, persistence and layout in both languages. Follow Steam login, Rockstar handshake, game creation, any low-memory prompt, first visible frame, the five benchmark segments and return to the library. Preserve the player's cloud choice. Record headroom, exit codes and completion separately for launch failures, interrupted runs and complete results. Launch another title to verify module and environment cleanup.
