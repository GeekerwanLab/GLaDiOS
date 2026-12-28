<!-- SPDX-License-Identifier: GPL-3.0-only
Copyright (c) 2026 GeekerwanLab
Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md. -->

# Metal 4（G11）研发验证报告

2026-12-27，基于上游主线 `origin/main`（`0f2dc618`，BCD 0.1.1023）与本地研究快照 G10（`0a58dbd`，重放于主线之上）。**所有实验开关严格保留全局默认关闭**：

- `mtl4-backend = 0`（全局 Metal 4 后端默认关闭）
- `mtl4-pega = 0`（PEGA 并发门控默认关闭；开启时的默认代价阈值校准为 `mtl4-pega-min-score = 128`）
- `m4-rp-carry = 0`（M4 跨列表 RenderPass 延展默认关闭）
- 未改动 `Tools/Build/engine.lock.json`、`deps.lock.json` 或 `VERSION`。

本文的 M3 指传统 `MTLCommandQueue`，M4 指 `MTL4CommandQueue`，与芯片代数无关。所有主机测试与基准均运行在 Apple M5 Max、macOS 27.2.1、Xcode 27.0 的原生离屏负载上，**不可直接外推为真实游戏帧率或真机 iPadOS 结论**。

---

## 1. 相对 G10 的核心改动（M1 / M2 / M3）

### M1 — 正确性、生命周期、并发与提交边界加固

- **PE 提交边界与生命周期**（[DeckM4Lifetime.h](../Runtime/Graphics/DeckM4Lifetime.h)、[OptD3D12Wave13.patch](../Runtime/Graphics/OptD3D12Wave13.patch)）：
  - 修复 `op 58` 部分提交（`ret == 0` 且 `out_completion_serial != 0`）、`op 62` 提交/取消歧义与 `mad_m4_publish` 失败后的错误重放或重复发信号风险；所有不可证明未提交的前缀一律转入队列隔离并保留在途资源，禁止整批重放。
  - 修复并发生产者 / 回收器 / 销毁（`mad_m4_begin`/`pin`/`old`/`abandon`/`publish`/`collect`/`drain`）在 TSan 下的锁序、可见性与超时隔离问题，补齐 `mad_m4_stop` 向 `Signal`、`Present`、`GetDeviceRemovedReason`、`ExecuteCommandLists` 的传播及 256 主机反馈环 / 128 PE 上限处理。
  - 加固时域缩放器历史切换（M4 ↔ M3 切换清空 `has_frame`、旧缩放器经 `mad_m4_old` 宽限期回收、OOM 不污染状态）与基准分割批次（`ideck_benchmark_boundary`）错误边界。
  - 消除无效准备浪费（前瞻 M3 边检查、预检拒绝统计与重试隔离）。
- **后端句柄表与同步加固**（[DeckMetal4Backend.h](../Runtime/Graphics/DeckMetal4Backend.h)、[OptMetal4UnixWave13.patch](../Runtime/Graphics/OptMetal4UnixWave13.patch)）：
  - 修复 `winemetal_unix.c` 队列句柄表查找与并发销毁之间的引用计数 UAF，用真实句柄表在 MRC+TSan 下通过压力验证（[DeckMetal4ConcurrencyTest.m](../Tests/Graphics/DeckMetal4ConcurrencyTest.m)）。
  - 解除 `deck_mtl4_acquire_slot` 等待 GPU 槽位时的互斥锁持有，防止队列销毁/查询互锁；收紧无条件屏障并完善 `op 62` 仅发信号（`SIGNAL_ONLY`）与 `op 63` 反馈排空 ABI。
- **反乐观基准框架**（[DeckMetal4Bench.m](../Tests/Graphics/DeckMetal4Bench.m)、[metal4_bench_runner.py](../Tests/Graphics/metal4_bench_runner.py)、[metal4_handoff.py](../Tests/Graphics/metal4_handoff.py)）：
  - 建立独立冷启动多进程（ABBA/BAAB 轮换）、保留首帧与慢尾帧、记录整进程墙钟、`init`/`drain`/`cpu_enc`/`gpu_ms`/`peak_rss_kb`/`loadavg` 及逐帧像素/缓冲区校验的基准框架。

### M2 — 兼容性补齐、热路径重构与 PEGA 门控

- **PEGA 并发门控（默认关闭）**（[OptD3D12Wave13.patch](../Runtime/Graphics/OptD3D12Wave13.patch)、[DeckMetal4Backend.h](../Runtime/Graphics/DeckMetal4Backend.h)、[DeckMetal4PegaProofTest.m](../Tests/Graphics/DeckMetal4PegaProofTest.m)）：
  - 在检测到其他队列持锁开放 M3 CB 时，允许受门控的 M4 批次通过专用 `m4_gate_event` + `op 62 SIGNAL_ONLY` 并发提交，同时保留严格 GPU 序与 CPU 超越保护；引入 $O(1)$ 命令列表工作量评分（`m4_work_score`），防止小批次因跨队列同步反而劣化墙钟。
