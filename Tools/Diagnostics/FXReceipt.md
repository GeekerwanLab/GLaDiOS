# 通过本地 DX12 程序验证 MetalFX 时域重建

[FXReceipt.c](FXReceipt.c) 是独立的 Windows x64 离屏测试。它通过 GLaDiOS 自带的 NGX 或 XeSS 接口创建超分辨率功能，提交 8 帧自制图案，等候 D3D12 围栏后读回输出，逐帧检查颜色与运动。整个测试不需 Steam、商业游戏、外部模型或额外 DLL。

## 编译

在仓库根目录下，将 `MINGW` 设为项目所用 LLVM-MinGW 的 `bin` 路径。默认构建 NGX 版。增加 `-DIDECK_TEST_XESS` 可单独构建 XeSS 版。两个 EXE 使用同一文件名，分别放在独立目录里。

```sh
OUT="$(mktemp -d)"
"$MINGW/x86_64-w64-mingw32-clang" -std=c11 -O2 -Wall -Wextra -Werror -mwindows -s \
    Tools/Diagnostics/FXReceipt.c -o "$OUT/FXReceipt.exe" -ld3d12 -luuid -luser32
XESS_OUT="$(mktemp -d)"
"$MINGW/x86_64-w64-mingw32-clang" -std=c11 -O2 -Wall -Wextra -Werror -DIDECK_TEST_XESS -mwindows -s \
    Tools/Diagnostics/FXReceipt.c -o "$XESS_OUT/FXReceipt.exe" -ld3d12 -luuid -luser32
printf '%s\n' "$OUT/FXReceipt.exe" "$XESS_OUT/FXReceipt.exe"
```

