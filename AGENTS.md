# GLaDiOS 仓库指南

**项目已从 iDeck 更名为 GLaDiOS。** 老检出、正在开发的分支和旧版设备先读[改名与兼容](Docs/改名与兼容.md)。开始改动前检查上游、当前分支和未提交修改，核对 GeekerwanLab/GLaDiOS 的最新主线。不要全局替换旧签名标识、数据键、ABI、旧包或第三方署名。新版本用 GLaDiOS 和定稿橙眼图标。

- 在 Mac 上从当前源码构建正式版、真机版或通用 IPA，先读[新 Mac 构建指南](Docs/Mac构建.md)，使用 `python3 -B Tools/Build/device.py --build dev01 --windows-kit`，选择未使用的构建号或新输出目录。脚本会校验并复用缓存，缺件时自动下载。不要要求旧签名构建、本机私有打包脚本或设备资料。构建和设备安装是独立任务，不要把签名材料放入公开发布包，也不要把第三方专有二进制提交到源码仓库或开发基线包。
- 预编译引擎静态库在 GitHub Releases 公开分发，摘要锁定在 `Tools/Build/engine.lock.json`。仅在需要重建底层静态库时，在配置好构建环境的 Mac 上运行 `python3 -B Tools/Build/sync_inputs.py prepare` 核验并同步锁文件。请勿手改摘要或跳过校验钩子；日常贡献者只需拉取代码后正常构建。
- 用户请求安装或更新且未指定本地构建时，按[公开部署指南](https://www.gladios.org/AGENTS.md) 主动获取并校验对应平台的测试包，默认用最新公开版。无需用户手动下载或登录 GitHub。实际部署以包内同版技能为准。
- 用户要求在 iPhone 或 iPad 安装、升级、重新签名、排查安装、核对设备适配或设置 JIT 时，先读 [gladios-deploy](Tools/Deploy/gladios-deploy/SKILL.md)。只排查 JIT、配对或 VPN 时直接用[本机 JIT 指南](Tools/Deploy/gladios-deploy/references/jit.md)，跳过选包和签名。在技能目录运行脚本。没有 IPA 仍可做设备与签名预检。部署工具默认保留现有安装，遇到设备不唯一、签名身份改变或尚未退出的游戏要先核实。
- 两端优先用同版 `scripts/deploy.py auto`，按 `next` 继续。Agent 负责依赖、选包、路径和校验值，按可验证的描述文件选择个人或开发者配置。没有匹配材料时继续协助交互签名和回读，不把待签包当作已授权。旧版本按该版技能操作。Mac 首次用 Xcode 注册设备和标识前须获用户授权。Windows 直接读取上述真实路径及 [Windows 指南](Tools/Deploy/gladios-deploy/references/windows.md)。不要索取密码、证书私钥或配对资料。
- 普通账号和开发者团队都应在首次签名时为主程序申请并保留「提高内存上限」，签完核对授权，装完确认两项助手和 `runtime.memoryLimit=true`。不得默认用 `--allow-reduced`。只修复内存权限时先 `probe`，沿用原构建、团队、标识和通道。同版支持时用 `auto --repair-memory`，已授权只验收。
- `Core/` 是可独立测试的 Swift 逻辑，`App/` 是 iOS 集成和 SwiftUI。运行时修改由 `Runtime/` 与 `Tools/Build/` 组合到上游目录。在这些源文件中维护变更，生成目录可按[构建说明](Docs/构建.md)重新创建。
- 最小验证用 `swift test -c release`（若系统默认指向 Command Line Tools，请先设置 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`）、`python3 -B -m unittest discover -s Tests/Deployment -p 'test_*.py'` 和 `python3 -B scripts/sync.py --verify`。修改显示器或启动逻辑后，再用还原的源码运行 `bash Tools/Build/check.sh "$T/src"`。预览、主机测试、设备安装与游戏实测分别报告。
- 保留上游许可证和署名。提交前检查暂存清单，排除本机签名、描述文件、IPA、用户存档、配对信息、个人路径、设备标识和运行日志。