- **兼容性扩展**（[OptD3D12Wave13.patch](../Runtime/Graphics/OptD3D12Wave13.patch)、[DeckMetal4Backend.h](../Runtime/Graphics/DeckMetal4Backend.h)、[DeckMetal4CompatTest.m](../Tests/Graphics/DeckMetal4CompatTest.m)）：
  - 支持 RenderPass `MC_DISCARD` 原地 `Store → DontCare` 优化（`exec_rp_late_store_mtl4`）。
  - 支持 Object / Mesh 着色器管线与绘制命令。
  - 支持 MetalFX 时域缩放 V2 子矩形偏移（`DECK_MTL4_FEAT_FX_SUBRECT_OFFSETS` / `fx_temporal_seg_v2`）。
- **后端热路径与受控屏障收窄**（[DeckMetal4Backend.h](../Runtime/Graphics/DeckMetal4Backend.h)）：
  - 2-way 2048 槽 `hcache`、直接 WMT 编码路径（`WMT_DIRECT=1`）以及基于资源写/读集合跟踪的受控拷贝屏障收窄（`BlitTrack`）。

### M3 — 硬件时间戳（N1）、热路径/冷启动优化、Mesh PSO 归档与完整 CI 接入

- **N1 `MTL4CounterHeap` 硬件时间戳（PE + 后端，零新 opcode）**（[OptD3D12Wave13.patch](../Runtime/Graphics/OptD3D12Wave13.patch)、[DeckMetal4Backend.h](../Runtime/Graphics/DeckMetal4Backend.h)）：
  - 锁定 ABI：`DeckMTL4Caps.timestamp_frequency_hz`（48B 静态断言）、`FEAT_COUNTER_HEAP_TS = 1u<<17`、段 `6u`（`WRITE_TIMESTAMP`，16B）与段 `7u`（`RESOLVE_TIMESTAMPS`，32B，`SCALE_NS = 1u`）、单批上限 64。
  - 后端使用 128 位防溢出 MSL 计算着色器（`deck_mtl4_ts_scale_ns`）按 1 GHz 纳秒刻度同 CB 原地缩放并透明恢复持久 `ct[0..1]` 绑定；规避 Apple Metal 4 `MTL4ComputeCommandEncoder` 连续时间戳静默丢写问题（改走 CB 级 `writeTimestampIntoHeap:atIndex:` 并正确维护跨段/跨批阶段屏障）。
  - PE 支持同批直写 `READBACK` 与 GPU-only `DEFAULT` 缓冲区、每查询堆共享 GPU `ts_buf`（经 `mad_mtl4_defer_free(..., 1)` 宽限期回收）、`count > 64` 全堆解析前自动冲刷在批写入、通过原子计数 `qh->sw_ts_pending` 严格保证 M3/`q->vis` ↔ M4 `ts_buf` 一致性，以及 `MAD_M4_REPLAY` 无损前插回放与 `evseq` 平移。
- **`m4-rp-carry` 安全护栏与 PEGA 阈值校准**（[OptD3D12Wave13.patch](../Runtime/Graphics/OptD3D12Wave13.patch)）：
  - `mad_rp_next` 使用无副作用的 `mad_mtl4_pega_cost_ok_ex(..., count_rej=0)` 避免错误截断或重复计拒绝；`struct mad_rp_carry` 携带 `rp_disc` 并在尾部 `MC_DISCARD` 命中活跃附件时禁止跨列表延展。
  - 依据交叉点实测将 PEGA 默认阈值从 `64` 校准为 `128`，并将 `mad_queue.m4_gate_gpu_pending` 统一为 `UINT64`。
- **后端热路径与冷启动优化 + Mesh PSO 持久化归档**（[DeckMetal4Backend.h](../Runtime/Graphics/DeckMetal4Backend.h)、[DeckPipelineArchive.h](../Runtime/Graphics/DeckPipelineArchive.h)）：
  - 按类缓存 TSan 安全资源 IMP（`BufClassIMP`/`TexClassIMP`/`SmpClassIMP`）；将 `AUTO_RESIDENCY` 跟踪并入 2-way 2048 `hcache`（`flags & 4u`）；单拷贝段 `BlitTrack` 快速跳过。
  - 增加 `DECK_MTL4_F0_TRACE=1`（默认关）分阶段首帧追踪；干净 `MTL4RenderPassDescriptor`（`rp_dirty_* = 0`）；延迟槽位初始化（热槽 `0..3`，槽位 `4..15` 按需分配，提供 `DECK_MTL4_EAGER_SLOTS=0/1` 消融开关）。
  - `DeckPipelineArchive.h` 增加 Mesh PSO 归档（`deck_arch_new_mesh_pso` 等），含 `logic_op_enabled` 回退、全部 `linkedFunctions` 检查以及 `supportIndirectCommandBuffers` / `requiredThreadsPer{Object,Mesh}Threadgroup` 哈希与复制。
