<!-- SPDX-License-Identifier: GPL-3.0-only
Copyright (c) 2026 GeekerwanLab
Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md. -->

# DXMT 动态缓冲区复用

适用于 GLaDiOS 在 iOS 本地运行的 ARM64EC D3D11 模块。常规版和兼容版都从相同的 DXMT 源码构建。配置写入单个游戏的文件，修改后要完整退出并重新启动游戏。无需清空着色器缓存。

## 为什么把数量设为 4096 仍然会重复分配

每个 `DynamicBuffer` 维护自己的队列。一次完整更新可以为同一个逻辑缓冲区换一块底层存储，让 GPU 继续读之前的数据。队首的 `will_free_at` 不大于 `coherent_seq_id` 时，这块存储才可复用。GPU 还在读时，即使队列很长也可能要新建。

旧实现取出一个可用副本后，在同一次申请里立刻裁掉多余的已完成副本。数量设置只影响普通压力档，还受每实例容量限制。以每次 7 KiB、刚有 1,719 个副本完成为例，假定随后没有新的完成事件。

| 旧策略 | 取出第一个后最多保留 | 这批最多复用 |
| --- | ---: | ---: |
| 普通档，未指定数量 | 64 | 65 |
| 普通档，数量 4096，默认容量 4096 KiB | 585 | 586 |
| 警告档，数量 4096 | 8 | 9 |
| 严重或终止档 | 0 | 1 |

旧的 `regret` 只看裁剪后的**下一次**申请。如果先命中 8 次，再连续新建上千次，这个计数可以完全不变。

## 新策略

- 只处理标志恰好为 `GpuManaged`、逻辑长度在 1 至 65,536 字节的本地缓冲区。不同资源不共享对象。远程 Metal、32 位模块、纹理、私有存储和已有的页内子分配继续走原路径。
- 成功复用后，优先保留最近 9 个提交序号范围内已经完成的副本。一个过期队首不会让刚完成的一整批失效。队首获取和实际裁剪仍走原有栅栏判断，最后一个引用仍在实例锁与注册表锁外释放。
- 只对超过原有保留数的部分计费。单个模块的额外额度在普通档为 32 MiB，警告档为 24 MiB。每份按逻辑长度向上对齐到 256 字节，最少计 4 KiB。这个数限制额外保留量，无法代表进程物理内存、驱动驻留量或 GPU 在途内存。策略不预分配。大批次每消耗约四分之一剩余额度就归还一部分，少于 32 份时整批归还。
- 年龄在再次使用或回收时检查。普通档中一个完全停用的对象可能暂时占着额度，直到再次访问、被扫描或销毁。共享上限始终生效。
- 首次进入警告档、强制回收和严重或终止档保留原回收规则。持续警告时，例行轮询只保护近期确实命中过的资源。短暂的栅栏未完成不抹掉近期活动记录，轮询本身不能续期。默认每 60 次轮询计数检查一次，命令完成和 Present 边界都会增加这个计数。

## 高频常量缓冲区分段

这是可单独启用的第二步。每次更新一个常量缓冲区时，DXMT 先写入当前 Metal 缓冲区中还没有用过的区段。用完这些区段才需要从原队列取下一份，整个对象仍然要等 GPU 完成最后一次使用才能重新进入队首。不同 D3D11 资源始终独立。

```ini
env.DXMT_DYN_SLICES = 8
```

- 默认关闭。可选值为十进制 2 至 16，删除该行即可回退。关闭批量保留或设置数量上限为 0 时，分段也关闭。
- 仅在本地 ARM64EC 模块中处理 4 至 16 KiB、长度为 16 字节倍数的普通 `D3D11_USAGE_DEFAULT` 常量缓冲区。绑定类型必须只有 `D3D11_BIND_CONSTANT_BUFFER`，无杂项或 CPU 访问标志，原有存储标志必须恰为 `GpuManaged`。动态映射、顶点、索引、纹理和远程上传均保留原路径。
- 检测到同一资源缺少可用副本且队列仍有至少 16 个在途对象后才启用。每个区段按 256 字节对齐，每个对象最多 64 KiB。只对后续新建的对象分段。混合队列按分段后的大小计费，超出原限额的对象不扩大保留额度。终止档不新建多区段对象。较大的分配失败时，恢复原始描述符并按原大小重试一次。
- 以 7168 字节和 8 段为例，一个新对象有 57344 字节。警告档的 8 份常规保留折合 1 个对象，严重档仍为 0。分段只能减少分配次数，无法消除在途数据本身。合并可能提高单个资源的高水位。测试时需要同时对比进程内存和 GPU 时间。
- 延迟命令列表可以重复执行。列表仍持有当前对象时，即时更新必须换用另一份对象，避免多次执行时向同一个尾部区段写入数据。编码线程可能同时释放命令列表，因此即时路径通过原子标志检查归属。新对象的交接、入队和归还仍在资源锁内完成。

