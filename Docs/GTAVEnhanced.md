<!-- SPDX-License-Identifier: GPL-3.0-only -->
<!-- Copyright (c) 2026 GeekerwanLab. Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md. -->

# Steam 版 GTA V 增强版 · Steam GTA V Enhanced

本页适用于从 GLaDiOS 游戏库启动的 Steam 版增强版（3240220）。传承版（271590）、安装器和其他商店的启动路径不在本次验证范围。请使用正常的 Steam 和 Rockstar 登录，保留原来的单游戏配置。

This check covers Steam GTA V Enhanced (3240220) launched from the GLaDiOS library. Legacy (271590), installers and other stores are outside its scope. Use the normal Steam and Rockstar sign-in flow and retain the per-game profile.

## 分段检查 · Identify the failing stage

| 现象 | 核对方法 |
| --- | --- |
| 进入启动器前停止 | 布局 2 下查找 `adopted early libcef hold` 或地址冲突记录。与[荒野大镖客 2](RDR2.md)共用一段 4 GiB 虚拟地址预留。只预留地址，不占用等量物理内存。 |
| 多次启动 RockstarService，报错 159 | 查找 `[fex-host]` 和 `steam=3240220`。默认模式 3 只补齐服务缺失的宿主核心数和 CPU 特性。记录中的 `added` 是位掩码，3 表示两项都补齐。继续检查是否成功启动 `GTA5_Enhanced.exe`。 |
| 已有游戏画面，初始化时出现错误 17 | 区分启动器和游戏各自的 Social Club 记录。检查游戏的页面加载是否超时，是否到达 `PAGE_READY` 和 `FINISHED`。当布局 2 和前台缓存策略均启用时，查找 `GTA V Enhanced CEF uses the code budget`。 |
| 登录或许可验证没有完成 | 单独检查登录与服务状态，记录发生阶段。不要用启动器的页面完成事件判断游戏初始化成功。 |

`SocialClubHelper.exe` 渲染游戏中的网页。该进程沿用池预算计算出的单块代码缓存上限，空间不足时可降回 16 MiB。它仍属于后台进程，不能提前占用为游戏保留的空闲块。其他后台程序保持 16 MiB 上限，无需关闭全局前台缓存策略或延长后台调度延时。

在 128 MiB 的程序窗口和默认低地址余量下，若只检测到下方 624 MiB、上方 608 MiB 的特定布局，且启动时已预留上方区间，分配器会优先使用上方的 608 MiB，给低地址的 C 区留下 496 MiB。此分支不会替换已有的双区方案。日志标记为 `608 MiB upper run`。

1. Check for an early libcef hold or an address collision before the launcher starts. Layout 2 can use the same 4 GiB virtual reservation as [RDR2](RDR2.md).
2. If the service retries with error 159, check `[fex-host]` for `steam=3240220`. Mode 3 supplies missing host core and CPU feature values. The `added` mask is 3 when both were missing. Verify that the launcher starts `GTA5_Enhanced.exe`.
3. If the game displays error 17, inspect the game's own Social Club page load for a timeout or a transition to `PAGE_READY` and `FINISHED`. The launcher records a separate page load earlier in the same session. Check sign-in and license validation failures independently.
4. With layout 2 and foreground budgeting enabled, look for `GTA V Enhanced CEF uses the code budget`. Only the Social Club browser can use the computed limit as a background helper. It can still fall back to 16 MiB and must observe the hold on freed game buffers. Other helpers keep their 16 MiB cap.

The `608 MiB upper run` message identifies a two-gap layout with the default low-address margin and a 128 MiB executable window. Using the existing upper reservation leaves 496 MiB of the lower 624 MiB for region C. An existing two-region selection takes precedence.

## 真机验收 · Device check

完全退出 GLaDiOS 后从游戏库启动。记录登录、启动游戏、游戏内页面就绪和故事模式就绪的时间。选择「故事」，确认序章或存档场景能响应暂停操作，再正常退出。复测时保留相同配置。分享结果前移除账号、设备标识和个人路径。

Start from a closed app and record sign-in, game launch, in-game page readiness and story readiness separately. Select Story, check that the prologue or a saved scene responds to Pause, then exit normally. Repeat with the same profile. Remove account details, device identifiers and personal paths before sharing results.

[主机回归和构建检查 · Host regression and build checks](构建.md)
