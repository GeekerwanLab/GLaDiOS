# 在新 Mac 上构建 GLaDiOS 真机版

在已拉取的 GLaDiOS 仓库根目录工作。可以把下面的请求交给本机能运行终端命令的 Agent。

```text
请用当前工作区源码构建 GLaDiOS 真机 Release。先读 Docs/Mac构建.md，按 Tools/Build/device.py 的流程自动取得并校验依赖。
保留本地改动和旧产物，使用新的构建号及输出目录。生成通用 IPA、Windows 整合包和 SHA256SUMS，报告校验结果。
只构建，不安装、不发布，不要索取旧签名包、个人证书或设备配对资料。
```

## 开始构建

准备 Apple 芯片 Mac、完整 Xcode 27 和 iPhoneOS 27 SDK、Metal Toolchain、Python 3.9 以上及 Git。若 `xcrun metal --version` 提示缺少 Metal 编译器，可运行 `xcodebuild -downloadComponent MetalToolchain`。构建本身无需在 Xcode 登录 Apple 账号。

自动下载预编译引擎静态库直接走公开 HTTPS。也可以用浏览器从[公开发布页](https://github.com/GeekerwanLab/GLaDiOS/releases)下载与当前锁文件对应的引擎 ZIP，将保留原名的 ZIP 放入下方缓存目录。脚本会校验 SHA-256，缓存齐全后无需再联网。

如果 GitHub 提示 `Too many attempts`，先停止重复授权。Git 同步和 GitHub CLI 登录是独立的。缓存已有基础输入和字体时，可先执行 `python3 -B Tools/Build/device.py --fetch-only --offline` 核对。若改用 Safari 下载，留意自动解压选项，缓存需要原始 ZIP 文件。

```sh
python3 -B Tools/Build/device.py --build dev01 --windows-kit
```

“关于”、游戏内性能栏和 Windows 助手显示仓库 [VERSION](../VERSION) 对应的发布标签。iOS 主应用、两个助手及可选隧道扩展使用相同的数字短版本。预发布后缀保留在应用内。文件名中的 1023 是兼容层构建号，`--build` 标识本次打包。“上游版本”检查的是兼容层更新。

About, the in-game performance overlay and the Windows assistant show the release tag from [VERSION](../VERSION). The app and its extensions share the numeric short version. The app also shows any prerelease suffix. The filename includes the engine build (1023) and the local `--build` ID. Upstream Updates checks the compatibility layer.

产物在 `outputs/GLaDiOS-1023-dev01/`。要再构建一次可改用 `dev02` 或指定一个新的 `--out` 目录。构建号用 2 至 12 位小写字母或数字，首位为字母，`iv` 保留给资源基线。不需要 Windows ZIP 时可省略 `--windows-kit`。

- `GLaDiOS-1023-dev01.ipa` 是当前源码的真机 Release 通用包，使用临时签名校验完整性，安装前要在本机按[部署指南](部署.md)签名。
- `GLaDiOS-1023-dev01.Windows.zip` 包含相同的 IPA、离线助手和当前版本的部署技能。
- `SHA256SUMS` 用于核对文件，在产物目录运行 `shasum -a 256 -c SHA256SUMS`。

脚本优先遵守当前进程的 `DEVELOPER_DIR`，否则先找 `/Applications/Xcode27.app`，再用系统选中的 Xcode。自定义安装位置时在当前终端执行 `export DEVELOPER_DIR="/实际路径/Xcode.app/Contents/Developer"`。整个流程不切换系统设置，不注册设备，不读取旧开发证书，不上传产物。

## 依赖从哪里来

[Mac 游戏运行环境](Mac游戏.md)随真机包一起构建。`device.py` 调用 [product.py](../Tools/MacLab/product.py) 编译 iPhoneOS 运行库和接口适配层。[源码和摘要](../Tools/MacLab/prepare.py)锁定 Tolkara、macos-on-ios-public、curl 和微软的 iOS .NET 运行包。默认下载缓存为 `~/Library/Caches/GeekerwanLab/iDeck/MacLab/archives`。自定义 `--cache` 时使用所选目录中的 `MacRuntime`。`--fetch-only` 和 `--offline` 同样适用。

Godot 的部分 .NET 导出使用随应用签名的 iOS .NET 运行时。Unity Mono 的解释器和基础类库由[移动端构建脚本](../Tools/MacLab/mono_build.py)使用[固定输入](../Tools/MacLab/mono_sources.json)编译。构建机需为 Apple 芯片 Mac。脚本下载所需的编译工具，只在临时目录使用，无需预装 Mono、.NET SDK 或游戏。首次构建的 Mac 运行环境需要下载约 452 MB 的公开运行库、源码、许可文件和工具，下载结果进入上述缓存。临时编译目录在构建结束后删除。玩家拿到的通用 IPA 已包含运行组件。

对于把 Mono 静态链接到 ARM64 主程序的 Godot 3 导出，真机构建使用[固定版本的公开 SDK](https://github.com/godotengine/godot-mono-builds/releases/tag/release-ae49eba)。[构建脚本](../Tools/MacLab/godot_mono.py)校验编译器、基础类库和许可文件，将同一版本的 `mscorlib` 静态 AOT 表与 IL 一起链接到 Mac 运行库，并将许可追加到 `MacRuntime/ThirdParty.txt`。模拟器构建不包含这套真机表。

[启动适配](../Runtime/MacLab/DeckGodotExports.inc)检查 Godot 的窗口类和主程序直接导出的代码地址。[解释器初始化](../Runtime/MacLab/DeckGodotMono.inc)仅对 Mono 6.12.0 的 `explicit/0cbf0e29` 构建启用，要求所需的嵌入接口齐全。域创建回调只为 `mscorlib` 注册一次预加载处理。游戏程序集仍由游戏加载，Unity Mono 和现有 .NET 流程各自独立。新增的映射处理只适用于该解释器的匿名私有数据预留，保留原始权限，不改动可执行映射。

用 `python3 -B Tests/MacLab/check.py` 检查桌面像素格式、直接链接与动态查询的作用范围、Mono 版本和导出符号。用 `bash Tests/MacLab/controls.sh <已启动的模拟器 UDID>` 运行 ES 绘制、着色器、共享上下文和像素读回测试。模拟器用合成图形测试窗口接口，游戏脚本与触控仍需真机验证。

Unity 的 iOS 运行库和模拟器运行库均用 Boehm 完整回收。移动端解释器在开启增量回收的对照测试中出现了间歇性文件访问和字符查找崩溃。测试会要求引擎切换为增量模式，确认仍使用完整回收，随后实际触发一次回收并核对计数。完整回收可能带来较长的单次停顿，尚未测量游戏中的长帧。Mac 上的构建工具不受此设置影响。

Unity 的原生辅助库可以直接导入 Mono 函数，绕过动态查询路径。[辅助库绑定](../Runtime/MacLab/DeckMonoImports.inc)会核对同一个应用包中两个 Frameworks 文件的路径、实际提供符号的映像和当前会话选用的运行库。五个已验证的入口与解释器使用同一套线程中断、错误状态和内部调用。其他来源的符号保持原绑定。用 `python3 -B Tests/MacLab/check.py` 检查来源不匹配、同名导出和入口缺失等情况。

基础类库按 Unix 规则检查路径中的空字符，不依赖可由程序修改的旧字符数组。当目录、备用目录和卷分隔符相同时，直接查找单个字符。不同的情况下沿用原来的多字符查找。修改此处时要一起检查中文路径、空字符拒绝、带点目录和文件名拆分。

移动端解释器使用随基础类库一起签名的静态泛型上下文调用入口。构建预留 16,384 个入口。旧配置在申请第 4,097 个入口时会中止。模拟器冒烟测试连续申请 8,192 个入口，再验证托管调用、异常恢复和退出。这个测试只验证调用表容量，不能据此判断某款游戏能否启动。

需要检查 Mono 的程序集解析、路径处理、只读内存引用、对象句柄、垃圾回收、脚本异常和退出清理时，在运行过 `device.py --fetch-only` 的构建机执行以下命令。需要可用的 iOS 模拟器运行时。测试会创建并删除单独的模拟器，使用自带的示例程序，不读取设备、Steam 账号或游戏。

```sh
python3 -B Tests/MacLab/mono_smoke.py
```

构建机无需安装 Steam 或任何游戏。打包脚本只接收[列明的运行库和资源](../Tools/MacLab/package_files.py)。安装时与其他框架一起签名。独立开发工具的测试入口、USB 资源服务、存档和游戏文件均不进通用 IPA。

每次更新源码后照常执行上面的构建命令。脚本读取当前提交的[依赖锁文件](../Tools/Build/engine.lock.json)，根据 SHA-256 选择对应的公开预发布（prerelease）Release。已缓存且校验通过的文件会直接复用。新旧版本独立保存，回到旧提交时仍能使用对应的依赖。开发者不需要安装发布钩子。

| 文件 | 来源与用途 |
| --- | --- |
| `BCD-source.tar.xz` | [公开的 0.1.1023 基线源码归档](https://github.com/GeekerwanLab/GLaDiOS/releases/download/v0.1.1023-iv/BCD-source.tar.xz)，使用仓库的增量还原工程 |
| `iDeck-1023-iv.ipa` | [iv 基线通用包](https://github.com/GeekerwanLab/GLaDiOS/releases/download/v0.1.1023-iv/iDeck-1023-iv.ipa)，提供已校验的运行资源、兼容层、两个基础助手和许可文件 |
| `iDeck-engine-1023-arm64-<摘要>.zip` | [预编译引擎静态库依赖](https://github.com/GeekerwanLab/GLaDiOS/releases)，含 16 个静态库、6 个生成头文件和 2 个图形 DLL，文件名中的摘要来自当前锁文件 |
| `llvm-mingw-20260421-ucrt-macos-universal.tar.xz` | [LLVM-MinGW 20260421](https://github.com/mstorsjo/llvm-mingw/releases/tag/20260421)，用于交叉编译游戏侧音视频 DLL，只在临时构建目录解包 |
| `bison-3.8.2.tar.xz` | [GNU Bison 3.8.2](https://ftp.gnu.org/gnu/bison/bison-3.8.2.tar.xz)，临时编译 Wine 构建工具，不修改系统安装 |

KosmicKrisp 由当前源码构建。脚本按 [KosmicKrisp 输入清单](../Tools/Build/kosmickrisp.lock.json)校验 Mesa、LLVM 22.1.8、Khronos 的 SPIR-V 源码及构建工具。在临时目录使用独立的 Python、CMake、Ninja、Meson 和 pkgconf，无需安装 Homebrew。首次构建会从源码编译 LLVM 和 Clang。解压后的 LLVM 源码约占 2.3 GiB，建议为构建缓存和临时目录预留额外空间。如果已有启用 RTTI、带开发头文件和共享库的 LLVM 22.1.8，可用 `KK_LLVM_CONFIG` 指向其 `bin/llvm-config` 以跳过 LLVM 编译。脚本仍会备齐下次离线构建所需的源码。

默认缓存为 `~/Library/Caches/GeekerwanLab/iDeck/1023/`。如果已经有可信的 BCD 归档，保留原件，把副本放进该目录即可跳过重复下载。只认名称和摘要与当前版本匹配的普通文件。若只有解压的源码，脚本仍会获取原始归档。也可以用 `--cache` 指定其他目录。缓存不符时脚本会停止，不会覆盖现有文件。预编译引擎包整包下载失败或超过三分钟时，脚本会自动尝试分段下载，单独重试失败的区段。合并后仍需通过完整文件的 SHA-256 校验。

```sh
# 只准备并校验输入，适合提前下载
python3 -B Tools/Build/device.py --fetch-only
# 五份基础文件及 KosmicKrisp 的构建依赖均已备齐后，禁止脚本联网下载
python3 -B Tools/Build/device.py --build dev02 --offline --windows-kit
```

## Windows 中文字体与临时程序

构建工具默认获取 [Noto Sans CJK SC 2.004 的 Regular 原文件](https://github.com/notofonts/noto-cjk/blob/Sans2.004/Sans/OTF/SimplifiedChinese/NotoSansCJKsc-Regular.otf)，核对字体和许可的 SHA-256，并将字体、署名与 OFL 1.1 一起放入 `fonts-ea`。Windows 桌面、安装器、游戏和 EA 登录窗口共用这一份字体。`--fetch-only` 会提前缓存它。离线时也可以加 `--cjk-font 路径/NotoSansCJKsc-Regular.otf`，兼容旧参数 `--ea-font`。

Wine 启动前，GLaDiOS 检查中文菜单常用字形，更新本应用拥有的字体链接和登记值。已有的同名文件、其他来源的链接及用户改过的登记值均会保留。

[临时程序启动器](../Runtime/Files/ToolHost.c)由同一套 LLVM-MinGW 构建，随 Windows 运行库打包。启动器、中文字体和许可会在最终 IPA 内逐项核对。解压和差分读取动态链接系统的 libarchive、liblzma 和 zlib。

## 哪些改动会进入包

- 从工作区重新生成工程，编译 iOS arm64 主程序、启动与中文框架、JIT 助手、可选网络扩展和 Wine 的 `virtual_ios.c`，更新图标、简体中文界面、配置表与部署工具。主程序按 Release 模式编译，图形驱动的首次构建另需编译 LLVM 和 Mesa，耗时较长。
- JIT 助手使用同版 Swift 源码和已校验的链接输入。封包时沿用模板里的扩展身份，并核对入口、系统要求和依赖库。内存助手沿用模板中的可执行文件。Windows 开始菜单的运行库工具和检测程序用已有的 LLVM-MinGW 重编，逐项对照导入表。
- 源码还原使用 Xcode 自带的 SwiftSyntax 定位需要更新的界面文案。正式包还会核对 `Assets.car`、辅助扩展、配对通知、启动提示及必要的原作署名。
- [音视频增量](../Runtime/Media/changes.json)单独校验，只允许修改随工作区重编的文件。从源码编译 WASAPI 驱动、WineMetal 和原生显示代码，在临时静态库副本中替换相应目标文件。
- 从源码构建 Arm64EC、AArch64 和 i386 各自的两版 MMDevAPI、Arm64EC 与 i386 的 DXGI 和 D3D11、Arm64EC 兼容模式的备用模块、D3D12 和两版 Metal 内核。按预编译引擎依赖中的 D3D12 接口和 NGX 实现核对兼容性。打包后复核 IPA 内 14 个音视频模块的摘要。
- [KosmicKrisp](../Runtime/Graphics/KosmicKrisp/README.md) 按 0001–0053 顺序应用全部 53 个补丁，校验全部受影响文件，重编 Metal 4 驱动和重试库。脚本验证架构、系统版本、导出符号、签名、版本和许可，覆盖 iv 模板中的旧驱动。封包后再校验两个库、版本文件和许可的 SHA-256。
- 驱动和本机 LLVM 工具分别保存在缓存下的 `KosmicKrisp/`。只改 Mesa 补丁时可以继续使用已校验的 LLVM 工具。同一基线、补丁、构建配方、Xcode 和 iPhoneOS SDK 可复用本机校验通过的结果。输入、编译或校验失败时构建停止，不能回退到旧驱动。测试包内不附带构建工具、依赖归档或未签名的缓存副本。
- Windows CPU 转译器默认使用已锁定的 1023 源码重编，启用 Apple 排程和定向分支反馈。WoW64 另用链接时优化，可加 `--no-fex-lto` 撤销这一项。使用 `--template-fex` 保留原 iv 模块。无需另取 FEX 仓库。若要使用带指令开关的下游源码版本，请参见[构建选择、验证和回退](CPU转译.md)。
- 其余引擎静态库、D3D12 基线及 NGX 由锁定的预编译引擎依赖包提供。Windows 兼容层中的其余资源和两个基础助手由 iv 模板提供。涉及这些模块的改动需要先重建对应依赖。脚本会比对已固定的增量记录、基础补丁和 MetalFX 源码指纹，避免把这些模块的旧二进制当成新结果。不要仅改指纹绕过检查。
- 核对主程序导出、同版资源、签名完整性、界面文字、测试入口和包内文件。应用启动、JIT 和实际游戏表现须另行在设备上验证。

旧的 `Tools/Build/package.py` 仅保留作历史本地打包参考。日常构建统一使用 `device.py` 即可。若只做核心测试、界面预览、还原上游工程或单独重编图形桥，请看[源码构建与测试](构建.md)。

## 维护者如何更新预编译引擎依赖

仅在需要更新底层预编译静态库或图形 DLL 时使用；日常应用开发与构建无需执行本节步骤。

1. 在本地工具链重新生成白名单内的静态库、头文件或图形 DLL 后，运行 `python3 -B Tools/Build/sync_inputs.py prepare`（配合 `--workspace`、`--native`、`--graphics` 指定产物目录）。脚本会校验格式并更新 `Tools/Build/engine.lock.json`。
2. `pre-push` 钩子会在推送前核对对应 Release 附件是否存在，缺失时上传到公开预发布（prerelease），并核实文件名、大小及 SHA-256。历史附件不要删除或覆盖。
3. 其他开发者拉取包含锁文件的提交后，照常运行 `device.py`（或 `--fetch-only` 预下载）。可用 `python3 -B Tools/Build/sync_inputs.py verify` 单独核对当前 HEAD 的附件完整性。

首次安装同步钩子时，在仓库根目录运行（需要 GitHub CLI 具备仓库 Release 发布权限）：

```sh
python3 -B Tools/Build/sync_inputs.py install
```

同步工具只处理当前 1023 格式的白名单文件，不上传签名 IPA、描述文件、设备数据或完整构建目录。切换基线版本、资源模板或新增二进制类型时需先适配构建流程。
