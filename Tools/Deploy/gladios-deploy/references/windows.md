# 用 Windows PC 自签 GLaDiOS

从可信的仓库或已核验的通用 IPA 获取这份技能。命令均在含 `SKILL.md` 的目录下运行。Windows 只需现成的通用 IPA，不负责编译 iOS 源码。不要从他人已签名的应用提取账号、签名或配对文件。

**有 Coding Agent 时**　优先按「Agent 预检」准备一次本机环境，然后执行「Agent 自动签名」。由 Agent 设置路径和发布方校验值，不要让用户自己选账号类别或重复手动检查文件。浏览器助手是无需 Python 的备用入口。

## 先确定路径

| 本机条件 | 建议操作 |
| --- | --- |
| 只想安装，没有开发证书 | 先看下面的「普通账号」。双击本地 `Windows.html` 即可，不用装 Python 或 Xcode |
| 只想检查包，暂时没接线 | 用浏览器助手，或用 Python 3.12 的 `prepare --offline`。仅生成待签副本 |
| 有受信任的 USB 真机 | 做只读预检。任何覆盖前先核对原安装、数据备份和原签名渠道 |
| 已有匹配的 Apple Development 证书、私钥和描述文件 | 可用「开发签名」。只在 Windows 当前用户证书库中使用私钥，权限取决于实际授权 |
| 已安装，只想启用或排查 JIT | 直接读[本机 JIT 设置与排障](jit.md)，跳过下载、签名和安装。无内置 VPN 时，国区可用 AmneziaWG，其他商店可选 WireGuard，也可沿用已装的 LocalDevVPN |

**不要索取或转发** Apple 密码、验证码、私钥、P12 密码、配对码、配对文件、个人 IPA 或原始设备日志。若需要用户确认账户、开发者模式、信任或 VPN 配置，说明当前一步，交给本人处理。不要代为撤销证书、注册设备、删除应用、改动现有驱动或关闭系统验证。

## 普通账号

