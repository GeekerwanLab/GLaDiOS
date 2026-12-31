<!-- SPDX-License-Identifier: GPL-3.0-only -->
<!-- Copyright (c) 2026 GeekerwanLab -->
<!-- Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md. -->

# 《皇牌空战 8》高地址兼容性复测 | ACE COMBAT 8 high-address checks

## 依赖与范围 | Dependency and scope

[bcd-games #52](https://github.com/GeekerwanLab/bcd-games/pull/52) 提供映射、异常处理和原生测试。主仓从 [bcd-1023-gladios04](https://github.com/GeekerwanLab/bcd-games/releases/tag/bcd-1023-gladios04) 的累计增量还原这组改动。构建先核对锁文件、发布清单和 27 个路径的输入及输出，再从还原源码编译两个 Wine 单元。更新依赖时按[发布校验步骤](RDR2.md)同时验证 DXMT。

[bcd-games #52](https://github.com/GeekerwanLab/bcd-games/pull/52) provides the mapping, fault handlers and native tests. GLaDiOS restores them from the cumulative delta in [bcd-1023-gladios04](https://github.com/GeekerwanLab/bcd-games/releases/tag/bcd-1023-gladios04). The build verifies the lock, release manifest and the inputs and outputs of all 27 paths before compiling the two Wine units. Follow the [release checks](RDR2.md) to verify DXMT alongside any dependency update.

### 工作原理 | How it works

《皇牌空战 8》的启动器请求固定的 4 KiB 缓冲区。首选地址是 `0x700100000000`，超过测试机的 512 GiB 进程虚拟地址上界。Wine 的普通分配失败后，依赖可以为此类请求保留 Windows 地址，并将数据存放在不可执行的宿主存储中。这不改变 iOS 给进程的虚拟地址上界或物理内存预算。

- 默认只为 Steam 应用 2288340 开启。单游戏选项 `env.MADEIRA_HIGH_VA_PAGES = 0` 可在重启后关闭。`1` 用于单独测试。
- 仅处理当前 x64 来宾进程的私有单页请求。保留地址须按 64 KiB 对齐，最多 32 页。按来宾进程和地址隔离访问，释放或进程退出后停止接受新访问。
- 高地址 Mach 处理根据出错线程确定归属。只有 SIMD 操作读取向量状态，加载结果写回失败时保留原 PC 和通用寄存器。跨页、权限不足、未知宽度和未支持的原子访问保留原异常。

The launcher requests a fixed 4 KiB buffer. Its first choice, `0x700100000000`, exceeds the test phone's 512 GiB process address ceiling. After a normal Wine allocation fails, the dependency can preserve the Windows address and store the bytes in non-executable host memory. The iOS address ceiling and physical memory budget remain unchanged.

- Enabled by default only for Steam app 2288340. To disable it on the next launch, set `env.MADEIRA_HIGH_VA_PAGES = 0` for that game. Use `1` for isolated tests.
- Only single private pages in the current x64 guest qualify. Reservations must be 64 KiB aligned. Up to 32 pages are keyed by guest process and address. Release or process exit stops new accesses.
- The Mach handler uses the faulting thread's owner. Only SIMD operations need vector state. Failed vector writeback preserves the program counter and general registers. Unsupported atomic operations, unknown widths, permission failures and cross-page accesses retain normal fault handling.

## 主机验证 | Host checks

按[构建说明](构建.md)还原源码，在 Apple 芯片 Mac 上从主仓根目录执行。组件检查要求两个 Wine 单元、三个头文件和主机测试齐全。只复测异常处理时可单独执行最后一条命令。

Restore the source using the [build guide](构建.md) and run these commands at the repository root on an Apple silicon Mac. The component suite requires both Wine units, all three headers and the host tests. Run the final command on its own for a focused fault-handler check.

```sh
native="$(cd "$T/src" && pwd -P)"
python3 -B scripts/sync.py --verify
python3 -B scripts/gen_notices.py --check
bash Tools/Build/check.sh "$native"
python3 -B Tests/Runtime/check_fault_state.py "$native" --require-high-va
```

依赖自带的测试覆盖页表、Wine API、ARM64 标量与向量访存。主仓还验证高地址处理和按需读取向量状态的低地址处理共存，并检查信号回退、跨进程拒绝和释放后访问。

The dependency tests cover page lifecycle, Wine APIs and native ARM64 scalar and vector transfers. The integration test exercises the high-page handler alongside lazy low-address vector state, including signal fallback, owner isolation and access after release.

## 真机复测 | On-device verification

以下实测来自 GLaDiOS 0.6.0 的较早原型，拆分后的 Mach 处理仍需真机复测。按正常 Steam 路径启动，分别记录这三步。

1. 高地址分配。检查 `[gva64] op=allocate` 的地址、长度和 `result=0`，随后检查访问的 `handled=1`。原生分配可能先记录 `[alloc-fail]`。一个候选成功后，游戏可能停止尝试其他地址。
2. 主程序。确认 `AceCombat8.exe` 加载和 D3D12 呈现。仅凭启动器返回码和宿主的 `launch-game-running=1` 无法判断。
3. 实际任务。分别记录标题、菜单、任务载入和可操控画面。按真实游戏进程测量帧率。片头、菜单与飞行应单独统计。

在 8 GiB 进程上限的 iPhone 上，映射修复后依次遇到 JIT 池不足、DLL 加载和共享页寄存器问题。进入菜单后，多次在战役入口看到 FManaTicker 读空指针。启用内置媒体组件后能进战役地图。把下列单游戏选项与游戏内的 LOW 预设、TSR 性能模式一起使用，实测到达海上救援和航母甲板「下机」提示。甲板处出现发热提示，尚未验证可操控飞行。后续运行仍出现过空指针读取和异常退出。多项设置同时变化，无法据此确认单项设置的效果。

保留原有设置和存档，下列值只用于复现。分段区实际大小随启动时地址布局变化。检查运行日志中的有效选项、内存助手和空闲存储。文件交换上限不等于物理内存，磁盘实际用量随运行而变。不要把这些值设成全局默认。

The device results below come from an earlier GLaDiOS 0.6.0 prototype. The separate Mach handler still needs a device retest. Launch through the normal Steam route and record three milestones.

1. Verify the address and length in `[gva64] op=allocate`, followed by `result=0` and accesses with `handled=1`. The native allocation can log `[alloc-fail]` first. A successful candidate can end the search.
2. Verify the child executable and D3D12 presentation. The launcher exit code and `launch-game-running=1` alone are inconclusive.
3. Record the title, menu, mission load and interactive gameplay separately. Measure performance in the actual game and distinguish flight from video or menu playback.

On an iPhone with an 8 GiB process limit the first subsequent problems involved JIT space, DLL loading and shared page register handling. Several campaign attempts reported null reads in FManaTicker. With the bundled media components enabled the game reached the campaign map. The options below together with the in-game LOW preset and TSR Performance reached the ocean rescue and the disembark prompt on the carrier. The heat warning appeared on deck. Flight control remains unverified. Later runs still showed null reads and abnormal exits. Several settings changed together, so these runs do not isolate their effects.

Preserve the player's settings and saves. Use these device-specific options only for per-game reproduction. Check effective values in the log, helper allocation and available storage. The actual split pool depends on address placement. A file-backed limit describes a storage budget, with actual disk use varying during play.

```ini
pool = 480
pool-above-window = 1
pool-low = 1
pool-low-margin = 16
pool-page-fit = 1
pool-split = 1
pool-split-retry = 1
pool-window-cut = 1
env.MADEIRA_X64_IMAGE_NOCOPY = 1
env.MADEIRA_OPTIN_DLLS = tbs,msmpeg2vdec,msauddecmft,mfplay,msvproc
env.MADEIRA_KUSER_KEEP_REGS = 1
env.MADEIRA_ANON_STORE_FLUSH = 1
d3d12-heap-va-align = 1
mempool-mb = 2048
env.MADEIRA_SWAP_COVERAGE = broad
env.MADEIRA_WG_64BIT = 1
env.MADEIRA_WG_VPROC = 1
swap-mb = 4096
swap-mode = 2
swap-min-mb = 1
env.MADEIRA_POOL_FEX = 2
swap-images = 1
```