- **全量 `Tools/Build/check.sh` 疏通与 Metal 4 CI 接入**（[Tools/Build/check.sh](../Tools/Build/check.sh)、[Tests/Runtime/check_gpu_timestamps.py](../Tests/Runtime/check_gpu_timestamps.py)、[Tests/Runtime/GPUTimestamps.c](../Tests/Runtime/GPUTimestamps.c)、[Tests/Graphics/Metal4PE/](../Tests/Graphics/Metal4PE/)）：
  - 修复 Wave 13 引入的 `check_gpu_timestamps.py`、`check_xess_depth.py`、`frame_probe.py`、`Snapshot.c` 与 `DeckD3D12OptTest.c` 抽取/锚点阻断，不弱化任何断言。
  - 将 `Metal4PE`（ASan + TSan）、`DeckMetal4ConcurrencyTest`（真实 `winemetal_unix.c` 句柄表 MRC+TSan）、`DeckMetal4CompatTest`（完整 WMT+FX `MTL_DEBUG_LAYER=1`）和 `DeckMetal4PegaProofTest`（`MTL_DEBUG_LAYER=1`）正式接入 `Tools/Build/check.sh`。

---

## 2. G10（`0a58dbd`）vs G11（M3）反乐观对照基准

测试平台：Apple M5 Max、macOS 27.2.1、Xcode 27.0、MRC `-O2`、`MTL_DEBUG_LAYER=0`。每组 8 个全新进程（`--pairs 4`，ABBA/BAAB 轮换），不剔除首帧与慢尾帧。

### 重要前提与宿主机争用披露（反乐观声明）

- **完整性**：全部 **760 / 760** 个独立进程零失败完成（`Final-A`: 144、`Final-B`: 144、`Final-C`: 48、`Final-D`: 360、`Final-E`: 64）：**`0` 错帧/错像素、`0` GPU 错误、`0` 硬件故障、`0` 卡死、`0` 次 `>100 ms`、`0` 次 `>=3.5 s`**，`Final-E` 全部 `32,768 / 32,768` 帧 `timed/done = 100%`。
- **宿主机外部争用**：全部 760 个进程运行期间宿主机存在外部后台负载（`loadavg_1m = 6.83–37.14`，超过静默阈值 `4.00`，均标记为 `CONTENDED`；本研发侧无并发干扰）。因此 **`<5–8%` 的耗时差异落在外部争用噪声区间内，不作为有效收益宣称**；仅在多进程一致且幅度显著的结构性改善处认定为真实收益，所有持平与负面结果一并保留。

### Final-A — W1 高工作集冷缺页与 `AUTO_RESIDENCY`（`loadavg 14.9–33.1`，`CONTENDED`）