1. 若有与通用 IPA 同步提供的 `*.Windows.html`，优先用 Edge 在本机打开。它已经绑定该版本的 SHA-256。技能目录中的通用 [Windows.html](../Windows.html) 可手动粘贴来自可信渠道的校验值。浏览器只在本地核验文件，点击「保存待签名 IPA」另存为 `GLaDiOS-for-signing.ipa`。保留原始通用 IPA。若用户只需要操作说明，不必安装开发工具。
2. 同一份通用 IPA 也可由 Agent 用下文的 `prepare` 准备。两种方法选一个即可。输出只含主程序、`MadeiraJITHelper.appex` 和 `MadeiraMemoryHost.appex`，不含技能或可选的 VPN 扩展。不要把临时文件重新当作通用 IPA。浏览器不读 USB，也不会验证原团队。
3. 首次签名优先选择本人信任、支持提高内存上限的工具。[AltStore Classic 2.2 及以上](https://faq.altstore.io/release-notes/altstore)支持此项权限，按 [Windows 指南](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)准备 AltServer，在设备端的 My Apps 导入待签 IPA。已有 [Sideloadly](https://sideloadly.io/) 安装请沿用原工具、原身份，签名后核对实际授权。只接一台目标真机，解锁并确认信任。**保留两个扩展**。不要移除 PlugIns、改最低版本或注入插件。用户只在信任的工具中登录和处理二次验证。
4. 主程序和两个助手分别需要 App ID。Apple 个人团队的 App ID 上限、设备上同时安装的应用数量和描述文件期限是不同限制。免费签名一般 7 天有效，到期前使用原工具、原 Apple 账号和相同应用标识续签。出现撤销证书、替换他人签名、卸载或清除数据的提示时停下。参考 [Apple 个人团队限制](https://developer.apple.com/help/account/basics/about-your-developer-account/) 与 [签名工具说明](https://sideloadly.io/faq)。
5. 保持联网，按系统实际提示确认本人开发者身份和开发者模式。打开 GLaDiOS 后按「安装验收」检查。第三方工具是否保留扩展、内存授权和原标识，要以实际回读为准。没有网络扩展授权时无需再签一个内置 VPN 版本。

## Agent 预检

在 Windows PowerShell 里运行。以可信来源的本机路径和独立获得的校验值设置 `$Archive`、`$Digest`。不要用待检文件自己算出的值代替发布方的校验值。没有 IPA 可以先运行 `devices`、`probe`。使用项目之外、当前用户独享且不在同步盘的本地 NTFS 目录。下面各节复用同一 PowerShell 会话。

```powershell
$ErrorActionPreference = 'Stop'
$Root = Join-Path $env:LOCALAPPDATA 'GLaDiOS'
$Stage = Join-Path $Root ('Stage\' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $Stage -Force | Out-Null
$Ready = Join-Path $Stage 'GLaDiOS-for-signing.ipa'
```

仅离线处理已有 IPA 时，标准库就够了。没有 Python 时直接用离线助手。

```powershell
py -3.12 -B -X utf8 scripts\deploy.py prepare --offline --source $Archive --sha256 $Digest --out $Ready
if ($LASTEXITCODE -ne 0) { throw '待签文件准备失败，保留原包。' }
```

接线预检、开发签名或验收时，使用 Windows x64 上独立的 Python 3.12 环境。若本机已有这些依赖，直接使用其解释器。首次准备依赖需要联网。只在确认可信后安装依赖。

```powershell
$Venv = Join-Path $Root 'deploy-312'
$Py = Join-Path $Venv 'Scripts\python.exe'
if (-not (Test-Path -LiteralPath $Py)) {
    py -3.12 -m venv $Venv
    if ($LASTEXITCODE -ne 0) { throw '请先检查 Python 3.12 x64。' }
}
& $Py -m pip install 'pymobiledevice3==11.15.5' 'cryptography==50.0.1' 'PyYAML==6.0.3'
if ($LASTEXITCODE -ne 0) { throw '部署依赖未就绪。' }
function Invoke-GLaDiOSDeployment {
    $lines = & $Py -B -X utf8 scripts\deploy.py @args
    if ($LASTEXITCODE -ne 0) { throw 'GLaDiOS 已停止，请检查上方提示。' }
    $lines
}
Invoke-GLaDiOSDeployment auto --source $Archive --sha256 $Digest --wait-device 180
```

## Agent 自动签名

Agent 可直接从解压目录内的 `.agents\skills\gladios-deploy` 用 `(Resolve-Path -LiteralPath '..\..\..\GLaDiOS.ipa').Path` 取得 `$Archive`。从已校验的发布清单或整合包根目录的 AGENTS.md 读取 `$Digest`。本机签名的默认描述文件目录为 `%LOCALAPPDATA%\GLaDiOS\Profiles` 和 `%APPDATA%\Apple Computer\MobileDevice\Provisioning Profiles`，其他位置使用 `--profiles`。如已存在描述文件，先按下文「开发签名」准备签名工具和 OpenSSL。无描述文件时无需安装这两个工具。

根据 [技能的 next 表](../SKILL.md#agent-默认流程)决定下一步。已有用户的新装指令、唯一目标和授权时，Agent 执行下列命令。若仅需准备或签名，删去 `--install --wait-trust 300`。已确认原身份、备份和退出的升级才加 `--upgrade`。新输出子目录应尚不存在。

用户指定普通账号时，预检和签名都加 `--personal-only`。新装返回 `use-personal-signer` 时，用同样参数加 `--stage $Run`。若返回 `interactive-sign`，使用已经生成的待签包和设备验证报告。旧版或指定签名材料时用下文 `prepare`。请本人在支持提高内存上限的工具中选定普通账号。Windows 不调用 Xcode，也不以外置 JIT 通道推断会员身份。

首次安装就检查主程序提高内存上限的授权。返回 `refresh-memory-profile` 时先核对描述文件，不自动降权。交互签名不能在安装前保证授权，先说明并取得同意。安装后核实 `runtime.memoryLimit=true` 和两个助手。若已有安装缺少权限，仅修复时用同版 `auto --repair-memory` 预检并沿用原签名工具，不要卸载。

```powershell
$Run = Join-Path $Stage 'signing'
$Report = Join-Path $Run 'report.json'
$Result = Invoke-GLaDiOSDeployment auto --source $Archive --sha256 $Digest --stage $Run --install --wait-trust 300 | Out-String | ConvertFrom-Json
$Result
```

- `route=windows-store` 时在当前用户证书库签名，自动回查并按授权安装验收。若 `next=verify-only`，只运行 `Invoke-GLaDiOSDeployment verify --signed-report $Report --wait-trust 300`。应用已打开时用 `--manual` 替换等待参数。
- `next=interactive-sign` 时，文件已在 `$Run\GLaDiOS-for-signing.ipa`，不要再打开 HTML 重新处理。协助用户打开已选工具并选文件，等待本人登录、授权。新装可在用户操作期间启动 `Invoke-GLaDiOSDeployment verify --prepared-report $Report --wait 300 --wait-trust 300`。Agent 会等到安装出现，并在设备报告未验证时等本人完成信任再验收。应用已打开时使用 `Invoke-GLaDiOSDeployment verify --prepared-report $Report --manual`。超时后只复查，不重新安装。
- `memoryStatus=request-not-granted` 表示工具未保留或 Apple 未签发提高内存限制，不能报告大内存可用。继续按同一身份查明原因。以下为手动分步命令，无需在成功后重复执行。

- 自动选择唯一一台已信任的有线 iPhone 或 iPad。设备重复时请用户只接目标设备，也可在本机显式传入 `--device` 和硬件 UDID。不会自动配对。无设备时先检查数据线、解锁、信任和 Apple Mobile Device 服务。参见 [pymobiledevice3](https://pypi.org/project/pymobiledevice3/11.15.5/)。
- `iDeckInstalls` 非零时优先沿用原签名方案。先核实可恢复的存档、配置、游戏库和原安装包，确认没有游戏、同步、下载或配对会话。需要覆盖时才使用 `--upgrade`。禁止靠卸载释放签名名额。不能确认原身份、备份或设备状态时保留原安装。
- `installedGrants` 是从设备读回的主程序授权。原通道为 `embedded` 时不要用普通签名覆盖。旧安装有内存授权时先说明第三方重签可能降级，仅在用户接受后加 `--allow-reduced`。签名客户端的账号和标识仍必须由本人核对。
- 使用接线模式为普通账号准备临时 IPA 时，用下面的命令替代离线命令。已有临时文件时选新输出路径。检查主程序与助手最低系统版本、可用空间和扩展数，再请用户完成图形界面签名。

```powershell
$Prepared = Join-Path $Stage 'prepared.json'
Invoke-GLaDiOSDeployment prepare --source $Archive --sha256 $Digest --out $Ready |
    Set-Content -LiteralPath $Prepared -Encoding UTF8
Get-Content -LiteralPath $Prepared -Raw
```

## 开发签名

这是可选的 Windows x64 路径。用户需在 Windows「当前用户 › 个人」证书库中已有可用的 Apple Development 开发身份和关联私钥。只有公钥的 .cer 无法签名。用户如需导入自己的开发身份，由本人用 Windows 系统向导完成，不要将密码写入命令行或交给 Agent。使用 [Apple 开发者后台](https://developer.apple.com/help/account/provisioning-profiles/create-a-development-provisioning-profile/) 为本机持有的标识准备有效开发描述文件。不要替用户在开发者后台改权限。

**已加入开发者计划，但还没有本机身份**　用户若只想先试用，可直接走普通自签。确需独立开发身份时，先确认团队的证书额度及管理权限。可在 Windows 当前用户上下文使用 [Microsoft certreq](https://learn.microsoft.com/windows-server/administration/windows-commands/certreq_1) 创建 PKCS#10 请求，私钥留在系统密钥提供程序中。仅由本人在 Apple 后台提交 CSR，选择 Apple Development。若成功签发，在同一用户上下文用 `certreq -accept` 关联签发证书和本机私钥，再用 `plan` 检查是否可用。创建密钥或申请证书需用户明确选择，不能因为额度已满就撤销旧证书。[Apple 官方 CSR 流程](https://developer.apple.com/help/account/certificates/create-a-certificate-signing-request/) 使用钥匙串访问。上述 Windows 申请路径尚未在真实开发者后台验收。

- 提供主程序与后缀 `.JITHelper`、`.MemoryHost` 的有效描述文件。全部要覆盖目标设备、同一团队、前缀和证书，并允许调试。若还具备 `.IDeckJIT`，主程序和该扩展均需获得 `packet-tunnel-provider` 才能走内置通道。内存上限和扩展虚拟地址以签发结果为准。
- 设置 `$Profiles` 指向仅存本项目开发描述文件的目录，`$Bundle` 为团队持有的主程序标识，升级且只有一个原安装时取 `'auto'`。不要使用通用占位标识。多团队时加 `--team`。要求内置 VPN 时，在 `plan` 和 `sign` 同时加 `--mode embedded`，缺少授权则停止。
- 检查完整版 [Git for Windows](https://gitforwindows.org/) 自带的 OpenSSL 3 或更新版，也可使用已安装在 `Program Files\OpenSSL-Win64\bin\openssl.exe` 的版本。只在用户选择本机开发签名时准备 [rcodesign 0.29.0](https://github.com/indygreg/apple-platform-rs/releases/tag/apple-codesign/0.29.0)。下面的 `setup` 只下载上游 Windows x64 签名工具到本机，核验压缩包和程序的 SHA-256。已有匹配版本不会重复下载。不会提交账号、IPA 或签名文件。

```powershell
& $Py -B -X utf8 scripts\windows_sign.py setup
if ($LASTEXITCODE -ne 0) { throw '签名工具未就绪。' }
Invoke-GLaDiOSDeployment plan --bundle $Bundle --profiles $Profiles --source $Archive --sha256 $Digest
```

先核对 `transport`、`memoryLimit`、`extendedVA`、`validThroughUTC`、`capabilitiesLost`、`payloadFits`、`helpersMeetOS`。空间判断只计解压大小，安装暂存和游戏需另留空间。若将损失授权，先复核原配置，默认停止。只有用户明确接受降低权限时才在签名与安装两步都加 `--allow-reduced`。

```powershell
$Local = Join-Path $Stage 'local.ipa'
$Signed = Join-Path $Stage 'signed.json'
Invoke-GLaDiOSDeployment sign --bundle $Bundle --profiles $Profiles --source $Archive --sha256 $Digest --out $Local |
    Set-Content -LiteralPath $Signed -Encoding UTF8
$Plan = Get-Content -LiteralPath $Signed -Raw | ConvertFrom-Json
$Plan
```

Windows 直接调用证书库。签名后回查主程序与各扩展的证书和权限。签名包包含设备资料，仅留在本机。安装前再次核实设备、授权和备份。以下是新装命令，只有明确升级原安装才追加 `--upgrade`。

```powershell
Invoke-GLaDiOSDeployment install --bundle $Bundle --source $Local --sha256 $Plan.signedSHA256
```

无法确认旧进程已退出时，检查设备开发服务支持。安装超时、结果为空或无法确定是否生效时，先 `probe` 并对照回执，禁止自动重试。系统签名验证仍由设备完成。

## 安装验收

1. 由本人打开 GLaDiOS。在 Windows 运行 `Invoke-GLaDiOSDeployment probe`。核对唯一目标、构建、安装通道和主程序实际授权。没有电脑也可以在「设置 › 支持 › 关于 GLaDiOS › 安装自检」检查扩展、内存授权和推荐分辨率。
2. 推荐用 USB 回读正在运行的新版 GLaDiOS。先运行下方命令，看到提示后再让用户点一次「安装自检」。90 秒内只接受本次新结果，不接受已存在的缓存，不需要重开。图形助手未生成 JSON 时去掉 `--prepared-report $Prepared`，改为人工核对构建。开发签名则把该参数换成 `--signed-report $Signed`。多份安装要明确选择原标识。

```powershell
Invoke-GLaDiOSDeployment verify --manual --prepared-report $Prepared
```

3. 已有设备开发服务且应用空闲时，可以去掉 `--manual` 做一次冷启动回读。缺少开发服务或容器访问受限时，报告设备上的自检结果和未完成的电脑验收，不弱化权限检查、不强退应用。旧版不支持自检时不能用旧回执代替。
4. 分别汇报「待签文件已准备」「签名已回查」「安装已确认」「本次回执已核对」「JIT 已验证」「游戏已运行」。只报告实际完成的项。安装自检能确认扩展存在和本机显示策略，不能证明 JIT 已成功附加或某款游戏达到目标帧率。升级后再核对存档与配对，不输出设备标识、个人应用标识及原始账户资料。

**验证边界** 截至 2026-12-22，已在隔离的 Windows 兼容环境中运行 Windows x64 工具做封装、证书及权限回查，并在 Mac 上对接线 iPad 测试共享 USB 读取路径。还缺原生 Windows PC 经本人账号自签到真机安装、续签的完整验收。不要把兼容环境测试称作 Windows 真机通过。
