<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
<!-- Copyright (c) 2026 GeekerwanLab. See ../../legal/LICENSE-EXCEPTION.md for the Madeira Converter Exception. -->

# GLaDiOS 的 Windows 转译器源码增量

[标准构建](../../Docs/CPU转译.md)从固定的 BCD 0.1.1023 源码还原两棵独立的 FEX 源树。只在临时目录中编译 Windows 模块。安装模板和静态引擎缓存原样保留。使用已有的构建缓存即可离线工作。

[清单](series.json)列明所有增量、顺序及各目标的输入和输出 SHA-256。[构建器](../../Tools/Build/translator.py)还对清单本身做独立校验，逐个核对实际变更路径。Darwin 的对照规则只在主机测试时使用。

| 文件 | 内容 |
| --- | --- |
| [IRPasses](IRPasses.patch) | 编译单元、标志计算、工作队列和寄存器分配 |
| [AddressTables](AddressTables.patch) | 解码次序、编译入口与代码页登记 |
| [Branches](Branches.patch) | 跳转目标与返回标签 |
| [Instructions](Instructions.patch) | 两目标可手动启用的标量、SIMD 和位域优化 |
| [ARM64EC](ARM64EC.patch) | 64 位入口规则和可选的 LEA、条件复制与 SETcc |
| [WoW64](WoW64.patch) | 32 位入口规则、地址窗口和特性检查 |
| [ZeroScrub](ZeroScrub.patch) | 按页检查新分配的查找表和返回栈，仅清零有残留内容的页 |
| [Emission](Emission.patch) | 按实际取指范围检查权限，按需记录子块符号，修复内存 JIT 重试时的来宾指令位置 |
| [Darwin](Darwin.patch) | Apple 芯片主机对照时保留系统寄存器 |

这些是 GLaDiOS 针对 1023 基线的项目改动。完整实验输入另见[下游审查版本](https://github.com/Yunfei-Geekerwan/GLaDiOS-fex/tree/8d3687360b9be21bacbf3a4d67540bf1d2c14d27/GLaDiOS/1023)。两者使用各自的清单和补丁顺序。此处的更改不涉及上游 FEX 工程的默认配置。

保留 [FEX 的 MIT 许可](../../legal/LICENSES/MIT-FEX.txt)、Madeira 和 [BCD 署名与附加条款](../Base/Notices/)。GLaDiOS 对转译器的新增部分使用 GPL-3.0-or-later 及 [Madeira Converter Exception](../../legal/LICENSE-EXCEPTION.md)。