| 用例 | 分支 | 路径 | p50 | p95 | p99 | max | init | f0_p50 | loop_ms | proc_ms | eff_fps | cpu_enc | gpu_ms | rss_p50 KB | load |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| W1_d1024_ws1536 | g10 | m3 | 1.058 | 2.265 | 4.156 | 17.995 | 250.9 | 0.975 | 1271.2 | 4524.8 | 226.3 | 351.6 | 268.7 | 108520 | 33.1* |
| W1_d1024_ws1536 | g11 | m3 | 1.008 | 1.718 | 2.980 | 4.476 | 243.5 | 1.112 | 1138.5 | 3852.1 | 265.8 | 321.8 | 238.1 | 108496 | 33.1* |
| W1_d1024_ws1536 | g10 | m4_op58 | 0.686 | 2.412 | 3.541 | 5.019 | 233.8 | 2.458 | 952.3 | 3364.5 | 304.4 | 318.7 | 239.4 | 111008 | 31.5* |
| W1_d1024_ws1536 | g11 | m4_op58 | 0.732 | 1.577 | 2.671 | 4.833 | 242.4 | 2.671 | 879.7 | 3254.7 | 314.6 | 323.6 | 230.3 | 110200 | 31.5* |
| W1_d1024_ws1536 | g10 | m4_split | 0.808 | 1.857 | 3.455 | 4.979 | 253.6 | 2.858 | 951.9 | 3425.4 | 298.9 | 338.8 | 280.8 | 111136 | 31.5* |
| W1_d1024_ws1536 | g11 | m4_split | 0.761 | 1.715 | 3.035 | 4.122 | 256.5 | 2.514 | 925.0 | 3300.0 | 310.3 | 333.9 | 258.2 | 110480 | 31.5* |
| W1_d1024_ws1536_autores | g10 | m3 | 1.192 | 2.001 | 2.776 | 3.979 | 181.8 | 1.294 | 1321.4 | 3442.7 | 297.4 | 419.2 | 281.2 | 73824 | 23.0* |
| W1_d1024_ws1536_autores | g11 | m3 | 1.155 | 1.801 | 2.194 | 2.961 | 180.1 | 1.203 | 1254.6 | 3009.1 | 340.3 | 410.1 | 235.1 | 73792 | 21.9* |
| W1_d1024_ws1536_autores | g10 | m4_op58 | 0.959 | 1.697 | 2.415 | 4.930 | 185.5 | 3.483 | 1062.2 | 2814.8 | 363.8 | 429.1 | 272.6 | 76760 | 21.9* |
| W1_d1024_ws1536_autores | g11 | m4_op58 | 0.961 | 1.841 | 2.789 | 4.131 | 169.4 | 3.011 | 1080.7 | 2790.9 | 366.9 | 385.6 | 338.6 | 76408 | 21.9* |
| W1_d1024_ws1536_autores | g10 | m4_split | 0.933 | 1.756 | 2.370 | 3.949 | 171.9 | 3.007 | 1045.0 | 2800.2 | 365.7 | 408.6 | 285.9 | 77584 | 21.9* |
| W1_d1024_ws1536_autores | g11 | m4_split | 0.866 | 1.503 | 2.918 | 4.606 | 167.3 | 3.060 | 977.0 | 2680.4 | 382.0 | 389.1 | 252.2 | 75968 | 21.9* |
| W1_d4096 | g10 | m3 | 2.198 | 3.067 | 3.807 | 5.805 | 123.4 | 2.308 | 1178.8 | 2704.8 | 189.3 | 575.2 | 189.9 | 52864* | 15.3* |
| W1_d4096 | g11 | m3 | 2.355 | 3.342 | 3.984 | 4.761 | 188.8 | 2.599 | 1261.4 | 2971.4 | 172.3 | 591.2 | 237.1 | 75480* | 15.3* |
| W1_d4096 | g10 | m4_op58 | 2.185 | 3.513 | 5.146 | 6.595 | 172.4 | 5.369 | 1220.5 | 2969.7 | 172.4 | 602.4 | 285.9 | 83760* | 15.3* |
| W1_d4096 | g11 | m4_op58 | 2.228 | 3.562 | 5.034 | 6.636 | 122.1 | 5.055 | 1228.6 | 2973.8 | 172.2 | 591.9 | 300.7 | 57168* | 15.3* |
| W1_d4096 | g10 | m4_split | 2.210 | 3.734 | 5.852 | 7.330 | 127.1 | 5.852 | 1234.6 | 2913.6 | 175.7 | 628.0 | 268.0 | 61648* | 15.3* |
| W1_d4096 | g11 | m4_split | 2.312 | 4.047 | 5.184 | 7.039 | 129.9 | 5.643 | 1301.5 | 2985.5 | 171.5 | 599.3 | 358.5 | 57288* | 15.3* |

- `W1_d1024_ws1536_autores`（`hcache` 融合 `flags & 4u` + 类缓存 IMP）：`cpu_enc` 在 `m4_op58` 下降 **10.1%**（`385.6` vs `429.1 ms`）、`m4_split` 下降 **4.8%**（`389.1` vs `408.6 ms`），`f0_p50` 下降 **13.6%**（`3.011` vs `3.483 ms`），相对 M3 领先 `1.20–1.38x`。
- **如实记录无收益项**：`W1_d1024_ws1536`（`AUTO_RESIDENCY=0`）仅靠类缓存 IMP 在 `cpu_enc`（`323.6` vs `318.7 ms`，`+1.5%`）与 `p50`（`0.732` vs `0.686 ms`）基本持平；`W1_d4096` 单缓冲热点循环同样基本持平（`p50 2.23` vs `2.19 ms`）。在 macOS 着色器缓存预热后的同批进程中，浅队列延迟槽位将 `W1_d4096` 的 M4 内存峰值从 `38.8–39.2 MB`（G10）降至 **`33.4–34.0 MB`（`-5.2 MB`，M3 约 `28.5–29.1 MB`）**。

### Final-B — W4 冷启动（`--cold-ref`）、RSS 与持续稳态（`loadavg 14.2–20.0`，`CONTENDED`）