## 单变量对照与回退

推荐先保持现有配置，其他参数不变。未设置 `DXMT_DYN_KEEP` 时，普通档常规保留数仍为 64，活跃批次默认上限 4096。显式设置为 0 会关闭活跃批次保护。指定正数时用该数限制批次。常规保留仍沿用原来的 64 份下限。

未写 `DXMT_DYN_KEEP_KB` 时，原有 4096 KiB 默认值只约束普通档的常规保留，活跃批次另受共享额度约束。**显式写入**这个选项会同时限制活跃批次，即使写入的值是 4096。

同一构建回到旧策略，只需在单游戏配置写入一行并重新启动。

```ini
env.DXMT_DYN_BURST = 0
```

删除这行即可恢复自动策略。对比时保持数量、容量、分辨率、帧率上限、缓存状态和温控条件一致。建议按旧、新、新、旧顺序重复同一段游戏，记录帧时中位数和 P99、忙线程 CPU 时间、进程内存、GPU 时间以及有无画面错误。压力升档时单独报告。

### 如何读取分段计数

每次原有内存统计输出时，`[dyn-slices]` 会给出多区段对象创建次数 `pages`、非零区段写入次数 `subwrites`、降级次数 `fallback` 和四档压力轮询累计次数。一个轮询值可覆盖多次提交，不能当作帧数。使用同一进程、同一场景的起止差值。

分段会让物理 FIFO 请求变少。物理复用率仍按 `Δhit / (Δhit + Δfresh)` 计算。比较每帧新建量时，优先使用同一窗口内的新建差值和帧数。对全量改写负载，可以将 `Δsubwrites` 和物理请求数相加估计逻辑更新次数。部分更新或同一区段被多次写入时，这个和不等于重命名次数。

### 可选诊断

需要定位残余开销时，在两个对照组都打开以下设置。计时组都应关闭诊断。它只输出汇总统计，没有上传步骤。

```ini
env.DXMT_DYN_REUSE_TRACE = 1
```

`[dyn-reuse]` 约每 120 个完成序号输出一次累计值。按同一启动、相同 `tier` 和 `class` 的相邻记录做差。档位 0、1、2、3 依次为普通、警告、严重和终止。大小桶为不超过 4 KiB、4 至 16 KiB、16 至 64 KiB 的纯 `GpuManaged`，其余归到 `other`。

| 字段 | 读法 |
| --- | --- |
| `hit`、`empty`、`fenced` | 复用成功、队列为空、队首尚未完成。命中率为 Δhit 除以三项增量之和 |
| `drop_alloc`、`drop_poll`、`drop_forced` | 申请时裁剪、持续警告下的例行裁剪、强制或升档裁剪。若 `fenced` 大但回收很少，应查 GPU 进度与提交节奏 |
| `base_max`、`keep_max` | 该桶观察到的常规和实际保留上限峰值 |
| `ready_max`、`pending_max` | 取出副本后、执行裁剪前，已完成和在途副本数的各自峰值 |
| `reserved` | 打印时整个模块的额外额度占用，单位为字节，各行不可相加 |

峰值是进程启动以来的最大值，各字段峰值可能来自不同实例和不同时段。跨线程读取是一组近似快照。诊断关闭时无需逐次统计队列前缀。每次测量结束后删除诊断项。

## 主机验证

按[构建说明](构建.md)还原源码。将 `SRC` 设为还原后的根目录。若要比较两版源码，将 `BASE` 设为使用上一版 DXMT（`dxmt-0.80-gladios02`）且未应用复用改动的还原目录。以下命令从仓库根目录执行。完整检查使用物理路径，避免临时目录别名影响输入校验。

```sh
python3 -B Tests/Graphics/check_dynamic_reuse.py "$SRC" --gpu
python3 -B Tests/Graphics/check_dynamic_reuse.py "$SRC" --tsan
python3 -B Tests/Graphics/check_dynamic_reuse.py "$SRC" --benchmark upload --original "$BASE" --output results.csv
bash Tools/Build/check.sh "$(cd "$SRC" && pwd -P)"
```

测试直接编译还原后的 `dxmt_dynamic.cpp`、头文件、引用计数和统计结构。主机替代了设备、日志和资源包装。它覆盖命令列表归还、栅栏、预算争用、过期队首、主动回收、压力切换、并发注册与卸载。GPU 测试让三批 Metal 命令同时在途并校验每个回读字。显式传 `--tsan` 运行线程检查，包括命令列表释放和即时区段申请交错的 32 次测试，常规检查使用 ASan 和 UBSan。

