---
name: gladios-deploy
description: 为 iPhone、iPad 上的 GLaDiOS（原 iDeck）设置或排查本机 JIT、配对、VPN、国区 AmneziaWG、WireGuard、LocalDevVPN 和 StikDebug 方式选择。也支持在 Windows PC 或 macOS 上预检、自签、安装、续签、升级和验收 GLaDiOS，检查存档保护、扩展、内存授权、屏幕和游戏分辨率。
---

# 部署 GLaDiOS

GLaDiOS 原名 iDeck。两种显示名都可能是原安装。先用同版工具核对旧身份、团队和已有权限，保留同一容器。若两者并存，请先确认目标。旧版设置页显示「关于 iDeck」。

在本技能目录运行命令。先分清用户要做的阶段和操作系统。没有 IPA 也能检查设备。只在获准安装或升级后写入设备。部署不需要 Steam 登录。

- **只问 JIT、配对或 VPN**　直接读[本机 JIT 设置与排障](references/jit.md)，跳过取包、签名和安装。按当前提示指导，保留原配对和 VPN。没有内置 VPN 时，国区可用 AmneziaWG，其他有供应的商店也可用 WireGuard。已有可信客户端支持本机环回时，可按指南手动测试「第三方 VPN 环回（实验性）」，不代为切换 VPN。先核对助手选择，再验证连接和 JIT。用户同意只读诊断时可用 `scripts/jit_check.py --usb`。
- **Windows PC** 先读 [Windows 部署与自签](references/windows.md)，按其中的 PowerShell 命令操作。优先使用 `auto`。Windows 不运行下文的 Xcode 命令。
- **Mac** 继续下文。两端使用同一通用 IPA。先核实用户要保留的原安装，切勿把安装者的签名资料写入技能、仓库或公共包。
- **只有设备** 可以在新版「设置 › 支持 › 关于 GLaDiOS › 安装自检」查看安装状态。它不会签名、启动游戏或开启 VPN。

两端均区分主应用和助手的最低系统要求。`helpersMeetOS=false` 时先说明限制，不承诺可在本机附加 JIT，不修改系统版本要求。密码、验证码、证书私钥、配对码和系统确认始终交给用户本人。缺少签名材料时只说明本机所需条件。

## Agent 默认流程

**首次签名就申请提高内存上限。** 普通账号和付费团队都要检查主程序的 `com.apple.developer.kernel.increased-memory-limit`。优先复用已有授权，缺少时按下文申请，保留两个助手。默认 `auto`、`sign` 和 `install` 都会拦截未授权的签名。只有用户明确接受默认上限才可加 `--allow-reduced`。交互签名工具无法预先核实权限时，先说明限制并取得同意，再协助签名和回读。通用包或待签包的申请标记不能代替启动回执 `runtime.memoryLimit=true`。

由 Agent 准备本机环境、找到包、读发布方的 SHA-256，自动检查目标。不要让用户填写命令、证书指纹、UDID、校验值或选择“免费还是付费”。查看 `next` 再继续，进程成功退出也可能表示仍在等授权。保留原包和暂存目录供安装后核验。

**Mac** 使用完整 Xcode 和 Python 3.9 以上。在本机设好 `ARCHIVE` 和 `SHA256`。只读预检与实际安装分开，只有用户要求安装、系统兼容且目标明确时才执行后一步。

```sh
umask 077
python3 -B scripts/deploy.py auto --source "$ARCHIVE" --sha256 "$SHA256" --wait-device 180
STAGE="$(mktemp -d)/signing"
python3 -B scripts/deploy.py auto --source "$ARCHIVE" --sha256 "$SHA256" --stage "$STAGE" --install --wait-trust 300
```

**Windows** 在 [Windows 指南](references/windows.md) 的「Agent 自动签名」使用同一命令。两端默认匹配唯一 USB 设备。已安装时按原标识和团队选签名。新装由同一团队、前缀、证书下的两个专用助手标识推断主标识。若有多套符合条件的材料，让用户在本机选择目标。用户已有明确的开发标识或私有描述文件目录时，两步都带上 `--bundle` 或 `--profiles`。

**用户指定只用普通账号时**，上面两步和后续每次 `auto` 都加 `--personal-only`。这会排除已知开发者团队，要求主程序与两个助手都有个人团队的描述文件。仅指定 `--mode companion` 只会改变 JIT 通道，付费团队也能用这个通道。用户未限定团队时保留默认自动匹配，不要求用户先判断账号类别。

