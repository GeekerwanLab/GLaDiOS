<!-- SPDX-License-Identifier: GPL-3.0-only -->
<!-- Copyright (c) 2027 GeekerwanLab. Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md. -->

# Steam 版《地平线：零之曙光 重制版》· Horizon Zero Dawn Remastered on Steam

实测对象为 Steam 2561580（`v1.5.89.0`），通过 Steam 从 GLaDiOS 游戏库在 iPhone 15 Pro Max（`iPhone16,2`）启动。下列临时默认值仅在 `iPhone16,2` 且 Steam 会话与游戏编号精确匹配时生效，不影响 2020 年原版（1151640）、安装程序、外部启动器或其他机型。

These settings target Steam app 2561580 (`v1.5.89.0`) launched from the GLaDiOS library on iPhone 15 Pro Max (`iPhone16,2`). Selection requires both the tested phone model and a matching Steam session. The 2020 Complete Edition (1151640), installers, external launchers, and other hardware keep their own settings.

## 临时默认值 · Launch defaults

只有当前游戏、Steam 会话和设备型号同时匹配时才补充以下缺失项。保留启动参数、单游戏配置、全局配置及 `env.MADEIRA_ENV_LOCKED` 中的显式设置，不回写配置文件。所有默认项按原生 65,535 字节配置上限整体校验。

The launcher supplies missing keys only when the game, Steam session, and device match. Explicit launch, per-game, global, and `env.MADEIRA_ENV_LOCKED` settings take precedence, and profile files are never rewritten. The defaults are accepted or skipped atomically within the native 65,535-byte config limit.

| 参数 · Key | 默认值 · Value | 用途 · Purpose |
| --- | --- | --- |
| `env.MADEIRA_FEX_AVX` | `1` | 通过游戏启动时的 AVX / F16C 指令集检查。Satisfy the startup AVX / F16C capability check. |
| `env.MADEIRA_OPTIN_DLLS` | `tbs,ntdsapi` | 为 PlayStation PC SDK 运行库启用所需 DLL；已有显式值（含空值）时保留原值。Enable DLLs imported by the PlayStation PC SDK runtime; preserve any explicit list (including empty). |
| `pool`, `pool-above-window`, `pool-split`, `pool-page-fit`, `pool-low`, `pool-split-retry` | `544`, `1`, `1`, `1`, `0`, `1` | 将 544 MiB 主池分段放在镜像窗口上方并关闭额外低区，避免 8 GB 机型在 6 GiB 进程上限内因低区膨胀触发内存回收。Place the 544 MiB split pool above the window without the optional low region on 8 GB hardware. |
| `env.MADEIRA_X64_IMAGE_NOCOPY`, `env.MADEIRA_FREE_DELAY_MS` | `1`, `0` | 减少 64 位镜像拷贝并立即释放已回收映射。Avoid redundant x64 image copies and disable delayed-free accumulation. |
| `mip0-full`, `pso-lazy-libs`, `heap-backing` | `1`, `1`, `2` | 保留完整 mip 链，按需加载 3 万余个 PSO 的 Metal 库，避免 `0x44` 堆在首帧前一次性计入全部物理占用。Preserve full mip chains, defer reloadable PSO libraries across 30k+ pipelines, and avoid upfront heap charging. |
| `vram-mb`, `vram-trim-mb`, `env.MADEIRA_DXGI_SRC`, `env.MADEIRA_DXGI_BUDGET_EVENTS` | `2048`, `2048`, `1`, `1` | 报告 2048 MiB 显存预算并开启 DXGI 预算变更通知。Report a 2048 MiB VRAM budget and deliver DXGI budget-change notifications. |
| `swap-mb`, `swap-mode`, `swap-min-mb`, `swap-images`, `default-buffer-swap`, `default-buffer-swap-mb`, `default-buffer-swap-max-mb`, `env.MADEIRA_SWAP_MIN_KB`, `env.MADEIRA_SWAP_RESERVE_MAX_MB` | `8192`, `2`, `1`, `1`, `1`, `16`, `0`, `64`, `9216` | 将大块保留区和 `DEFAULT` 缓冲区落盘且不设低上限（实测转移 1,200 MB `DEFAULT` 缓冲），保留任意显式 swap 策略。Back large reservations and DEFAULT buffers on disk without a low cap (offloaded 1,200 MB in testing); respect any explicit swap policy. |
| `async-submit`, `async-snap` | `1`, `1` | 异步提交 D3D12 命令队列并快照录制列表，解决跨队列 `Queue::Wait` 先于 `Queue::Signal` 导致的 5 秒超时死锁和开场动画卡死。Enqueue cross-queue `Queue::Wait` asynchronously to avoid the 5 s fence timeout deadlock during the opening cinematic. |
| `env.MADEIRA_FASTSYNC`, `env.MADEIRA_SRV_DIRECT`, `env.MADEIRA_THREAD_QOS` | `0`, `2`, `Background*=user-initiated` | 规避引擎等待队列竞争，降低后台线程抢占渲染线程的概率（若显式设置 `inproc-sync` 则保留）。Avoid wait-queue contention and background-thread preemption (skipped when `inproc-sync` is explicitly set). |
| `typed-view-align`, `typed-view-shadow`, `typed-view-rgb32`, `rp-carry` | `16`, `1`, `1`, `1` | 保持引擎类型化缓冲视图对齐和渲染通道续接。Maintain typed buffer view alignment and render-pass carry. |
| `low-graphics-tip`, `env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT` | `1`, `1` | 提示使用低画质预设，并在 Steam 确认关闭后结束 Dock 会话。Remind players to use the lowest graphics preset and finish the Dock session after clean Steam shutdown. |

