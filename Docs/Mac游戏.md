# Steam 游戏的 Mac 版下载和启动

**在游戏库点「收藏」右侧的「原生Mac游戏」**，可以查看库中由 Steam、GOG 或 Epic Games 明确提供 Mac 版的游戏。未安装或已装 Windows 版的游戏也会列出。升级后如果结果不全，请登录对应商店账号并下拉刷新游戏库。

这个标签包括仅提供 Intel Mac 版的游戏。GLaDiOS 目前只支持从 Steam 下载 Mac 版，GOG 和 Epic Games 仍下载 Windows 版。能否在 iPhone 或 iPad 上启动，请查看游戏详情。

## 选择游戏版本

打开一款未安装的 Steam 双平台游戏，在「安装」下方直接点 **Mac 版** 或 **Windows 版**。也可打开「游戏选项 → 推荐 → 下载 → 游戏版本」。选中后先看安装按钮和预计占用，点安装才会下载。手选只对这款游戏生效，点「恢复自动」可重新使用推荐版本。

| 首次安装时可用的信息 | 自动选择 |
| --- | --- |
| 这次公开构建的 Mac 启动程序包含 ARM64，或 Steam 明确标明支持 Apple 芯片 | Mac 版。通用程序即使同时含有 Intel 版本也可以尝试 |
| 本机已确认启动程序只有 Intel 版本，或使用桌面启动脚本 | Windows 版。有检测结果时，以同一构建的实际启动程序为准 |
| Steam 仅列出 32 位 Mac 版，或还无法判断架构 | Windows 版。没有 Apple 芯片标记也可能是通用程序 |
| 只有一个平台可供下载 | 保留可用平台 |

如果 Steam 未标明是否支持 Apple 芯片，安装前可在详情页点 **检测 Mac 架构**。GLaDiOS 用本机登录的 Steam 账号，从公开分支读取有权访问的清单和少量程序数据。不会开始安装、加入下载队列或运行游戏。可以取消检测。如果 Steam 暂时无法连接、程序结构无法识别或清单不完整，可保留当前选择，也可直接手选版本。

检测结果只用于给出下载建议。手选的版本不会被检测结果覆盖。程序包含 ARM64 仍可能在启动时遇到系统接口、引擎或第三方启动器的兼容性问题。Steam 的 macOS 平台标记和 64 位标记本身无法区分 Intel 和 Apple 芯片。仅 Intel 的 Mac 程序无法通过修复文件变为 ARM64。

**已经下载或安装**，暂停、继续、更新和修复都沿用当前平台。首次下载尚未完成时，点「停止下载」并确认清除进度后才可重新选择。已安装的双平台游戏在详情页提供「如何切换版本」。请先备份存档，点游戏详情页右上角的「卸载」，确认卸载后再回到详情页选择版本。跨平台存档可能不通用。

To switch between installed Windows and Mac versions, back up your saves first. Tap **Uninstall** at the top right of the game page, confirm, then reopen the page to choose a version. Saves may be incompatible across platforms.

**装好 Steam 的 Mac 版后，可以直接从游戏详情尝试运行。** 《赛博朋克 2077》《博德之门 3》和《Hades II》的指定公开构建有专用适配，其他完整安装可用通用流程。两种方式都使用应用内的 Mac 运行环境和本机 JIT。已有游戏不会被自动卸载或跨平台覆盖。

## 从 iPhone 或 iPad 直接安装

1. 在 GLaDiOS 登录拥有游戏的 Steam 账号，刷新游戏库，打开游戏详情。确认选择了 Mac 版并阅读版本提示。
2. 点「安装 Mac 版」。GLaDiOS 用设备上的 Steam 会话取得内容，游戏文件保存在所选游戏库。无需在 Mac 上预装游戏。若只想从 Steam 下载，在下载设置中关闭从局域网内的电脑下载。
3. 等待下载和校验结束。点「开始游戏」或「尝试运行」。首次使用请先按[部署指南](部署.md)配置本机连接。完成签名、配对和系统授权后，游戏通过手机或平板本机的助手申请 JIT，无需在 Mac 上运行 Steam、转发游戏文件或连接调试器。
4. **查看启动进度。** 内置 Mac 运行环境和 Windows 游戏共用启动页。可查看当前步骤、耗时和实时日志。按需下载还会显示已校验和补齐的资源量。申请 JIT 前可取消，已校验的内容会保留。系统授权或连接工具可能短暂切走画面。若启动页显示「启动中断」，请先看原因，再点「返回游戏库」。已进入游戏运行环境时，下一次启动可能需要完全退出并重开 GLaDiOS。
5. **打开游戏菜单。** 轻点悬浮栏的三横线图标，或按手柄 Back + Start。隐藏悬浮栏后，可在画面顶部空白处双指按住半秒，再到「推荐」打开悬浮栏。点双箭头展开快捷工具。要向游戏发送 Esc，请在菜单里选「发送 Esc 键」，或使用展开后显示的 Esc 键。

### 《杀戮尖塔 2》本机单人模式

在普通版 GLaDiOS 中登录拥有游戏的 Steam 账号，打开《杀戮尖塔 2》，选择 **Mac 版** 并点「安装 Mac 版」。完整安装后点「尝试运行」。已有完整 Mac 版安装的玩家可以直接重试。详情页的「上次启动」提示描述的是之前的结果，无需为此重新下载游戏。

下载和运行游戏都不需要 Mac。启动时仍要联网核验 Steam 授权、公开版本和游戏文件，并使用设备上的 JIT。核验通过后，GLaDiOS 为原版游戏选择自带的单人模式。首次看到「什么是抢先体验？」时，点「继续」。

首次使用默认触控，可直接点按游戏画面。已选过虚拟手柄的玩家会保留原选择。若点按没有反应，点悬浮栏的手指图标切换触控，或在「操控」里关闭「显示虚拟手柄」。

首次进入菜单时，游戏就可能新建本地档位。这个档位与桌面 Steam 进度分开，没看到原进度时请保留原存档和备份。切换 Steam 账号时也要留意同一设备上的本地进度。菜单显示多人入口不代表联机、Steam 云存档或成就可用。

### 在 Mac 游戏中操作

- **推荐** 可以返回游戏、发送 Esc、打开键盘、查看 Steam 服务提示。支持正常退出请求的游戏还会显示「请求退出游戏」。请先在游戏中保存。打开菜单不保证游戏暂停，原生读取外接手柄的游戏可能仍会接收按键。
- **显示** 提供四档性能浮窗和位置调整。帧率根据当前游戏窗口的 Metal 画面呈现时间计算。游戏没有可测的 Metal 图层、尚未显示画面或停止刷新时，读数可能显示为横线。桌面尺寸由屏幕比例和可用预算决定，游戏的实际渲染尺寸还会受游戏内设置影响。片头影片和固定比例的画面仍可能留黑边。
- **操控** 可以显示或隐藏悬浮栏和虚拟手柄，切换布局、编辑按键、调节右摇杆和打开键盘。「游戏选项 → 设置 → 操控」可选择让悬浮栏跟随全局设置。Mac 版的控件与 Windows 版独立保存。
- **工具** 可以查看运行帮助、打开实时日志，或把日志叠加到游戏画面上。日志可能含个人信息，分享前请检查。

### 在 Mac 游戏中使用 MetalFX

在「游戏选项 → 推荐」直接开启 **MetalFX 空域超分**。「游戏选项 → 设置 → 显示」保留同一个开关。也可随时打开「游戏菜单 → 显示」切换并查看状态。开关按游戏保存，默认关闭，关闭性能浮窗不影响超分。

- 支持的 iPhone 和 iPad 可以将游戏交给屏幕的低分辨率 Metal 画面等比放大，宽高最多各放大 2 倍。看到「生效中」及输入、输出尺寸，表示已显示超分画面。无需连接 Mac。
- 画面已达到显示区域的分辨率时，可尝试降低游戏内的输出分辨率。没有兼容画面时会保留原画面。游戏若直接呈现画面、没有通过 Metal 命令缓冲区提交显示，开关可能一直显示「等待」，此时超分尚未生效。GLaDiOS 不会改写游戏内设置，也不会改变触控坐标。
- 游戏自带的 MetalFX 选项由游戏决定。GLaDiOS 的开关处理最终画面，包含游戏界面。它不提供需要游戏运动矢量的时域超分或插帧。