| 用例 | 分支 | 路径 | p50 | p95 | p99 | max | init | f0_p50 | loop_ms | drain | proc_ms | eff_fps | cpu_enc | gpu_ms | ibar | rss_p50/max KB | load |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| W4_cold | g10 | m3 | 0.161 | 0.756 | 9.901 | 13.530 | 149.3 | 0.522 | 206.4 | 3.2 | 2218.4 | 230.8 | 55.0 | 163.0 | 0 | 69304/72864 | 20.0* |
| W4_cold | g11_lazy | m3 | 0.161 | 0.690 | 10.663 | 12.345 | 146.4 | 0.497 | 210.3 | 4.6 | 1976.6 | 259.0 | 54.2 | 176.2 | 0 | 68992/70208 | 20.0* |
| W4_cold | g11_eager | m3 | 0.149 | 0.780 | 10.605 | 13.657 | 153.7 | 0.517 | 205.7 | 5.2 | 1673.8 | 305.9 | 54.0 | 174.5 | 0 | 69608/70688 | 20.0* |
| W4_cold | g10 | m4_op58 | 0.167 | 0.795 | 10.790 | 14.024 | 151.4 | 0.600 | 221.9 | 3.2 | 1821.0 | 281.2 | 72.2 | 139.8 | 4608 | 76768/77536 | 20.0* |
| W4_cold | g11_lazy | m4_op58 | 0.163 | 0.845 | 10.644 | 13.593 | 150.0 | 0.650 | 229.8 | 3.7 | 1779.9 | 287.7 | 77.5 | 137.4 | 4608 | 77136/80144 | 20.0* |
| W4_cold | g11_eager | m4_op58 | 0.159 | 0.708 | 10.581 | 12.619 | 153.5 | 0.599 | 215.6 | 4.4 | 1790.3 | 286.0 | 68.3 | 131.4 | 4608 | 77304/78272 | 20.0* |
| W4_cold | g10 | m4_split | 0.162 | 0.750 | 10.980 | 13.136 | 158.2 | 0.625 | 217.8 | 5.2 | 1788.4 | 286.3 | 68.3 | 134.8 | 4608 | 77208/79072 | 20.0* |
| W4_cold | g11_lazy | m4_split | 0.152 | 0.788 | 10.265 | 11.502 | 157.4 | 0.547 | 210.6 | 4.9 | 1746.3 | 293.2 | 73.1 | 119.5 | 4608 | 78232/79648 | 20.0* |
| W4_cold | g11_eager | m4_split | 0.167 | 0.751 | 10.744 | 14.710 | 149.1 | 0.559 | 219.2 | 4.5 | 1859.0 | 275.4 | 70.0 | 133.0 | 4608 | 77680/78496 | 20.0* |
| W4_sustained | g10 | m3 | 0.177 | 0.469 | 0.813 | 4.763 | 80.3 | 0.118 | 3659.7 | 8.9 | 4676.2 | 3503.7 | 1617.8 | 2820.2 | 0 | 27176/27648 | 15.3* |
| W4_sustained | g11_lazy | m3 | 0.183 | 0.454 | 0.770 | 3.301 | 81.2 | 0.104 | 3683.6 | 8.8 | 4733.0 | 3461.7 | 1638.0 | 2776.3 | 0 | 27064/27504 | 15.3* |
| W4_sustained | g11_eager | m3 | 0.180 | 0.479 | 0.804 | 3.370 | 80.9 | 0.122 | 3741.8 | 11.1 | 4725.8 | 3466.9 | 1667.6 | 2830.9 | 0 | 26904/27632 | 15.5* |
| W4_sustained | g10 | m4_op58 | 0.151 | 0.431 | 0.723 | 2.259 | 85.2 | 0.777 | 3186.9 | 9.6 | 4213.4 | 3888.5 | 1181.7 | 2424.8 | 147456 | 32896/33088 | 15.5* |
| W4_sustained | g11_lazy | m4_op58 | 0.147 | 0.437 | 0.757 | 4.715 | 87.1 | 0.858 | 3181.9 | 10.6 | 4201.2 | 3899.8 | 1154.6 | 2404.3 | 147456 | 33792/34368 | 15.5* |
| W4_sustained | g11_eager | m4_op58 | 0.146 | 0.413 | 0.688 | 7.932 | 82.4 | 0.916 | 3074.5 | 8.5 | 4067.6 | 4028.0 | 1112.8 | 2367.6 | 147456 | 33752/34304 | 15.5* |
| W4_sustained | g10 | m4_split | 0.146 | 0.428 | 0.710 | 3.237 | 82.4 | 0.666 | 3080.7 | 8.9 | 4160.3 | 3938.2 | 1118.6 | 2314.8 | 147456 | 32984/33488 | 15.5* |
| W4_sustained | g11_lazy | m4_split | 0.145 | 0.412 | 0.685 | 2.572 | 81.5 | 0.707 | 3041.5 | 8.8 | 4123.7 | 3973.1 | 1092.7 | 2323.7 | 147456 | 33832/34352 | 15.5* |
| W4_sustained | g11_eager | m4_split | 0.143 | 0.410 | 0.731 | 3.536 | 83.2 | 0.848 | 3043.1 | 9.3 | 4031.5 | 4064.0 | 1090.6 | 2303.4 | 147456 | 33856/34160 | 15.5* |

