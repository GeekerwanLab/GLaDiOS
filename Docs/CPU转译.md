<!-- SPDX-License-Identifier: GPL-3.0-only -->
<!-- Copyright (c) 2026 GeekerwanLab. Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md. -->

# Windows CPU 转译器的构建与验证

**普通版只为 WoW64 默认启用链接时优化。** ARM64EC 和 WoW64 均从已校验的 1023 源码重建，采用 Apple M1 指令排程和五个编译单元的分支反馈。主转译器无需另备检出或应用内设置。配套构建还会自动核验并按需下载 [Steam 版《荒野大镖客 2》的专用输入](RDR2.md)。重建会增加打包时间和临时空间。

| 选择 | 读取的输入 | 指令优化 | 代码缓存 |
| --- | --- | --- | --- |
| 省略 FEX 参数 | 1023 原始源码与[默认目标清单](../Tools/Build/FEX/default.json) | 两个目标均用排程和反馈，WoW64 另加链接时优化 | 原版 |
| `--no-fex-lto` | 1023 原始源码与[基础编译配置](../Tools/Build/FEX/build.json) | 两个目标只用排程和反馈 | 原版 |
| `--fex-lto` | 1023 原始源码与[链接优化配置](../Tools/Build/FEX/lto.json) | 在默认配置上另给 ARM64EC 两个单元启用链接时优化 | 原版 |
| `--fex-wide-lto` | 1023 原始源码与[扩展链接配置](../Tools/Build/FEX/wide.json) | 试验 ARM64EC 53 个、WoW64 57 个单元的链接时优化 | 原版 |
| `--fex-core-feedback` | 1023 原始源码与[独立反馈清单](../Tools/Build/FEX/core6.json) | ARM64EC 仅为 Core.cpp 增加六条函数反馈，WoW64 沿用普通版 | 原版 |
| `--template-fex` | 原 iv 模板 | 隐藏这些设置 | 原版 |
| `--fex-link-lifetime CHECKOUT` | 原始 1023 与[块链接页回收清单](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/f1e64bf5b7815bd1a5eb8ec9cd0da82039dbefa4/GLaDiOS/1023/research/block-links-lifetime/series.json) | 基础配置不加链接优化，另测最终回收，不提供指令开关 | 原版 |
| `--standard-fex CHECKOUT` | [标准候选清单](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/25494c627e21037bca6afbc3294c4cffea4fe9db/GLaDiOS/1023/standard/series.json) | 默认关闭，可独立开启 | 保留原版文件名、版本与失效逻辑 |
| `--standard-fex CHECKOUT --fex-apple-tune` | 同一标准候选，试用 Apple M1 指令排程 | 六项默认关闭，仅支持配置文件和高级设置 | 与标准候选相同 |
| `--source-fex CHECKOUT` | [第二轮实验清单](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/8d3687360b9be21bacbf3a4d67540bf1d2c14d27/GLaDiOS/1023/series.json)或[第一轮](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/8a49c630d35a2340189f13acae5cb1fb4287aefe/GLaDiOS/1023/series.json) | 条件满足时默认开启，可独立关闭 | 使用独立进程键与 FXCC 版本 |
| `--research-fex CHECKOUT --variant scalar` | 单独锁定的跨基本块标量候选 | 默认尝试标量，其余关闭 | 与标准候选相同 |
| `--research-fex CHECKOUT --variant scalar-rip` | 单独锁定的标量与寻址候选 | 默认尝试标量，RIP 等其余项关闭 | 与标准候选相同 |
| `--research-fex CHECKOUT --variant scalar-mask` | 本地标量比较研究输入 | 默认尝试标量，比较掩码等其余项关闭 | 与标准候选相同 |
| `--research-fex CHECKOUT --variant integer` | 本地整数研究输入 | 默认尝试标量，四项整数改写等其余项关闭 | 与标准候选相同 |
| `--research-fex CHECKOUT --variant vector` | 本地向量研究输入 | 默认尝试标量、MOVMSKPS 与 BLENDV 掩码，其余关闭 | 与标准候选相同 |
| `--research-fex CHECKOUT --variant wow64-absolute` | 本地 32 位寻址研究输入 | 默认尝试标量，绝对寻址等其余项关闭 | 与标准候选相同 |