**MetalFX in Mac games.** Turn on **MetalFX Spatial Upscaling** on the first tab of **Game Options**. The same switch is available under **Settings → Display** in Game Options. You can also switch it on or off and check its status under **Display** in the in-game menu. The setting is off by default and saved per game. It works with the Performance HUD off and without a Mac.

On supported devices, GLaDiOS scales the final Metal image, including the game’s UI, by up to 2× per axis. **Active** and the input and output sizes confirm that an upscaled frame has reached the display. If the image is already at display resolution, try lowering the output resolution in the game. Incompatible surfaces keep the original image. Games that call the drawable’s presentation method directly can stay in the waiting state. The upscaler currently observes presentation through a Metal command buffer. Upscaling is inactive in that state. Game settings and touch coordinates stay unchanged. A game’s own MetalFX options are separate. Temporal scaling and frame generation require additional input from the game.

### 其他 Steam Mac 游戏的实验性启动

点一次「尝试运行」即可。请把应用留在前台。应用向 Steam 核对当前账号、公开版本和内容清单，检查主程序、动态库、架构和所需内存，再申请本机 JIT。准备期间可取消。没有专用适配也能发起尝试，同一款游戏更新到其他公开构建后也可以走通用流程。

通用流程需要完整安装、可确认的 Steam Mac 安装记录、唯一的标准启动项和包含 ARM64 的 macOS 程序。仅有 Intel 程序、使用定制可执行文件或依赖其他应用共享安装时，会在启动时说明限制。游戏还可能依赖桌面服务、框架或未支持的引擎功能。尝试前请先备份存档。

如果连接 Steam 时短暂断网，应用会自动重试一次。仍未连接时，请恢复网络再点「尝试运行」。登录已失效时请重新登录，有授权提示时核对当前账号并刷新游戏库。遇到安全连接错误请检查设备日期与时间，或换用可信网络。这些情况都不用重新安装。

如果收到文件错误，请根据提示处理。内容确实与 Steam 清单不符时再用「游戏选项 → 管理 → 存档与文件 → 检查并修复文件」。目录别名、依赖库不兼容或仅有 Intel 版本无法靠反复下载解决。系统可能用 `/var` 和 `/private/var` 表示同一个容器，加载器会按解析后的实际路径核对文件，并在载入前复核内容。

启动不按游戏编号分组放行。专用适配只决定已验证的构建使用哪些优化。通用流程会根据安装包结构查找 Unity、Godot 等引擎动态加载的运行库，并核对实际打开的每个程序文件。安装时的清单校验和启动时的检查都在设备上完成。

首次尝试新游戏时，GLaDiOS 会根据已验证的安装内容选择兼容设置，无需手动指定引擎。读取资源时先按原文件名查找。只有找不到文件、且忽略大小写后仅有一个匹配项时，才重试读取。写入操作不会使用这条规则，文件名和存档位置保持不变。

在同一应用包内识别到 Unreal 引擎目录和项目资源包时，游戏查询当前工作目录会得到与读取操作一致的大小写规则。设备磁盘格式保持不变。应用会按当前 Metal 设备的注册标识匹配显卡驱动信息。首次启动可能需要等待游戏编译着色器。《Stray》的纹理缓冲区处理和《杀戮尖塔 2》的单人启动参数仍仅用于各自的游戏。

游戏使用 Unity Mono 或 Godot 的 .NET 脚本时，应用还会检查对应的程序集及启动配置。识别到受支持的目录结构后，应用可在设备上解释执行脚本。iOS 版运行库随 GLaDiOS 一起安装，游戏仍从当前账号的 Steam 游戏库下载。游戏自己的脚本、原生插件和数据不会打入通用安装包。新版本的引擎、桌面端专有接口和第三方插件仍可能需要额外适配。

使用 Cocoa 双缓冲 OpenGL 窗口的 Mac 游戏可以复用[窗口和图形接口适配](../Runtime/MacLab/Adapters/DeckDesktopGL.m)。系统 OpenGL 的直接导入、`dlopen` / `dlsym` 和通过系统框架查询的函数使用同一套窗口缓冲映射。支持一部分 3.2 Core 和旧版窗口调用，可转换常见的 GLSL 1.10、1.20、1.50 和 3.30 着色器前导。是否能运行还取决于着色器正文、纹理格式和其他引擎接口。需要 OpenGL 4.1、立体显示、多重采样窗口或独立 CGL 上下文的游戏仍有限制。

遇到 OpenGL 报错或无法开窗的旧版桌面 OpenGL 游戏，可在「游戏选项 → 设置 → 显示」开启 **桌面 OpenGL 兼容模式**（下次启动生效）。该开关会启用扩展兼容接口（含立即模式、矩阵栈和宽松像素格式），GameMaker 游戏会自动启用。

除 `GCController` 外，运行环境也提供虚拟 Xbox 360 的 IOKit HID 手柄桥接（`IOHIDManager`），便于直接轮询 HID 手柄的 macOS 游戏（例如使用 `libYoYoGamepad.dylib` 的 GameMaker 游戏）接收虚拟 Xbox 手柄输入。

对于会在单进程内重启自身的 macOS 游戏（例如调用 `fork()` + `exec*()`、`exec*()`、`posix_spawn()` 或 `NSWorkspace` 重启自身的程序，如 GameMaker 多章节 `game_change()`），运行环境提供进程内安全重执行支持：保存并恢复非 ObjC 的可写数据段、清理旧一代的运行线程与定时/音频/显示回调，再使用新的命令行参数重新进入游戏入口，避免 iOS 禁止 `fork()` 导致的卡死。

若游戏在首个窗口出现前中断，重新打开详情页可查看上次启动提示。系统拒绝游戏引擎额外申请的可执行内存时，请从应用切换器关闭 GLaDiOS。重新打开游戏详情后，可点「如何切换版本」了解 Windows 版的安装步骤。

**若引擎仍在重试，请先查看等待页的实时日志。** 上述关闭应用的步骤适用于启动已经中断的情况。游戏自行重试成功后，对应的 .NET 初始化提示会消失。等待首个窗口满 30 秒时，支持退出请求的游戏会显示「请求退出游戏」。

若游戏开窗后很快报错退出，也可在同一版本的游戏详情中查看上次启动提示。仅出现悬浮栏或帧率读数无法证明已经进入游戏。《控制》构建 `21225456` 需要在开窗后收到键盘、鼠标或手柄的按下事件，才会记入「最近玩过」。

GLaDiOS selects engine settings from the verified installation. Read-only lookups try the original name first and retry only for a unique case-insensitive match. Recognized Unreal layouts use the same case rules for the current game directory and driver information for the active Metal device. The first launch may take time while shaders compile. Texture buffer adaptations and single-player arguments stay specific to their original titles.

For older desktop OpenGL games that hit OpenGL errors or fail to open a window, turn on **Desktop OpenGL Compatibility** under **Game Options → Settings → Display** (applied on the next launch) to enable extended immediate-mode, matrix-stack, and relaxed pixel-format support. GameMaker games enable this automatically. Alongside `GCController`, the runtime also exposes a virtual Xbox 360 IOKit HID gamepad bridge (`IOHIDManager`) for games that poll HID directly (such as GameMaker’s `libYoYoGamepad.dylib`). Single-process macOS games that relaunch themselves (`fork()` + `exec*()`, `exec*()`, `posix_spawn()`, or `NSWorkspace` self-relaunch, including GameMaker multi-chapter `game_change()`) use in-process self-re-exec: non-ObjC writable data sections are snapshotted and restored, prior-generation threads, timers, audio, and display links are torn down, and the game re-enters its main entry point with the new arguments instead of stalling on iOS’s blocked `fork()`.

While the engine retries .NET startup, keep the launch screen open to follow the live log. Games that support **Request Quit** offer it after 30 seconds without a window. If a game exits with an error shortly after opening a window, check the last launch message on its details page. Control build `21225456` appears in **Recently Played** only after a key, mouse button or controller button is pressed while the game window is open.

<a id="steam-on-device"></a>

#### 用设备上的 Steam 账号启动单人模式 / On-device Steam single-player

下表列出了可在设备上尝试单人启动的 Mac 公开版本。《控制》目前只验证到许可协议页。已安装普通版 GLaDiOS 并设置好本机 JIT 后，下载游戏和每次启动都不需要 Mac。