- **`--cold-ref` 修正了 M2 的首帧测量偏差**：当 M3 与 M4 同等以全新冷队列进入第 0 帧时，`W4_cold` 的 `f0_p50` 仅为 `0.50–0.52 ms`（M3）vs `0.55–0.65 ms`（M4，约 `1.1–1.3x`），排除了早期复用预热参考队列造成的 6x 假象。
- **如实记录延迟槽位在长程轮转中的零 RSS 收益**：`W4_cold`（64 帧）与 `W4_sustained`（2048 帧）采用 `ROUND_ROBIN` 轮转，第 4..15 帧最终仍会分配全部 16 个槽位，因此 `g11_lazy` 与 `g11_eager` 最终 RSS 无差别（`77.1` vs `77.3 MB` 冷态；`33.8` vs `33.8 MB` 稳态，较 G10 高 **`+0.9 MB`**，源于 2048 槽 2-way `hcache` 扩容），且 `W4_cold` 爬坡阶段 `cpu_enc` 增加 `+4–9 ms`（不劣化 p99）。
- **`F0_TRACE=1` 归因**：`W1_d1024_ws1536_autores` 首批 `1617.3 us` vs 次批 `454.3 us`（`+1163 us` 主因是 `encode +577 us` 首次 `3.35 MB` 分配器缺页与 1536 缓冲 `hcache` 填充、`first_enc +180 us` 驱动首次编码器初始化、`res_commit +150 us`、`begin_cb +123 us`、`acq +122 us`；`cache_imps` 仅 `3.9 us`）。`W4_sustained`（16,384 帧）中 M4 全面优于 M3（p50 `-18–23%`、`cpu_enc -29–34%`、`gpu_ms -14–18%`、`eff_fps +11–17%`）。

### Final-C — W5 互不重叠拷贝突发（`loadavg 11.9–12.2`，`CONTENDED`）

| 分支 | 路径 | p50 | p95 | p99 | max | loop_ms | drain | proc_ms | eff_fps | cpu_enc | gpu_ms | ibar | rss_kb | load |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| g10 | m3 | 0.171 | 0.553 | 0.834 | 3.191 | 235.6 | 4.5 | 2146.2 | 477.1 | 178.6 | 268.7 | 0 | 70656 | 12.2* |
| g11 | m3* | 0.178 | 1.025 | 16.953* | 26.300* | 779.8* | 3.6 | 2718.7* | 376.6* | 189.3 | 1208.5* | 0 | 71200 | 12.2* |
| g10 | m4_op58 | 0.321 | 0.678 | 1.266 | 2.844 | 395.5 | 19.8 | 2070.7 | 494.5 | 103.0 | 396.7 | 205824 | 72560 | 12.2* |
| **g11** | **m4_op58** | **0.089** | **0.214** | **0.440** | **0.742** | **110.6** | **12.7** | **1678.2** | **610.2** | **94.7** | **96.9** | **33792** | **70992** | 12.2* |
| g10 | m4_split | 0.316 | 0.632 | 1.024 | 5.014 | 375.5 | 21.0 | 2113.6 | 484.5 | 105.5 | 377.7 | 205824 | 72656 | 12.2* |
| **g11** | **m4_split** | **0.100** | **0.328** | **0.560** | **1.805** | **140.5** | **13.0** | **1753.1** | **584.1** | **98.0** | **128.3** | **33792** | **71936** | 12.2* |

- 受控拷贝屏障收窄将段内屏障减少 **83.6%**（`33,792` vs `205,824`），相对 G10 实现 **`3.61x` p50、`2.88x` p99、`4.09x` GPU、端到端 `eff_fps +23.4%`**；相对未受外部脉冲影响的 `g10 m3`（`0.171 ms`），M4 从落后 `1.88x` 翻转为领先 **`1.92x` p50（`2.77x` GPU）**。（注：`g11 m3*` 样本含一次外部负载长尾，不拿该畸高 M3 作为夸大基线。）

### Final-D — W3 PEGA 代价模型交叉点（`s0` / `s64` / `s128`，`loadavg 6.8–37.1`，`CONTENDED`）