XeSS 版按 Intel 公开的 [通用接口](https://github.com/intel/xess/blob/main/inc/xess/xess.h) 和 [D3D12 接口](https://github.com/intel/xess/blob/main/inc/xess/xess_d3d12.h) 独立声明 x64 参数，运行时加载 GLaDiOS 提供的 `libxess.dll`。测试使用 Ultra Quality（104）、低分辨率运动矢量、反向深度和自动曝光。当前适配器在这一档以 1.5 倍重建，输出 1158 × 756 时应得到 772 × 504 的输入，便于与 NGX「性能」档比较。

## 在 GLaDiOS 里运行

| 测试版本 | 独立档案中的来源 | 系统目录桥接库 | 接口成功值 |
| --- | --- | --- | --- |
| NGX | `bcd-fx-source = ngx` | `nvngx.dll` | `00000001` |
| XeSS | `bcd-fx-source = xess` | `libxess.dll` | `0` |

1. 将 EXE 放入可写的独立目录，作为本地 64 位程序添加。仅在这个测试程序的设置里选择「性能」（`bcd-fx-mode = speed`）和上表对应的来源。测试本身没有随附游戏插件，不能依靠自动检测选档。保留现有全局配置和其他程序的设置。
2. 无参数启动。程序按 Windows 虚拟显示器尺寸向所选接口查询推荐输入大小。要指定时域输出，可把启动参数设为单个尺寸，如 `1158x756`。核对报告中 `PLAN` 与该次超分计划是否相符。样例限制输出宽 512 到 4096 像素、高 320 到 3072 像素。
3. 程序不创建窗口或交换链。记录写入 EXE 旁的 `FXReceipt.exe.fx.txt`。每次重跑前将上次报告移走，程序用 `CREATE_NEW` 拒绝覆盖。
4. 负对照用相同入口和配置，将启动参数设为 `--query-only`。此时只做能力查询。XeSS 版创建上下文、查询推荐输入尺寸后销毁上下文，不提交任何帧。报告末行应为 `DONE query-only`。本次启动不应有匹配的时域 GPU 成功回执。

## 如何判读

- `RUNTIME` 记录 GLaDiOS 的 D3D12 模块。程序只检查对应入口是否存在。核对对应版本的成功值及 8 次 `D3D12_EvaluateFeature` 或 `xessD3D12Execute` 调用。XeSS 版还会记录接口版本和质量档。
- `FRAME` 中围栏值从 1 到 8。绿色方块在红蓝背景上先向右再向左移动。第 0、4 帧重置历史，第 4 帧交换背景左右颜色。每帧以 63 × 31 个采样点检查画面，背景两侧色差不达标的比例最多 1%，绿色点应为 70 到 210 个，水平重心与预期相差最多画幅的 4%。运动矢量使用低分辨率 RG16 浮点纹理，深度为反向 R32 浮点，输入和输出均为 RGBA8。
- `DONE frames=8 errors=0` 表示全部提交、围栏等待及像素检查通过。缺少末行时，查看最后一次调用和 `FAIL`。退出码 2 表示无法创建报告，3 为写入失败，4 为检查未通过，5 为 D3D12 错误，6 为超分接口未返回成功值，7 为系统目录的桥接库未加载，8 为输出图案不合预期。
- 独立核对应用缓存中的 `BCD-MetalFX-<档案标识>.request` 与 `BCD-MetalFX-<档案标识>-0.txt`。两者首字段应是相同的本次启动标识，后者第二字段为 `1`，后四个尺寸与 `PLAN` 相符。应用从 Metal 命令缓冲区完成回调异步写入成功位，稳定尺寸会去重，不能按文件数推算帧数。测试程序不会写入这些回执。
- 离屏测试没有空域呈现步骤，不需要 `-1.txt`。通过表示该独立程序能通过选定的 NGX 或 XeSS 接口获得符合图案的 MetalFX 时域输出。商业游戏的选项、自动检测、时域画质与持续运行稳定性都需另外验证。

## 本机诊断包

用已有构建环境执行 `python3 -B Tools/Build/device.py --build srtest01 --fx-probe`。该参数不能与 `--windows-kit` 合用。普通包不含本节的手动测试入口和文件诊断。

可在 Wine 的 C 盘新建独立目录 `GLaDiOSFXTest`，将本文编译的 NGX 版命名为 `FXReceipt.exe` 或将 XeSS 版命名为 `FXReceiptXeSS.exe`，一次只放入一个程序。请勿覆盖已有目录或将其加入游戏库。重新打开应用，点「仅查询」或对应的时域测试按钮。两者均使用临时的性能档和独立回执，测试结束后移走报告再进行下一轮。完成后移除自建的测试目录和程序。文件存在时才显示手动测试按钮。

如果还需要 NGX 文件元数据诊断，改用 `--ngx-probe` 构建。排查已安装游戏时，按该游戏自己的会话和回执核对。诊断构建中 `[fx-file]` 只报告两个候选文件名和已解析到应用内桥接文件的文件头读取请求，最多各记录 64 次。桥接 DLL 与常规包保持逐字节一致。核对装载请查看模块日志，核对接口返回值请查看独立测试程序的报告。文件打开不代表运行了库内代码。

如需核对 Authenticode 元数据，可在 GLaDiOS 的一次性 Wine 日志中加上 `trace+imagehlp,trace+wintrust,trace+loaddll`。日志可能包含设备和游戏路径，仅在本机分析。按同一线程及文件句柄检查 `ImageGetCertificateHeader`、`IMAGEHLP_GetNTHeaders`，并确认两者后确有应用内桥接文件的 `header` 记录。若缺少这一记录，不能仅凭前后时间或相同句柄断定检查对象。句柄可能会重用。空证书表、签名读取失败、未装载、未提交、GPU 未完成是不同观测点。只有游戏或 SDK 给出明确的拒绝原因，才能确认其决策。

## 自动模式下区分接口与实际执行

启动请求中的 `dual` 是仅用于该次会话的双接口配置，优先请求 NGX 并同时向游戏提供 XeSS。它不能作为手动来源写入游戏设置。只看到该请求、两份库链接就绪、能力查询或 `[fx-metal] temporal=1` 仍无法判断实际执行。

在同一次运行中查找 `[fx-provider] source=ngx` 或 `[fx-provider] source=xess`。每种来源首次编码后分别记录一次，游戏切换超分技术时可以出现两种记录。通过启动编号核对 `-0.txt` 的 GPU 完成结果。完成记录按尺寸去重，若两种来源均曾提交，不能凭同一条回执分别归因。缺少第一段回执时不将空域完成视为时域成功。

对仅提交高分辨率运动矢量、需要从 UE 预处理匹配深度的 XeSS 游戏，检查同一队列的 `[fx-xess-stats] execute` 行。比较 `execute` 与 `encoded` 的累计值，另看 `[fx-temporal]` 的输入、运动矢量尺寸和历史重置。呈现可能由另一队列负责。正常游戏无需独立测试程序。