| 游戏 / Game | Steam App ID | Mac 公开构建 / Public build |
| --- | --- | --- |
| 潜水员戴夫 / DAVE THE DIVER | 1868140 | 27054572 |
| 苏丹的游戏 / Sultan’s Game | 3117820 | 25901963 |
| 控制 终极合辑 / Control Ultimate Edition | 870780 | 21225456 |

1. 在 iPhone 或 iPad 的 GLaDiOS 里登录拥有游戏的 Steam 账号。《控制》还支持下文所述的 Steam 家庭共享。打开详情页，选择「Mac 版」并点「安装」。已有同版安装时无需重下。
2. 保持联网，点「尝试运行」。按提示完成本机 JIT 设置。启动时会向 Steam 确认游戏授权和当前版本。若提示账号正在别处游戏，先在另一台设备上保存并退出。
3. 在游戏菜单中可查看运行帮助。游戏只能使用本次授权范围内的单人功能。游戏内的 Steam 云存档、成就写入、创意工坊查询和联机功能不可用。GLaDiOS 的存档检查仍遵循原设置。启动会向 Steam 报告游玩状态，可能累计游玩时间。

**《控制》的首次启动与 Steam 家庭共享**

使用安装游戏的账号启动。成人账号可以使用 Steam 确认可借的家庭副本。家人在玩另一款游戏时，仍可借用《控制》。家里只有一份《控制》且有人正在玩时，请等对方退出。家里有多份时，GLaDiOS 会在当前账号获准使用的副本中选择空闲的一份，并等 Steam 确认分配。若未能确认，请检查网络和家庭库，刷新游戏库后重试。