| 用例（工作量评分） | 路径 | `s0` p50 / loop / cpu / admit% | `s64` p50 / loop / cpu / admit% | **`s128`（现默认值）p50 / loop / cpu / admit%** |
| --- | --- | --- | --- | --- |
| W3_cpu_open (1) | direct_m3 | 0.174 / 444.1 / 18.9 / 0% | 0.178 / 463.7 / 20.4 / 0% | 0.180 / 474.1 / 21.6 / 0% |
| W3_cpu_open (1) | pega_gate | 0.335 / 799.6 / 29.6 / 100%（1.93x 退化） | 0.175 / 454.4 / 18.6 / 0% | **0.173 / 453.3 / 18.0 / 0%（持平）** |
| W3_cpu_open_r8 (57) | direct_m3 | 0.764 / 1042.7 / 137.1 / 0% | 0.764 / 1008.2 / 136.9 / 0% | 0.754 / 1039.2 / 135.2 / 0% |
| W3_cpu_open_r8 (57) | pega_gate | 0.909 / 1216.0 / 106.0 / 100%（+20% 退化） | 0.718 / 903.6 / 130.5 / 0% | **0.715 / 893.4 / 125.8 / 0%（持平）** |
| W3_cpu_open_r16 (113) | direct_m3 | 0.841 / 810.1 / 156.0 / 0% | 0.841 / 790.6 / 155.3 / 0% | 0.884 / 830.6 / 158.9 / 0% |
| W3_cpu_open_r16 (113) | pega_gate | 0.950 / 923.3 / 98.2 / 100%（+13% 退化） | 0.936 / 892.0 / 107.5 / 100%（+11% 退化） | **0.887 / 830.3 / 156.1 / 0%（消除退化）** |
| W3_cpu_open_heavy (401) | direct_m3 | 2.071 / 1161.9 / 254.7 / 0% | 2.218 / 1235.3 / 260.2 / 0% | 2.078 / 1195.5 / 267.2 / 0% |
| W3_cpu_open_heavy (401) | pega_gate | 1.823 / 1024.0 / 157.3 / 100% | 1.888 / 1064.1 / 164.8 / 100% | **1.721 / 955.7 / 154.8 / 100%（p50 -17%、loop -20%、cpu -42%、p99 -33%）** |
| W3_gpu_busy (1) | direct_m3 / g10 | 0.226 / 285.1（g10: 0.214 / 279.6） | 0.206 / 270.6（g10: 0.224 / 298.5） | 0.199 / 253.5（g10: 0.230 / 319.0） |
| W3_gpu_busy (1) | pega_gate | 0.240 / 400.0 / 0.4% | 0.247 / 587.8* / 0%（p99=6.24*） | 0.254 / 687.6* / 0%（p99=6.91*） |

- 实测验证了将默认阈值从 `64` 提高至 `128` 的必要性：`s64` 在 `score=113` 仍准入并造成 `+11%` p50 / `+13%` loop 退化；`s128` 拒绝全部中小批次（`score = 1 / 57 / 113`），仅准入重负载（`score = 401`）并获得 `p50 -17–20%`、`loop -20–23%`、`p99 -27–33%`、`cpu -40–42%`。
- 注：`W3_gpu_busy` 中 5 个进程（`loadavg = 34.5–37.1` 瞬时峰值）出现外部宿主机抖动，其余 11 个 `s64`/`s128` 进程（`p50 = 0.178–0.241 ms`，`p99 = 0.657–1.785 ms`）与 `g10_guard` 持平。

### Final-E — 跨队列交接稳定性（模式 13–16 × 256 帧 × 8 进程，峰值 `loadavg 33.75`，`CONTENDED`）

| 模式 | 分支 | 成功进程 | done/timed | bad/err/flt/stl | >100 / >=3.5s | proc_ms | eff_fps | mixed p50 | mixed p95 | mixed p99 | mixed max |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 13 | G10 | 8/8 | 4096/4096 | 0/0/0/0 | 0/0 | 4463.5 | 458.8 | 0.587 | 1.214 | 1.910 | 7.243 |
| 13 | G11 | 8/8 | 4096/4096 | 0/0/0/0 | 0/0 | 3969.4 | 516.0 (+12.4%) | 0.576 | 1.171 | 2.051 | 4.438 (-38.7%) |
| 14 | G10 | 8/8 | 4096/4096 | 0/0/0/0 | 0/0 | 3623.3 | 565.2 | 0.561 | 1.145 | 1.895 | 3.017 |
| 14 | G11 | 8/8 | 4096/4096 | 0/0/0/0 | 0/0 | 3704.0 | 552.9 (-2.2%) | 0.580 | 1.110 | 1.899 | 3.194 |
| 15 | G10 | 8/8 | 4096/4096 | 0/0/0/0 | 0/0 | 3605.1 | 568.1 | 0.465 | 1.128 | 1.788 | 3.683 |
| 15 | G11 | 8/8 | 4096/4096 | 0/0/0/0 | 0/0 | 3303.3 | 620.0 (+9.1%) | 0.451 | 1.068 | 1.778 | 3.232 |
| 16 | G10 | 8/8 | 4096/4096 | 0/0/0/0 | 0/0 | 3321.0 | 616.7 | 0.445 | 1.056 | 1.874 | 3.160 |
| 16 | G11 | 8/8 | 4096/4096 | 0/0/0/0 | 0/0 | 3328.5 | 615.3 (-0.2%) | 0.453 | 0.935 (-11.5%) | 1.749 (-6.7%) | 3.430 |

---

## 3. Mac 主机验证矩阵