[更换转译器源码的旧提案](https://github.com/GeekerwanLab/GLaDiOS/pull/95)保留为草稿。低电量真机复验中，标准候选在不同输入上出现相反的冷转译结果，暂不将该下游源码设为默认。个人下游的[标准候选归档](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/pull/3)与应用原审查提交 `6290717` 使用相同的转译器输入，清单 SHA-256 为 `ddba1fbc3fa494ca18cb7cebc5b65e287771d827f1d1805f15901944688b73f6`。历史测量只适用于原受测版本。将候选改为默认值前，须由维护者按[组织贡献规范第 4 节](https://github.com/GeekerwanLab/.github/blob/main/CONTRIBUTING.md#4-cross-repository-change-workflow)完成依赖评审和合入、带校验和的版本发布、主应用依赖锁和声明更新，再重新验收。本地标准候选仍需显式指定检出，与普通构建为指定游戏加载的独立输入分开。

## 普通构建与回退

在[新 Mac 构建环境](Mac构建.md)使用以下命令，选择未使用的构建号。第一份采用默认配置。第二份只关闭 WoW64 的链接时优化，保留两种架构的排程和反馈。第三份保留 iv 模板中的原始模块。

~~~sh
python3 -B Tools/Build/device.py --build fexopt01
python3 -B Tools/Build/device.py --build fexbase01 --no-fex-lto
python3 -B Tools/Build/device.py --build fexiv02 --template-fex
~~~

两种架构各有 60 个核心编译单元使用 `-mtune=apple-m1`，保留现有目标 CPU、ARMv8-A 和 CRC。只给译码、寄存器分配、标志消除、指令分派和 ARM64 发射五个单元增加 [Clang 分支计数](../Tools/Build/FEX/README.md)。构建器校验计数、编译选项、模块摘要、Wine 标记和导入导出，再写入临时应用。校验失败会停止，使用新构建号与 `--template-fex` 可直接回退。

本配置只改变转译器本身的编译方式。应用不会采集游戏数据，不改变客体代码缓存的格式或失效规则。旧版 IPA 仍使用原来打包的转译器。要试用新的客体指令改写或逐游戏手选，需要另选对应的源码构建。

### 按目标选择链接时优化

普通版和只关闭链接优化的 `--no-fex-lto` 版都保留[指定游戏的专用转译器](RDR2.md)。从 Steam Dock 启动《荒野大镖客 2》时，两者默认选用相同的专用模块。`--fex-lto`、`--fex-wide-lto`、`--fex-core-feedback`、回收试验与其他显式试验包不附带第二套 DLL。做对照时请用其他游戏。

普通版在 WoW64 的 57 个核心单元启用完整 LTO，保留磁盘缓存、解释器回退和浮点状态三个单元的原生对象。ARM64EC 的两个 DLL 沿用基础配置的成品。给 `device.py` 加上 `--fex-lto` 可让 ARM64EC 的寄存器分配和 IR 属性查询也一起优化。对照时保持同一个提交、缓存和其余参数，另选构建号。

~~~sh
python3 -B Tools/Build/device.py --build fexlto01 --fex-lto
python3 -B Tools/Build/device.py --build fexwide01 --fex-wide-lto
~~~

使用 `--fex-wide-lto` 可把 ARM64EC 的优化范围从两个单元扩大到 53 个，WoW64 仍使用相同的 57 个单元。与 `--fex-lto` 做同一游戏的对照，分别检查首次转译和重复进入同一段代码的耗时。扩展范围会影响打包开销，首次转译更快时也可能遇到重复查找变慢。移除该参数即可回到普通构建。

两套目标的编译选项、位码来源与成品摘要分别检查。若链接优化校验失败，构建会停止。要单独撤销链接时优化，可用 `--no-fex-lto` 重新构建。这些选择只影响打包。见[适用范围与验证](../Tools/Build/FEX/README.md#链接时优化)。

在 Mac 上，用 Darwin 转译核心对照[原有排程和反馈版](https://github.com/GeekerwanLab/GLaDiOS/pull/153)的 Apple 链接程序。测量同一批入口的首遍转译加 1、8、64、256 或 1,024 遍重查的线程 CPU 时间。WoW64 对应的主机配置在两种输入（DLL、EXE）和两种排列（顺序、打乱）下，20 项中位节时为 4.15% 至 7.42%。单看第一次重查，合计慢 1.14%。x64 两单元版在打乱的 DLL 输入重查 1,024 遍后合计慢 1.97%，因此保留为试验。链接时优化可能增加打包耗时和内存需求。不能用这些耗时推算手机游戏帧率。

### 单独验证 Core.cpp 的分支反馈

在同一个提交上，先按普通配置打包，再换一个构建号进行对照。

~~~sh
python3 -B Tools/Build/device.py --build fexcore01 --fex-core-feedback
~~~

这个选择保留普通版的五个反馈单元和 WoW64 链接优化。只有 ARM64EC 的 `Core.cpp` 加载[另外六条函数记录](../Tools/Build/FEX/README.md#独立的-corecpp-反馈)。包内标识为 `optimized-core-feedback`，`GLaDiOSFEXSeries` 记录独立清单摘要。它与其他转译器构建参数互斥，不增加游戏内开关。移除参数并换构建号即可恢复普通配置。

主机转译核心在部分首译任务中执行的指令较少，热运行的总体指令数未见明确改善。实际耗时还受代码布局、缓存和设备状态影响。请分开测试首次转译、重复查找和预热后的运行时间。

### 共享表关闭时回收块链接页

回收试验沿用排程和分支反馈。比较时请用 `--no-fex-lto` 单独构建对照包。只有在最后一份共享表引用释放时，才销毁当前块链接表并归还它独占的资源页。退出单个线程后，其他线程仍可能持有同一张表。这里不改变运行中的清空和查找路径，也不降低资源在使用过程中的峰值。

先准备[新 Mac 构建环境](Mac构建.md)，然后在应用项目运行以下命令。锁定的[个人研究输入](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/pull/7)单独检出，不能叠加其他 FEX 构建参数。去掉 `--fex-link-lifetime` 及其路径、换一个构建号即可回到普通优化版。

~~~sh
LINK_FEX="$(mktemp -d)/fex"
git init -q "$LINK_FEX"
git -C "$LINK_FEX" fetch --depth=1 https://github.com/Yunfei-Geekerwan/GLaDiOS-fex.git f1e64bf5b7815bd1a5eb8ec9cd0da82039dbefa4
git -C "$LINK_FEX" checkout --detach FETCH_HEAD
python3 -B Tests/Runtime/Translation/check_compiler.py --fex-link-lifetime "$LINK_FEX"
python3 -B Tools/Build/device.py --build links01 --fex-link-lifetime "$LINK_FEX"
~~~

主机检查使用空表和 256 个无回调的整数节点。分别放下两个持有者，核对各次分配仅在最后一份引用消失时释放。两种架构另按原有入口核对译码、生成字节与地址映射。主机构建不运行 Windows 模块。

回收会增加关闭时间。在独立的 Mac 表操作中，空表额外约 0.86 微秒，32,768 个节点按顺序和乱序插入时分别额外约 92 和 208 微秒。实际游戏是否走到最终析构、目标系统是否成功回收和并发换代行为仍需验证。没有真机内存或帧率结论。

## 选择构建方式

各 FEX 构建方式互斥。选择未使用的构建号，用同一个应用提交和相同的其他参数做比较。构建不会自行安装应用。缺少 Metal Shader Converter 且只验证 CPU 时可统一加 `--omit-msc`，这类包缺少 D3D12 的 DXIL 转换器。

下面先在独立目录取得标准候选。已有此提交时直接将 `STANDARD_FEX` 设为检出根目录。构建器只读取选定的清单和列出的增量，不执行检出内的构建脚本。

```sh
STANDARD_FEX="$(mktemp -d)/fex"
git init -q "$STANDARD_FEX"
git -C "$STANDARD_FEX" fetch --depth=1 https://github.com/Yunfei-Geekerwan/GLaDiOS-fex.git 25494c627e21037bca6afbc3294c4cffea4fe9db
git -C "$STANDARD_FEX" checkout --detach FETCH_HEAD
python3 -B Tools/Build/device.py --build fexstd01 --standard-fex "$STANDARD_FEX"
python3 -B Tools/Build/device.py --build fexiv01 --template-fex
```

第二轮实验沿用原来的选项。标准候选检出也保留第二轮实验输入。传入同一检出时，`--source-fex` 读取 `GLaDiOS/1023/series.json`，`--standard-fex` 读取 `GLaDiOS/1023/standard/series.json`。两个位置各自校验，缺失或不匹配时中止。

```sh
FEX_CHECKOUT="$(mktemp -d)/fex"
git init -q "$FEX_CHECKOUT"
git -C "$FEX_CHECKOUT" fetch --depth=1 https://github.com/Yunfei-Geekerwan/GLaDiOS-fex.git 8d3687360b9be21bacbf3a4d67540bf1d2c14d27
git -C "$FEX_CHECKOUT" checkout --detach FETCH_HEAD
python3 -B Tools/Build/device.py --build fexexp01 --source-fex "$FEX_CHECKOUT"
```

### 试用 Apple M1 指令排程

只在构建标准候选时加 `--fex-apple-tune`。用新构建号分别打包，保持其他参数一致。去掉此参数即可构建原标准候选。指定 `--template-fex` 可退回 iv 模板。

```sh
python3 -B Tools/Build/device.py --build fextune01 --standard-fex "$STANDARD_FEX" --fex-apple-tune
```

[排程设置](../Tools/Build/fex-apple.cmake)只给两个 Windows 目标各自的 57 个 `FEXCore_object` 编译单元追加 `-mtune=apple-m1`。ARM64EC 保留 Cortex-A78，WoW64 保留通用 CPU，均沿用 `-march=armv8-a+crc`。构建器校验实际编译命令。环境变量 `FEX_MTUNE` 不会启用此选项。

在独立的 Mac 主机回放中，LLVM-MinGW Clang 22 编译的 Darwin 目标每项测了 48 组正反对照。首次转译耗时的中位降幅为 x64 的 1.21% 和 WoW64 的 0.76%。x64 二次查询耗时中位增加 1.22%，未通过多重比较校正。换用 Apple Clang 后，首次转译未见显著改善。尚未验证手机游戏表现，因此只提供显式选择。

## 研究构建

研究构建要求同时指定 `--research-fex` 和 `--variant`。`scalar` 和 `scalar-rip` 的输入来自[个人下游归档评审 #4](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/pull/4)的[固定提交 `f4fca07e87911a38bb17d78875772986f24dcfc4`](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/tree/f4fca07e87911a38bb17d78875772986f24dcfc4/GLaDiOS/1023/research)。每种构建只接受下表中自己的清单和增量。缺失或摘要不符会停止构建。标准候选、两份旧实验检出和模板的选择规则保持原样。

| 参数 | 相对检出根目录的路径 | 清单 SHA-256 |
| --- | --- | --- |
| `scalar` | [`GLaDiOS/1023/research/scalar/series.json`](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/f4fca07e87911a38bb17d78875772986f24dcfc4/GLaDiOS/1023/research/scalar/series.json) | `4bc5ac134dadffa367aea6ee4e9a2a49658d60d45f779041a1d7ef79c4a766a4` |
| `scalar-rip` | [`GLaDiOS/1023/research/scalar-rip/series.json`](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/f4fca07e87911a38bb17d78875772986f24dcfc4/GLaDiOS/1023/research/scalar-rip/series.json) | `1abb4540946f7cd0e2cb1d23e164bce6bab6e29e7c837f2b515ed512c9c87e42` |
| `vector` | [`GLaDiOS/1023/research/vector/series.json`](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/b223758490228e01948b58929e78e09e9245a9a9/GLaDiOS/1023/research/vector/series.json) | `5a9cf216fc90035a5a1cbe631eaf31dd8a8fb1469d98632aac01930439c9c263` |
| `wow64-absolute` | [`GLaDiOS/1023/research/wow64-absolute/series.json`](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/b223758490228e01948b58929e78e09e9245a9a9/GLaDiOS/1023/research/wow64-absolute/series.json) | `fc387b79a4415d5020b205266e367ab2a0d25dc303230b83db009657f09f32d0` |
| `scalar-mask` | [`GLaDiOS/1023/research/scalar-mask/series.json`](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/7727fc5a32772081a978938f5aa45ae1300b8d26/GLaDiOS/1023/research/scalar-mask/series.json) | `6fb84013fa63c60fb30b9da69584d2eb0d4b68ec81199b997ef82ee49139fcad` |
| `integer` | [`GLaDiOS/1023/research/integer/series.json`](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/7727fc5a32772081a978938f5aa45ae1300b8d26/GLaDiOS/1023/research/integer/series.json) | `22a136495f9f0237310d967f1ea758ba3c72312dd8747847f77e7156e738bf8f` |

`vector` 和 `wow64-absolute` 来自[个人下游归档评审 #5](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/pull/5)的[固定提交 `b223758490228e01948b58929e78e09e9245a9a9`](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/tree/b223758490228e01948b58929e78e09e9245a9a9/GLaDiOS/1023/research)。该版本也保留原始的标量和 RIP 目录，四种选择都可用。旧的 `f4fca07e` 只含前两种研究输入。

`scalar-mask` 和 `integer` 来自[个人下游归档评审 #6](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/pull/6)的[固定提交 `7727fc5a32772081a978938f5aa45ae1300b8d26`](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/tree/7727fc5a32772081a978938f5aa45ae1300b8d26/GLaDiOS/1023/research)。该提交包含全部六种研究输入。已有这份检出时，将 `RESEARCH_FEX` 设置为其根目录即可。以下构建命令任选一条，使用未占用的构建号。

~~~sh
RESEARCH_FEX="$(mktemp -d)/fex"
RESEARCH_REV=7727fc5a32772081a978938f5aa45ae1300b8d26
git init -q "$RESEARCH_FEX"
git -C "$RESEARCH_FEX" fetch --depth=1 https://github.com/Yunfei-Geekerwan/GLaDiOS-fex.git "$RESEARCH_REV"
git -C "$RESEARCH_FEX" checkout --detach FETCH_HEAD
test "$(git -C "$RESEARCH_FEX" rev-parse HEAD)" = "$RESEARCH_REV"

python3 -B Tools/Build/device.py --build fexs01 --research-fex "$RESEARCH_FEX" --variant scalar
python3 -B Tools/Build/device.py --build fexr01 --research-fex "$RESEARCH_FEX" --variant scalar-rip
python3 -B Tools/Build/device.py --build fexv01 --research-fex "$RESEARCH_FEX" --variant vector
python3 -B Tools/Build/device.py --build fexw01 --research-fex "$RESEARCH_FEX" --variant wow64-absolute
python3 -B Tools/Build/device.py --build fexmask01 --research-fex "$RESEARCH_FEX" --variant scalar-mask
python3 -B Tools/Build/device.py --build fexint01 --research-fex "$RESEARCH_FEX" --variant integer
~~~

**表中六种研究构建在清单摘要匹配时默认尝试标量，只有 `vector` 另请求两个向量开关。** Wine 依次读取全局配置和最终的单游戏配置后，应用才为仍缺失的键设置本次启动的请求。继承值、配置锁和显式的 `0`、空值或其他值都优先于自动请求。请求不会写入文件。会话结束、失败或重试时恢复这些转译器选项的进程初始值。应用识别到调试、单步或完整自修改检查时不追加请求。临时工具、安装脚本及可检测到的配置读写失败也不自动开启，既有显式设置仍按模块原规则判断。

「默认尝试」与「请求开启」说明本次配置意图。模块仍会检查 AFP、SVE、架构及缓存条件，启动日志中的 `scalar fold=`、`WoW64 bitfields=` 行里的 `scalar=`、`MOVMSKPS=` 与 `BLENDV masks=` 可核对模块许可。具体指令还需满足匹配条件。研究构建不进入标准版的手选调优，也不沿用此前的手选批准。

要回到先前的关闭状态，在高级设置选「关闭」，或在单游戏配置中将 `env.GLADIOS_FEX_SCALAR`、`env.GLADIOS_FEX_MOVMSKPS`、`env.GLADIOS_FEX_BLEND_MASK` 中对应的项分别设为 `0`，完整退出并重开 GLaDiOS。空值显示为「已设空值（关闭）」。选择「默认尝试」会移除全局覆盖，包括显式空值。单游戏配置仍优先。普通模板不显示这些开关。若材料混用了 UTF-8 和旧编码，删除某一项会让其余字节切换解码方式时，应用保留原文件。可先将原始配置另存为 UTF-8 再编辑。

研究构建只在寄存器高位能够确定为零时省去标量结果合并。分别检查 XMM 的高 96 位和高 64 位。控制流汇合时，所有前驱都需要提供相同保证。外部入口和尚未处理的回边按未知处理。加减乘除、最小值、最大值、平方根、部分比较和转换仍按原顺序执行，保留精度、舍入方式、状态标志和指令位置标记。额外分析可能增加首次转译时间。

`scalar-rip` 在 64 位程序中另提供 `env.GLADIOS_FEX_RIP_LOADS`。相邻浮点或向量读取可以共用同一基本块里的基址。每次读取仍单独执行，宽度、顺序和故障位置保持不变。遇到分段、地址长度覆盖、重定位、可修补位移、向量 TSO、调试或完整自修改检查时保留原路径。该项独立于 LEA 开关。寄存器压力及代码布局变化可能导致回退。

`vector` 同时请求已有的跨块标量优化与两个向量开关。硬件 AFP 开启时，模块会跳过标量优化，两个向量开关仍各自判断。只想保留向量请求时，在全局或单游戏配置中写入 `env.GLADIOS_FEX_SCALAR = 0` 并完整重启。`env.GLADIOS_FEX_MOVMSKPS` 用整数向量运算提取四个单精度数的符号位。`env.GLADIOS_FEX_BLEND_MASK` 在完整的向量比较结果符合选择宽度时省去掩码移位。旧的 SIMD 开关仍独立，默认关闭。

`wow64-absolute` 的标量请求适用于两个模块，AFP 生效时会被拒绝。此构建只给 32 位程序增加 `env.GLADIOS_FEX_WOW64_ABSOLUTE_LOADS`，在同一基本块内为相邻读取复用基址，仍分别执行每次读取。部分游戏会变慢，首次转译也可能更久。

**已有 SIMD 设置的游戏。** `wow64-absolute`、`scalar-mask` 和 `integer` 在本次启动读取到 `env.GLADIOS_FEX_SIMD = 1` 时保留用户的选择，不再自动请求标量。部分 CPU 绘图场景同时开启两者会变慢。要同时使用，请明确写入 `env.GLADIOS_FEX_SCALAR = 1`。当最终生效的 SIMD 设置为关闭时，仍默认尝试标量。已有标量值、空值和配置锁仍然优先，改动后请完整退出并重启。

自动调优在交接前和成功计分前复核研究包支持的全局及单游戏设置，包括大小写不同的环境变量名。相关值在交接前变化时撤回本次性能试验。若本局未确认 Wine 导出的设置、实际请求与预期不符，或计分时发现设置有变，则跳过本次成功成绩。玩家明确否决和运行失败仍按原规则回退。配置接近 64 KiB 时应先精简内容。交接后追加的环境值可由 Wine 读取，原生读取器只看前 65,535 字节。

`vector` 与 `wow64-absolute` 都不含 RIP 相对加载开关。调试、逐条自修改检查、持久缓存、代码映射或重定位路径会跳过新增优化。启动日志反映模块请求状态，实际应用范围还受每次编译的限制。手动调优仍只接受标准候选的六项。下方的标量与寻址历史结果不适用于其他候选。

### 标量比较和整数指令

`scalar-mask` 和 `integer` 都保留六项基本设置，其中三项适用于 32 位程序。两种构建只默认请求标量。已有的全局、单游戏和继承值仍然生效。新增的五项分别出现在对应构建中，均支持 ARM64EC 与 WoW64。修改后完整退出并重新打开应用。模块日志只能确认启动条件，实际改写还取决于目标指令。

- `scalar-mask` 要求 AFP 关闭且标量运算已经生效。掩码开关本身不会强制开启标量。如果之前已手动打开掩码，新增的标量请求可能让它首次生效。要撤销这项联动，显式关闭标量或单独关闭掩码。对照时保持 `env.GLADIOS_FEX_SCALAR = 1`，只切换 `env.GLADIOS_FEX_SCALAR_MASK` 的 0 与 1。查看模块日志中的 `scalar compare masks=`。
- `integer` 提供窄整数比较、零扩展后右移、移位与算术运算合并、整数乘加四项。可分别开启，日志中的 `narrow cmp=`、`movzx shr=`、`shift ALU=` 和 `product ALU=` 按此顺序列出。

**整数候选保留原有的异常恢复差异。** [归档的主机对照](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/7727fc5a32772081a978938f5aa45ae1300b8d26/GLaDiOS/1023/research/integer/README.md#正确性边界)中，普通整数读取触发异常后，部分已定义的算术标志与手工计算不符。原 `scalar`、整数候选四项全关、相关选项单开以及四项全开各有 64/240 次出现差异，输入相同。关闭四项无法消除这一差异。

要撤回某项，将它显式设为 0 后重启。删除单游戏配置行会恢复继承全局设置。要恢复原始 iv 模板，请在重新构建时指定 `--template-fex`。其他构建隐藏不支持的键并保留原有配置，切回时仍可能重新生效。

[逐项检查](../Tests/Runtime/Translation/check_later.py)由运行检查调用，覆盖两种架构。用同一候选分别检查关闭、单开、再关闭时的代码和结果，核对标志、输入、输出、来宾入口及页面登记。应命中的样例检查目标指令数量的变化，应回退的样例逐字节比较代码与映射。标量掩码还检查单独开启时是否保留原路径。此检查不衡量游戏性能，也不涵盖上面提到的异常恢复差异。

~~~sh
python3 -B Tests/Runtime/Translation/check.py --research-fex "$RESEARCH_FEX" --variant scalar-mask
python3 -B Tests/Runtime/Translation/check.py --research-fex "$RESEARCH_FEX" --variant integer
~~~

### 标量与寻址候选的主机检查

主机测试可用下列命令，指定其他缓存时分别加上 `--cache`。第一项直接检查关闭各项时两种架构的解码、JIT 和映射，不经过应用的启动请求。第二项还核对启用时的分支汇合、循环回边、混合宽度、YMM 高位、同址重读及保护页故障。验证纯标量候选时改用 `--variant scalar`，跳过仅适用于额外寻址开关的检查。

~~~sh
python3 -B Tests/Runtime/Translation/check_compiler.py --research-fex "$RESEARCH_FEX" --variant scalar-rip
python3 -B Tests/Runtime/Translation/check.py --research-fex "$RESEARCH_FEX" --variant scalar-rip --wow64
~~~

### 研究结果与限制

2026 年 12 月 27 日的 iOS 模拟器对照使用 Apple 芯片 Mac、x64 回放和线程 CPU 时间。测试工具基于应用提交 `9988792`，两份清单及增量与本节固定输入逐字节一致。下表将旧标准候选单开标量与 `scalar-rip` 同开标量和 RIP 寻址比较。每行先把四个场景等权汇总，再取 21 个正反组的中位数。负值表示耗时缩短。

| 程序与寄存器布局 | 预热后执行 | 首次编译及预链接 |
| --- | ---: | ---: |
| Arc Court，常规 | −22.21% | +4.94% |
| Arc Court，ARM64EC 模型 | −22.29% | +4.91% |
| ToyPathTracer，常规 | −3.76% | +6.30% |
| ToyPathTracer，ARM64EC 模型 | −3.48% | +4.62% |

两个程序的表现有差异。按 192 项场景对照做 Holm 校正后，Arc Court 的 8 项热执行对照全部通过，ToyPathTracer 仅 1 项通过。只在新标量上加开 RIP 时，Arc Court 两种布局分别缩短 5.26% 和 4.93%，ToyPathTracer 的额外变化均未通过校正。仅把旧标量换成新标量时，常规布局下 ToyPathTracer 的 O2 第二场景首次编译耗时增加 11.06%。建议分别试用两个开关。

实体 iPhone 的独立复验只做首次转译和预链接，**没有执行生成的动态代码**。Arc Court 每项仅 8 个配对组，新标量相对旧标量的总耗时中位变化为 +4.63%，新标量上另开 RIP 为 +2.68%。双侧精确符号检验的 p 值分别为 0.0703 和 0.2891，两项均未通过。预链接已计入总耗时。模拟器没有加载完整 Wine、图形或音频后端，以上数据不能据以推算实际手机的帧率、温度或续航。

## 替换范围

[构建器](../Tools/Build/translator.py)核对清单、每个增量和变更前后文件的摘要。它使用锁定的 BCD 0.1.1023 源码、[还原脚本](../Runtime/Base/apply_source.py)、[构建参数](../Runtime/Base/fex-make.sh)、LLVM-MinGW 和 KosmicKrisp 已校验的 CMake、Ninja。两个目标在独立目录中还原，WoW64 使用自己的补丁链和 32 位地址窗口。源码来自同一个归档，两个目标的还原结果有差异。

| 目标 | 模板中要替换的文件 | 适用改动 |
| --- | --- | --- |
| ARM64EC | `arm64ec-windows/xtajit64.dll` 和 `xtajit64-avx.dll` | 共用同一份 PE，含通用改动和下表中的指令优化 |
| WoW64 | `aarch64-windows/xtajit.dll` | 通用改动、位域和 SIMD，AFP 关闭时还包含标量优化 |

构建器检查补丁的目标文件、模板 DLL 摘要、架构、Wine 内置标志、混合架构元数据和导入导出。两个目标都通过后才写入临时应用目录。封包阶段核对三份模块的 SHA-256。安装模板、引擎缓存、`engine.lock.json`、签名身份与依赖版本保持原样。

在 IPA 的 `Payload/Madeira.app/Info.plist` 中，`GLaDiOSFEXProfile` 对普通构建为 `optimized-wow64-lto`，对 `--no-fex-lto` 为 `optimized`，对 `--fex-lto` 为 `optimized-lto`，对 `--fex-wide-lto` 为 `optimized-wide-lto`，对 `--fex-core-feedback` 为 `optimized-core-feedback`。其余构建使用 `block-links-lifetime`、`standard`、`standard-apple-m1`、`experimental` 或 `research-*`。`GLaDiOSFEXSeries` 记录对应清单的 SHA-256。普通构建使用 `default.json`，其中固定了每个目标的编译清单摘要。两种标准候选的清单摘要相同。`--template-fex` 不写这两个字段。

## 运行时开关

只有未加 `--fex-apple-tune` 的 `--standard-fex` 构建可在真机上[手选一项 FEX 实验](自动调优.md#只对这款游戏试用一项-fex-优化)，针对单款游戏测量与撤回。普通自动调优不会自行选择这些开关。切换到排程版后启动游戏会取消该游戏的手选 FEX 实验，切回后需重新选择和测量。原有的全局和单游戏显式设置仍生效。

使用带有研究开关的下游源码构建时，在「设置 › 更多 › 高级设置」中搜索 `GLADIOS_FEX` 或中文名称。先只改一项，完整退出并重新打开 GLaDiOS，再启动游戏。用相同场景比较首次加载和预热后的帧耗时。某项导致游戏变慢或显示异常时，选择「关闭」。选择「默认」会删除对应的全局覆盖。

单游戏配置中可以按下表写一行，`1` 表示请求开启，`0` 表示关闭。该游戏的行优先于全局设置。删去这一行会重新继承全局值。同一配置重复写入时，以最后一行为准。应用启动时保存转译器变量的初始值，在 Windows 启动前及结束时恢复这些初始值。原先没有的变量会被移除，不更改配置文件。模板构建隐藏转译器设置，切回源码构建后原有配置仍在。

以下优化适用于源码构建的 iOS 内存 JIT。WoW64 还要求非零地址窗口、未启用 AVX、未设置 `BCD_DISABLE_WOW_LOOKUP=1`。LEA、条件复制和 SETcc 只在 ARM64EC 启用。磁盘缓存、预生成代码缓存、代码缓存验证、SVE 或 `MADEIRA_FEX_LOCAL_OFF=1` 时保留原指令路径。标量优化也要求 AFP 关闭。可在启动日志中查找 `GLaDiOS: scalar fold=`、`GLaDiOS: branch moves=` 或 `GLaDiOS: WoW64 bitfields=` 核对实际状态。

| 单游戏配置 | 请求开启的优化 | 保留原路径的情况举例 |
| --- | --- | --- |
| `env.GLADIOS_FEX_SCALAR = 1` | 标量运算省去多余的高位合并，研究构建还会检查前驱基本块 | 不能确认保留位全零、AFP 开启 |
| `env.GLADIOS_FEX_SIMD = 1` | 简化单元素重排、等值寄存器重排和比较后的字节掩码 | 拷贝源被改写、掩码缺少完整的 128 位比较定义 |
| `env.GLADIOS_FEX_BITFIELDS = 1` | 移位与连续掩码合为 UBFX 或 UBFIZ | 目标寄存器不同、需要写标志、掩码不连续或跨指令位置标记 |
| `env.GLADIOS_FEX_LEA = 1` | ARM64EC 上直接按 32 位计算 LEA 的低 32 位 | 分段或地址长度前缀、重定位、可修补位移、实际内存访问、异源运算覆盖索引 |
| `env.GLADIOS_FEX_BRANCH_MOVES = 1` | 条件分支和一条寄存器复制改为条件选择 | 独立复制、访存、回边、需要保留中断检查或额外的指令位置标记 |
| `env.GLADIOS_FEX_SETCC = 1` | SETcc 写低字节时省去不必要的合并 | 同一块内未证明原寄存器全零、写高字节或内存 |
| `env.GLADIOS_FEX_RIP_LOADS = 1` | `scalar-rip` 的 ARM64EC 模块复用相邻读取的基址 | WoW64、向量 TSO、重定位或调试状态 |
| `env.GLADIOS_FEX_MOVMSKPS = 1` | `vector` 的单精度符号位提取 | 双精度或 256 位操作 |
| `env.GLADIOS_FEX_BLEND_MASK = 1` | `vector` 的向量比较掩码复用 | 掩码被覆盖、比较宽度不足、跨基本块 |
| `env.GLADIOS_FEX_WOW64_ABSOLUTE_LOADS = 1` | `wow64-absolute` 的相邻绝对地址读取 | 64 位程序、分段、变址、16 位寻址、可修补位移 |
| `env.GLADIOS_FEX_SCALAR_MASK = 1` | `scalar-mask` 的标量比较掩码复用 | 标量运算未生效、AFP 开启、掩码被改写 |
| `env.GLADIOS_FEX_NARROW_COMPARE = 1` | `integer` 的 8 位或 16 位整数与常量比较 | 常量不适用或仍需保留 |
| `env.GLADIOS_FEX_MOVZX_SHR = 1` | `integer` 的零扩展读取后逻辑右移 | 中间存在部分写入或寄存器改写 |
| `env.GLADIOS_FEX_SHIFT_ALU = 1` | `integer` 的移位与加法、按位与、或、异或合并 | 宽度不同或移位结果还有其他用途 |
| `env.GLADIOS_FEX_PRODUCT_ALU = 1` | `integer` 的低位整数乘积和加法合并 | 减法或需要保留中间乘积 |

当 LEA 的基址、索引和目标是三个不同的寄存器时，只对同一基本块内已有移位加法结果的算式做简化。保留部分原指令可避免混合分支负载中实测到的布局回退。

[条件选择](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/25494c627e21037bca6afbc3294c4cffea4fe9db/GLaDiOS/1023/standard/ARM64EC.patch)在寄存器分配后检查跳过的整块，只处理向前跳过一条纯寄存器复制的情况。若同一目标刚被零扩展写入，且接下来只有 32 位比较，可直接用 W 寄存器选择。前面刚计算出 0 或 1 时，用 X 寄存器保留跳过复制时的完整旧值。两条路径都保留原块，供其他分支进入。可预测的分支有时更快，因此独立复制仍走原路径。

条件复制与 SETcc 在单步、调试符号、GDB 服务或完整自修改检查下不启用。插入指令前还会检查调试寄存器、陷阱标志、代码映射与缓存状态。日志表示模块开关状态，某个块是否符合条件取决于上述检查。

## 标准候选的改动与边界

六项全部关闭时仍然使用以下编译改动。完整回退请指定 `--template-fex`，不必改动任何游戏设置或删除用户缓存。

- [解码器](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/25494c627e21037bca6afbc3294c4cffea4fe9db/GLaDiOS/1023/standard/AddressTables.patch)直接处理入口，按最小来宾地址依次取出待解码目标。多个前驱可以指向同一地址，取出时一并移除所有副本。用已排序的基本块表识别访问过的目标，单独记录因指令重叠等原因略过的地址。
- [解码与入口表](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/25494c627e21037bca6afbc3294c4cffea4fe9db/GLaDiOS/1023/standard/AddressTables.patch)按访问顺序收集来宾入口与代码页。发生乱序时，在解码暂停或返回之前排序去重，再按地址与已解码块匹配。重新开始时释放容量超过 1,024 项的地址表。跨页登记先独立保存后续通知还要用的地址，以免在回调期间依赖原来的解码迭代器。此前的任意嵌套编译风险仍需在设备上验证。
- 编译结果按完整 64 位来宾地址排列，重复键保留首次映射。正常按序追加，乱序时在有序位置插入。查找缺失键返回空指针。每次编译最多预留 8 项入口，实际条数不受预留量限制。较高的预留量可能增加短时内存开销。
- [跳转表](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/25494c627e21037bca6afbc3294c4cffea4fe9db/GLaDiOS/1023/standard/Branches.patch)按地址排列，创建完所有目标后再查询。[返回标签](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/25494c627e21037bca6afbc3294c4cffea4fe9db/GLaDiOS/1023/standard/Branches.patch)与块主体标签分开存放，用同一块号定位。编译线程会暂时保留数组容量，超大表在下一次小图编译时释放。
- [编译阶段](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/25494c627e21037bca6afbc3294c4cffea4fe9db/GLaDiOS/1023/standard/IRPasses.patch)把四个相关的 IR 实现文件放进同一编译单元。[标志计算](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/25494c627e21037bca6afbc3294c4cffea4fe9db/GLaDiOS/1023/standard/IRPasses.patch)按本次调用保存小图、短队列和少量前驱。超出容量时使用原分配器，保留无效块号、缺失节点、链表与迭代次数检查。
- [寄存器分配](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/25494c627e21037bca6afbc3294c4cffea4fe9db/GLaDiOS/1023/standard/IRPasses.patch)把一个 SSA 值的首选寄存器和实际寄存器放在相邻的两个字节中。逆向扫描保存最近一次访问对应的值，减少重复查询。未登记类别的寄存器数量初始化为零。保留换出、回填和合并约束。
- [标志计算](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/25494c627e21037bca6afbc3294c4cffea4fe9db/GLaDiOS/1023/standard/IRPasses.patch)将仅读标志的操作和不碰标志的操作放在同一条短路径上。控制流图仍逐项核对块号，并保留原来的错误计数与日志。
- [清零检查](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/25494c627e21037bca6afbc3294c4cffea4fe9db/GLaDiOS/1023/standard/ZeroScrub.patch)用于创建查找表和返回栈。每个 16 KiB 区段先检查开头的 8 个字节，再以 256 字节为一组检查，逐字节核对末尾不足一组的部分。只有发现残留数据才写入该段。短段和未对齐起点使用相同的边界约束。
- [取指检查](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/25494c627e21037bca6afbc3294c4cffea4fe9db/GLaDiOS/1023/standard/Emission.patch)逐次核对当前字节或整个字段是否落在已知可执行区间。调试寄存器 DR7 非零、区间失效或字段跨界时，仍执行完整的断点和映射检查。不会预读后续字节。
- [指令位置表](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/25494c627e21037bca6afbc3294c4cffea4fe9db/GLaDiOS/1023/standard/Emission.patch)按预计用量预留至多 64 项，实际记录可继续增长。仅在启用块符号命名时收集子块偏移。内存 JIT 因远距离跳转或临时缓冲不足而重新生成代码时，会丢弃上一次尝试留下的指令位置，避免故障回到错误的来宾指令。

标准候选保留原来的文件区间查询、链接分配和失效逻辑。启用磁盘缓存读取或生成预编译缓存时，保留原版重试行为和持久化格式。

## 完整实验版另有的改动

显式传入 `--source-fex` 时，构建器使用下列实验版实现。关闭六个运行时开关后仍会保留这些编译和缓存改动。

- [取指检查](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/8d3687360b9be21bacbf3a4d67540bf1d2c14d27/GLaDiOS/1023/common/Fetch.patch)只在本条指令的最长范围落入已有可执行区间，且没有调试寄存器断点时复用结果。不会预读整段或扩大读取宽度。
- [内存 JIT](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/8d3687360b9be21bacbf3a4d67540bf1d2c14d27/GLaDiOS/1023/common/Section.patch)仅在有消费者时查询文件区间。[块元数据](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/8d3687360b9be21bacbf3a4d67540bf1d2c14d27/GLaDiOS/1023/common/Metadata.patch)按需记录子块符号，远跳或缓冲区不足触发重试时清掉上一次的指令偏移。测试用两条远距离奇偶分支和 4,500 条加载指令，检查保护页故障能回到第一条加载。
- [缓存版本](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/8d3687360b9be21bacbf3a4d67540bf1d2c14d27/GLaDiOS/1023/common/CacheRevision.patch)在进程键及 FXCC 头使用 `0x474c0201`，隔离可能含旧指令偏移的缓存。机器目录保持不变。新读者拒绝旧版、未知和过短的头。本版 FXCC 记录布局不变，锁定的旧读者仍能读回。首次使用可能重编，保留两代缓存会增加占用。
- [页表](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/8d3687360b9be21bacbf3a4d67540bf1d2c14d27/GLaDiOS/1023/common/BlockPages.patch)在块内保存最多两个页号，较长列表独立拥有。失效时[单次遍历](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/8d3687360b9be21bacbf3a4d67540bf1d2c14d27/GLaDiOS/1023/common/Invalidate.patch)匹配范围。[清零扫描](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/8d3687360b9be21bacbf3a4d67540bf1d2c14d27/GLaDiOS/1023/common/ZeroScrub.patch)按 128 字节归并，逐字节检查余数，避免反复写入全零页。
- [跨页登记](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/8d3687360b9be21bacbf3a4d67540bf1d2c14d27/GLaDiOS/1023/common/PageEntries.patch)只遍历一次解码器给出的地址集合。当页面列表至少有 256 项且即将扩容时，核对最近一段是否以完整的 64 位地址序列重复。只删去确认重复的完整周期，保留每个地址第一次出现的顺序。无规律的重复仍可能累积。磁盘缓存和 FXCC 读入沿用原登记方式。
- [链接表](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/8d3687360b9be21bacbf3a4d67540bf1d2c14d27/GLaDiOS/1023/common/BlockLinks.patch)优先复用已解除链接的节点，清表时重置游标。分配量跟随同一代的峰值，最后一个所有者销毁后释放页。底层分配器仍可能在新分配时处理其他线程归还的页。正常 ARM64EC 编译与链接入口会屏蔽重复通知。嵌套异常可能清除保护位，仍需真机覆盖重编、异常和旧缓冲换代重叠的情况。

第一轮实验使用旧的解码和寄存器分配。第二轮加入标准候选的入口表、标志计算与寄存器分配改动，并将指令位置映射的预留量上限提高到 128。两代使用同样的实验缓存格式。

## 在 Apple 芯片 Mac 上复现标准候选

沿用上文的 `STANDARD_FEX`。所有结果文件须使用未占用的路径。自定义缓存时，给下列命令加相同的 `--cache` 参数。在同一台 Mac 上依次运行，避免同时编译或执行其他计时任务。

~~~sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
python3 -B Tools/Build/device.py --fetch-only --standard-fex "$STANDARD_FEX"
OUT="$(mktemp -d)"
python3 -B Tests/Runtime/Translation/check_compiler.py --standard-fex "$STANDARD_FEX" --rounds 72 --results "$OUT/standard-compile.json"
python3 -B Tests/Runtime/Translation/check.py --standard-fex "$STANDARD_FEX" --sanitize --wow64 --windows-bc \
  --windows-compression --pairs 41 --results "$OUT/standard.json"
echo "$OUT"
~~~

- 编译检查在两种架构上分别构建原始和标准 FEXCore。按地址和五种乱序逐字节比较解码、JIT、入口及页面登记。计时轮数须为偶数，每两轮各执行一次正序和反序。省略 `--rounds` 只检查一致性。
- 运行检查同时验证标准指令路径与显式开启全部可用指令优化的路径。性能计时只比较原始和标准配置。两版必须共享进程缓存键，FXCC 文件逐字节相同，并能双向完整或局部重定位。
- [故障位置测试](../Tests/Runtime/Translation/check_scalar.py)用两条远距离奇偶分支和 4,500 条加载指令触发重试。原版可能将保护页上的第一条加载误报为来宾偏移 `+19`。标准候选在默认配置和开启全部可用优化时都必须恢复到 `+16`。[解码测试](../Tests/Runtime/Translation/check_invalidation.cpp)还会在已缓存的区间内分别对操作码和立即数字段设置断点，检查跨界字段、区间重置及过长指令。
- [配置测试](../Tests/Runtime/Translation/check_environment.py)使用还原的应用配置读取器、Wine 过滤逻辑和本仓库的 Swift 会话清理入口。保留原十键的 1,024 种组合，按各构建支持的键分别穷举，并检查跨组键对单独开启或关闭，去重后共 2,193 种输入。还原后运行 `bash Tools/Build/check.sh "$T/src" --standard-fex "$STANDARD_FEX"`，可从标准输入提取两个目标的实际 CPU 与调试状态条件。改用 `--research-fex "$RESEARCH_FEX" --variant scalar-mask` 或 `--research-fex "$RESEARCH_FEX" --variant integer` 可分别检查对应输入。冷转译对照在关闭所有运行时开关时进行。

界面预览可按[构建说明](构建.md)运行 `Tools/Build/simulator.py`，再用 `--fex-profile` 指定上文的构建类型，查看对应选项。不传参数时预览模板设置。界面预览不包含 Wine，也不能用来评价转译性能。

## 在 Apple 芯片 Mac 上复现实验版

首次按构建指南准备缓存。沿用上文的 `FEX_CHECKOUT`。第一轮实验可换用下文的 `PREVIOUS_FEX`，另选结果路径。下列命令从指定版本归档重新建立两套对照，使用独立临时目录，无需游戏数据、真机或签名。使用自定义缓存时，两条命令都加相同的 `--cache` 参数。结果文件须使用未占用的路径。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
python3 -B Tools/Build/device.py --fetch-only --source-fex "$FEX_CHECKOUT"
RESULTS="$(mktemp -d)/gladios-fex.json"
python3 -B Tests/Runtime/Translation/check.py --source-fex "$FEX_CHECKOUT" --sanitize --wow64 --windows-bc \
  --windows-compression --pairs 41 --link-rounds 1024 --results "$RESULTS"
echo "$RESULTS"
```

- 两目标都对提取的缓存、页扫描及队列方法运行普通检查。加 `--sanitize` 后再用 ASan 和 UBSan 运行这些方法。它不对 JIT 生成的机器码做消毒器插桩。
- 短测可省略 `--pairs`、`--results` 和 `--link-rounds`。两架构都检查整数和向量寄存器的复制、覆盖以及奇偶标志与辅助进位。x86-64 验证高位、标志、故障地址恢复、断点、重定位、缓存和自修改代码。加 `--wow64` 还会编译两份启用地址窗口的 FEXCore，运行 i686 客户代码。WoW64 模型按本机能力设置 AFP，关闭 LRCPC2。生产 WoW64 不公布 AVX，额外的 i686 AVX 用例强制该指令集，仅检验关闭优化的回退路径。测试专用的 [Darwin 补丁](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/blob/8d3687360b9be21bacbf3a4d67540bf1d2c14d27/GLaDiOS/1023/tests/Darwin.patch)为系统保留 x18，只用于本机对照。
- 计时用 Clang 从相同源码编译 SSE4.2、AVX2 和原生 arm64 版本，含归档中 Wine 使用的 BC1–5 纹理解码器。每次比对完整输出，另核对两版 FEX 的 FPSR。结果按项目打乱顺序，交替运行前后版本。
- 冷编译取 1 MiB 客户代码区内 512 或 2,048 份相同入口的平均时间，包含该入口生成的多个基本块。热执行先预热一次，再取 5 次、每次 1,048,576 次循环的中位数。两者均为单进程墙钟耗时。缓存和链接测试用线程 CPU 时间。1 和 6 个来宾上下文在一个宿主线程上轮流执行。
- 链接测试每轮将 512 个 CALL 和 512 个 JMP 指向同一跨页目标，改写目标后检验每个跳转的恢复。记录当前进程的 `phys_footprint` 相对测试起点的增量，包含进程内其他分配。它与安装包大小、游戏总内存是不同指标。

## 只比较 Windows 入口的编译

[独立编译检查](../Tests/Runtime/Translation/check_compiler.py)传入以下两份检出时，在同一次运行里建立原始 1023、上一轮和本轮三套 FEXCore。沿用上文的 `FEX_CHECKOUT`。在同一台 Mac 上用相同缓存，避免同时编译或跑其他计时任务。

```sh
PREVIOUS_FEX="$(mktemp -d)/fex"
git init -q "$PREVIOUS_FEX"
git -C "$PREVIOUS_FEX" fetch --depth=1 https://github.com/Yunfei-Geekerwan/GLaDiOS-fex.git 8a49c630d35a2340189f13acae5cb1fb4287aefe
git -C "$PREVIOUS_FEX" checkout --detach FETCH_HEAD
COMPILE_RESULTS="$(mktemp -d)/compile.json"
python3 -B Tests/Runtime/Translation/check_compiler.py --source-fex "$FEX_CHECKOUT" \
  --previous-fex "$PREVIOUS_FEX" --rounds 72 --results "$COMPILE_RESULTS"
echo "$COMPILE_RESULTS"
```

- 从锁定 LLVM-MinGW 的四个运行库提取代码段内的导出入口，另取 BCD 归档自带的 40 个 x64 和 x86 可执行文件的入口与函数符号。同一文件内相同偏移只取一次，不同程序可以包含相同启动代码。驱动只编译，不运行任何 Windows 输入或其翻译结果。来宾地址固定，地址冲突时测试会终止。
- 比较三版的解码记录。按地址顺序和五种乱序，另将两轮 GLaDiOS 源码构建生成的代码、元数据、入口偏移和双向页映射逐字节对比。只把每块末尾随进程变化的分派器引用清零，宿主入口统一记录为相对于代码缓冲起点的偏移。结果文件只保存摘要、计时和计数。
- 省略 `--rounds` 时只做一致性检查。三版计时的轮数须为 6 的倍数。每六轮覆盖三种版本的六种执行顺序。每种架构、输入和入口顺序分别统计。`cold_cpu_ns` 为完成整个列表的线程 CPU 时间，`repeat_lookup_cpu_ns` 为再次查找同一列表的时间。两者都不测来宾代码执行速度。

## Windows x64 纹理解码与压缩

`--windows-bc` 让 LLVM-MinGW 按 Windows x64 调用约定单独编译 Wine 的 BC1–5 解码器。开启 SSE4.2 和 AVX2，各用 `-O2`、`-O3` 和 `-Os`，保留编译器默认的循环展开和函数内联。输入为固定种子的 32 位随机字，避免只覆盖少数端点顺序。仅在本地执行刚编译的无导入、无基址重定位的测试程序。驱动保留代码和常量的相对位置，在切换到可执行权限前解析直接调用。

解码每次 524,288 个循环。`--windows-compression` 独立编译同一份归档中的 `stb_dxt.h`，覆盖 Alpha、BC4、BC5 及两档质量的 BC1 和 BC3。各用 SSE4.2 和 AVX2，优化级别为 `-O2`、`-Os`。压缩每次 65,536 个循环。两组均只统计热时间。压缩的输入是伪随机像素。纯色块、平滑渐变和带有大面积纯色的图标可能受益较少，少数可预测分支也可能变慢。可单独关闭条件复制复测。

JSON 的 `windows.duplicate_of` 和 `compression.duplicate_of` 分别列出代码与常量相同的项。建议保留首次出现的版本，按每项配对耗时比中位数求等权几何平均。两组分别报告，与常规测试分开统计。旧版在 AVX2 BC5 的两种展开布局中曾出现明显回退。验证时应特别比较这两项，并注意 BC1 和 BC3 的小幅变化。