## 一次性运行库与游戏内设置 · One-time runtime and in-game settings

- **PlayStation PC SDK 运行库**：实测 GLaDiOS 的 Steam 安装流程会跳过游戏自带的 `install_pspc_sdk_runtime.bat`（日志记录 `scripts=1 programs=0`），直接启动可能弹出 `E-002`。与[《剑星》说明](启动空间.md)相同，可在 Windows 桌面会话临时设置 `env.MADEIRA_MSIEXEC_DUAL_ARCH = 1`，以 `install_pspc_sdk_runtime.bat quiet` 安装随游戏提供的运行库（实测版本 `3.00.00.13`，两个 MSI 均返回 `0`），完成后移除临时桌面设置。启动默认项不会自动运行安装程序。
- **PlayStation PC SDK Runtime**: The Steam install flow skips the bundled `install_pspc_sdk_runtime.bat` (`scripts=1 programs=0`), which can trigger an `E-002` error on launch. Following the same steps documented for [Stellar Blade](启动空间.md), run `install_pspc_sdk_runtime.bat quiet` once in a Windows desktop session with temporary `env.MADEIRA_MSIEXEC_DUAL_ARCH = 1` (tested with bundled `3.00.00.13`, both MSIs returning `0`), then remove the temporary desktop override. Launch defaults do not run installers automatically.
- **游戏内画质预设**：在 8 GB 内存机型上，启动器实测配合了游戏内「极低（Very Low）」画质预设，并在游戏注册表中关闭 `IncreasedMemoryStreamingCache`（设为 `0`）。启动器不会自动改写游戏内画质设置或注册表。
- **In-game graphics preset**: On 8 GB hardware, testing used the in-game Very Low preset with `IncreasedMemoryStreamingCache` set to `0` in the Wine user registry. The launcher does not modify in-game graphics settings or registry entries.
- **磁盘空间**：`swap-mb = 8192` 配合文件支持存储（实测峰值 7,152 MB）需要充足的可用存储空间；同时不要在 8 GB 机型上启用 `mempool-mb`（`MemoryHost` 辅助进程会与主进程争用总物理内存）。
- **Storage and MemoryHost**: Disk-backed swap peaked at 7,152 MB during testing, so keep sufficient free storage. Do not enable `mempool-mb` on 8 GB hardware, as the `MemoryHost` extension competes with the main process for total physical RAM.