在 Apple M5 Max、Xcode 27.0 上对集成后的完整树执行验证（全部退出 0）：

| 检查项 | 覆盖范围与结果 |
| --- | --- |
| 完整未删减 `Tools/Build/check.sh "$SRC"` | **退出 0（`GLaDiOS component checks passed`）**：含 Swift 核心测试、宿主安全检查、`check_gpu_timestamps.py`、`check_xess_depth.py`、`check_pipeline.py`、`DeckD3D12OptTest`（9/9）、Wave 9/10/13（ASan+TSan）、`DeckArchiveTest`、`DeckDXMTArchiveTest`、`Metal4PE`（ASan+TSan）、`DeckMetal4ConcurrencyTest`（真实 `winemetal_unix.c` 句柄表 MRC+TSan）、`DeckMetal4CompatTest`（WMT+FX ARC+`MTL_DEBUG_LAYER=1`，`407` 批零错误）、`DeckMetal4PegaProofTest`（ARC+`MTL_DEBUG_LAYER=1`）、`Media/check.sh` |
| ARM64EC PE DLL 重建与导入/导出比对 | `madeira_d3d12.dll` 零新增 Metal 4 警告（仅 4 条既有上游非 M4 警告），导入表与导出表与基线逐字节一致 |
| iOS 26.0 目标交叉编译 | `arm64-apple-ios26.0` 下 `Metal4PE/test.c`（`-Werror`）与还原 `winemetal_unix.o` 编译通过，Metal 4 头文件零警告 |
| 真实后端延迟记录验证（32 轮） | `test-record.py --cycles 32`：32/32 正常组 `bad=0 errors=0` + 32/32 对照组 `detected=32` |
| CI 项核对 | `swift test -c release` 全部通过、`Tests/Deployment` 全部通过、`Tests/Media` 全部通过、`scripts/sync.py --verify` 与 `scripts/release.py --show` 通过、禁用二进制/本地路径扫描零命中 |

---

## 4. 未验证项与边界（Unverified Scope）

1. **未做真机 iOS / iPadOS 验证**：本次未在任何物理 iPhone 或 iPad 上部署、安装、签名或执行任何二进制；真机调度器、TBDR 带宽、内存 Jetsam 上限与 Metal 4 驱动行为须在独立真机审计会话中实测。
2. **未构建 IPA / 签名产物**：未生成 IPA，未访问任何签名证书、描述文件或设备标识。
3. **未做商业游戏 / 完整 Windows 链路验证**：未启动 Steam 或商业 Windows 游戏，未覆盖真实游戏着色器变体、长时运行显存碎片与整机功耗/温控。
4. **未做静默宿主机微基准**：本文 760 进程基准全部在外部负载（`loadavg 6.8–37.1`）下采集，`<5%` 级亚毫秒差异须在 `loadavg < 2` 环境下复测才能定性。
5. **不宣称根治历史 ~4s 跨队列超时**：原审计会话在 iPadOS/macOS 观测到的自然 ~4s 跨队列超时属于底层驱动/事件拓扑边界；G11 仅保证边界可检测、失败不重放、不提前释放、不静默放行，因此继续保持全部 Metal 4 与 PEGA 开关默认关闭。

---

## 5. iOS 真机交接测试编译指引

在配置好 Xcode 与真机测试工程的审计环境中，可用与主机相同的测试源码编译为 iOS `arm64-apple-ios26.0` 目标对象（替换入口符号接入测试壳），分别验证以下 4 项：

- **`G11-PE`**：由 `Tests/Graphics/Metal4PE/run.py` 抽取还原树切片后，使用 `-target arm64-apple-ios26.0 -std=c11 -Wall -Wextra -Werror -Dmain=g11_pe_main` 编译 `Tests/Graphics/Metal4PE/test.c`。
- **`G11-record`**：对还原树运行真实延迟/对照验证，确认正常组 `bad=0 errors=0`、对照组 `detected == cycles`。
- **`G11-pega-proof`**：以 `-target arm64-apple-ios26.0 -fobjc-arc -O2 -IRuntime/Graphics` 编译 `Tests/Graphics/DeckMetal4PegaProofTest.m`（开启 Metal 验证层跑完 Proof-1A/1B 与 NC-1/2/6/7）。
- **`G11-compat`**：以 `-target arm64-apple-ios26.0 -fobjc-arc -O2 -IRuntime/Graphics -I"$SRC/dxmt/src/winemetal" -DDECK_MTL4_ENABLE_WMT_TRANSLATOR=1 -DDECK_MTL4_ENABLE_METALFX=1` 编译 `Tests/Graphics/DeckMetal4CompatTest.m`，在真机上核验 WMT Direct、Object/Mesh、MetalFX V2、Mesh PSO 归档与 N1 硬件时间戳（段 `6u`/`7u` + `SCALE_NS`）。