| next | Agent 后续动作 |
| --- | --- |
| `sign` | 具备本机签名条件。使用新目录执行第二步。只要求生成签名包时省略 `--install --wait-trust 300` |
| `select-personal-team` | 请本人在 Xcode › Settings › Apple Accounts 选择 Personal Team，再预检。仍有多个时在本机明确 `--team`，不使用默认付费身份 |
| `provision-personal` | 已有候选团队，缺少完整授权。取得下方首次申请许可后给第二步加 `--provision`，保留 `--personal-only` |
| `use-personal-signer` | Windows 缺少个人团队签名材料。首次安装继续用 `auto --personal-only` 加 `--stage <新目录>`，检查 `interactive-sign`。旧包或指定目录时用 `prepare`。请本人在可信工具中选择普通账号 |
| `enable-developer-mode` | 请本人在设备「设置 › 隐私与安全性」开启开发者模式、重启并确认，重新连接后从预检继续 |
| `prepare` | 缺少可自动匹配的签名。Mac 优先看下方 Xcode 申请，其他情况用交互签名。只准备副本时使用 `--stage` |
| `interactive-sign` | 使用目录内的 `GLaDiOS-for-signing.ipa`，继续下方交互签名与自动回读。此时尚未签名或安装 |
| `confirm-upgrade-and-backup` | 若 `sameBuild=true` 且只需核验则直接验收。需要升级或续签时核实原身份、可恢复备份和空闲状态。获准后用 `--upgrade` 重新预检，按新的 next 继续 |
| `use-original-signer`、`provide-previous-app` | 沿用原工具、原账号和标识或在本机传入 `--previous-app`，不新建容器 |
| `refresh-memory-profile` | 主程序缺少内存授权或签名材料不齐。检查 `memoryAction`。`canProvisionWithXcode=true` 时按下方说明征得授权后加 `--provision` 继续。其他情况用原签名工具检查描述文件和最终签名 |
| `review-capabilities-lost` | 会减少已有能力，先核对原团队并补齐缺失授权。不要自动降权 |
| `inspect-installed-signature` | 使用同版 USB 环境读原签名与构建号，读不到就保留原安装 |
| `verify-installed` | 原签名已有权限。运行 `verify` 或安装自检，无需重签 |
| `verify-only` | 已执行安装，用 `verify --signed-report "$STAGE/report.json" --wait-trust 300` 复核。即使 `profileValidated=true`，iOS 也可能拒绝首次启动。遇到 `trust-or-signature` 请本人先核对签名、完成信任并解锁。若已打开应用可改用 `--manual`，禁止盲目重装 |
| `review-memory-signing` | 回执未获提高内存限制。保留安装，说明限制并核查签名工具及描述文件 |
| `check-jit` | 报告构建、助手和授权。按[本机 JIT 设置与排障](references/jit.md)给出适用方案。只在获准后验证 JIT，游戏实测另行记录 |

**Mac 首次申请或续期**　已有匹配授权时不要重复申请。需要申请时，由用户在 Xcode › Settings › Apple Accounts 登录。一次说明注册当前设备、申请 App ID 及签发描述文件的影响。普通账号需要主程序和两个助手共 3 个 App ID，开发者内置通道还需要 1 个。获得授权后在第二步加 `--provision`，同一次操作无需再次索要许可。若只有一个可用个人团队，`--personal-only` 可从 Xcode 的本机记录选取候选，无需用户抄 Team ID。仅在 Xcode 无法自行创建证书时引导本人在目标团队的 Manage Certificates 中创建 Apple Development 证书。

工具只编译临时空目标以取得描述文件，不安装它们。专用标识按团队固定。普通账号只给主程序申请提高内存上限。识别到开发者配置时再申请扩展寻址、调试内存和内置通道。只需外置通道加 `--mode companion`。若 Mac 出现钥匙串确认，请本人核对 codesign 和自己的开发证书后在本机操作。中断后先只读预检，新装 `--personal-only` 会复用已经签发且匹配的部分文件。禁止撤销证书或重复注册。

**首次信任**　保持数据线连接。若 `probe` 显示 `profileValidated=false` 或启动提示 `trust-or-signature`，请本人联网，在「设置 › 通用 › VPN 与设备管理 › 开发者 App」核对自己的签名并信任，按系统提示完成验证和解锁。此时不必手动打开应用。`--wait-trust` 仅在 USB 能读到未验证状态时，等待原设备和同一安装完成信任后再启动一次。Windows 使用下方 USB 环境，Mac 可选用含 pymobiledevice3 11.15.5 的本机环境。只有 Xcode 时如未取得信任状态，按提示完成后只重试验收。仍被拒绝时检查签名及权限。