## 复测范围与已知限制 · Verification scope and known limitations

- **真机实测**：iPhone 15 Pro Max（`iPhone16,2`，iOS 27.2.1，8 GB RAM / 6,144 MiB 进程上限），在既有完整权限 GLaDiOS 0.7.1 宿主上使用上述配置项与已安装的 PlayStation PC SDK Runtime `3.00.00.13` 实测（窗口 1560 × 720）。连续运行约 30 分钟（`t+1808s`），完整通过启动标徽、全部开场命名仪式过场动画（此前会在 `Queue::Wait` 处卡死）、实时 3D 主菜单、新建游戏（中等难度）并进入「6 年后」母神之怀幼年埃洛伊片段。日志记录：共 36,158 次 `[xp]` 提交（1,738.8 秒，平均 20.79 FPS）、188,349 个 Metal 命令缓冲退休且 `0 ENDED IN ERROR`、505 批绘制 `0 skipped`、`0` 次 `Queue::Wait` 超时、`0` 次 `[freeze]` 停顿间隔、30,667 个 PSO 延迟释放库（2,544 次按需读回，`0` 次失败）、75 个 `DEFAULT` 缓冲落盘（1,200 MB）。
- **Real-device verification**: Tested on iPhone 15 Pro Max (`iPhone16,2`, iOS 27.2.1, 8 GB RAM / 6,144 MiB process limit) on the existing full-entitlement GLaDiOS 0.7.1 host at 1560 × 720 with PlayStation PC SDK Runtime `3.00.00.13` installed and the launch settings above. A continuous ~30-minute run (`t+1808s`) passed the opening logos, the entire naming-ceremony intro cinematic (previously deadlocked on `Queue::Wait`), the live 3D main menu, New Game creation (Normal difficulty), and the "6 Years Later" Mother's Embrace young-Aloy sequence. Telemetry recorded 36,158 `[xp]` presents across 1,738.8 s (20.79 FPS average), 188,349 retired Metal command buffers with `0 ENDED IN ERROR`, `0` skipped draws across 505 batches, `0` `Queue::Wait` timeouts, `0` `[freeze]` gaps, 30,667 lazily evicted PSO libraries (2,544 reloaded, `0` failed), and 75 file-backed `DEFAULT` buffers (1,200 MB).
- **已知限制**：约 30 分钟后在母神之怀向遗迹过渡阶段，进程峰值 `lifetimeMax` 达 5,938 MiB（低于 6,144 MiB 单进程上限），但整机 8 GB 物理内存因 `wired`（5,632 MiB）与压缩页压力触发系统 `vm-pageshortage` Jetsam 退出。8 GB 机型上进入遗迹后的可操作实玩、战斗、长时间游玩及菜单手动退出尚未完成验证。
- **Known limitations**: At ~30 minutes during the Mother's Embrace transition toward the ruins, `lifetimeMax` reached 5,938 MiB (still below the 6,144 MiB per-process limit), but system-wide 8 GB physical memory pressure (`wired` 5,632 MiB plus compressed pages) triggered an iOS `vm-pageshortage` Jetsam termination. Interactive ruins play, combat, sustained play, and manual in-game quit on 8 GB hardware remain to be verified.
- **构建与预览范围**：本变更仅更新 `Core/DeckPoolLayout.swift`、单元测试与文档，未重编或重签整包 IPA，未运行模拟器预览。
- **Build and preview scope**: This change updates `Core/DeckPoolLayout.swift`, unit tests, and documentation only; no full IPA rebuild/re-sign or simulator preview was performed.