首次启动时，等片头播完，在标题画面按一次手柄 **A**。如果许可协议只显示 `MENU_EULA_TEXT`，或者英文正文提到《心灵杀手 2》（Alan Wake 2），请勿确认。退出游戏，在 [Steam 上核对《控制》的许可协议](https://store.steampowered.com/eula/870780_eula_1)。GLaDiOS 不会代为接受协议。

目前仅支持借用游戏本体。家庭共享期间请保持联网。退出游戏时会归还副本。若 Steam 撤销授权或账号断线，单人服务也会断开。儿童账号请通过 Steam 客户端启动游戏，以便应用家长控制设置。

《苏丹的游戏》首次进入标题画面时可能询问是否收集数据。请自行选择。若《潜水员戴夫》提示无法取得分级所需的地区信息，请检查网络并重新登录 Steam。切换界面语言不会改变游戏地区或已安装的语言。

若看到「可用的连续 JIT 内存不足」，请从应用切换器完全退出 GLaDiOS，再打开并点「尝试运行」。无需重新下载游戏。重新打开时，若检测到默认游戏库中已安装上表中的《潜水员戴夫》，GLaDiOS 会在显示游戏库前尝试为它保留一段连续地址空间。启动任意游戏时都会先归还这段空间，再按实际需求分配。

**《潜水员戴夫》的操作和存档**

- 使用 Xbox 手柄时请按游戏提示操作。若游戏不响应，选择「键鼠映射」并重启游戏。在此模式下，用左摇杆移动，按 Y 确认（空格），按 B 返回。在船头看到「潜水」时，持续按住 Y 直到提示消失。入水后用左摇杆游动。可点按悬浮栏中的 **i** 查看操作说明。
- 游戏会先读取自己的本地存档。GLaDiOS 另在应用的文稿目录下保留一份可备份的进度，路径为 `GLaDiOS/MacSaves/1868140/账号编号/`。首次启动时，若两边都没有该账号的目录，GLaDiOS 会复制这个账号在设备上已有的 Steam 存档。若已有一边，启动时只补齐缺少的目录，保留现有进度。
- 每次启动后，GLaDiOS 首次改写或删除文稿目录中的某个存档前，会在 `Previous` 中保留一份副本。本地进度不会自动上传到 Steam 云。其他设备上的变化也不会自动覆盖这里的进度。
- 换机或卸载应用前，退出游戏并备份文稿中的整个账号文件夹。在新设备上，首次运行游戏前将它放回相同位置。若准备存档失败，请保留原件，检查可用空间，等同步结束后重试。

You can try single-player startup on this device with the public Mac builds above. Testing for Control reached the license agreement. No Mac or desktop Steam client is needed to download or launch them.

1. In GLaDiOS on your iPhone or iPad, sign in to the Steam account that owns the game. Control also supports Steam Families as described below. Open the game page, select **Mac version** and tap **Install**. You can keep a matching installation.
2. Stay online, tap **Try Running** and follow the on-device JIT instructions. GLaDiOS checks the license and build with Steam. If the account is playing elsewhere, save and quit on the other device first.
3. Open the in-game menu for runtime help. In-game Steam Cloud, achievement updates, Workshop queries and multiplayer are unavailable. GLaDiOS keeps your existing save-check settings. Steam receives the playing status and may count playtime.

**Starting Control and using Steam Families**

Use the account that installed the game. Adult accounts can borrow a copy that Steam confirms is available. You can play Control while a family member plays a different game. If someone is playing the family’s only copy of Control, wait for them to quit. If your family owns several copies, GLaDiOS selects an available copy your account can borrow and waits for Steam to confirm the assignment. If confirmation fails, check your connection and family library, refresh the game library and try again.

On first launch, wait for the intro to finish. Press **A** once at the title screen. If you see `MENU_EULA_TEXT` or an agreement that names Alan Wake 2, leave it unconfirmed. Quit and [check Control’s agreement on Steam](https://store.steampowered.com/eula/870780_eula_1). GLaDiOS never accepts the agreement for you.

Borrowing currently covers the base game only. Stay online while playing. Quitting returns the copy. Single-player services disconnect if Steam withdraws access or your account loses its connection. For child accounts, use the Steam client so parental controls apply.

Sultan’s Game may ask for your data collection preference at the title screen. Choose the option you prefer. If DAVE THE DIVER can’t get the region needed for its age rating, check your connection and sign in to Steam again. Switching interface languages does not change the game’s region or installed language.

If you see “Not enough contiguous JIT memory,” close GLaDiOS from the app switcher, reopen it and tap **Try Running**. You can keep the installed game. When GLaDiOS detects the DAVE THE DIVER build listed above in the default library, it tries to reserve a contiguous range of addresses before displaying the library. It releases that range before allocating JIT memory for whichever game you launch.

**DAVE THE DIVER controls and saves**

- Follow the in-game prompts for Xbox Controller. If the game does not respond, select **Keyboard and Mouse** and restart the game. In this mode, use the left stick to navigate, Y to confirm (Space) and B to go back. At the bow, hold Y until the Dive prompt disappears. Use the left stick to swim. Tap **i** in the floating toolbar for help.
- The game reads its own local saves first. GLaDiOS also keeps a copy you can back up under `GLaDiOS/MacSaves/1868140/account-number/` in Documents. If neither account folder exists on first launch, GLaDiOS copies the current account’s existing Steam saves on this device. If one folder already exists, GLaDiOS copies it to the missing location and preserves the original.
- Before changing or deleting an existing save in Documents for the first time each session, GLaDiOS saves a copy in `Previous`. Local progress does not upload to Steam Cloud. Changes from other devices do not replace this copy automatically.
- Before changing devices or removing the app, quit the game and back up the entire account folder in Documents. On a new device, restore it to the same location before the first launch. If save preparation fails, keep the originals, check free space and retry after sync finishes.

#### Steam 初始化失败时

应用内 Steam 登录可用于下载游戏。部分游戏启动时还需要桌面 Steam 客户端，当前 iPad 和 iPhone 运行环境无法提供这项服务。如果界面出现橙色的圆形 **i** 图标，点按可查看本次运行提示。游戏能继续时仍可单机游玩。关闭提示后，可从「游戏菜单 → 工具 → Mac 游戏运行帮助」再次查看。

- 若游戏显示自己的错误对话框，可先点对话框中的「退出」。游戏报告找不到运行中的客户端时，松开虚拟摇杆和按键即可点按手柄空白区域。若按键遮住目标，可在「操控」中关闭「显示虚拟手柄」。
- 若一直停在加载画面，打开「游戏菜单 → 推荐」，查看是否有「请求退出游戏」。有进度时先保存。确认后，GLaDiOS 会按 Mac 应用的标准流程请求退出。游戏可以延迟或取消退出。若游戏完全无响应，请从应用切换器关闭 GLaDiOS，未保存的进度可能丢失。
- 游戏出现窗口后仍可能退出。若游戏自带的 Steam 组件初始化失败，随后游戏在首个窗口出现后一分钟内以非零状态退出，且本次尚未计入最近游玩，详情页会保留提示。提示只关联本机安装的游戏和构建版本，不影响再次尝试。重新下载通常无法补齐桌面服务。

通用启动会在窗口收到首次按键或鼠标点击后更新「最近游玩」。触控按键、直接点按游戏画面，以及游戏读取 Xbox 手柄后的首次按键都能触发更新。为兼顾片头播放和外接手柄，未报告 Steam 或托管入口问题的游戏也能在开窗约 15 秒后计入。游戏报告没有运行中的桌面客户端或无法载入托管入口时，暂缓更新。

### 已配对但无法开启 JIT

点「查看 JIT 设置」或打开「设置 → JIT 与 VPN」。配对和本机连接是两个步骤。已配对的设备可保留现有配对信息和下载文件。

- 带有内置 VPN 的签名可在「启动游戏」里添加配置。使用独立 LocalDevVPN 时，请先在该应用内完成首次配置。
- 没有内置 VPN 时，国区可安装 [AmneziaWG](https://apps.apple.com/cn/app/amneziawg/id6478942365)，其他有供应的商店也可用 [WireGuard](https://apps.apple.com/app/id1441195209)。两者都在「本地连接」打开「WireGuard 环回连接」，点「共享环回配置」，只导入本机选定的客户端。
- 手动连接后返回 GLaDiOS 点「测试」，再点「开启 JIT」。确认就绪后即可从游戏库启动。手动连接的通道由本人断开。遇到问题或需要快捷指令时，参见[本机 JIT 设置与排障](../Tools/Deploy/gladios-deploy/references/jit.md)。

### 外接手柄

打开 **游戏选项 → 设置 → 操控 → 手柄输入方式**，为当前 Mac 游戏选择输入方式。下次启动游戏时生效。原先已开启键鼠映射的游戏会保留该设置。

- **Xbox 手柄**（默认）将「完整手柄」和当前外接手柄合为一个 Xbox 手柄。隐藏屏幕按键后，外接手柄仍可操作。游戏是否显示 Xbox 按键提示取决于它的手柄支持。
- **键鼠映射** 适用于仅支持键鼠或不响应手柄的游戏。两种手柄都发送下方的键鼠操作。
- **外接手柄直连** 让游戏直接读取系统手柄，例如在需要分别识别多个手柄时使用。建议在启动前连接。此时屏幕上的「完整手柄」发送键鼠操作。《赛博朋克 2077》无法处理部分系统设备通知，保留 Xbox 手柄和键鼠映射两种方式。

Choose **Game Options → Settings → Controls → Controller Input** for each Mac game. Changes take effect on the next launch. Games that already used keyboard and mouse mapping keep that setting.

- **Xbox Controller** is the default. Full Controller and the active external gamepad share one Xbox controller. Hiding the on-screen buttons leaves the external controller active. Button prompts depend on the game.
- **Keyboard and Mouse** maps both controllers to keys and mouse input. Try it for games that ignore controllers.
- **Native Controller** lets the game detect connected controllers individually. Connect them before launching. Full Controller still sends keys and mouse input. Cyberpunk 2077 only offers the first two options because it cannot handle some device notifications.

#### 《赛博朋克 2077》 / Cyberpunk 2077

默认情况下，游戏把「完整手柄」和当前外接手柄识别为一个 Xbox 手柄。两根摇杆和扳机都保留模拟量。隐藏屏幕按键后，外接手柄仍可使用。

1. 片头出现跳过提示时按 **B**。到标题画面后，按「完整手柄」右下角的 **☰（Menu）** 继续。
2. 用方向键选择，**A** 确认，**B** 返回。在游戏的「设置 → 控制」中按 **X** 查看 Xbox 键位图，用 **LT / RT** 切换按键方案。
3. 用悬浮栏的 Esc 后，轻按方向键即可切回 Xbox 提示。如果仍显示键盘提示，在「手柄输入方式」中选择「Xbox 手柄」并重启游戏。

By default, the game sees **Full Controller** and the active external gamepad as one Xbox controller. Both sticks and triggers retain their analog range. You can hide the on-screen buttons and keep using the external controller.

1. Press **B** when the skip prompt appears during the intro. At the title screen, press **Menu (☰)** at the bottom right of Full Controller to continue.
2. Use the D-pad to navigate, **A** to confirm and **B** to go back. In the game’s **Settings → Controls**, press **X** to see the Xbox button layout. Use **LT / RT** to change the control scheme.
3. After using Esc on the floating bar, tap the D-pad to restore Xbox prompts. If keyboard prompts persist, select **Xbox Controller** under **Controller Input** and restart the game.

#### 键鼠映射 / Keyboard and mouse mapping

用左摇杆控制 WASD，右摇杆移动指针。RT 单击鼠标左键，LT 单击右键。A、B、Y 对应回车、Esc 和空格，X、LB、RB 对应 E、Q、R。

The left stick sends WASD and the right stick moves the pointer. RT left-clicks and LT right-clicks. A, B and Y send Return, Esc and Space. X, LB and RB send E, Q and R.

### 虚拟手柄

**想直接点游戏画面时**，先看悬浮栏。使用完整手柄时，点手指图标隐藏按键，点手柄图标恢复原布局。收起悬浮栏后也能切换。若没有手指图标，点三横线图标打开菜单，在「操控」中关闭「显示虚拟手柄」。如果悬浮栏靠近屏幕边缘不易点按，可长距离拖到画面内侧。也可按手柄 Back + Start 打开菜单。

要换布局，点双箭头展开悬浮栏，再点四格图标。首次打开沿用原来保存的设置。更改布局、显示状态或按键位置后，只对当前 Mac 游戏生效。

需要点选、框选或翻页时，可从「操控」或四格图标打开[触控方案](触控方案.md)。选择方案后可从悬浮栏切回原手柄布局。

- **完整手柄** 默认发送 Xbox 手柄输入。若游戏只支持键鼠，按上方说明选择「键鼠映射」。
- **方向键 + Z / X / C** 适用于用方向键移动的游戏。左侧摇杆发送方向键，右侧提供 Z、X、C 等按键。跳跃、攻击的具体键位请查看游戏内的控制设置。
- **键盘和鼠标** 提供 WASD 摇杆、常用按键和鼠标左右键。点悬浮栏的手柄图标可隐藏虚拟手柄，直接点按游戏画面。Unity 会先更新光标再接收点击。

按键不够时，点悬浮栏的 **滑杆图标 → 添加**，选择字母、数字、方向键、鼠标按键或摇杆。把按键拖到顺手的位置，点「完成」保存。点「还原」可撤销本轮编辑。

### 《博德之门 3》按需安装

默认下载完整游戏。若本机放不下完整游戏但有足够空间按需安装，在详情页点「改为按需下载」，确认容量后再点「安装」。也可在首次安装前打开「游戏选项 → 推荐 → 下载 → 游戏版本」，选择「Mac 版（按需下载）」。仅限下表的公开版和本机游戏库。预计首次占用约 10 GB，另需为系统预留 4 GiB。游玩需要联网，建议使用无线局域网。切换到完整安装需重新安装。

安装时下载程序、框架、基础资源、28 个大型数据包的文件头和其中 7 个包的索引。GLaDiOS 还会预先下载真机测试中启动阶段用到的资源。点「开始游戏」后，GLaDiOS 先检查启动资源，从 Steam 补齐缺失或损坏的块。进度页可点「取消启动」，已校验的块会保留。启动后首次读取新资源时仍可能等待下载。

启动时，游戏可能弹出关于磁盘大小写敏感的提示，文字中会提到《神界：原罪 2》。本次测试在该提示中点「继续」后能正常加载。加载进度可能在 52% 或 93% 停留一段时间。游戏的用户协议由玩家自行决定。

按需读取沿用 Steam 下载设置，数据块通过内容清单校验后才写入本机。缓存用量随游戏进度增加，最终可能接近完整安装。重新打开 GLaDiOS 扫描游戏库时，容量统计会计入已缓存的数据。空间不足、断网或内容校验失败会中断读取。恢复网络和空间后重启游戏。文件管理器可能显示完整逻辑大小，复制稀疏文件到其他磁盘还可能占满目标盘，请勿手动迁移。

安装或修复时若连接短暂中断，GLaDiOS 会重试，并在连续超时、速率显著下降时重新获取 Steam 的内容服务器列表。已校验的资源会保留。如果下载已停止，可在下载页或游戏详情点「重试」。按需安装也支持「游戏选项 → 管理 → 存档与文件 → 检查并修复文件」，可用它预先补齐启动所需的资源。

Mac 和 iPhone 都支持 ARM64。程序还要匹配操作系统、系统框架和图形接口。JIT 能在运行时编译代码，不能让 iOS 自动提供 macOS 的运行环境。这里的静态移植需要可用于 iOS 的源码或发行方提供的 iOS 组件。[Apple 对平台与架构的说明](https://developer.apple.com/forums/thread/715385)

## 商业游戏二进制测试

开发者可用[独立真机测试工具](Mac二进制测试.md)分别测试本机已安装的 Steam Mac 版《赛博朋克 2077》和《博德之门 3》。这条实验路径使用开发签名、USB 调试和 macOS 接口适配。它不要求游戏源码，当前只用于验证指定版本。iPhone 17 已运行到《赛博朋克 2077》的用户协议页。《博德之门 3》已实测进入主菜单、打开视频设置并返回。两款游戏都未验证进入游戏世界后的表现。测试应用与正式客户端的容器独立。

## 安装与更新

1. 刷新游戏库。GLaDiOS 检查 Steam 的平台列表、Mac 启动项和内容包。单独的共用数据或语言包不足以将一款跨平台游戏判为有 Mac 版。`macosapplesilicon` 只用于识别已声明的 Apple 芯片兼容性。[Steam 的内容包规则](https://partner.steamgames.com/doc/store/application/depots)
2. 可选架构检测根据 Steam 指定的启动项查找唯一的应用包或安装根目录下的程序。对应用包先读取清单中的 `Info.plist`，再按需读取 Mach-O 头及加载命令。通用文件优先检查 ARM64 切片。检测最多读取 8 个基础包清单和 12 块、合计 6 MiB 的解压后程序数据，清单和重试流量另计。程序块按 Steam 清单核对，数字结果按游戏和公开构建缓存。启动时独立核验实际文件。
3. 下载前重新读取当前产品信息和所选分支。按平台选择主程序、共用数据、语言包和有权下载的 DLC。授权由 Steam 校验。多版本基础包仅在 Steam 明确拒绝某包、许可列表确认无权下载且仍有匹配的 Mac 基础包时允许略过该包。共用内容、语言包和专用构建需要的内容仍须完整。
4. Mac 版保留清单中的大小写。启动项与清单中的应用包名仅大小写不同时，安装器只接受清单中唯一匹配的包，并复核包内的 `Info.plist` 和主程序都属于本次下载。框架中的相对链接需要指向同一安装中的清单条目，且不能循环或越出安装目录。普通文件下载完成后再创建链接。解析使用 Steam 的 [FileMapping.linktarget 字段](https://github.com/SteamDatabase/Protobufs/blob/master/steam/content_manifest.proto)。
5. 启动时核对登录账号的游戏库、安装记录、公开构建、内容清单、ARM64 和 macOS 目标平台。内置的 JIT 适配还会核对主程序、随附动态库和 `Info.plist` 的 SHA-256。若有对应的静态移植则优先使用。缺少启动支持时保留文件，可校验、更新和卸载。不会把 Mac 版交给 Wine。

从 Mac 导入时保留 Steam 的 `appmanifest_<编号>.acf`。对于没有 GLaDiOS 标记的安装，游戏库通过 Mac 专用内容包识别平台。只有共用内容包时无法据此确认平台。发现遗留的 Mac 应用包却缺少安装记录时，请恢复原记录或选择其他游戏库。更新中断后先继续下载或校验文件。

### 验证范围

下表记录已适配的 Steam 公开构建和选择简体中文时的完整安装估算。实际下载量随清单、语言和 DLC 变化。

| 游戏及公开构建 | Mac 主内容包 | 简中内容包 | 预计下载 | 预计占用 |
| --- | --- | --- | --- | --- |
| 赛博朋克 2077 · 27201887 | 1460472、2060314 | 2060311 | 67.14 GB | 70.66 GB |
| 博德之门 3 · 27290467 | 1419660 | 1419667 | 128.67 GB | 156.49 GB |
| Hades II · 25481925 | 1145355 | 包含在主包中 | 10.54 GB | 11.69 GB |

在 iPhone 17 上关闭局域网传输，从 GLaDiOS 的 Steam 游戏库直接安装，读取安装记录确认了下列结果。表中容量为本次实测时安装清单记录的十进制大小，启动后新增的缓存另计。

| Mac 版 | 安装方式 | 安装记录 | 真机启动验证 |
| --- | --- | --- | --- |
| 赛博朋克 2077 · 27201887 | 本体含简中 | 70.66 GB | 片头、标题画面和用户协议页 |
| 博德之门 3 · 27290467 | 按需含简中，验证暂停、续传和修复 | 9.55 GB（含启动预下载） | 片头、加载至 100% 和中文用户协议页，升级后冷启动可再次到达 |
| 空洞骑士：丝之歌 · 27590378 | 本体 | 9.92 GB | 仅验证安装 |
| 潜水员戴夫 · 27054572 | 本体 | 5.96 GB | 此次仅验证安装。参见[后续设备端复测](#steam-on-device) |
| LIMBO · 18220724 | 本体，修复应用包大小写后续传 | 113 MB | 仅验证安装 |
| Hades II · 25481925 | 本体 | 11.69 GB | 主菜单、选项、开场剧情、第一关移动、暂停和返回主菜单 |

上述真机启动使用 GLaDiOS 开发测试构建，从游戏详情点「开始游戏」，由 Xcode 调试会话提供 JIT。手机自行下载游戏，测试未覆盖独立的本机 JIT 连接。《赛博朋克 2077》和《博德之门 3》的直装测试在协议页停止，需由玩家本人处理协议。《博德之门 3》未验证完整下载模式。

《Hades II》测试时，虚拟手柄映射为键盘和鼠标。方向键选择菜单，A 确认，B 返回或暂停，左摇杆移动。游戏在测试机上使用本地存档，未验证 Steam 云存档和成就。其他依赖桌面 Steam 服务的游戏仍可能无法运行。

另一次 iPhone 17 原位更新测试使用应用自带的本机 JIT 助手和内置连接。《Hades II》进入主菜单后，虚拟方向键可在菜单项之间切换。测试电脑通过 USB 操作界面和观察结果，未用 Xcode 附加游戏、转发游戏请求或从电脑提供运行文件。未做物理拔线复测。

### 设备端单人模式复测 / On-device single-player checks

两台设备都使用普通构建、设备上的 Steam 账号和本机 JIT 助手。测试时关闭了桌面 Steam。电脑通过 USB 部署应用、操作界面并记录结果，未向游戏提供 JIT、Steam 服务或游戏文件。未做物理拔线复测。

Both devices used a standard build, the signed-in Steam account and the on-device JIT helper. Desktop Steam was closed. The computer used USB for deployment, UI testing and diagnostics. It supplied no JIT, Steam service or game files. We did not test with the cable physically disconnected.

在 iPad mini（A20 Pro）上关闭局域网传输后，从 Steam 重新获取《潜水员戴夫》（27054572）的清单和本体。9,085 个分块校验通过。冷启动后可进入标题画面和设置。使用独立测试存档验证了新游戏、序章对话、下潜、游动、正常退出和重新启动后继续游戏。未测试后续章节。

On iPad mini (A20 Pro), DAVE THE DIVER (27054572) downloaded its manifest and base game from Steam with LAN transfers disabled. All 9,085 chunks passed verification. A cold start reached the title screen and settings. With separate test saves we started a new game, played through the opening dialogue, dived, swam, quit normally and resumed after restarting. We did not test later chapters.

在 iPhone 18 Pro Max 上，关闭局域网传输，重新从 Steam 获取《苏丹的游戏》（25901963）的公开清单和游戏本体。6,929 个分块校验通过，3,972 个文件与同版原安装逐一匹配。冷启动后看到主菜单和数据收集选项，未代选、未读档。

On iPhone 18 Pro Max, Sultan’s Game (25901963) downloaded its public manifest and base game from Steam with LAN transfers disabled. All 6,929 chunks passed verification. All 3,972 files matched the previous installation. A cold start reached the main menu with the data collection prompt open. No option was selected and no save was loaded.

在 iPad Pro（M4）上，Steam 为当前成人账号分配了一份空闲的家庭共享副本。《控制》终极合辑（21225456）播放片头后进入动态标题画面。按屏幕手柄 **A** 可打开游戏的许可协议页。仅在游戏收到按键或点击后才计入「最近游玩」。中文环境中协议页显示占位符，英文环境中正文提到了另一款游戏。实测到此停止，未接受协议，也未进入主菜单、关卡或存档界面。

On iPad Pro (M4), Steam assigned an available family copy to the current adult account. Control Ultimate Edition (21225456) played the intro and reached its animated title screen. Pressing **A** on the on-screen controller opened the game's license agreement. Recently Played updates only after the game receives a button press or click. The Chinese screen showed placeholders. The English text named a different game. We stopped before accepting the agreement. The main menu, gameplay and saves remain untested.

### 《赛博朋克 2077》手柄复测 / Cyberpunk 2077 controller tests

在 iPhone 18 Pro Max 上，Steam Mac 版《赛博朋克 2077》（构建 `27201887`）用「完整手柄」两次冷启动进入主菜单，均正常退出并返回游戏库。测试覆盖方向键、A 和 B、LB 和 RB 切换设置标签、X 查看 Xbox 键位图、摇杆移动光标和滚动、扳机切换按键方案，以及键盘和 Xbox 提示之间的切换。

另在同一台手机的独立测试程序中，用 Apple 的系统虚拟手柄验证外接输入的连接、断开和重连。未使用蓝牙实体手柄，未读档或测试游戏世界内的移动、战斗和驾驶。

On iPhone 18 Pro Max, the Steam Mac build of Cyberpunk 2077 (`27201887`) reached the main menu with Full Controller on two cold starts. Both sessions exited normally to the library. We checked D-pad navigation, A and B, LB and RB for switching settings tabs, X for the Xbox layout, both sticks for cursor movement and scrolling, the triggers for changing control schemes, and switching between keyboard and Xbox prompts.

A separate test app on the same phone used Apple’s virtual controller to check connection, disconnection and reconnection through the external controller input path. We did not test a physical Bluetooth controller, load a save or test movement, combat or driving in the game world.

### 《土豆兄弟》Mac 版在 iPad Pro 上的复测

在 13 英寸 iPad Pro（M5）上，使用基于 0.7.1 的本地适配构建测试 Steam Mac 构建 `27597900`（游戏 1.2.0.8，Godot 3 Mono，ARM64）。公开版 `gladios09` 在创建 OpenGL 像素格式时停止。适配后可进入主菜单、选择角色和武器、用虚拟摇杆移动、自动射击、拾取材料、暂停、升级、购买武器和进入后续波次。退出并重开应用后，能从商店恢复两把武器和剩余材料。

在「游戏库」选择 Mac 版并点「尝试运行」。需要用触控指针时可从悬浮栏收起手柄。此构建仍需要通过原有启动检查。游戏无法初始化桌面 Steam 客户端时会自行进入本地模式，存档与原 Windows 版分开。没有验证跨平台同步、成就、创意工坊或联机。退出游戏后按提示关闭并重开 GLaDiOS，再启动下一次游戏。

### iPad 上此前的启动结果

在 iPad Pro（M4）上用 GLaDiOS 自带的 Steam 会话和本机 JIT 助手进行测试。电脑通过 USB 部署应用、操作界面和观察结果，未向游戏提供调试器、运行文件或 Steam 客户端。未做物理拔线复测。表中结果只对应列出的公开构建，供玩家参考。其他游戏也可从详情页发起尝试。

| Mac 版及公开构建 | 实测进度 | 遇到的问题或验证范围 |
| --- | --- | --- |
| 逃离鸭科夫 · 24013657 | 中文标题、主菜单、设置往返、均衡难度开局、开场剧情、进入 3D 场景、左摇杆移动、暂停及返回主菜单 | 使用 macrun44。测试未保存新进度，未验证读档、后续关卡和长时间运行 |
| 缺氧 · 27244950 | 完成程序集加载，继续处理语言资源和世界设置 | macrun49 已越过原来的 Mono 互斥锁错误。Steam 初始化失败后，游戏主动请求退出，退出码为 2，未进入主菜单 |
| 苏丹的游戏 · 25901963 | 显示“梅姬祈祷中”，可从运行帮助请求退出，也能取消请求 | 此前 Steamworks 初始化失败，随后出现空引用。参见[后续设备端复测](#steam-on-device) |
| LIMBO · 18220724 | 启动器记录了游戏自身的 Steam 初始化失败 | 首个窗口出现前收到 SIGSEGV。重开应用后可查看启动提示 |
| 极乐迪斯科 · 26155564 | 中文主菜单、设置、新游戏、开场对话、房间内移动与交互、暂停、返回菜单，重新打开后点「继续游戏」读回本地存档 | 从 Steam 直接安装。在测试的开局阶段会生成本地自动存档。未验证后续章节、联网、成就和云存档 |
| 请出示证件 · 10817815 | 进入中文主菜单，打开设置并返回 | 未开始新局 |
| 魔法少女的魔女审判 · 21793620 | 进入主菜单，打开中文设置并返回 | 未开始新局 |
| 空洞骑士：丝之歌 · 27590378 | 中文菜单、新游戏、开场动画、苔藓洞穴缚丝、移动、跳跃、攻击、暂停，保存退出后两次重新启动并读回本地存档 | 使用 iOS 版 Unity Mono 解释器。确认触控布局会随游戏保留。未验证整个流程、联网、成就和云存档 |
| 杀戮尖塔 2 · 26655341 | 普通版在设备上显示「抢先体验」说明。点「继续」到达中文主菜单，选「退出」并确认后正常结束 | 使用游戏自带的本地单人模式。未开始对局，未验证读档、联机或成就 |
| Dead Cells · 23762174 | 完成安装，详情页和启动提示均显示处理器架构 | 安装根目录的主程序只有 Intel x86_64 版本。可考虑 Windows 版，本次未测试其运行情况 |
| Hades II · 25481925 | 进入主菜单 | 用于对照专用启动流程 |
| Stray · 12863654 | 通过安装核验和 JIT 准备 | 3252522 解决了首个桌面会话接口缺失的问题，随后在链接阶段停止，未显示游戏窗口 |
| 冰汽时代 2 · 27505773 | 完成显示接口解析并出现 Unreal Engine 提示 | 3252522 中引擎报告文件系统区分大小写，点 Quit 后退出。未进入游戏菜单，重新下载不能改变文件系统行为 |

《逃离鸭科夫》在标题画面显示「点击屏幕继续」时，可以点悬浮栏的手指图标隐藏按键，直接点菜单。使用「键鼠映射」时，也可按完整手柄的 **RT** 发送鼠标左键。进入场景后点手柄图标恢复按键，左摇杆移动，展开悬浮栏后点 Esc 暂停。返回主菜单时请留意未保存进度的提示。

In Escape from Duckov, tap the finger icon on the floating bar to hide the controls and tap the title screen. With **Keyboard and Mouse** selected, **RT** also sends a left click. Tap the controller icon to bring back the buttons.

macrun44 在《缺氧》的语言资源初始化期间出现 Mono 互斥锁错误。macrun48 和 macrun49 均已越过该故障点。另一次本地诊断确认，游戏的 Steam 管理器在语言资源加载前就请求退出。这些游戏可以在请求退出后继续执行一段初始化和清理代码。

macrun49 上，《逃离鸭科夫》也记录了 Steam 初始化失败，仍然可以从中文标题页进入单机场景。测试了左摇杆移动、暂停和不保存返回。《丝之歌》复测了中文菜单、方向键和 Z/X/C 布局、第四槽存档识别和正常退出，未重新进入关卡。四款未进入主菜单的游戏均未更新「最近游玩」。单凭 Steam 组件的返回值无法判断一款游戏能否继续运行。

《空洞骑士：丝之歌》可点悬浮栏的四格图标，选「方向键 + Z / X / C」。用左摇杆选择菜单，按右上角「回车」确认。开局按住 A 缚丝，Z 跳跃，X 攻击，Esc 暂停。字母提示对应键盘。若用「完整手柄」配合「键鼠映射」，手柄上的 A 对应回车。其他按键可在游戏内「选项 → 键盘」查看，再用悬浮栏的滑杆图标添加。

In Hollow Knight: Silksong, use the arrow-key layout with Z, X and C for keyboard prompts. Hold the keyboard **A** key to bind. When Full Controller uses **Keyboard and Mouse**, its **A** button sends Return.

《极乐迪斯科》还验证了横屏触摸开局房间内的窗户，角色走到窗前并打开交互选项，点「离开」返回。测试使用本地自动存档。游戏日志仍有桌面 Steam 服务和网络连接提示。菜单退出可能同时结束 GLaDiOS 进程。

《杀戮尖塔 2》早期曾因桌面 .NET 运行时额外请求 JIT 内存失败而中止。使用随应用签名的 iOS .NET 运行时后，macrun49 能显示游戏自己的 Steam 初始化错误，但未能进入主菜单。普通版现已在同一游戏构建上验证本机单人模式。此选项只用于这款游戏通过核验的 Mac 导出。其他依赖桌面客户端的游戏仍可能停在启动阶段。[Steamworks 初始化条件](https://partner.steamgames.com/doc/sdk/api#initialization_and_shutdown)

《七日杀》《请出示证件》和《传送门》在这次测试的 Steam 游戏库中都没有 Apple 芯片标记。下载前检测分别发现 Intel x86_64、包含 ARM64 的程序和桌面启动脚本。自动选择只为《请出示证件》改用 Mac 版。三次检测均未创建安装任务，《请出示证件》在后续测试中才单独下载。

### 《Stray》在 iPad mini 上的复测 / Stray on iPad mini

在 iPad mini（A20 Pro）上用本机 JIT 助手复测了 Steam 的 Mac 版《Stray》（12863654）。游戏通过了文件系统大小写检查，无需重装或改名。已验证中文主菜单、设置、开场动画、角色移动、与另一只猫互动、暂停、返回标题画面和退出。完整虚拟手柄用方向键选择菜单项，A 确认，B 返回，左摇杆移动。游戏提示 Q 时按 LB。未验证后续章节、存读档或云同步。

The Steam Mac build of Stray (12863654) passed the case-sensitive file system check on iPad mini (A20 Pro) with the on-device JIT helper. No reinstall or file renaming was needed. We tested the Chinese menu, settings, opening cinematic, movement, interaction with another cat, pause, return to title and quit. On the full virtual controller, use the D-pad to navigate, A to confirm, B to go back and the left stick to move. Press LB for the Q prompt. Later chapters, saving, loading and cloud sync remain untested.

### 《苏丹的游戏》的本地日志

游戏启动时会尝试在主目录下创建模组日志。在 iPad 上，这个位置可能不可写。GLaDiOS 将该游戏的模组日志放在应用容器内的 `Library/Logs/GLaDiOS/3117820/ModLog`，仅处理对应目录和其中的 `.log` 文件。已有原目录时保留原路径。不会迁移存档、调整模组订阅或替玩家选择是否收集数据。

### 其他历史测试

在 `gladios01` 的开发者团队签名版中，另一次真机测试从 iPhone 上已有的 Steam 目录启动《Hades II》，Xcode 协助准备 JIT 后分离，进入第一关，确认移动、暂停及不保存退出。这次未验证手机独立开启 JIT 后进入游戏，也未覆盖后续新增的通用实验入口。

三款小型游戏在上述测试版本中只开放 Mac 版下载。在独立的 iOS 模拟器诊断中，《丝之歌》的 Unity Mono 运行时未能完成初始化。《潜水员戴夫》和 LIMBO 都报告了 `SteamAPI_Init` 失败，未验证进入主菜单。[Valve 的初始化要求](https://partner.steamgames.com/doc/api/steam_api#SteamAPI_Init)

另外在 Mac 上用三份已缓存的 Steam 主清单对照原安装，共核对 326 项文件、目录和链接。临时目录用空文件复现路径和修复流程，《博德之门 3》的 13 个框架链接均指向预期目标。

## 在 Mac 上检查游戏

在 Steam 中打开「管理 → 浏览本地文件」，找到游戏本身的 `.app`。在仓库根目录运行以下命令，将示例路径换成该应用的路径。

```sh
python3 -B Tools/Diagnostics/mac_game.py "/path/to/Game.app"
```

工具用 Xcode 只读检查主程序，优先看 ARM64 切片。结果中 `armMac` 为真表示程序有面向 macOS 的 ARM64 版本。报告列出架构、目标平台、最低系统版本、在当前 iPhone SDK 中未找到的直接框架依赖、弱链接和非系统依赖。`embedded` 只检查主程序直接引用、位于 `Contents/Frameworks` 的前 32 个本地库或框架。即使缺失框架列表为空，也要另行检查传递依赖、动态加载、具体 API、图形资源和游戏服务。

### 《赛博朋克 2077》实测

Steam 的 Mac 版（App ID `1091500`，公开构建 `27201887`）通过了原包签名检查。主程序只有 ARM64，最低系统为 macOS 15.5。下表按 ARM64 切片列出直接依赖。用同一份空程序逐个测试链接，列出的框架在 macOS SDK 27.3 可链接，在 iPhoneOS SDK 27.3 找不到对应的独立框架。

| 文件 | 目标系统 | 需要处理的框架 |
| --- | --- | --- |
| `Cyberpunk2077` | macOS 15.5 | AppKit、Cocoa |
| `libBink2MacArm64.dylib` | macOS 11.0 | Carbon、AudioUnit |
| `libREDGalaxy64.dylib` | macOS 11.0 | Cocoa |
| `libGameServicesSteam.dylib` | macOS 14.5 | 未发现缺少的直接框架 |
| `libsteam_api.dylib` | macOS 11.0 | 未发现缺少的直接框架 |

iOS 27.3 模拟器的标准安装器拒绝了原始应用包，报告只有 macOS ARM64。独立开发工具在沙盒内读取未改写的原安装，另行加载其 ARM64 代码及随附的四个动态库。模拟器完成 17,680 个初始化函数后进入原版游戏的主入口，Steam 接口报告没有运行中的桌面客户端，随后游戏继续进入 Metal 初始化。模拟器上的图形限制及真机记录见[二进制测试](Mac二进制测试.md)。

## 开发者接入

- 先确认可以为 iOS 移植并分发相关代码。将游戏逻辑、图形后端和平台接口面向 iPhoneOS SDK 编译。原有授权、账号和服务要求由发行方的移植保留。游戏资源通过用户自己的 Steam 安装取得。[Apple 游戏移植工具](https://developer.apple.com/games/game-porting-toolkit/)
- 在 `App/` 目录加入实现 [DeckMacPort](../App/Integration/DeckMacPort.swift) 的 `NSObject` 子类。Objective-C 类名用 `IDeckSteamPort_` 加十进制 Steam App ID。例如测试应用 42 使用 `@objc(IDeckSteamPort_42)`。用 `#if !IDECK_PREVIEW` 排除预览构建。
- 在 `builds` 中列出经过实测的 [DeckMacGame.Build](../Core/DeckMacGame.swift)。 `appID` 是游戏编号，`buildID` 是公开版本，`depotID` 和 `manifestID` 应取自包含主程序的 Mac 专用内容包。`bundle` 是从游戏安装目录开始的 `.app` 相对路径。每次发布新构建都应复验资源格式。
- `player(install:build:)` 在主线程创建游戏的 `UIViewController`。只读取授权范围内的资源，使用自己的 iOS 存档目录和生命周期处理。GLaDiOS 提供退出按钮。Windows 的启动参数、驱动设置和云存档路径不会自动套用。
- 按[构建指南](Mac构建.md)生成新版。按[源码还原步骤](构建.md#从干净的源码开始)准备 `$T/src` 后运行下列检查。测试包含一个只链接进测试程序的移植、真实的通用 Mac 可执行文件、iOS 对照程序和 Steam 安装记录。无需登录 Steam。

```sh
bash Tools/Build/check.sh "$T/src"
```

### 通过配对的 Mac 验证启动

带有 USB 测试开关的构建不包含上述设备端单人模式。验证独立下载和启动时，请使用普通构建。The USB lab build excludes the on-device single-player integration. Use the standard build for standalone testing.

这个开关仅用于开发者自行构建的测试包。游戏和画面仍在 iPhone 或 iPad 上运行。USB 辅助程序在 Apple 芯片 Mac 上临时加载该游戏自带、签名和摘要均通过验证的 Steamworks 库，由正在运行的官方 Steam 客户端确认游戏和当前账号的授权。可能显示「游戏中」并累计 Steam 时长。普通构建没有此接口。

**先备份，使用没有个人进度的测试环境，只观察到主菜单。** 游戏可以自行连接发行商服务、读取电脑账号的昵称与游戏身份，并在设备上建立本地设置或初始档。辅助程序不转发云文件、登录凭据、游戏会话票据、成就写入或好友动态。它无法约束游戏自己的网络通信，也无法阻止玩家点击「开始游戏」。遇到授权、登录、隐私或存档选择时停止测试。

1. 在同一份源码上构建并按[部署指南](部署.md)签名。请用未占用的构建号，不能与 Windows 整合包一起构建。若需保留 Windows 的图形转换功能，按[构建指南](Mac构建.md)提供本机的 Metal Shader Converter。
2. 在已信任且通过数据线连接的设备上打开 GLaDiOS。使用已获授权并完整安装的 Mac 版，先结束其他游戏、下载和同步。打开游戏详情，暂时别点启动。电脑也要先退出其他游戏。
3. 使用[二进制测试指南](Mac二进制测试.md)中的 USB Python 环境，在同一份源码里启动辅助程序。以下示例使用一个《杀戮尖塔 2》的测试构建。

```sh
python3 -B Tools/Build/device.py --build usbmenu01 --mac-steam-usb
# 完成上面的签名、安装与设备准备后再执行
"$PY" -B Tools/MacLab/steam_usb.py --app 2868840 --build usbmenu01
```

默认要求电脑账号与设备安装清单中的所有者一致。连接多台设备时，用 `--device` 指定唯一的已配对设备。仅在两端账号都真实拥有游戏、获准使用另一个账号且已经完成隔离时，才可添加 `--isolated-menu`。此模式还会检查本次启动的 GLaDiOS 已关闭 Steam 云存档。可在专用测试设备的设置中关闭后重新打开应用。测试结束并完成本地数据核对前不要恢复同步。

出现 `USB ready` 后，在 150 秒内启动指定游戏。请求只对本次启动有效。保持数据线连接，通过游戏自己的退出按钮或运行帮助中的「请求退出游戏…」结束。遇到版本、签名、授权或设备不匹配时请停止，不要更换游戏库文件或绕过校验。

若启动前拔线，先确认上一条辅助命令已结束。重新连接后，等原请求的 150 秒有效期结束，再运行同一条命令。准备下一次连接时会自动回收可识别的过期请求。仍有效或已被替换的请求会保留，无需为清理缓存而启动游戏。

本轮只核对了以下三个 Mac 版的 SDK。主菜单、对局、联网和存档应分别验收。设备端出现主菜单不代表后续功能可用。

| Steam App ID | Mac 构建 | 验证边界 |
| --- | --- | --- |
| 2868840 | 26655341 | 《杀戮尖塔 2》，检查主菜单显示与退出 |
| 3117820 | 25901963 | 《苏丹的游戏》，检查首屏，保留数据收集选择 |
| 457140 | 27244950 | 《缺氧》，检查主菜单和退出。此模式不签发或验证会话票据 |

《缺氧》在初始化时可能查询 DLC 许可并启用手柄动作集。许可结果由官方客户端提供，查询范围仅限本次账号、游戏本体和客户端列出的 DLC。动作集仅作用于本次会话中已识别且仍连接的控制器。游戏请求会话票据时，设备端会返回不可用，既不生成也不传输票据。此前若启动中断，原版游戏可能显示模组安全模式提示。请先核对自己的模组设置。

`--methods` 只显示接口名和分类状态。排障时请勿发送账号、设备标识、游戏文件或原始日志。运行 `python3 -B Tests/MacLab/test_steam_usb.py` 可离线检查分发范围、消息长度、账号约束和连接清理，无需游戏、账号或设备。

### 复用 Mac 视图源码

[DeckAppKit](../App/Integration/DeckAppKit.swift) 为可重新编译的 Swift 游戏提供一组与 AppKit 同名的接口。别名只在移植文件内生效，系统和 Steam 仍然看到真实设备。支持的范围是单个固定逻辑尺寸的游戏视图。它不会向 macOS 可执行文件提供 AppKit 的二进制接口。

把平台导入放在游戏视图文件顶部。私有别名只用于该文件中的私有视图类，外部入口仍使用 `UIViewController`。参见[共用视图测试](../Tests/Runtime/AppKitView.swift)。

```swift
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
private typealias NSApplication = DeckAppKit.Application
private typealias NSWindow = DeckAppKit.Window
private typealias NSScreen = DeckAppKit.Screen
private typealias NSView = DeckAppKit.View
private typealias NSGraphicsContext = DeckAppKit.GraphicsContext
private typealias NSEvent = DeckMacEvent
#endif
```

在 iOS 端的 `player(install:build:)` 内创建视图，读取经过校验的资源并返回 `DeckAppKit.Window(contentView: view)`。例如 `GameView(frame: CGRect(x: 0, y: 0, width: 1280, height: 720))` 指定游戏逻辑坐标。视图从 `viewDidMoveToWindow()` 开始调度渲染，窗口变为 `nil` 时停止计时器和绘制。

- `NSApplication.shared.mainWindow` 和 `NSScreen.main` 描述当前游戏窗口。画面按比例适应安全区，逻辑尺寸保持不变。用 `convertToBacking(_:)` 获取实际像素区域。
- 既可以在 `draw(_:)` 中使用 `NSGraphicsContext.current?.cgContext`，也可以给 `layer` 赋一个自行配置的 `CAMetalLayer` 并打开 `wantsLayer`。GLaDiOS 按可用区域更新 Metal 的显示尺寸，保留移植指定的设备、格式和色彩空间。
- 触摸对应鼠标左键，拖动离开画面后仍会收到松开事件。窗口坐标从左下角开始，`convert(_:from:)` 处理 `isFlipped`。实体键盘支持字母、数字、方向键、回车、空格、退格、Tab 和 Esc。失焦时释放已按下的键和鼠标。
- 未实现桌面菜单、多窗口、完整的视图层级、输入法或任意 Cocoa、Carbon 接口。涉及这些功能的游戏仍需要按源码适配。

## 静态移植的真机验证范围

在 iPhone 17 上使用独立开发签名应用，对同一组自有游戏逻辑和关卡资源做了对照。测试用的 Steam 清单来自本地样例。Mac 和 iPhone 分别编译，iPhone 在普通启动和 Xcode 调试两种状态下各运行 600 帧。逐帧记录帧号、游戏状态和像素，600 帧的累计摘要与 Mac 一致。该静态移植测试没有在手机上运行商业游戏。

调试器确认 JIT 表达式可以执行。系统加载器仍拒绝目标平台为 macOS 的同团队签名 ARM64 测试动态库，报告需要 iOS 平台。用 iPhoneOS SDK 重编译后可以加载。[Apple 的构建架构指南](https://developer.apple.com/documentation/technotes/tn3117-resolving-build-errors-for-apple-silicon)

共用视图在 Mac 上用系统 AppKit 运行，在 iPhone 上用 DeckAppKit 运行。模拟按下、拖动、松开和 Shift 加右方向键后，默认坐标和翻转坐标的绘图摘要均相同。真机上的 Metal 图层完成了取帧、渲染、提交和像素回读。iPhone 和 iPad 模拟器还验证了点按、拖动、旋转后画面与输入位置对齐、退出和重新进入。

另一组 Metal 测试将同一计算内核分别面向 macOS 和 iOS 编译，两台设备均能加载两份库，四次输出的像素摘要一致。这个结果仅覆盖测试内核和受测设备。商业游戏仍需逐项验证。