**交互签名与自动回读**　首次安装优先使用本人信任、支持提高内存限制的签名工具，例如 [AltStore Classic 2.2 及以上](https://faq.altstore.io/release-notes/altstore)。已有安装沿用原工具。若用户已选定工具且本机支持界面操作，帮助打开工具、选择待签文件及唯一设备，保留两个扩展。本人已选用 [AltServer 直接安装](https://faq.altstore.io/release-notes/altserver) 时，可按住 Option（Mac）或 Shift（Windows）点菜单栏或托盘图标，选择「Sideload .ipa…」。该路径需另行核验内存授权。

登录、二次验证、账户与系统授权只由本人处理，不代填密码，不收集会话。若不能控制界面，仅请用户完成剩余操作。新装时在用户操作期间运行以下命令，检测到新安装后自动核验。只在初次交互安装时用 `--wait 300`。应用已经打开时去掉两个等待参数，改用 `--manual`。

```sh
python3 -B scripts/deploy.py verify --prepared-report "$STAGE/report.json" --wait 300 --wait-trust 300
```

`accountType` 是根据本机签名材料判定的配置类型。`personal` 表示描述文件有个人团队标记，`developer` 依据扩展能力或原始签发周期推断，`unknown` 表示证据不足。不要用剩余天数或是否装了 Xcode 推测会员身份。实际签名仅使用已批准的权限。待签包的 `memoryLimitRequested` 表示申请意图。以回执的 `memoryLimit`、`extendedVA`、`debugMemory` 和可选的 `processLimitMiB` 为准，后者是当前进程上限估算，区别于整机内存 `memoryMiB`。旧包可能缺少申请或诊断字段。

## 仅修复已有安装的内存授权

先 `probe` 看原安装。已有授权就验收，不要重签。缺少授权时在同版工具目录用原构建的通用 IPA 只读预检。Windows 使用对应的 PowerShell 入口。

```sh
python3 -B scripts/deploy.py auto --repair-memory --source "$ARCHIVE" --sha256 "$SHA256"
```

按 `next` 处理。确认游戏和下载已退出、备份可恢复、获准覆盖后加 `--upgrade --stage <新私有目录> --install`。原团队已有匹配授权就复用。只有需要 Xcode 签发或更新时才在本人授权后加 `--provision`。修复只适用于同一构建和原身份，保留原 VPN 通道及权限，不接受 `--allow-reduced`。非本工具管理的标识，缺少匹配授权时沿用原签名工具。不要卸载或改用其他账号。

若 `runtime.memoryLimit=false`，看 `memoryAction`。`runtime.profileMemoryLimit=true` 提示描述文件允许，优先检查签名工具丢失权限。`false` 提示描述文件缺少授权。字段缺失时分别检查两处。无法自动读取时，在「设置 › 支持 › 关于 GLaDiOS › 安装自检」核对权限及两个助手。未获授权或无法回读时如实说明，不盲目重装。

## 找到目标和可用条件

在 Mac 上使用完整 Xcode 与 Python 3.9 或更高版本。先确认 `xcrun --find devicectl` 可用。若 Mac 安装多个 Xcode，可在本次 shell 用 `DEVELOPER_DIR` 指向支持目标系统的版本。保持签名私钥在本机钥匙串。

```sh
umask 077
python3 -B scripts/deploy.py devices
python3 -B scripts/deploy.py probe
```

- 默认只选唯一一台接线的 iPhone 或 iPad 真机。`auto --wait-device 180` 仅在只读预检时等待接线和信任，不执行签名、注册或安装。若 Mac 已配对且用户要用已知设备，可用 `probe --device paired` 让 Xcode 刷新唯一真机，核对后再继续。这个选项不创建配对，不能和 `--usb` 同用。多台设备时，用本机 `xcrun devicectl list devices --json-output` 确定目标。不能唯一对应时向用户核实。用 `--device "$UDID"` 指定目标，硬件 UDID 取自 `hardwareProperties.udid`，区别于 CoreDevice 的 `identifier`。设备名和标识留在本机。
- `probe` 会寻找已装的 GLaDiOS。升级时若只有一个安装，可沿用 `--bundle auto`。首次安装需提供该团队已配置的独立 `--bundle "$BUNDLE"`。多个同名安装先核实原应用。不要把通用 IPA 内的占位标识当作个人签名方案。
- 首次信任、系统密码、开发者模式、系统配对和授权在设备上完成。只向用户索取缺少的选择，例如目标设备、IPA 的本机位置或团队。不要请求账户密码、证书私钥、配对码或 Steam 登录数据。

## 规划签名

```sh
python3 -B scripts/deploy.py plan --device auto --bundle auto
```

用于新装时把上面的 `auto` 应用标识替换成真实标识。可用 `--team` 和可重复的 `--profiles` 指定本机团队与描述文件目录。`plan` 和 `sign` 同时传入硬件 UDID 与 Bundle ID 时默认离线，只检查本机描述文件。升级或检查实际面板时保留 `--device auto`，或加 `--connected` 核对指定的在线设备。`--previous-app` 和 `--usb` 也会触发真机检查。

检查主应用和后缀为 `.JITHelper`、`.MemoryHost` 的两个必要扩展。它们需有同一开发签名、团队、App ID 前缀及设备覆盖。工具优先保留内存权限，再选择可行的 VPN 方案。

- `embedded` 需要主程序与 `.IDeckJIT` 的描述文件都批准 `packet-tunnel-provider`。约定全程留在应用内时指定 `--mode embedded`，不满足条件会停止。
- `companion` 没有内置网络扩展，可用「内置」JIT 助手配合 AmneziaWG 或 WireGuard 的环回配置，也可沿用已装的 LocalDevVPN。免费团队仍需核实两个基础扩展、自签限额、到期日、内存和扩展虚拟地址授权。缺少描述文件时，通过用户授权的 Xcode 流程补齐。不要代用户注册权限或改 VPN 长期设置。
- `capabilitiesLost` 有值时先核查原团队和描述文件。只有用户接受相应降级时，才在签名和安装两步加 `--allow-reduced`。它不会放宽身份匹配。

## 签名和安装

只使用可信来源的通用 IPA 和独立核对过的 SHA-256。本仓库不包含 IPA。用 IPA 内的技能时，先核验整个文件，再将 `GLaDiOSKit/gladios-deploy` 完整解压至新目录。不要从未知包直接执行代码。以下命令假设已选定目标，`ARCHIVE` 和 `SHA256` 已在本机赋值，`BUNDLE` 为已核实的标识或升级时的 `auto`。各阶段沿用同一设备和通道参数。不要把安装输出放进 Git 仓库。

```sh
set -eu
umask 077
STAGE="$(mktemp -d)"
python3 -B scripts/deploy.py plan --bundle "$BUNDLE" --source "$ARCHIVE" --sha256 "$SHA256"
python3 -B scripts/deploy.py sign --bundle "$BUNDLE" --source "$ARCHIVE" --sha256 "$SHA256" \
  --out "$STAGE/local.ipa" > "$STAGE/signed.json"
LOCAL_SHA="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["signedSHA256"])' "$STAGE/signed.json")"
```

核对签名结果里的 `packageBuild`、`transport`、内存授权和 `validThroughUTC`。若出现 `payloadFits=false`，先处理空间不足。该值只比较解压大小，不包括安装暂存、游戏和后续下载空间。签名包包含设备资料，只保留在本机。

**新装** 用下面的命令。它不卸载现有应用，也不会自动启动游戏。

```sh
python3 -B scripts/deploy.py install --bundle "$BUNDLE" --source "$STAGE/local.ipa" --sha256 "$LOCAL_SHA"
```

**覆盖升级** 先核实存档、游戏配置、游戏库索引及回退安装包可恢复。保存并比对用户数据摘要。游戏、下载、配对、同步正在进行时先保护会话，不强制结束。确认目标已退出，使用下面的命令。若能从配对设备读取原授权，原签名应用副本可不传。否则用 `PREVIOUS_APP` 指向保留的原签名 `Payload/Madeira.app`。同签名升级仍需核对原团队、前缀和钥匙串组。

```sh
python3 -B scripts/deploy.py install --bundle "$BUNDLE" --source "$STAGE/local.ipa" --sha256 "$LOCAL_SHA" \
  --upgrade --previous-app "$PREVIOUS_APP"
```

## 在设备上读回

```sh
python3 -B scripts/deploy.py verify --bundle "$BUNDLE" --signed-report "$STAGE/signed.json"
```

安装结果中的 `commandCompleted` 只表示命令执行完成。若 `installed` 为 `null`，旧版与新版可能共用相同版本号，或 Xcode 无法提供构建号。先执行回读，切勿据此盲目重装。单独检查已有安装时，可省略 `--signed-report`。

如果用户已打开新版 GLaDiOS，或无法通过开发服务启动，可用已配对的 USB 环境执行 `verify --manual`。命令提示后请用户在应用「设置 › 支持 › 关于 GLaDiOS」点一次「安装自检」。这仅回读新生成的本机缓存，不关闭应用。`helpersPresent=true` 表示两个必要扩展都在应用包内。旧版缺少该字段时明确标注未验证。

从本次冷启动读回 `runtime`，核对 `build` 对应签名输出的版本，`transport` 和两个内存授权没有变化。一次性校验值可防止使用旧报告。设备已在运行时不会强退。旧版本可能没有回执。升级后再核对本机存档摘要、游戏库与配对状态，不要以安装工具的退出码替代验收。

- `panel` 是横向面板像素，`newGameDefault` 是新游戏的虚拟显示器推荐值，`desktopBase` 是当前桌面基础值。由设备读取原生像素与物理内存计算，避免把逻辑点数、分屏窗口大小、其他机型或桌面配置直接写给所有游戏。若 USB 与应用读数不同，先核对设备和有效显示器。
- 新版的「自动匹配本机」会在换设备后更新。旧版保存的具体尺寸和手动选择的数值都按固定尺寸处理。若用户想让某个旧游戏跟随新设备，可在该游戏「显示 › 分辨率」选「自动匹配本机」。选标注「设备推荐」的具体尺寸会固定该值。
- 保留用户原有分辨率、画面比例和单游戏选项。游戏存档、游戏自身设置、专用兼容规则和超分管线可影响运行画幅。回执不代表某游戏已经按推荐值渲染。需要验证实际帧时，使用获准的游戏或样例检查 HUD 与超分实测。
- 画幅验收要区分游戏内场景、固定比例标题与过场。先对照 Windows 显示器尺寸、实际输出与屏幕比例，再对比同一处 3D 场景的上下和左右视野。若比例正确仍有黑边，可在「游戏选项 › 显示 › 画幅修复」查看已收录的方案。仅在用户授权后为指定游戏安装。程序不会随部署静默装模组，也不要默认拉伸或裁切。
- 若目录下载超时，可导入目录指定版本的原版 ZIP，也可以把该原名 ZIP 放到 GLaDiOS 的文件目录后点「从本机安装」。保留内置的 SHA-256、空闲状态、冲突及风险确认检查。手动修改过的 INI、旧版安装和没有适配的游戏应保持原状。测试无效时在模组页移除，核实原文件和存档。
- `refreshHz` 是面板上限。不要默认拉满帧率、开启插帧、修改 JIT 池或强启 DLSS。分别检查 `temporalFX`、`spatialFX` 和 `frameGenerationFX`，它们对应时域超分、空域超分和 MetalFX 帧生成。旧版缺少最后一个字段时报告未验证。设备支持帧生成不保证某款游戏或其画面格式支持。内置 JIT 的首次系统 VPN 确认由设备所有者完成。仅在获准的启动测试中检查连接、JIT 附加和释放，保留用户手动连接的 VPN。

## 出错时

如果 Xcode 列得出设备但查询应用超时，可以在已有可信 `pymobiledevice3` 环境中对相应命令加 `--usb`。已验证版本为 11.15.5。此路径仍用 Xcode 识别设备，只连接已经信任的 USB 真机。没有该依赖时可走 Xcode 路径，安装前可能拿不到屏幕数据，首次启动依然按真机面板计算。不要用截图或型号表推断分辨率。

安装超时或中断后先用 `probe` 核对版本。`installedBuild` 缺失或 `buildStatus` 为 `unknown` 时，无法据此判断是否已升级。目标已更新、构建号相同或查不到时，先用新回执对照签名记录。回执能确认启动版本与能力，不能证明同构建号 IPA 的二进制完全一致。状态不明时保留原应用和数据，不重复写入。系统提示无法验证时先检查联网、签名有效期和设备授权。需要用户处理的验证、登录、密码、云存档冲突留给本人。

最终报告区分“签名通过”“安装成功”“回执已核对”“JIT 已验证”和“游戏已实测”。只列出实测结果和仍需处理的具体阻塞，不输出设备标识、个人 Bundle ID、签名资料、原始回执或游戏路径。
