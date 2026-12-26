# BCD 0.1.1023 基线补丁与校验归档

本目录保存基于 [BCD 0.1.1023 基线归档](https://github.com/GeekerwanLab/GLaDiOS/releases/tag/v0.1.1023-iv)（原上游 release tag 已移除）的历史补丁集、简中词表、许可声明与校验清单，供 [`Tools/Build/restore.py`](../../Tools/Build/restore.py) 在干净源码上还原基线工程。原始源码归档、签名、游戏、个人配置与运行日志均未提交在本目录。许可证与原作者说明见 [`Notices/`](Notices/)。

> 从源码还原、组件测试与生成通用 Release IPA 的完整流程，请直接查阅 [源码构建与测试](../../Docs/构建.md) 与 [新 Mac 构建指南](../../Docs/Mac构建.md)。

## 目录内容

| 内容 | 文件 / 目录 | 说明 |
| --- | --- | --- |
| FEX 共用补丁 | `patches/shared.patch` | ARM64EC 与 WoW64 目标各应用一次 |
| 64 位补丁 | `patches/arm64ec.patch` | 共用补丁后应用 |
| 32 位补丁 | `patches/wow64.patch` | 独立的 WoW64 目标使用 |
| Wine 补丁 | `patches/wine.patch` | 线程接口与浮点分类修正 |
| Madeira D3D12 补丁 | `patches/d3d12.patch` | 基线 D3D12 与天空修复 |
| 启动器与简中资源 | `LocalChinese/` | 简中译文表与本地化输入 |
| 来源与校验 | `provenance.json`、`*source-hashes.json`、`rebuild.json` | 记录上游基线摘要、文件变更与重构输入 |

简中译文在 `LocalChinese/zh-Hans.json` 中维护。静态翻译按用途分为 `exact` 与 `other` 两组，键不能重复。启动器显示词典取 `exact` 和 `phrases`，系统本地化表取 `exact` 与 `other`。

## 独立校验脚本

以下工具保留给基线回归使用（需传入本地解压后的未修改 `bcd-0.1.1023` 目录与对应 `BCD-source.tar.xz` 路径）：

```sh
python3 -B Runtime/Base/apply_source.py "$STOCK" --archive "$ARCHIVE"
python3 -B Runtime/Base/apply_source.py "$STOCK" --wow
python3 -B Runtime/Base/host_checks.py --stock "$STOCK"
```

`apply_source.py` 严格核对本基线交付的摘要；如需基于修改后的源码开发，请先在独立副本上操作或使用 `Tools/Build/restore.py` / `Tools/Build/device.py`。

## 压缩已签名包

```sh
python3 -B Runtime/Base/compact.py <input.ipa> <output-slim.ipa>
```

适用于常规单卷 IPA。可用 `--library` 指定已安装的 `libdeflate` 动态库，缺失时回退到系统 ZIP 高压缩。目标必须是新路径。工具保留安装内容并校验输出与签名，不会重签、安装或修改设备授权。
