<!-- SPDX-License-Identifier: GPL-3.0-only -->
<!-- Copyright (c) 2026 GeekerwanLab -->
<!-- Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md. -->

# 默认转译器的编译输入

这里的文本记录 LLVM 前端的分支计数。只在 Mac 打包时使用。iPhone、iPad 和 Windows 客体不收集或上传运行数据。原始 1023 源码、原有目标 CPU 和指令集均保持不变。可用 `--template-fex` 跳过重编。

## 计数来源

开发时用项目锁定的 LLVM-MinGW Clang 22.1.4，按 x64 和 i686 分别生成自写 C 样本。样本覆盖颜色混合、坐标更新、网格、区域匹配、游程展开、文本比较、音量限制、向量运算、条件更新、图像遍历、投影和查表。12 类计算各 40 个变体，分别按 O2、Os、关闭自动向量化的 O2 编译，共 1,440 个入口。训练只转译这些入口。游戏回放和 Windows 运行库测量样本没有参与生成计数。

分别用两套目标对应的原始 1023 核心，在 Darwin 上重复采集三次。排除时钟统计、运行库专有符号、无分支、低频和计数不一致的记录。再以真实 Windows 编译命令导出的 Clang 插桩信息逐项核对函数名、函数结构标记及计数器数量，只保留五个指定单元使用的完整记录。不要把两种架构的计数混用。

| 模块 | 计数 | 训练样本的 SHA-256 |
| --- | --- | --- |
| ARM64EC | [188 个函数](arm64ec.txt) | `beaa7732d886b55497141e2efaeabafd65bb2bf27ad83cd509f0abe3e669636b` |
| WoW64 | [184 个函数](wow64.txt) | `f1a37941c1ad315bc3c5cd5fe3d9fdb1419b5b6c6a73853ca942bc16467b114a` |

## 核验与更新

[构建清单](build.json)固定输入与输出。每个架构使用安装包构建流程已验证的 `llvm-profdata merge` 生成临时数据文件，再核对其 SHA-256。过期或未覆盖的目标单元会触发编译错误。若升级编译器、源基线或 CMake 目标布局，请重新采集并核对上述信息、指令集和两套接口，同时复测生成码、入口和双向页映射、首次转译、查询及预热后的游戏执行。不要将原始采样文件、绝对路径或游戏文件加入此目录。

## 独立的 Core.cpp 反馈

`--fex-core-feedback` 使用相同的 1,440 个 x64 训练入口。逐项比对三次采集与目标编译器为 `Interface/Core/Core.cpp` 生成的插桩信息。排除结构不符、已在 188 条记录中出现或与其他被核对单元共用的函数。保留[六条完整记录](core6.txt)，共 140 个计数值，包含原始零值。只把这些记录用于这个编译单元。

[独立清单](core6.json)绑定普通构建、源文件、计数文本、合并结果、[附加脚本](core6.cmake)和 ARM64EC 成品。构建时分别生成 `cold.profdata` 与 `core6.profdata`，检查各自的来源、参数和摘要。ARM64EC 的 60 个核心对象均保持原生。WoW64 沿用普通版的 57 个链接优化单元。

更新时请用两条不同长度的干净路径重建并与普通版对照。仅允许 ARM64EC 的 `Core.cpp` 新增反馈输入和两条严格诊断。分开核对两个 ARM64EC 文件名、WoW64 模块、导入导出及混合架构信息。撤销该试验时，去掉构建参数即可。

## 链接时优化

[默认清单](default.json)按架构分别记录编译清单的 SHA-256。ARM64EC 固定为 [build.json](build.json)，WoW64 固定为 [lto.json](lto.json)。`--no-fex-lto` 对两个目标都使用 `build.json`，`--fex-lto` 则都使用 `lto.json`。回收试验仍使用 `build.json` 的编译参数和自己的成品摘要。

选择链接时优化的目标在基础配方后附加 [lto.cmake](lto.cmake)。仅给选定的核心单元加 `-flto=full`，只向对应 Windows DLL 的链接步骤传入 LTO 参数。ARM64EC 将 `RegisterAllocationPass.cpp` 与定义 IR 属性查询函数的 `IRDumper.cpp` 一起优化，保留混合架构的其他边界。WoW64 选择除 `DiskCache.cpp`、`InterpreterFallbacks.cpp` 和 `FPState.cpp` 以外的 57 个核心单元。全局 LTO、Windows 封装和第三方库保持原有设置。

[lto.json](lto.json) 固定基础编译配方、附加脚本和每个目标的实际范围。`sources` 按完整编译命令及对应对象提取位码源文件名，以 `FEXCore/Source/` 为根，路径用斜线分隔。按字典顺序排列，每行含一个 UTF-8 路径和末尾的 LF，记录整个列表的 SHA-256。`module` 为完整 DLL 的 SHA-256。中间位码可能含不同的编译目录和行位置，不能代替成品核对。

`--fex-wide-lto` 在以上脚本后追加 [wide.cmake](wide.cmake)，只为 ARM64EC 再选 51 个单元。保留 `JitSymbols.cpp`、`DiskCache.cpp`、`Core.cpp`、`InterpreterFallbacks.cpp`、`FPState.cpp`、`LongJump.cpp` 和 `Telemetry.cpp` 为原生对象，以保持有序导入及内联汇编边界。原来的两个单元仍只应用一次 `-flto=full`。WoW64 的编译命令和两个目标的链接参数保持原样。[wide.json](wide.json) 固定 `lto.json` 的摘要、附加脚本和 ARM64EC 目标的 53 个来源及成品摘要。该构建使用独立标识，不增加应用内的指令开关。

更新时在两个不同长度的干净路径重新编译。比较两份完整 DLL、导入库、模板的有序导入和导出、ARM64EC 混合入口与跳板，分别确认 60 个核心单元、五个反馈单元和两个目标的位码范围。不要跳过普通版或可选版的校验。首遍转译和命中查询应分开复测，另核对生成代码、双向页映射和用户程序的输出。

[普通构建与原模板回退](../../../Docs/CPU转译.md#普通构建与回退)
