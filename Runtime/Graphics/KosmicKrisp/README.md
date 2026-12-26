# KosmicKrisp / Mesa 补丁（`0038`–`0053`）

基于 `mesa-b39d173ca9369c19fda2635be6655d308067e52d` 及 BCD 0.1.1023 基线中的 `playport-patches` `0001`–`0037` 整理。全部补丁保留上游 `SPDX-License-Identifier: MIT` 许可与署名。

[标准构建](../../../Docs/Mac构建.md)会自动获取源码、按顺序应用 53 个补丁，并编译和验证 iOS arm64 动态库。`Tools/Build/engine.lock.json` 仍然只跟踪原有的预编译引擎静态库输入。驱动的公开构建输入和目标文件的 SHA-256 记录在 [kosmickrisp.lock.json](../../../Tools/Build/kosmickrisp.lock.json)。

其中 `0038`–`0042` 五个基础补丁最初来自社区贡献（相关源码提交已整理至 [mesa-kosmickrisp 提交历史](https://github.com/GeekerwanLab/mesa-kosmickrisp/commits/gladios/main)），合入时补充了并发、缓存兼容性和构建检查。补丁自身的 MIT 声明不覆盖已有的 37 个补丁及最终库中的其他代码。原有署名与许可见[第三方说明](../../../THIRD-PARTY-NOTICES.md)。

## 补丁列表

| 补丁 | 文件 | 作用 |
| --- | --- | --- |
| `0038-kk-no-vs-subgroup-sysvals.patch` | `kk_physical_device.c`, `nir_to_msl.c` | 关闭 `subgroupQuadOperationsInAllStages`，并在顶点着色器中将 subgroup 调用、尺寸、数量和编号分别降级为 `0u`、`32u`、`1u` 和 `0u`，修复 Metal 拒绝顶点着色器使用 `thread_index_in_simdgroup` 的编译失败。 |
| `0039-kk-free-msl-and-precomp-nir.patch` | `kk_shader.c`, `vk_pipeline.c`, `vk_pipeline_cache.{h,c}` | 在磁盘缓存路径释放已完成编译的 MSL 文本，保留着色器二进制导出和普通序列化所需的源码，增加 `vs/fs/cs` 存活计数，加载时跳过本驱动的哨兵并保留其他 `type = -1` 原始条目，并在写入 `disk_cache` 后从强引用内存缓存丢弃 precomp/raw NIR。 |
| `0040-kk-chunked-mtl4-archive.patch` | `mtl_compiler.{h,m}`, `stubs/mtl_compiler.c`, `kk_device.c` | 按分片持久化只读 `MTL4Archive`（在 iOS 27 `BITFIELD64_BIT(11)` 早退路径和正常路径均启用，目录按 GPU family / MSL 版本 / workaround 稳定化），加入 SHA-256 `MTLLibrary` LRU 缓存与内存压力裁剪、可选 `MTL4Compiler` 轮换、`malloc_zone_pressure_relief` 以及旧缓存 VS subgroup MSL 自动重试修复。 |
| `0041-kk-pipeline-cache-sentinel-and-prune.patch` | `vk_pipeline_cache.{c,h}` | 启用 `disk_cache` 时在 `vkGetPipelineCacheData` 中避免 `O(N)` 锁表遍历，返回单个 `type = -1` 的哨兵条目（默认 `131072` 字节）；完整写入或内存压力较高时按缓存限频，在锁外释放 `cache->object_cache` 强引用并调用 `malloc_zone_pressure_relief`。 |
| `0042-kk-stable-driver-build-sha.patch` | `kk_instance.c` | 默认使用语义化 ABI 标签 `KKIDECK-M263-A1` 代替随每次链接变化的 Mach-O `LC_UUID`，避免局部重编使 `driverUUID`、`pipelineCacheUUID` 和 `mesa_shader_cache` 失效（后续变更 MSL 生成或管线序列化格式时须递增该标签）。 |
| `0043-kk-leak-fix-and-telemetry.patch` | `kk_cmd_buffer.c`, `vk_pipeline_cache.{h,c}`, `mtl_compiler.{h,m}`, `stubs/mtl_compiler.c`, `kk_device.c` | 在 `kk_cmd_release_resources` 中补释放 `cmd->state.gfx.render_pass_descriptor` 并置 `NULL` 防止泄漏与 double-free；启用 `disk_cache` 时为强引用 `object_cache` 增加按数量/时间/压力的自动 prune（每 512 次新增或距上次 prune 满 30 秒且条数 ≥ 64，不强依赖 `vkGetPipelineCacheData`，可用 `KK_AUTO_PRUNE=0` 回退）；VS subgroup 旧 MSL 重试路径改为走 `kk_compile_library_rotating` 防止绕过轮换器；补充 `MADEIRA_KK_MEM_LOG=1` 开启的 30 秒 `[kk-mem]` 遥测日志（默认静默零开销），打印 `object_cache.entries`、`lib_cache`、`chunks`、`lib_rot`、`phys_footprint` 与 `DefaultMallocZone` 用量。 |
| `0044-kk-async-archive-flush-and-mru.patch` | `mtl_compiler.m` | 满 `1024` 条触发的归档刷盘（`flushForce:NO`）改走串行 GCD 队列异步执行 `serializeAsArchiveAndFlushToURL`、`rename` 与 `newArchiveWithURL`（单在途背压，达 `2×` 或 `phys > 6500 MB` 同步等待，`flushForce:YES` 与 `dealloc` 同步排空，可用 `MADEIRA_KK_ASYNC_ARCHIVE=0` 回退）；`MTL4Archive` 查找改为 MRU 命中起点倒序遍历；将旧 `MTL4Compiler` 释放与日志移出 `g_lib_comp_lock` 写锁；节流 `kk_lib_cache_store` 中的 `task_info` 采样。 |
| `0045-kk-command-allocator-reset.patch` | `kk_cmd_buffer.c`, `kk_cmd_pool.c` | 保持 `MTL4CommandAllocator` 随 `kk_cmd_buffer` 生命周期持有（严禁在 `end_recording()` 中 GPU 仍读时 reset），仅在命令缓冲 reset/destroy 与 `kk_ResetCommandPool`（规范保证 GPU 完成）时调用 `mtl_command_allocator_reset`，并在 `kk_TrimCommandPool` 中释放空闲 allocator 与 command buffer，遏制长时 `DefaultMallocZone` 增长。 |
| `0046-kk-lighter-barriers.patch` | `mtl_encoder.{h,m}`, `stubs/mtl_encoder.c`, `kk_cmd_buffer.{h,c}`, `kk_query_pool.c` | 默认将 `MTL4VisibilityOptionResourceAlias` 收窄为 `MTL4VisibilityOptionDevice`（仅在 occlusion query / geometry heap 场景保留 alias 可见性）；收窄 `end_encoder()` 全管线屏障为编码器实际产生与消费阶段；完整映射 `VkPipelineStageFlags2`。可通过 `MADEIRA_KK_LIGHT_BARRIERS=0` 回退原有全量屏障。 |
| `0047-kk-hotpath-cpu-and-ds-cache.patch` | `mtl_argument_table.m`, `mtl_encoder.m`, `mtl_render_state.m`, `mtl_command_queue.m`, `mtl_residency_set.m`, `kk_cmd_buffer.c`, `kk_device.{h,c}`, `kk_shader.c` | 移除纯 ObjC 消息发送热路径的多余 `@autoreleasepool`（保留分配、`NSError`、`NSString` 与回调块上的 pool）；按设备缓存动态 `MTLDepthStencilState`（上限 `512`）；`kk_cmd_bind_root_to_argument_table` 增加 `root_addr` 去重；`residency_set` 增加 `dirty` 标记避免无变更重复持锁 `commit`。 |
| `0048-kk-memoryless-and-msaa-barriers.patch` | `mtl_types.h`, `mtl_device.{h,m}`, `stubs/mtl_device.c`, `kk_bo.{h,c}`, `kk_buffer.c`, `kk_physical_device.c`, `kk_device_memory.c`, `kk_image_layout.{h,c}`, `kk_image.{h,c}`, `kk_image_view.c`, `kk_cmd_buffer.{h,c}`, `kk_cmd_draw.c` | 新增默认关闭（`MADEIRA_KK_MEMORYLESS=0`）的 `TRANSIENT_ATTACHMENT` → `MTLStorageModeMemoryless` 灰测支持（注册 `LAZILY_ALLOCATED`、首版仅放行 MSAA color + 单采样 depth/stencil、在 `kk_image.c:633-638` 追加 `SAMPLED_BIT` 前判定、防 `align_B == 0` 除零、跳过 `mtl_handle_input`/`gpuResourceID`、排除 `MTLResidencySet`、禁止 `Load`/`Store`/`StoreAndMultisampleResolve`）；在 `MADEIRA_KK_LIGHT_BARRIERS` 开启时避免无关 barrier 盲目拆断 MSAA render pass。 |
| `0049-kk-small-bo-pool-and-pool-max.patch` | `kk_cmd_pool.c`, `kk_event.c`, `kk_bo.{h,c}`, `kk_device.{h,c}` | 修复 `kk_cmd_pool.c:79` `> KK_CMD_POOL_BO_MAX` → `>=` off-by-one 缺陷；新增双层小 BO 共享 `MTLHeap` slab 池（默认开启，`MADEIRA_KK_BO_POOL=0` 回退）：`cmd_bo`（`128 KB` 共享 `4 MB` heap、每槽独立 `mtl_buffer`）与 `<= 256 B` 小块（如 `4 B` `VkEvent` 共享 `64 KB` slab）；严格排除 `vkAllocateMemory` / `opaque_fd` / `vm_remap` / 大块；`kk_DestroyDevice` 在销毁 `residency_set` 前释放残余 slab。 |
| `0050-kk-imp-cache-and-state-dedup.patch` | `mtl_argument_table.m`, `mtl_encoder.m`, `kk_cmd_buffer.{h,c}`, `kk_cmd_draw.c` | 在 `mtl_argument_table.m` 与 `mtl_encoder.m` 引入原子 class-matched `(Class, IMP)` 缓存（代理/捕获包装类不匹配自动回退 `objc_msgSend`，`MADEIRA_KK_IMP_CACHE=0` 回退）；在 `kk_cmd_buffer` 新增 `kk_render_enc_cache`（`cs_start_render` 清零），拆分 viewport/scissor 去重并缓存 PSO/DS/光栅与深度标量状态（`MADEIRA_KK_STATE_DEDUP=0` 回退），修复 `kk_cmd_draw.c:1012` 先释放再编译 DS 的地址复用 aliasing 陷阱。 |
| `0051-kk-wave10-hardening.patch` | `mtl_argument_table.m`, `mtl_command_queue.m`, `mtl_compiler.m`, `mtl_encoder.m`, `kk_bo.c`, `kk_cmd_buffer.{h,c}`, `kk_cmd_draw.c`, `kk_device_memory.c`, `kk_image.{h,c}`, `vk_pipeline_cache.c` | Wave 10 安全边界加固（`KK-01`..`KK-15`）：重启描述符将 memoryless 附件切为 `DONT_CARE` 防止中途重清屏；`memoryless_eligible` 与 `memoryless` 解耦至绑定确认 `is_lazy` 后启用；`kk_barrier_touches_attachment` 补检 `depth_att`/`stencil_att` `resolve_iview` 与 `ALIAS_BIT`，`kk_barrier_requires_encoder_split` 补检 `MEMORY_WRITE_BIT`；`kk_cmd_buffer_dirty_all_gfx` 同步失效 `enc_cache`；`0044` 异步刷盘通过 `_inflight*` ivar 避免 MRR block 双倍峰值内存并移除死 `_flushLock`、移出锁内 `task_info`；`end_encoder` 保留 `uses_alias` 与 `MTL_STAGE_ALL`；拒 `MUTABLE_FORMAT_BIT`/多平面 memoryless 与 `LAZILY_ALLOCATED` + `DEVICE_ADDRESS_BIT`/export；校验 `tiny_slabs` `cpu_base`/`gpu_base` 并清零复用槽位；`vk_pipeline_cache_maybe_auto_prune` 将 `task_info` 移出锁外并节流 1s；`mtl_command_queue_commit` 恢复 `@autoreleasepool`；IMP 缓存补 `nil` 早退与 `pthread_once`。 |
| `0052-kk-batch-queue-submit-and-copy-barrier.patch` | `kk_queue.c`, `kk_cmd_copy.c` | `kk_queue_submit` 将最多 `64` 个连续可合批 CB 收集为一次 `mtl_command_queue_commit(..., batch, nbatch, options)` 提交，在非 stand-in drawable、`submitted` 重录、stand-in 捕获边界及 `mtl_signal_event` 前 flush（`MADEIRA_KK_BATCH_COMMIT=0` 回退）；`copy_through_buffer` 多 slice 拷贝拆分为全部 `t2b` → 单次 `BLIT→BLIT` barrier → 全部 `b2t`（`MADEIRA_KK_COPY_BATCH_BARRIER=0` 回退）。 |
| `0053-kk-copy-batch-slc-threshold.patch` | `kk_cmd_copy.c` | Wave 11 SLC 阈值门控：在 `copy_through_buffer` 入口采用防溢出 64 位公式 `layer_count * buffer_slice_size_B * depth`（`depth == 0` 视作 `1`），仅在 `layer_count > 1 && total_copy_bytes > 0 && total_copy_bytes <= batch_max_bytes` 时走批量 `t2b -> 1 barrier -> b2t`；新增 `MADEIRA_KK_COPY_BATCH_MAX_BYTES`（默认 `4ull << 20` = `4 MiB`，严格十进制无符号 `uint64_t` 校验）支持免重编阈值扫描，并保留 `MADEIRA_KK_COPY_BATCH_BARRIER=0` 向后兼容（强制返回 `0`）。 |

## 兼容性与回退

- Metal 顶点阶段不能接收这些 subgroup 参数。0038 给旧着色器提供常量以便继续编译，不能模拟跨顶点的数据交换。驱动只向 Vulkan 报告片段和计算阶段的 subgroup 支持。
- 只有驱动的磁盘缓存可用时才启用哨兵。驱动在本机另存实际编译结果，游戏保存的哨兵本身不包含完整管线，移到另一台设备上可能要重新编译。关闭磁盘缓存、缓存目录创建失败或将哨兵大小设为零时，继续使用普通序列化。
- 应用给出的存储空间不足时，驱动返回 `VK_INCOMPLETE` 和实际写入长度。部分写入不会引发缓存清理。完整保存后的清理由每个缓存分别限频，不影响正在使用的管线。

## 环境变量

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `MADEIRA_KK_ARCHIVE_CHUNK` | `1024` | 每个 `MTL4Archive` 分片包含的管线数量（`0` 关闭归档）。 |
| `MADEIRA_KK_ARCHIVE_MAX_MB` | `12288` | 单个归档目录的容量上限（MiB，64–65536）。超限后保留可读分片，停止新增。 |
| `MADEIRA_KK_LIB_CACHE` | `2048` | `MTLLibrary` LRU 缓存上限（随 `phys` 阶梯缩容至 `256`/`64`/`0`）。 |
| `MADEIRA_KK_LIB_COMPILER_ROTATE` | `16384` | 每多少次库编译未命中轮换一次 `MTL4Compiler`（`0` 关闭）。 |
| `MADEIRA_KK_PC_SENTINEL_BYTES` | `131072` | `vkGetPipelineCacheData` 哨兵数据长度（字节，`0` 使用常规序列化并保留缓存所需的 MSL 与 NIR）。 |
| `MADEIRA_KK_STRICT_BUILD_ID` | 未设置 | 设为 `1` 时恢复使用 Mach-O `LC_UUID` 作为 `driver_build_sha`。 |
| `KK_AUTO_PRUNE` | `1`（开启） | 设为 `0` 时关闭 `vk_pipeline_cache` 的按新增条数/定时自动 prune，仅保留 `0041` 在 `vkGetPipelineCacheData` 中的裁剪逻辑。 |
| `MADEIRA_KK_MEM_LOG` | 未设置 | 设为 `1` 时每 30 秒输出一行 `[kk-mem] periodic:` 遥测日志，定位 `object_cache.entries`、`lib_cache`、`chunks`、`lib_rot`、`phys_footprint` 与 `DefaultMallocZone` 增长；默认关闭零开销。 |
| `MADEIRA_KK_ASYNC_ARCHIVE` | `1`（开启） | 设为 `0` 时关闭 `0044` 的串行后台 GCD 异步归档刷盘，回退到触发线程同步刷盘。 |
| `MADEIRA_KK_LIGHT_BARRIERS` | `1`（开启） | 设为 `0` 时关闭 `0046` 精细屏障优化与 `0048` 的 MSAA 无关 barrier 免拆 pass 保护，恢复全量屏障与原拆 pass 逻辑。 |
| `MADEIRA_KK_MEMORYLESS` | `0`（关闭灰测） | 设为 `1` 时开启 `0048` 的 `TRANSIENT_ATTACHMENT` → `MTLStorageModeMemoryless` 与 `LAZILY_ALLOCATED` 内存类型（首版仅放行 MSAA color + 单采样 depth/stencil）。 |
| `MADEIRA_KK_BO_POOL` | `1`（开启） | 设为 `0` 时关闭 `0049` 的 `cmd_bo`/`VkEvent` 共享 `MTLHeap` slab 池，回退到独立 `kk_alloc_bo`。 |
| `MADEIRA_KK_IMP_CACHE` | `1`（开启） | 设为 `0` 时关闭 `0050` 的 ObjC `(Class, IMP)` 缓存，全部桥接调用走 `objc_msgSend`。 |
| `MADEIRA_KK_STATE_DEDUP` | `1`（开启） | 设为 `0` 时关闭 `0050` 的 `kk_render_enc_cache` 渲染编码器状态去重。 |
| `MADEIRA_KK_BATCH_COMMIT` | `1`（开启） | 设为 `0` 时关闭 `0052` 的 `kk_queue_submit` 多 CB 批提交，回退到逐个 `count=1` 提交。 |
| `MADEIRA_KK_COPY_BATCH_BARRIER` | `1`（开启） | 设为 `0` 时关闭 `0052` 的 `copy_through_buffer` 多 slice 屏障合并（在 `0053` 中优先级高于 `MADEIRA_KK_COPY_BATCH_MAX_BYTES`，强制阈值 `0`）。 |
| `MADEIRA_KK_COPY_BATCH_MAX_BYTES` | `4194304`（`4 MiB`） | `0053` 的 `copy_through_buffer` 批量屏障合并总字节阈值（严格十进制无符号 `uint64_t`；非法值如负号、尾随字符或溢出回退默认 `4 MiB`；设为 `0` 关闭批量，设为 `1073741824` 可放宽至 `1 GiB` 供扫描对比）。 |

## 构建和复核

从仓库根目录执行。标准构建不要求手动应用补丁。`restore.py` 会将 0038–0053 加入还原工程的 `build/mesa-ios/playport-patches/`，而 `device.py` 负责从干净的 Mesa 源码生成实际驱动。

```sh
python3 -B Tools/Build/device.py --fetch-only
# 可选，在支持 Metal 4 的 Mac 上测试计算、渲染、旧着色器修复、
# 并发写入、释放与重新加载、容量限制和关闭开关。不安装到设备。
python3 -B Tests/Runtime/check_kosmickrisp.py
python3 -B Tools/Build/device.py --build kk01 --windows-kit --offline
unzip -p outputs/GLaDiOS-1023-kk01/GLaDiOS-1023-kk01.ipa \
  Payload/Madeira.app/gl/libvulkan_kosmickrisp.version
```

版本行应含 `profile=playport patches=53 llvm=22.1.8`。安装名保持不变，`libvulkan_kosmickrisp.dylib` 仍为重试库，通过 `@rpath` 重新导出 `libvulkan_kosmickrisp_real.dylib`。游戏继续沿用原有图形后端选择规则。复核其他构建号时替换路径中的 `kk01`。

修改补丁时要在同一 Mesa 提交和 37 个原始补丁上重新应用，逐个复核目标文件再更新 `patched` 摘要。涉及 MSL 生成或序列化格式的不兼容改动还要更新 0042 的稳定 ABI 标签及其检测。运行以上测试后，在真机上验证驱动加载、缓存写入和重新创建管线。

## PR 作者提供的游戏实测（iPhone 18 Pro Max，《底特律：化身为人》）

以下数字对应作者的先前构建。当前合并版本的独立 GPU 测试不涵盖整场游戏的帧率和峰值内存。

- **补丁前**：顶点着色器曾出现 `111` 次 `thread_index_in_simdgroup` 编译失败；`vkGetPipelineCacheData` 返回空/过小数据导致卡在 `98%`；补齐哨兵突破 `98%` 后主菜单基线 `7,492–7,511 MB`，进入第一章显示完日期后在 `8,164 MB` 触发 Jetsam OOM。
- **补丁后**（`1564×720`）：
  - `MTL4Archive` 加载 `29/29` 分片（`3,384.8 MB`），管线命中率 `99.7%`（`75,002 / 75,264`，平均 `0.95 ms`），`vs_fix=0/0`。
  - 落盘时触发 `[kk-mem] pruned pipeline cache: dropped=68674 phys=6335->5531MB (pData=1)`，`live` 由 `139,271` 降至 `189`（`vs=79 fs=73 cs=37`），单次释放 `804 MB`。
  - 编译 + 主菜单 + 第一章 60 FPS 全程 `phys` 峰值 `6,713 MB`，稳定游玩期 `6,552–6,628 MB`（距 `8,191 MB` 上限余量约 `1.56 GB`），`Failed to create MTL` / `VK_ERROR` / 崩溃信号均为 `0`。
  - 作者提交的版本相比游戏实测构建另有两项变更（`0041` 的 `MADEIRA_KK_PC_SENTINEL_BYTES` 与 `0042` 的 `KKIDECK-M263-A1` 标签），需要在相同设备和游戏场景下另行复测。
  - 另观察到长时间游玩期 `DefaultMallocZone` 存在缓慢增长（约每 30 个周期 `+13 MB`），建议后续单独排查。