基准默认交替执行 5 轮，每轮预热 6 次、计时 180 次。若未提供 `--original`，用同一个程序关闭新策略作对照。`cpu` 替代底层存储，`metal` 真正创建共享 Metal 缓冲区，`upload` 再写入每个缓冲区。每行计时仅包含主机上的分配、更新和回收循环。`mean_ms`、`p50_ms`、`p99_ms` 使用单调时钟，`mean_thread_ms` 统计执行循环的线程平均 CPU 时间，不包含其他线程和 GPU 时间。存活数与 Metal 分配量在每轮更新结束时采样，不包括轮内瞬时峰值。结果不可换算为 iPhone 游戏 FPS。

## 源码和发布校验

[dxmt #4](https://github.com/GeekerwanLab/dxmt/pull/4) 在依赖仓维护[复用策略](https://github.com/GeekerwanLab/dxmt/blob/c635ff9cfc5e0c853b37e9562a031b68b9022f5f/src/dxmt/DeckDynamicReuse.hpp)和 D3D11 实现。主仓通过 [deps.lock.json](../deps.lock.json) 锁定 [dxmt-0.80-gladios03](https://github.com/GeekerwanLab/dxmt/releases/tag/dxmt-0.80-gladios03)。[还原流程](../Tools/Build/rdr2_runtime.py)校验 `SHA256SUMS`、`dynamic-reuse.diff` 和 `dynamic-reuse.json`，确认基线及发布提交后，在还原目录的 `dxmt/` 下应用一次增量。应用前后逐一核对 9 个路径的 Git 对象标识，包括新增的策略头文件。

更新依赖时按[发布校验步骤](RDR2.md#依赖发布后的接入--integration-after-dependency-releases)核对所有附件。日常构建从已校验的源码重编 DLL。使用相同工具链时，可将 [media_bridge.py](../Tools/Build/media_bridge.py) 输出的 `verified.json` 与发布附件 `dxmt-pe-1023.zip` 内的同名清单比较，核对 6 个 DLL 的 SHA-256。

## D3D11 端到端验证

主机用例用替代对象检查队列，下面两个可选的 x64 Windows 程序还会经过游戏使用的 D3D11 入口、编码器和实际存储。使用项目锁定的 llvm-mingw 工具链，将其 bin 目录加入 PATH。在仓库根目录编译，产物保留在本机。

```sh
src=Tests/Graphics/DynamicReusePE
out=$(mktemp -d)
mkdir "$out/reuse" "$out/draw"
x86_64-w64-mingw32-clang -std=c11 -O2 -Wall -Wextra -Werror -mwindows -static -Wl,--no-insert-timestamp \
  -o "$out/reuse/ReuseProbe.exe" "$src/ReuseProbe.c" -ld3d11 -ldxguid -ldxgi -luser32
x86_64-w64-mingw32-clang -std=c11 -O2 -Wall -Wextra -Werror -mwindows -static -Wl,--no-insert-timestamp \
  -o "$out/draw/DrawProbe.exe" "$src/DrawProbe.c" -ld3dcompiler_47 -ld3d11 -ldxguid -ldxgi -luser32
```

在测试设备上分别从可写的独立目录启动，分辨率设为 960 × 540。每轮将各自的 `result.csv` 另存，程序遇到已有结果会退出。保持 `DXMT_DYN_KEEP=4096`，先设置 `DXMT_DYN_BURST=0`，再删除该项，最后加上 `DXMT_DYN_SLICES=8`，每次冷启动。在分段组确认日志的 `[dyn-slices]` 中 `pages` 和 `subwrites` 确实增长。

- [ReuseProbe.c](../Tests/Graphics/DynamicReusePE/ReuseProbe.c) 每批全量更新同一个 7168 字节常量缓冲区 64 至 4096 次。抽取 8 次拷贝，隔 1 或 3 帧逐字回读。最后分别检查重复执行延迟命令列表和紧随其后的即时更新。通过时最后两行依次为 `deferred,64,0` 和 `end,0,10240,0`。每组 128 批，比较时舍弃前 16 批。`wall_us` 包含生成数据、更新和提交拷贝所用的时间，不含 Present 或下一批前的回读等待。
- [DrawProbe.c](../Tests/Graphics/DynamicReusePE/DrawProbe.c) 将同一份常量缓冲区绑定给顶点和像素着色器，连续更新和绘制，中途不重新绑定。覆盖 4096、4112、7168、8192、8208 和 16384 字节，逐像素检查跨帧写入的首、中、尾部常量。通过时最后一行为 `end,0,110592,0`。
