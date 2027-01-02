# Changelog

> SemVer tracking starts at [`VERSION`](VERSION) (starting at `0.2.0`). Historical pre-SemVer entries (`1023-*`) are preserved below in Chinese.

## [v0.7.2] - 2027-01-02

### 主要变化

- 已安装且支持卸载的游戏，详情页星标旁会显示「卸载」。点按或用手柄选择后仍需确认。下载中、更新中、由外部库管理或只能从列表移除的游戏不会显示这个按钮。（[#333](https://github.com/GeekerwanLab/GLaDiOS/pull/333)）
- iPad 游戏库顶栏用「≈」标出系统提供的电量估值。从后台返回或插拔充电线后，读数和无障碍提示会一起刷新。（[#335](https://github.com/GeekerwanLab/GLaDiOS/pull/335)）
- 游戏因内存不足退出后，即使缓存的交换文件建议来自另一种语言，恢复提示也会跟随当前界面语言。（[#336](https://github.com/GeekerwanLab/GLaDiOS/pull/336)）
- 修复 Steam 版《GTA V 增强版》进入故事模式时 Rockstar 服务反复重启和 Social Club 启动受阻的问题。游戏强制转为横屏后，菜单和虚拟手柄会跟随游戏窗口。未验证线上模式。（[#324](https://github.com/GeekerwanLab/GLaDiOS/pull/324)）
- Steam 版《钢铁雄心 IV》的推荐启动规则可直接打开游戏，跳过提前退出的 Paradox 启动器。这样启动时无法在启动器中选择模组组合。现有自定义设置会保留。（[#334](https://github.com/GeekerwanLab/GLaDiOS/pull/334)）
- 改善 Steam 正式版《剑星》的启动和光照。运行一次并退出后，可在游戏选项中开启「修复远景闪烁和黑块」。开启会备份 Engine.ini，并改变接触阴影和烟雾受光。若未另行编辑，关闭即可还原。iPad Pro 开场测试仍有少量着色器错误，后续关卡未验证。（[#337](https://github.com/GeekerwanLab/GLaDiOS/pull/337)）
- 改善 Steam 版《巫师 3》DX12 启动黑屏、过场动画和威伦地形绘制卡顿。验证范围为 5.02 版的部分场景，DX11 和其他商店版本未测试。（[#339](https://github.com/GeekerwanLab/GLaDiOS/pull/339)）
- 在 iPhone 15 Pro Max 上，为 Steam 版《地铁：离去》标准版调整默认渲染和内存设置，改善雪地过曝、菜单蓝闪和标题栏残留。山谷场景仍接近设备内存上限。增强版不使用这组默认值。（[#340](https://github.com/GeekerwanLab/GLaDiOS/pull/340)）
- 《欧洲卡车模拟 2》因 Steam 连接失败切到离线模式，且在首帧前以 0x36 退出时，会提示检查网络并重开应用。自动调优识别到这种情况后不计分，也不会反复建议重试。（[#338](https://github.com/GeekerwanLab/GLaDiOS/pull/338)）
- 改进《极品飞车：热力追踪 重制版》的 Steam 和 EA 启动衔接及退出后返回游戏库的流程。默认关闭这款游戏的 EA 64 位浮窗。作者的测试已进入自由驾驶，但 EA 仍可能超时，连接 Autolog 或退出时仍可能报错。（[#341](https://github.com/GeekerwanLab/GLaDiOS/pull/341)）
- Mac 游戏默认提供 Xbox 手柄。修复 Steam Mac 版《控制》终极合辑启动时的闪退。作者在 iPad Pro 上验证到许可协议页，该页可能显示异常文字，主菜单和关卡未验证。（[#330](https://github.com/GeekerwanLab/GLaDiOS/pull/330)）
- 改进 Steam Mac 游戏的启动识别、窗口缩放和出错提示。只读资源名称大小写不符时，仅在已验证的安装目录内尝试唯一匹配，写入路径保持原样。（[#316](https://github.com/GeekerwanLab/GLaDiOS/pull/316)）
- 改进 Mac 版《土豆兄弟》使用的 OpenGL 窗口和 Godot 3 Mono 支持，可处理标题画面输入和本地续玩。Mac 版使用独立本地存档，退出时仍可能提示有资源未释放。跨平台同步、成就、创意工坊和联机未验证。（[#332](https://github.com/GeekerwanLab/GLaDiOS/pull/332)）
- [#342](https://github.com/GeekerwanLab/GLaDiOS/pull/342) 整合了本次启动规则、退出提示和界面改动，并将运行时更新到 [bcd-1023-gladios06](https://github.com/GeekerwanLab/bcd-games/releases/tag/bcd-1023-gladios06)，其中包含 [bcd-games #54](https://github.com/GeekerwanLab/bcd-games/pull/54) 的《钢铁雄心 IV》内存优化。

### Highlights

- Eligible installed games now have an Uninstall button next to the star. Touch and controller actions both open the confirmation dialog. The button stays hidden during downloads and updates, for externally managed games and for entries that can only be removed from the list. ([#333](https://github.com/GeekerwanLab/GLaDiOS/pull/333))
- The iPad library header marks the system’s battery estimate with ≈. The reading and its accessibility label refresh together when charging changes or the app returns to the foreground. ([#335](https://github.com/GeekerwanLab/GLaDiOS/pull/335))
- After a low-memory exit, swap file advice now follows the current interface language even if an earlier message was cached in the other language. ([#336](https://github.com/GeekerwanLab/GLaDiOS/pull/336))
- Fixed Rockstar service restart loops and Social Club startup issues in GTA V Enhanced Story Mode on Steam. The menu and virtual gamepad follow the game window when it switches to landscape. Online play was not tested. ([#324](https://github.com/GeekerwanLab/GLaDiOS/pull/324))
- The recommended Steam launch rule for Hearts of Iron IV opens the game directly when the Paradox Launcher quits early. This skips the launcher’s mod playset selector. Existing custom settings are preserved. ([#334](https://github.com/GeekerwanLab/GLaDiOS/pull/334))
- Improved startup and lighting for the full Steam version of Stellar Blade. After running the game once and quitting, you can enable “Fix distant flicker and black patches” in game options. This backs up Engine.ini and changes contact shadows and smoke lighting. Turning it off restores the original if you have not edited the file separately. Some shader errors remain in the opening area on iPad Pro. Later levels were not tested. ([#337](https://github.com/GeekerwanLab/GLaDiOS/pull/337))
- Improved DX12 startup, cutscenes and terrain stutter in Velen for The Witcher 3 on Steam. Testing covered selected scenes in version 5.02. DX11 and other storefronts remain untested. ([#339](https://github.com/GeekerwanLab/GLaDiOS/pull/339))
- On iPhone 15 Pro Max, the standard Steam edition of Metro Exodus gets new defaults for rendering and memory use. These address overexposed snow, blue menu flashes and a lingering title bar. Memory use in the valley still approaches the device limit. The Enhanced Edition keeps its previous settings. ([#340](https://github.com/GeekerwanLab/GLaDiOS/pull/340))
- If Steam falls back to offline mode after a connection failure and Euro Truck Simulator 2 exits with 0x36 before the first frame, the app suggests checking the network and reopening GLaDiOS. When auto-tuning detects this case, it skips scoring the run and stops suggesting retries. ([#338](https://github.com/GeekerwanLab/GLaDiOS/pull/338))
- Improved the handoff between Steam and EA and the return to the library in Need for Speed Hot Pursuit Remastered. The 64-bit EA overlay is disabled by default for this game. The author reached free drive, but EA timeouts and errors when connecting to Autolog or quitting can still occur. ([#341](https://github.com/GeekerwanLab/GLaDiOS/pull/341))
- Mac games now get an Xbox controller by default. Fixed a startup crash in Control Ultimate Edition for Mac on Steam. The author reached the license screen on iPad Pro. That screen can show unexpected text, and the main menu and levels remain untested. ([#330](https://github.com/GeekerwanLab/GLaDiOS/pull/330))
- Improved engine detection, window resizing and error reporting for Steam Mac games. Read-only lookups can retry a case mismatch when a single entry matches inside the verified installation. Write paths are unchanged. ([#316](https://github.com/GeekerwanLab/GLaDiOS/pull/316))
- Improved OpenGL window and Godot 3 Mono support for Brotato on Mac, including title-screen input and resuming local games. The Mac version uses a separate local save. A resource warning may still appear on exit. Cross-platform sync, achievements, Workshop and multiplayer remain untested. ([#332](https://github.com/GeekerwanLab/GLaDiOS/pull/332))
- [#342](https://github.com/GeekerwanLab/GLaDiOS/pull/342) integrates the launch rules, exit messages and interface changes. It updates the runtime to [bcd-1023-gladios06](https://github.com/GeekerwanLab/bcd-games/releases/tag/bcd-1023-gladios06), which includes the Hearts of Iron IV memory optimization from [bcd-games #54](https://github.com/GeekerwanLab/bcd-games/pull/54).

### 新功能 · Features
- feat(display): offer a reversible Stellar Blade lighting fix (`fa4f63d`)
- feat(mac): offer the shared Xbox controller in every Mac game (`ea7f67c`)
- feat(mac): select Unreal guest reads by verified package layout (`f4c0dda`)

### 修复 · Bug Fixes
- fix(integration): preserve game-specific exit checks and preview builds (`0342654`)
- fix(steam): explain ETS2 early exits after offline fallback (`ec08837`)
- fix(launch): start Stellar Blade from Steam and stabilize Metal rendering (`79447f2`)
- fix(launch): improve Steam and EA startup for Hot Pursuit Remastered (`5f9fe00`)
- fix(d3d12): stabilize Metro Exodus on iPhone 15 Pro Max (`ce80b51`)
- fix(d3d12): restore The Witcher 3 DX12 startup and gameplay (`4944268`)
- fix(mac): support Cocoa OpenGL windows and Godot 3 Mono on iOS (`35aa038`)
- fix(i18n): localize cached low-memory recovery advice (`efcfbfb`)
- fix(header): show the precision of the iPad battery reading (`c7a72f5`)
- fix(steam): launch Hearts of Iron IV through the game executable (`dbc36c3`)
- fix(game): show Uninstall beside the star on the game page (`d984f76`)
- fix(mac): start Control with a verified Steam single-player session (`13b5825`)
- fix(mac): keep the Xbox player index consistent across input APIs (`5d70566`)
- fix(mac): start Control with the bundled Coherent GT interpreters (`1df05cc`)
- fix(launch): avoid image overlap and thread stack exhaustion in GTA V Enhanced (`bd5b44a`)
- fix(controls): follow the game window after a forced rotation (`061c499`)
- fix(launch): restore Rockstar service and Social Club startup for GTA V Enhanced (`9e621c1`)
- fix(mac): match Unreal driver queries to the active Metal device (`bcc3a38`)
- fix(mac): reject late windows and client events after a failed exit (`30fc168`)
- fix(mac): clear recovered runtime hints across launch threads (`d527ade`)
- fix(mac): report confirmed errors after the first game window (`235bc7e`)
- fix(mac): keep resized game content inside the host viewport (`f0f0c24`)
- fix(mac): resolve read-only case variants from the verified install (`a23a08c`)

### 构建与依赖 · Build, Dependencies & CI
- chore(deps): pin bcd-1023-gladios06 and regenerate notices (`6cfee79`)
- build(wine): verify the published HOI4 allocator and host checks (`7ffbafb`)
- chore(deps): pin bcd-1023-gladios05 and refresh notices (`6667138`)
- build(wine): restore GTA V Enhanced from the released runtime (`e4886b2`)
- refactor(mac): keep engine defaults separate from title rules (`de80f53`)
- refactor(mac): exercise package selection in the core CI suite (`369eb49`)

### 文档与许可 · Documentation and licensing
- test(integration): isolate launch defaults and reject stale Wine hosts (`71263d0`)
- test(build): check the game page uninstall control in the IPA (`6b64d0e`)
- test(mac): verify both Control interpreter settings on exit (`387a483`)
- test(mac): verify controller selection on reopening the options picker (`b8d4208`)
- docs(mac): describe tested Control startup and controller mappings (`a0f93a9`)
- docs(mac): explain automatic reads and recoverable startup hints (`410417b`)

## [v0.7.1] - 2027-01-01

### 主要变化

- Windows 和 Mac 游戏新增 8 套触控预设，共 11 套。每款游戏都能复制现有键位和灵敏度，或从空白方案开始。左手布局方向和赛车踏板标签已修正。已有自定义布局会保留，仍可在本机编辑和恢复。此版本移除了布局文件的导入、导出和分享。（[#325](https://github.com/GeekerwanLab/GLaDiOS/pull/325)）
- 虚拟手柄自动隐藏后，点一次悬浮栏上的手柄按钮就能唤回。图标和无障碍提示也会跟随手柄的实际显示状态。（[#327](https://github.com/GeekerwanLab/GLaDiOS/pull/327)）
- 开启云存档后，可在「开始游戏」下方查看 Steam 的同步文件数和进度，或 Epic 的传输进度。打开这一栏即可重试或处理存档冲突。启动前等待同步时，进度始终对应正在启动的游戏。（[#328](https://github.com/GeekerwanLab/GLaDiOS/pull/328)）
- 在「游戏选项 › 推荐」中，打开「帧生成」下方的「超分」，可查看 MetalFX 分级超分和纯空域超分的适用条件。关闭分级超分后会恢复之前保存的纯空域倍率。（[#329](https://github.com/GeekerwanLab/GLaDiOS/pull/329)）
- 修复 Steam 版《皇牌空战 8》启动器申请高地址缓冲区失败的问题。仅对这款游戏默认开启。若需关闭，请在游戏配置中写入 `env.MADEIRA_HIGH_VA_PAGES = 0` 后重启游戏。此项不增加设备可用内存，关卡中的稳定性仍在验证。（[#326](https://github.com/GeekerwanLab/GLaDiOS/pull/326)）
- 修复 Steam 版《天国：拯救 2》同时安装两个游戏模块时的启动崩溃，减少马鬃闪蓝、地形暗闪和运动模糊重影。保留手动设置的启动参数和游戏画质。作者在 iPad mini 上验证了游戏 1.5.6 版的部分场景。（[#331](https://github.com/GeekerwanLab/GLaDiOS/pull/331)）

### Highlights

- Windows and Mac games now offer 11 touch presets, including eight new ones. Copy bindings and sensitivity from an existing preset or start with a blank layout for each game. Left-handed directions and racing pedal labels are fixed. Saved layouts remain available to edit and restore on this device. Layout file import, export and sharing have been removed. ([#325](https://github.com/GeekerwanLab/GLaDiOS/pull/325))
- Tap the gamepad button on the floating bar once to bring back an auto-hidden gamepad. The icon and accessibility label now reflect whether the gamepad is visible. ([#327](https://github.com/GeekerwanLab/GLaDiOS/pull/327))
- With cloud saves enabled, check Steam file counts and sync progress or Epic transfer progress below Play. Open the row to retry or resolve a save conflict. While a launch waits for sync, the progress stays with the game you started. ([#328](https://github.com/GeekerwanLab/GLaDiOS/pull/328))
- In Game Options, open Upscaling below Frame Generation on Recommended or Quick Picks. The page explains when to use Two-Stage MetalFX Upscaling or Spatial Upscaling Only. Turning off two-stage upscaling restores the saved spatial scale. ([#329](https://github.com/GeekerwanLab/GLaDiOS/pull/329))
- Fixed a high-address buffer allocation failure in the ACE COMBAT 8 Steam launcher. This compatibility setting is enabled by default only for this title. To disable it, add `env.MADEIRA_HIGH_VA_PAGES = 0` to the game configuration and restart the game. The device memory budget stays the same. Mission stability is still under review. ([#326](https://github.com/GeekerwanLab/GLaDiOS/pull/326))
- Fixed a startup crash in the Steam version of Kingdom Come: Deliverance II when both game modules are installed. The update reduces blue flashes on horse manes, dark flashes on terrain and ghosting during motion blur. It preserves custom launch options and in-game graphics settings. The author tested selected scenes in version 1.5.6 on an iPad mini. ([#331](https://github.com/GeekerwanLab/GLaDiOS/pull/331))

### 新功能 · Features
- feat(menu): group upscaling below frame generation in Quick Picks (`a48caff`)
- feat(cloud): show save progress on the game page and before play (`b55a66d`)
- feat(controls): tune eleven touch presets and keep customization local (`cbc0613`)

### 修复 · Bug Fixes
- fix(d3d12): stabilize Kingdom Come Deliverance II startup and rendering (`362ef16`)
- fix(controls): wake auto-hidden gamepads from the floating bar (`1cf10cb`)
- fix(controls): correct left-handed directions and racing pedal labels (`a7af9c9`)

### 构建与依赖 · Build, Dependencies & CI
- chore(deps): pin bcd-1023-gladios04 and refresh notices (`ad58e43`)
- build(wine): restore high guest pages from bcd-games (`f9ece9b`)

### 测试与文档 · Tests and documentation
- test(wine): reject incomplete high VA integrations (`3cb69ab`)
- test(wine): check high guest pages with lazy ARM64 fault state (`d10500f`)

## [v0.7.0] - 2027-01-01

### 主要变化

- 修复设备储存空间用尽、日志无法写入时，应用在显示游戏库前闪退的问题。腾出空间后，下一条日志会重新尝试写入，无需重启。([#322](https://github.com/GeekerwanLab/GLaDiOS/pull/322))
- 修复《影之刃零》反复打开、关闭世界地图时可能卡死的问题。([#302](https://github.com/GeekerwanLab/GLaDiOS/pull/302))
- Steam Mac 版《潜水员戴夫》（构建 27054572）和《苏丹的游戏》（构建 25901963）可以使用设备上已登录的 Steam 账号进入单人模式。启动需要联网和游戏授权。游戏内云存档上传、成就写入、创意工坊及联机仍不可用。([#319](https://github.com/GeekerwanLab/GLaDiOS/pull/319))
- Steam Mac 版《赛博朋克 2077》可以识别外接手柄和屏幕上的「完整手柄」。在标题画面按手柄的 Menu 键继续。([#320](https://github.com/GeekerwanLab/GLaDiOS/pull/320))
- Steam Mac 正式版《DELTARUNE》沿用试玩版的资源路径修复，默认显示方向键和 Z、X、C。已保存的个人布局仍然优先。([#315](https://github.com/GeekerwanLab/GLaDiOS/pull/315))
- Mac 游戏新增「MetalFX 空域超分」，默认关闭，可在游戏选项或游戏内菜单的「显示」页按游戏开启。支持的画面最多放大到原宽高的 2 倍。《潜水员戴夫》等直接呈现画面的游戏仍显示原图，状态为「等待」。 ([#323](https://github.com/GeekerwanLab/GLaDiOS/pull/323))
- 修正 Mac 游戏分配 Metal 堆内存时，系统误拒绝部分有效资源请求的问题。([#318](https://github.com/GeekerwanLab/GLaDiOS/pull/318))
- 本地 ARM64EC D3D11 游戏可以复用更多已完成的动态缓冲区，减少连续写入时的重复分配。分段写入默认关闭，远程 Metal 和 32 位路径不变。([#321](https://github.com/GeekerwanLab/GLaDiOS/pull/321))
- 内置 JIT 新增「第三方 VPN 环回（实验性）」，默认关闭。仅适用于能将 `10.7.0.1/32` 送回本机的可信 VPN。请先在 VPN 应用中连接，再到「设置 › JIT 与 VPN › 本地连接」开启并测试。GLaDiOS 会保留该连接。([#314](https://github.com/GeekerwanLab/GLaDiOS/pull/314))

### Highlights

- GLaDiOS can now open the library when storage is full and logging fails. After you free up space, the next log entry retries the write without a restart. ([#322](https://github.com/GeekerwanLab/GLaDiOS/pull/322))
- Fixed a freeze when repeatedly opening and closing the world map in Phantom Blade Zero. ([#302](https://github.com/GeekerwanLab/GLaDiOS/pull/302))
- The Steam Mac versions of DAVE THE DIVER (build 27054572) and Sultan’s Game (build 25901963) can start single-player sessions using the Steam account signed in on the device. Launch requires an internet connection and game ownership. In-game cloud uploads, achievement writes, Workshop and multiplayer remain unavailable. ([#319](https://github.com/GeekerwanLab/GLaDiOS/pull/319))
- Cyberpunk 2077 for Steam on Mac recognizes a connected controller and the full on-screen gamepad as Xbox input. Press Menu at the title screen to continue. ([#320](https://github.com/GeekerwanLab/GLaDiOS/pull/320))
- The full Steam Mac release of DELTARUNE now uses the demo’s resource path fix and defaults to the arrow keys and Z, X and C. Saved layouts still take priority. ([#315](https://github.com/GeekerwanLab/GLaDiOS/pull/315))
- Mac games now offer per-game MetalFX Spatial Upscaling, off by default. Enable it under Display in Game Options or the in-game menu. Supported frames can scale up to 2× per axis. Games that present directly, such as DAVE THE DIVER, keep the original image and show a waiting status. ([#323](https://github.com/GeekerwanLab/GLaDiOS/pull/323))
- Fixed a Metal heap allocation mismatch that could reject valid resource requests from Mac games. ([#318](https://github.com/GeekerwanLab/GLaDiOS/pull/318))
- Local ARM64EC D3D11 games can reuse more completed dynamic buffers during bursts of writes. Slicing remains off by default. Remote Metal and 32-bit behavior is unchanged. ([#321](https://github.com/GeekerwanLab/GLaDiOS/pull/321))
- Built-in JIT has an experimental third-party VPN loopback option, off by default. It requires a trusted VPN that routes `10.7.0.1/32` back to this device. Connect in your VPN app, then enable and test the option under Settings › JIT & VPN › Local Connection. GLaDiOS leaves that connection in place. ([#314](https://github.com/GeekerwanLab/GLaDiOS/pull/314))

### Features
- feat(mac): add per-game MetalFX spatial upscaling (`7d1a169`)
- feat(jit): verify loopback over a user-managed third-party VPN (`38ad3e4`)

### Performance
- perf(dxmt): retain completed rename bursts within pressure budgets (`fc8a07e`)

### Bug Fixes
- fix(startup): keep GLaDiOS open when the log file cannot grow (`90547fb`)
- fix(mac): expose one Xbox controller to Cyberpunk 2077 (`e67e379`)
- fix(mac): start DAVE and Sultan with the device Steam session (`caa99f5`)
- fix(mac): align Metal placement heaps with resource sizing (`1a31b80`)
- fix(mac): apply DELTARUNE runner settings to the full Steam game (`331bf5d`)
- fix(build): load the map fix from the shared runtime release (`782f55d`)
- fix(launch): preserve SMC on steered aliases and non-exec sub-pages (`dadd6e4`)

### Build, Dependencies & CI
- chore(deps): pin dxmt-0.80-gladios03 and refresh notices (`f3eddf9`)
- build(dxmt): restore buffer reuse from the verified release delta (`bd2a6ac`)
- chore(deps): pin bcd-1023-gladios03 and refresh notices (`b588537`)

### Documentation & Legal
- test(dxmt): exercise local defaults and remote slice opt-in (`74f7830`)
- legal(dxmt): complete reuse source, test and guide notices (`7aedf08`)
- test(dxmt): verify constant buffer copies, command replay and shader reads in D3D11 (`09b0c99`)

## [v0.6.0] - 2026-12-31

### 主要变化

- 在游戏库用手柄快速连按或折返时，当前筛选项会保持在屏幕内。超长合集名仍可通过无障碍标签完整读取。
- 悬浮栏闲置 3 秒后淡出，第一次点按就能操作。Mac 游戏的 Esc 键与菜单分开。iPad 使用全尺寸控件时，悬浮栏会避开屏幕顶边。
- 修复 Mac 游戏缩放窗口、切换布局或回到前台后出现的误触、卡键和鼠标失效。双指唤回悬浮栏时，手势不会误点游戏。菜单打开时，外接鼠标也不会操作背后的游戏。
- Mac 游戏启动期间提出的停止请求会保留到游戏可以处理时。Steam 提示会区分桌面客户端缺失和初始化失败，并保留 USB 启动测试的限制说明。
- 修复 Steam Mac 版《DELTARUNE》第一、二章试玩版的启动、画面和触控。Steam 版《荒野大镖客：救赎 2》会在载入游戏库前尝试为 Social Club 预留虚拟地址，必要时为本次启动补回 960 × 720 显示模式。已有的手动设置优先。
- 修复 iPad 上 Steam Mac 版《Stray》（构建 12863654）的文件系统大小写报错和开场黑屏。作者在 iPad mini 上验证了开场移动与互动。标题画面的猫轮廓仍有暗块，开场亮处偶见黑点。后续章节、存读档和云同步尚未验证。
- Steam Mac 版《杀戮尖塔 2》在普通版中会尝试游戏自带的本机单人模式。首次启动默认用触摸操作，保留已有手柄设置。仍需联网验证 Steam 授权并开启 JIT，**本地进度可能与 Steam 存档分开**。目前仅验证到主菜单和退出。
- 更换转译器后，调优会先测量当前版本的基准。启动准备和手动选择时减少重复读取游戏配置，上一局的调用返回栈设置不会带到下一局。
- 从 Steam 启动《极品飞车：最高通缉》2012 版时，EA 启动预设会保留更多写法的显式返回栈设置，包括 0 和自定义预留量。
- 从源码构建时可用 `--fex-core-feedback` 试验 ARM64EC 的六个函数优化。公开包沿用原有转译器设置。

### Highlights

- Focused library filters stay visible when you hold a direction or quickly reverse it on the controller. Long collection names keep their full accessibility labels.
- The floating bar fades after three seconds of inactivity. The first tap still works. Mac games keep Esc separate from the menu, and full-size iPad controls leave room at the top of the screen.
- Fixed stray taps, stuck keys and lost mouse input when resizing Mac game windows, switching layouts or returning to the foreground. The two-finger gesture that brings back the floating bar no longer clicks the game. Mouse input stays out of the game while the menu is open.
- Mac games now keep stop requests made during startup until the game can respond. Steam guidance distinguishes a missing desktop client from an initialization failure and preserves the limits shown during USB startup tests.
- Fixed startup, rendering and touch input in the Steam Mac demo of DELTARUNE Chapters 1 and 2. For the Steam edition of Red Dead Redemption 2, the app tries to reserve virtual address space for Social Club before loading the library. It restores the 960 × 720 mode for the session when needed and respects manual overrides.
- Fixed the case-sensitive file system warning and black screen at the start of Stray on iPad (Steam Mac build 12863654). The contributor tested movement and interaction in the opening scene on iPad mini. Dark tiles remain around the cat silhouette on the title screen, and occasional dark specks appear in bright areas of the opening scene. Later chapters, saves and cloud sync remain untested.
- For the Steam Mac edition of Slay the Spire 2, the standard build tries the game’s local single-player mode. It starts with direct touch and respects saved controller preferences. You still need JIT and an online Steam license check. **Local progress may be separate from Steam saves.** Testing covered reaching the main menu and quitting.
- Tuning measures a new baseline after a translator change. Launch preparation and manual selection read the game profile fewer times. Call and return stack settings no longer carry over from the previous Windows game.
- The EA launch preset for Need for Speed Most Wanted (2012) on Steam recognizes more ways of specifying return stack settings, including zero and custom reserve sizes.
- Source builds can opt in to six-function profile feedback for ARM64EC with `--fex-core-feedback`. The downloadable packages keep the existing translator settings.

### 新功能 · Features

- feat(controls): dim the floating bar when idle and keep Mac Esc (`1c64a7e`)

### 性能 · Performance

- perf(fex): offer separate feedback for ARM64EC Core.cpp (`26d837c`)
- perf(tune): read the game profile once per FEX planning call (`c2195a4`)

### 修复 · Bug Fixes

- fix(library): keep focused filters visible during rapid navigation (`9c3c891`)
- fix(mac): start Slay the Spire 2 with direct touch by default (`58c0c82`)
- fix(mac): launch verified Slay the Spire 2 in local mode (`db2e713`)
- fix(mac): run Stray through Unreal startup and render the opening scene (`61f64fd`)
- fix(rdr2): reserve Social Club space before library load and restore missing display modes (`e8058b4`)
- fix(fex): respect explicit return settings on EA launches (`a3ae6e0`)
- fix(mac): keep Steam guidance specific to the launch mode (`f08e92b`)
- fix(fex): restore call-return settings between Windows sessions (`545257f`)
- fix(mac): run the DELTARUNE Chapters 1 and 2 demo on iOS (`1e6ddf1`)
- fix(mac): keep the iPad floating bar clear of the top edge (`efc4512`)
- fix(mac): show how to reach game controls behind the virtual pad (`c9864a3`)
- fix(mac): share mouse presses with mapped controller buttons (`9ec7e2a`)
- fix(mac): route mouse callbacks to the focused game window (`31d694f`)
- fix(tune): wait for a current baseline before confirming any test (`2ccb100`)
- fix(mac): keep the touch switch in place when the pad hides (`83a6d20`)
- fix(mac): suspend game mouse input while the menu is open (`8e26ae2`)
- fix(mac): distinguish floating bar taps from deliberate drags (`25a38a4`)
- fix(mac): deliver window clicks to nested content views (`f18fc37`)
- fix(mac): supply and transfer the initial window content view (`93bc3bb`)
- fix(fex): wait for this translator's baseline before manual selection (`38812b5`)
- fix(fex): isolate tuning measurements across translator builds (`fd31de9`)
- fix(mac): keep late key releases within their original layout (`91e04e2`)
- fix(mac): reserve menu recovery touches for the floating bar (`eca1261`)
- fix(mac): wait for event delivery before offering to quit (`0e38f38`)
- fix(mac): preserve stop requests made during application launch (`257f3fe`)
- fix(mac): drop old stick contacts when the layout resets (`6142d89`)

### 测试与文档 · Tests and documentation

- test(mac): group Stray adapter checks before product setup (`b12fe1e`)
- docs(mac): explain local progress and verified menu startup (`6707d14`)
- test(tune): cover ordinary controls after a translator change (`3c31af8`)

## [v0.5.0] - 2026-12-30

### 主要变化

- Windows 和 Mac 游戏可分别保存即时战略、角色扮演和视觉小说触控方案，游戏中可切换触控与虚拟手柄。游戏保持横屏，转动设备即可换边。
- 「游戏选项」和应用设置优先显示常用项，支持中英文跨标签搜索。游戏配置草稿可检查重复键。
- 安装前可查看预计占用和目标位置的可用空间。下载队列可按状态筛选，游戏库可找出没有游玩记录的已安装游戏。
- Mac 游戏启动中断时会显示已知原因。等待首个窗口时，可向支持正常退出的游戏发送退出请求。
- 调整 Steam 版《影之刃零》的攻击特效和 XeSS 桥接。D3D12 提前编译部分管线和 Metal 4 自适应归档均默认关闭。发行包沿用原有默认 FEX 转译器。

### Highlights

- Save separate Strategy, CRPG and Visual Novel touch profiles for Windows and Mac games. Switch between touch and the virtual controller during play. Games follow either landscape orientation.
- Game Options and Settings put common controls first and support cross-tab searches in English and Simplified Chinese. Check a game configuration draft for duplicate keys.
- Compare the estimated install size with free space at the destination. Filter downloads by status and find installed games with no recorded play history.
- Interrupted Mac game launches show the cause when known. While waiting for the first window, you can request a normal quit if the game supports it.
- Updated hit effects and XeSS bridging for Phantom Blade Zero on Steam. Selective D3D12 pipeline precompilation and adaptive Metal 4 archiving are off by default. The release keeps the existing default FEX translator.

### Features
- feat(settings): prioritize common game, app and in-game controls (`e8d769a`)
- feat(controls): fit the virtual gamepad to the available screen (`38ce16d`)
- feat(input): add per-game touch profiles and controller handoff (`38a16b0`)
- feat(mac): pause the live log view in the game menu (`9e589e2`)
- feat(files): add Up One Level to the file options menu (`610c930`)
- feat(settings): find advanced settings by a menu choice label (`e0957ee`)
- feat(settings): check a game config draft for duplicate keys (`18c6185`)
- feat(downloads): filter the queue by task status (`1f7afeb`)
- feat(library): filter installed games with no recorded play (`ab430bf`)
- feat(store): revisit the last three searches during this visit (`9bb19c3`)
- feat(display): follow either landscape side during gameplay (`53c339a`)
- feat(downloads): jump to failed and paused jobs (`c3cfd84`)
- feat(install): show estimated size and space at the destination (`301fc7a`)

### Performance
- perf(graphics): bridge short PSO gaps after repeated early binds (`f80b898`)
- perf(graphics): coalesce overwritten binds in the record-ahead queue (`6054c8b`)
- perf(graphics): prepare selected PSOs and adapt Metal 4 capture (`62fbd63`)
- perf(library): index Steam recommendation badges for large batches (`17465a7`)
- perf(settings): shorten common environment keys before indexing (`6a934b6`)
- perf(controller): publish input mode only on a handoff (`322182a`)
- perf(downloads): check focus registrations along the route (`8c3c4f5`)
- perf(library): reposition one renamed game in the merged order (`4452f62`)
- perf(artwork): reuse a verified disk preview on fallback (`49cc9ab`)
- perf(fex): offer extended ARM64EC LTO as an explicit build (`0fc5496`)
- perf(artwork): share overlapping reads of the same cover URL (`67d07e8`)
- perf(downloads): compute the home shortcut in one pass (`bbbec25`)
- perf(library): reuse title order for games without play dates (`f6961e7`)
- perf(metal): retire completed render attachments after contention (`e9ea8dc`)
- perf(mac): trim work and allocations in frame statistics (`492fa91`)
- perf(files): reuse completed filters within a directory snapshot (`447b30d`)
- perf(artwork): reuse eligible covers while a better image loads (`2631c60`)
- perf(fex): request scalar folds unless SIMD is already selected (`0bb2637`)
- perf(library): sort catalog hits using only the selected keys (`074dfac`)

### Bug Fixes
- fix(settings): respect active menus and refresh controller actions (`dfe100e`)
- fix(mac): restore image view tags without covering their contents (`03e795d`)
- fix(input): keep shared mouse buttons held across trackpad handoff (`65175dd`)
- fix(input): release active contacts when the game changes displays (`2db766d`)
- fix(mac): keep launch interruptions and controller input on screen (`cbe1ee4`)
- fix(input): bind the Windows compositor to the game window (`684dd60`)
- fix(mac): show when a game declines a quit request (`1a66bc4`)
- fix(mac): explain failed launcher connections on return (`15053ec`)
- fix(mac): load desktop ICNS icons from application resources (`e9eeb8a`)
- fix(pbz): allow XeSS with a pinned NVIDIA adapter on Steam (`ff1850b`)
- fix(pbz): correct hit effect views and capture dual XeSS bindings (`6318faf`)
- fix(settings): match fullwidth input in advanced search (`81a661c`)
- fix(store): keep search results when repeating a failed refresh (`4816522`)
- fix(installs): refresh external space after library changes (`f326cac`)
- fix(files): recheck the selected folder before browsing (`2d1756e`)
- fix(mac): accept the resolved zero-valued Objective-C vtable (`64b4c42`)
- fix(mac): limit alternate filename retries to read-only requests (`ae43137`)
- fix(mac): restore control tags and search view subtrees (`b0cacf8`)
- fix(mac): report guest window visibility and main window status (`df5bb8b`)
- fix(mac): release the main queue before waiting for a quit reply (`347e882`)
- fix(mac): supply standard hand, resize and text cursors (`78e6712`)
- fix(mac): support in-memory AppKit bitmap conversions (`ff04342`)
- fix(files): keep Up One Level in reach at accessibility text sizes (`ac2bcf0`)
- fix(mac): resize the launch screen when the game rotates (`def185a`)
- fix(settings): stop accepting controller input as the page closes (`ccea134`)
- fix(files): show the folder just left when navigating up (`b623b5d`)
- fix(settings): keep advanced search state through rotation (`3e65fbc`)
- fix(artwork): release cached covers on early memory warnings (`19d42b7`)
- fix(mac): keep launch controls reachable after rotation (`d4d9607`)
- fix(mac): handle legacy workspace application lookups (`921f587`)
- fix(artwork): recover damaged store covers across views (`c2eb486`)
- fix(library): retain gamepad focus while recycling grid tiles (`093ca18`)
- fix(display): release the iPad game lock for the next device turn (`4be2094`)
- fix(fex): bind research trials to the startup environment (`825f00a`)
- fix(fex): check the exported settings before crediting a trial (`241b7a4`)
- fix(version): show the GLaDiOS release in the app and Windows kit (`dbb4303`)
- fix(mac): require input for Control before recording recent play (`d916315`)
- fix(fex): include research aliases in trial fingerprints (`f87ac97`)
- fix(install): keep the shortfall visible with large text (`4b308e2`)

### Documentation & Legal
- docs(readme): restore the original install table and developer sections (`a29671d`)
- test(controls): restore bilingual game option row checks (`3344077`)
- test(mac): exercise the named icon resource path directly (`3140ecf`)
- test(controls): exercise stored pad positions in profile saves (`489cd4e`)
- docs(readme): shorten the Chinese production credit (`c42cefd`)
- docs(readme): lead with AI installation and credit Geekerwan (`6cf3a8b`)
- docs(pbz): document hit effects and XeSS verification (`1dd1b1a`)
- test(pbz): exercise hit effects and dual XeSS launch defaults (`5203ccd`)

## [v0.4.0] - 2026-12-29

### Features
- feat(fex): offer the pinned block link lifetime experiment (`fea6220`)
- feat(settings): copy a local installation check summary (`ffcbf33`)
- feat(files): show match counts for the current folder (`0b7afa8`)
- feat(downloads): show failed and paused counts for multi-item queues (`b1e7353`)
- feat(library): filter installed games in favorites and collections (`261d604`)
- feat(settings): filter advanced settings by explicit overrides (`0954324`)
- feat(ui): 统一橙眼、深蓝和瓷白配色，改进游戏启动与紧凑布局 (`587844c`)
- feat(i18n): 为 GLaDiOS 界面和运行时提供简体中文与英文 (`a7ac33a`)
- feat(files): sort by modification time or size without rereading (`7e7f32d`)
- feat(mac): unify launch feedback and in-game controls (`c2633a2`)
- feat(fex): add opt-in scalar-mask and integer research builds (`7df42ce`)
- feat(metal4): add cached IMPs, AUTO_RESIDENCY, lazy slots & Mesh PSO (`2ec6e3d`)
- feat(metal4): add N1 CounterHeap PE timestamps, carry guards & check.sh (`ccfd2c3`)
- feat(metal4): add direct WMT, 2048 hcache, barrier narrowing & compat (`3bad158`)
- feat(metal4): add PEGA gate, rp-discard, Object/Mesh & FX V2 PE (`dffc20d`)
- feat(metal4): preserve PE replay segments and defer retirement (G10) (`6ce3fb7`)

### Performance
- perf(fex): enable selective LTO for WoW64 in ordinary builds (`1c87f97`)
- perf(fex): offer selective link-time optimization for stock translators (`722ba80`)
- perf(files): filter large patch source lists off the main thread (`386eff9`)
- perf(fex): request scalar folding with the verified vector build (`7f70020`)
- perf(build): clone eligible source files when staging on macOS (`f85042c`)
- perf(art): reuse letterbox backgrounds for cached covers (`889da10`)
- perf(files): simplify case folding for contiguous ASCII file names (`5439bd0`)
- perf(fex): enable verified scalar and vector research defaults (`8e19e0e`)
- perf(epic): keep one source file in memory while packing cloud saves (`0324676`)
- perf(fex): optimize the stock 1023 translators by default (`e79392f`)

### Bug Fixes
- fix(mac): keep file-only debug segments out of guest memory (`620189f`)
- fix(mac): support guest text input contexts during startup (`5774a6f`)
- fix(mac): supply desktop imports used after Steam verification (`9111a62`)
- fix(mac): honor missing optional game dylibs during launch (`96848f9`)
- fix(mac): let Control load the system MetalFX framework (`551ffcb`)
- fix(build): retry small RDR2 release files through the public API (`21bb1d7`)
- fix(rdr2): integrate the Steam runtime and 8 GB session settings (`a0a0d29`)
- fix(mac): provide virtual display and desktop startup APIs (`3252522`)
- fix(mac): handle sparse zero holes in Steam checks and Mac launch (`78587fc`)
- fix(history): show unavailable for out-of-range dates (`f402172`)
- fix(ui): preserve the shared launch artwork and log announcements (`793f793`)
- fix(mac): keep the HUD readable over a light system appearance (`db8dcb8`)
- fix(fex): restore option aliases at game boundaries (`fed1510`)
- fix(ui): 让小屏游戏库的恢复按钮和收藏提示清晰可见 (`d063902`)
- fix(config): preserve edits when the configuration changed elsewhere (`5b62cd9`)
- fix(settings): skip saving unchanged game configuration snapshots (`f30b9ed`)
- fix(ui): 提高两套配色的输入提示对比度，让小屏高级搜索完整可读 (`cdebfb9`)
- fix(ea): keep registry edits within the shared read limit (`50aa4a2`)
- fix(ui): 让大字版游戏文件筛选框和结果保持在键盘上方 (`c9267d1`)
- fix(build): 将 iPad 游戏窗口配置同步到实际打包模板 (`7c6c9b3`)
- fix(preview): match the device settings catalog and memory exclusions (`bf7b767`)
- fix(ui): 缩短文件面板标题并按应用语言显示文件大小 (`fc65d32`)
- fix(library): preserve unreadable favorites and collections on edits (`e7dfe29`)
- fix(ui): 对齐 iPad 游戏横屏与预览窗口配置 (`5013977`)
- fix(ui): 解除单侧横屏限制时保持 iPad 当前朝向 (`c10bea1`)
- fix(downloads): reject stale Steam stop confirmations (`5d52ad4`)
- fix(hud): find space beside controls when all anchors overlap (`b6e9733`)
- fix(build): validate both resource tables before removing English inputs (`faf1476`)
- fix(localization): translate the Workshop keep-files confirmation (`a46d31b`)
- fix(library): preserve saved game covers when replacements fail (`0d03273`)
- fix(library): save removed folder entries before cleaning up covers (`b496b41`)
- fix(library): retry the original play time on a later session save (`fc242b8`)
- fix(library): report partial recommendation resets and allow retries (`eef27f8`)
- fix(library): keep local game text edits after a failed save (`ff8aae9`)
- fix(store): hide expired quotes in cached pages and visible cards (`40256f8`)
- fix(config): follow the selected language on a failed draft save (`8c13e4e`)
- fix(dates): format library and tuning labels with local calendar helpers (`97e05ec`)
- fix(config): keep edits available when saving the game config fails (`7896784`)
- fix(config): retire migrated settings after confirming file changes (`88e87a2`)
- fix(epic): follow the selected language for backup errors (`47fb51f`)
- fix(mac): zero-fill unstaged data pages for all built-in Mac profiles (`69b89d8`)
- fix(files): discard directory results cancelled before display (`9fe4d95`)
- fix(epic): verify existing save backups before replacing local files (`68a8883`)
- fix(gog): preserve custom launch settings across updates and repairs (`86ff221`)
- fix(steam): display the installed Mac edition after catalog changes (`1ccd76d`)
- fix(controls): keep touch layout edits available after a failed save (`ddb285f`)
- fix(gog): resolve V1 file overrides and refresh resumed update plans (`c750a13`)
- fix(mods): clean up abandoned staging directories after import (`5da37ac`)
- fix(i18n): translate the full executable memory warning (`e1174ce`)
- fix(menu): preserve player choices when launch recommendations change (`fa38e07`)
- fix(library): preserve original Steam title search in Duo (`8a7f483`)
- fix(dock): keep launch callbacks with the latest accepted request (`afe03f9`)
- fix(menu): retain an explicit return to 60 FPS after a failed save (`4570dcd`)
- fix(metal4): fix WMT handle UAF, unlock slot waits & add op62 ABI (`e53d87e`)
- fix(metal4): harden PE submit boundaries, teardown & TSan races (`12e4c0d`)

### Build, Dependencies & CI
- chore(deps): pin the reviewed BCD and DXMT runtime releases (`713967a`)

### Documentation & Legal
- test(mac): check optional binding order and missing host markers (`8da9670`)
- docs(mac): record the two remaining launch stages on iPad (`05ef097`)
- test(launch): cover Steam RDR2 service environment inheritance (`74aff4a`)
- docs(fex): distinguish the default translator build from manual trials (`ea783c6`)
- docs: 按仓库规范补全新增界面、双语资源及测试的署名 (`b91c165`)
- test(ui): 在 iPad 键盘收起后按弹窗内坐标检查筛选栏 (`e48f15b`)
- test(metal4): eliminate TSan M3-fallback cascade in mt_B6_pega_race (`01d4815`)
- test(ui): 复核中文云存档状态文字的识别与对比度 (`2dea17e`)
- test(mac): check the portrait HUD against the menu button (`7abd513`)
- test(runtime): group optional offline app checks for restored sources (`b9eacad`)
- test(mac): exercise the launch handoff and session menu on iOS (`44a937c`)
- docs(metal4): document G11 hardening, compatibility, and benchmarks (`dbebaa2`)
- test(metal4): wire Metal 4 suites into check.sh and M3 benchmarks (`07c7aaf`)
- test(metal4): add W1/W5/PEGA crossover and env-ablation benchmarks (`e6cf11b`)
- test(metal4): add anti-optimism benchmark harness and handoff runner (`d0d2100`)

## [v0.3.0] - 2026-12-28

### Features
- feat(fex): offer optional vector and WoW64 address trials (`5c80f31`)
- feat(fex): select pinned scalar research kits explicitly (`7889ae8`)
- feat(tuning): let players test one FEX option per game (`7681944`)
- feat(fex): opt into pinned standard inputs from a local checkout (`9988792`)
- feat(tuning): add per-game performance trials with verified rollback (`47e6a01`)
- feat(maclab): handle controller and scoped Workshop startup calls (`760f85e`)
- feat(maclab): test typed Steamworks calls over paired USB (`ef43aa3`)

### Performance
- perf(menu): skip unchanged session profile writes (`4d5c00c`)
- perf(settings): reuse the game profile during a details refresh (`9aba37e`)
- perf(theme): avoid repeated palette writes while picking a color (`97cc062`)
- perf(steam): avoid redundant install size reads (`5c74855`)
- perf(build): reduce peak memory compiling the option catalog (`ff1d6a9`)
- perf(fonts): encode Wine registries within the byte limit (`14f698a`)
- perf(library): reuse catalog postings and Steam ordering (`1fefe34`)
- perf(library): reuse stable Steam badge matches (`baa6eaf`)
- perf(fex): support faster cold compilation in source builds (`60a7d57`)
- perf(fonts): compare existing files in chunks (`58e4742`)
- perf(fex): validate conditional moves and repeated page registrations (`e4e1e36`)
- perf(fex): narrow LEA folding and test Windows texture decoders (`64e0fd1`)
- perf(mac): reuse preload ranges for each pack (`db1919a`)
- perf(mac): isolate sequential read cursors by pack (`1d21bdb`)
- perf(wine): index JIT aliases, load fault state on demand and sample return diagnostics (`d07da16`)
- perf(build): check archive ranges and share exclusive cache copies (`0643bc1`)
- perf(art): share cover reads across concurrent requests (`c218380`)
- perf(files): move large directory filters off the main actor (`b43e789`)
- perf(build): stream engine digests and installer payloads (`c1ae294`)
- perf(files): buffer delta headers and reuse directory scans (`6e35f8b`)
- perf(files): reuse buffers for copies, hashing and archive writes (`ab5733f`)
- perf(build): bound engine downloads and IPA repacking queues (`8d372c5`)

### Bug Fixes
- fix(library): retain custom Steam titles across catalog refreshes (`6f7cc31`)
- fix(localization): translate DLC counts before composing download summaries (`69e1d04`)
- fix(stores): retain installation links when library writes fail (`3daeeda`)
- fix(library): retain session menu edits when recommendations change (`17f3354`)
- fix(localization): keep the DLC download total with its equals sign (`df951b4`)
- fix(library): preserve launch settings on recommendation upgrades (`d8491d8`)
- fix(store): keep pull-to-refresh stable across view updates (`6b718a8`)
- fix(tuning): recognize localized approval prompts during restoration (`31cdd25`)
- fix(settings): preserve session profiles after failed saves (`0d35f29`)
- fix(library): retain retry candidates during batch rule matching (`864a507`)
- fix(cloud): honor back while a Duo cloud menu closes (`c04ec33`)
- fix(library): keep 60 FPS selected during a profile retry (`e5a8433`)
- fix(settings): index the visible research scalar description (`99c886c`)
- fix(library): keep manual settings on recommendation retry (`78c4456`)
- fix(store): offer retry when search has no usable response (`d813a94`)
- fix(steam): keep cloud notices tied to the original launch (`a2ce2d1`)
- fix(settings): keep search focus and consume edited shortcuts (`de2e1b4`)
- fix(library): apply batch recommendations after saving the library (`2ae4e60`)
- fix(store): keep controller selection valid across refreshes (`7c202fc`)
- fix(tuning): isolate standard trials from research FEX controls (`1afc37c`)
- fix(library): keep the game action factory out of line (`dcfc0ab`)
- fix(tuning): reject changes to other FEX switches during trials (`9b15323`)
- fix(library): resolve the current card when activating it (`30df9e0`)
- fix(tuning): count available FEX trials in the game menu (`e8a35b0`)
- fix(tuning): protect startup overrides and pin manual FEX trials (`2ec74fa`)
- fix(tuning): verify effective AFP and preserve manual pauses (`1ba3209`)
- fix(tuning): verify the numeric Apple feature record emitted by FEX (`6c768bb`)
- fix(library): check the store before applying game progress (`967c51a`)
- fix(library): report only saved games from a batch scan (`94adac9`)
- fix(fex): restore inherited option bytes across Wine sessions (`aea6760`)
- fix(library): keep the selected source visible when unavailable (`4ad7b4c`)
- fix(library): switch query scope and collection together (`21bd2cf`)
- fix(library): restore grid focus when closing a menu (`8ba8f47`)
- fix(maclab): share modal checks across standalone test hosts (`354c61a`)
- fix(settings): refresh peers only after confirmed edits (`f3e7d28`)
- fix(mac): release held input when the game window loses focus (`724806f`)
- fix(settings): clear BOM-prefixed overrides and refresh memory values (`534edbe`)
- fix(files): forward patch picker cancellation to the listing task (`7ae00b5`)
- fix(downloads): clear the copied indicator when discarding a file (`bad47ae`)
- fix(files): preflight patch and asset destinations together (`4e9f142`)
- fix(mac): honor each reader deadline for shared pack requests (`62dad93`)
- fix(controls): refresh option actions and keep tuning focus (`5e567a9`)
- fix(files): finish write refreshes and keep the visible directory (`306c934`)
- fix(session): update the play bar frame after a resize (`d536da7`)
- fix(display): use the budgeted minimum when mode search fails (`840e872`)
- fix(steam): recheck installed programs after option lookup (`5fe4a66`)
- fix(steam): keep launch choices and arguments from Settings (`90bf2d1`)
- fix(options): preserve drafts and manual launch choices on reopen (`f397b63`)
- fix(tuning): protect native settings and start trials at handoff (`0ddfefa`)
- fix(tuning): handle exact thresholds and missing trial logs (`6c53658`)
- fix(preview): check sideways portrait frames in simulator captures (`887629b`)
- fix(maclab): route Sultan’s Game mod logs to app storage (`cc6742c`)
- fix(launch): check the final snapshot and clear stale progress (`2c412ec`)
- fix(fonts): recognize registered files after case-only renames (`3737004`)
- fix(tools): include the main exit code when ending a child wait (`959b594`)
- fix(tools): keep new host status visible to the next poll (`98ab10e`)
- fix(fonts): reuse installed files across import extensions (`2c46cc4`)
- fix(setup): reset scroll position when changing steps or JIT paths (`32887cd`)
- fix(files): ignore repeated inbox URLs before checking capacity (`104160f`)
- fix(shop): cap incoming responses and preserve newer refreshes (`2ba48a6`)
- fix(mac): check alternative executable evidence for lone scripts (`5778b9c`)
- fix(mac): cache architecture only for retained installations (`19e8ad3`)
- fix(fonts): check both registry updates before changing launcher links (`9730428`)
- fix(maclab): support Oxygen Not Included menu startup over USB (`7e6518b`)
- fix(fx): recognize quoted values and Direct3D aliases (`25650c3`)
- fix(fx): share bounded writes and preserve trailing carriage returns (`f44e0b8`)
- fix(fonts): keep launcher registration within the read limit (`dd91eba`)
- fix(fx): preserve unrelated lines while updating local settings (`d6d9b82`)
- fix(fx): enforce the configuration size limit before writing (`3b32b8a`)
- fix(downloads): clear Steam Mac speed before a retry delay (`1a59a5e`)
- fix(home): restore focus when shortcuts appear or disappear (`a53b3ad`)
- fix(runtime): verify main actor isolation when purging artwork (`0e931a5`)
- fix(maclab): reserve more static Mono generic context slots (`2a046b7`)
- fix(home): restore an available control on an empty library (`0a5d063`)
- fix(home): bind controller actions to the selected game (`770ec71`)
- fix(downloads): show the first active job and its queue rate (`f3abadc`)
- fix(settings): preserve controller focus across recycled rows (`5dc7a12`)
- fix(downloads): verify the live queue before resuming a job (`c3843db`)
- fix(downloads): recheck transfer state before stopping Windows (`b3e77f5`)
- fix(downloads): preserve Steam progress across server refreshes (`b6c51e0`)
- fix(input): use the selected swipe vector for reversal and gating (`712f254`)
- fix(graphics): preserve inferred sizes when refilling a custom plan (`b2120ab`)
- fix(input): account for filtered swipe time and earlier stops (`d563d3b`)
- fix(input): preserve controller order while joins are pending (`81d8f0f`)
- fix(input): anchor menu focus to the nearest valid row (`c88fbed`)
- fix(build): handle system aliases when trimming workspace paths (`9e87602`)
- fix(launch): recheck EA install progress on restart confirmation (`ba1a652`)
- fix(launch): notice same-size EA installer updates before restart (`5ecbc04`)
- fix(files): validate pending undo and resume interrupted cleanup (`ccacd9c`)
- fix(build): group the FEX checkout with build inputs and fix test link (`66a1e10`)
- fix(maclab): recover interrupted USB preparation on reconnect (`940a7cc`)
- fix(files): allow retrying a failed file in the same batch (`dc66082`)
- fix(launch): match profile decoding across Foundation versions (`b8d63ff`)
- fix(audio): preserve queued frames across overlapping pauses (`a498efb`)
- fix(audio): keep finite signal statistics with each stream (`10195b7`)
- fix(audio): retry stopped units when a route refreshes (`ed66fff`)
- fix(audio): retain sample position between render callbacks (`fedb53a`)
- fix(launch): count decoded profile bytes in the PBZ budget (`7965295`)
- fix(maclab): check launcher isolation before arming USB tests (`7e63bde`)
- fix(maclab): limit Steam events to the active game and account (`9a849da`)
- fix(maclab): allow menu taps and decline cloud probes locally (`b35cf01`)
- fix(maclab): pin the paired client to the selected SDK interfaces (`44e8573`)
- fix(maclab): isolate refused Workshop queries from the session (`a181e99`)
- fix(maclab): disable remote saves and presence in menu tests (`6901eaf`)
- fix(maclab): query action handles and subscribed Workshop items (`350ead9`)
- fix(maclab): keep isolated menu tests out of recent play (`2514f58`)
- fix(maclab): scope USB completion reads to supported callbacks (`c670f6e`)
- fix(maclab): route typed Steamworks client interface getters (`15ed293`)
- fix(launch): preserve PBZ profile settings and reject invalid XeSS plans (`43b09c4`)
- fix(mac): unwind unpublished pack state on setup failure (`824c2e8`)
- fix(files): preserve keyboard focus as filter results change (`c511594`)
- fix(mac): stop link verification and repair after cancellation (`76654a5`)
- fix(mac): stop cancelled install manifest probes (`5e9ef4e`)
- fix(build): preserve prefix maps through Xcode flag parsing (`d96cff2`)
- fix(build): clean up incomplete engine extraction on failure (`76a8124`)
- fix(build): preserve helper paths and reuse unchanged project inputs (`77ba4b8`)
- fix(launch): enable declared XeSS bindings for Phantom Blade Zero (`8c13adf`)
- fix(settings): retain valid focus when a rule row is recycled (`0ddbb10`)
- fix(files): discard staging results after cancellation (`01f3569`)
- fix(settings): navigate beyond visible recommended rules (`d7bb66f`)
- fix(launch): preserve Phantom Blade Zero lighting on Steam (`1fb91f0`)
- fix(sync): reject duplicate paths and unpopulated worktrees (`8c10c92`)
- fix(build): stop range retries after a download fails (`9768a72`)
- fix(controls): share checked touch protocols across app and MacLab (`b713b42`)
- fix(files): prevent competing patch download callbacks (`cdadff8`)
- fix(sync): verify dependency checkouts before switching revisions (`8e7ca1a`)
- fix(maclab): clear stale Steam hints after mixed recovery (`663df17`)
- fix(maclab): retain managed client events from worker threads (`0610491`)
- fix(maclab): keep prompt taps blocked until the last contact lifts (`434c6c0`)
- fix(maclab): handle early exits and controller-blocked Steam dialogs (`725460c`)
- fix(maclab): bind Unity native helpers to the active Mono runtime (`57c2ff1`)

### Build, Dependencies & CI
- build(fex): try Apple scheduling for standard translator cores (`170b3ff`)
- build(fex): support verified 1023 translator source checkouts (`acac3c4`)

### Documentation & Legal
- test(graphics): report archive memory failures before success (`72589c4`)
- test(controller): walk the memory directory before opening the guide (`2b626a8`)
- test(maclab): catch delayed duplicate quit requests (`03786d5`)
- test(tuning): preview manual FEX controls for both guest modes (`02e5800`)
- test(maclab): wait for the quit callback before restoring focus (`fe38af3`)
- legal(input): complete notices for the four files added in PR #20 (`7a593de`)
- test(settings): compile generated option checks in small batches (`4d98f72`)
- test(controller): require active memory focus inside the viewport (`6db8610`)
- test(controller): enter the memory guide from the settings list (`5dbb0fd`)
- test(fonts): check case aliases without creating a second file (`b71637f`)
- test(fex): compare cold translation and executable page maps (`224c7ac`)
- test(fx): include frame mode in the standalone session check (`e45850a`)
- test(simulator): check preview languages before using a device (`a4be243`)
- test(simulator): wait for setup pages before accepting captures (`41e3a6d`)
- test(graphics): order table reads and synchronize archive teardown (`8d398ba`)
- docs(fex): explain source inputs, validation and rollback (`9c01e59`)
- test(fex): cover i686 wraparound and record benchmark input digests (`cc416f4`)
- test(fex): exercise x86-64 and i686 guests and cache invalidation (`af450bd`)
- docs(maclab): explain the USB menu test and its boundaries (`addab3e`)
- test(core): cover Mac bundle and executable identification (`fa11c30`)

### Other Changes
- 修复 Mac 原生游戏的手柄直连和 Windows 启动时的玩家识别 (`9b4549d`)

## [0.2.0] - 2026-12-26

### Changed & Added
- Reorganized repository into the **GLaDiOS** multi-repository architecture (`deps.lock.json`, `scripts/sync.py`, centralized `legal/`, auto-generated `THIRD-PARTY-NOTICES.md`).
- Added SemVer release management (`VERSION`, `scripts/release.py`, `.github/release.yml`) and bilingual Windows signing helper (`1-Start-Here.Windows.html`).
- Consolidated graphics & runtime documentation, updated website/deploy links to `https://www.gladios.org`, and removed dead links and internal workflow references.
- Kept optimized Metal 3 as the default D3D12 backend, with an opt-in experimental Metal 4 toggle (`Settings › Graphics & Display › Experimental`, iOS 26+).

### Historical Highlights (zh-CN)

- 「设置 › 关于 GLaDiOS › 安装自检」新增[测试通知图标](Docs/改名与兼容.md#升级后通知仍显示旧图标)。用已有通知权限即可核对系统图标，无需启动游戏或下载。打包时同时检查 iPhone 和 iPad 的图标配置、编译资源和成品图片。

- [虚拟手柄的右摇杆](Docs/菜单.md#虚拟手柄和右摇杆)可选推杆或滑屏。游戏内可调灵敏度、低速精度、死区、起步补偿和上下方向，支持试手并按游戏保存。优化边缘落指、松手回中、多指抢杆及肩键、扳机触控范围。
- 显示虚拟手柄时，空白画面的触摸不会模拟鼠标。开启手柄会取消尚未触发的长按并释放触屏拖动。隐藏手柄或切换到键鼠布局即可按原设置点按。

- 首次设置、JIT 三种开启方式、快捷指令引导和启动失败后打开的设置页统一使用 GLaDiOS 橙眼图标。主程序与扩展的显示名、系统提示和助手消息同步更新。
- 更新了重启提示、推荐配置说明、存档与手柄布局导出名称、Windows 开始菜单和内置检测工具。高级设置显示简写，仍能用原键搜索和写入。保留旧快捷指令、用户自定义内容和上游许可。

## GLaDiOS 1023-gladios01

- iDeck 现更名为 GLaDiOS，采用橙色机械眼图标。旧安装可原位升级，继续使用原签名团队、应用标识、存档、配对及快捷指令。
- 部署工具同时识别新旧名称。多份安装时先核对目标，不能按新名称直接创建另一份安装。

- Windows 游戏详情新增[文件与补丁管理](Docs/游戏文件.md)，支持系统导入和下载、ZIP 与 7z、批量 xdelta、覆盖备份及撤销。临时运行 EXE 需单独确认，保留原游戏入口。
- Windows 桌面、游戏及安装器共用内置中文字体，补足菜单和文本框的字形回退。按启动程序识别 OpenGL 需求、混合位数的子进程和 .NET 地址空间限制，保留手动配置。
- 普通 Apple 账号和开发者账号首次安装时均优先申请提高内存上限，默认阻止未授权的分步签名和安装。Windows 个人团队缺少本机签名材料时可自动准备待签包和验收报告。
- 未授权时，GLaDiOS 在游戏库显示[内存授权指引](Docs/部署.md#首次签名和内存修复)，区分描述文件缺少授权与签名遗漏。支持从设置和游戏详情重新打开，复制或分享修复指令。已授权的安装不显示引导。

## 2026-12-24 · iDeck 1023-macjit13

- [从 Steam 游戏库安装和启动 Mac 版](Docs/Mac游戏.md)。全新安装时，Steam 提供 Mac 版的游戏默认下载 Mac 版。下载前请看详情页的启动提示。双平台游戏可在「游戏选项 → 下载 → 游戏版本」改选 Windows 版。更新和续传沿用原平台。
- 内置的实验性 Mac 运行环境需要 JIT，目前适配《赛博朋克 2077》《博德之门 3》和《Hades II》的指定构建。沿用 iDeck 的虚拟手柄和工具栏，按设备屏幕比例提供显示模式。《博德之门 3》另可选按需下载，需联网，缓存随进度增加。
- iPhone 17 直接从 Steam 安装，开发测试构建通过 Xcode 开启 JIT 后，《Hades II》验证到第一关，《赛博朋克 2077》和按需安装的《博德之门 3》验证到用户协议页。本轮未验证独立的本机 JIT 连接。
- 改善 Steam 调起 EA app 和 Ubisoft Connect 的兼容性。修复《影之刃零》菜单视频黑屏和部分几何绘制缺失，优化着色器加载和地址空间预留。
- 修复 Wine 多线程并发写入时 FEX 重试计数相互覆盖引起的卡死。新装的 64 位游戏可识别 DLSS 超分组件，保留已有分辨率和手动选择。

## 此前版本的累计改动（截至 1023-kk03）

- 2026-12-23 修正「设置 › 商店与账号 › Steam › 从局域网内的电脑下载」的说明。局域网传输向 Steam 登记的设备名也统一为「iDeck」，沿用原设备标识和设置。
- [Windows 和 Mac 自动签名](Docs/部署.md)。Agent 优先复用匹配的开发签名，普通签名包只申请提高内存上限和必要的调试权限。安装自检显示实际授权和当前进程内存上限估算，升级前检查身份和权限变化。
- [识别 Steam 的 Apple 芯片 Mac 版](Docs/Mac游戏.md)。更新和续传保留原平台，避免混装。
- [复用部分 AppKit 视图源码](Docs/Mac游戏.md#复用-mac-视图源码)。移植可用 UIKit 承接单窗口、触摸和键盘事件，并通过 Core Graphics 或 Metal 显示画面。
- [整理菜单与手柄导航](Docs/菜单.md)。设置支持按功能搜索和按组跳转，快速访问只显示当前可用的快捷操作。游戏库统一筛选与排序，清除筛选可保留原排序。
- 游戏选项保留常用操作，按需显示扩展控制、兼容性与调优、存档与文件、游戏管理。卸载移到完整游戏选项，停止下载和移除合集需确认，默认选中取消。
- 改善小屏、大字号和读屏操作。手柄打开子菜单后可逐级返回原位置，触控关闭按钮始终可用。
- 游戏悬浮栏去掉底板，默认收为两个小图标。支持全局设置、逐游戏覆盖和运行中切换。隐藏后可在画面顶部双指按住半秒或用 Back + Start 打开菜单。虚拟手柄出现时会尽量让出按键位置。
- 支持游戏中接入、断开和重连手柄。连接状态变化时通知 Windows 游戏重新检测，断开时清除按住的按键、组合键和键鼠映射状态。为只在启动时检测手柄的游戏增加可选的玩家 1 预留。
- 修正《黑神话：悟空》详情页误报缺少 NVIDIA 低延迟库的问题。仅忽略 64 位 `sl.common.dll` 的可选引用，仍提示游戏主程序和其他组件缺少的文件。
- 画幅配置缺少字段、同名字段重复或数值无效时，保留原配置并提示未同步。配置已经正确时可继续自动跟随。
- 打开模组详情时核对现有文件与安装记录，手动同步多份配置前先检查所有副本。补充 [110 条目录规则回归和《悟空》日常版复测](Docs/画幅适配.md)。
- 游戏输出 5.1 环绕声时，按当前设备自动选择 Apple 空间音频、独立多声道或立体声混音。双声道游戏保留原有声像。
- 为 D3D11 和 D3D12 增加 BT.2020/PQ HDR10 输出，传递游戏提供的静态元数据。切回 SDR 时清除 HDR 状态。
- 在游戏菜单的「显示」中加入当前音频输出与 HDR10 状态，无需在 iDeck 增加设置。

## 2026-12-23 · iDeck 1023-local-iz

- 在已适配的本机 Steam 游戏中增加「显示 › 画幅修复」。支持下载或导入摘要匹配的原版 ZIP，使用原有安装记录和卸载流程。部分由 iDeck 管理的 INI 配置可在启动前跟随虚拟显示器，保留旧配置和手工修改。
- 《黑神话：悟空》支持按需使用 WukongTweak 0.8.5。仅修正画幅与视野，关闭控制台，保留游戏默认后处理。[查看 iPad mini 实测与限制](Docs/画幅适配.md)。
- 《悟空》可在启动时尝试补齐映像尾部并预留分段主池。修正 HUD 把不可用的地址间隙计入主池容量的问题，单列 FEX 代码区。[查看启动条件与设备抽样](Docs/启动空间.md)。
- Steam 登录长时间无回应时提供取消入口。只在确认主动退出、早期 JIT 异常后仍持续出帧且随后没有新增故障时，纠正退出误报。补齐相关中文提示。
- 重排游戏内菜单与触控快捷栏，优先显示 MetalFX 帧生成。移除 itch.io 商店入口与下载支持，保留本地文件和模组导入。
- 修复 Xcode 把进程路径作为 URL 处理时，部署工具无法核实原应用是否空闲的问题。检测到运行中的应用或进程信息不完整时仍会停止覆盖。

## 2026-12-22 · iDeck 1023-local-iv

- 桌面图标改为深蓝渐变，保留白色轮廓与蓝色圆心。浅色和深色外观分别设定底色，系统着色与透明外观仍跟随用户设置。
- 主页、导航栏、设置、关于页和首次设置共用桌面图标的图稿。同步更新仓库图标、Windows 离线助手和分发包。

## 2026-12-22 · iDeck 1023-local-iu

- 增加 Windows 离线自签助手。可将通用 IPA、助手和 Agent 技能合为一次下载。浏览器或部署命令可以从同一通用 IPA 准备仅含主程序和两个助手的临时文件，保留原数据、Unix 文件权限和压缩内容。用户本人完成第三方工具登录和签名。
- 支持 Windows x64 开发证书库、Apple 描述文件检查、应用和各扩展独立授权、签名回查及 USB 部署。保留已有内存和网络扩展授权的升级检查。
- 在「设置 › 关于 iDeck」增加安装自检。可从设备查看助手、内存、VPN 通道及屏幕推荐值，也可通过 USB 只读取本次自检。无需为检查而退出应用，普通启动不生成报告。

## 2026-12-22 · iDeck 1023-local-is

- 用面板实际像素、比例和物理内存计算新游戏的初始虚拟显示器尺寸。保留桌面自定义值、旧条目和按游戏设置，移除按固定分辨率推断旧设置的迁移。
- 低内存设备减少解码封面缓存，保留当前画面的清晰度。手动选择分辨率、MetalFX 档位、帧率和 JIT 路径仍由用户控制。
- 支持在一次指定的本机启动中回读面板、虚拟桌面、显示能力、内存授权和通道类型。正常启动不生成部署回执。
- 部署技能增加真机选择、只读预检、签名能力比较、显式覆盖与回执核验。Xcode 无法确认构建号时保留为待验证，安装超时不自动重试。

## 2026-12-22 · iDeck 1023-local-ir

GeekerwanLab 基于 BCD Games 0.1.1023 与 Madeira 的独立修改版。对应代码包含上游补丁、界面和运行时修改，以及生成、检查和部署工具。

- 重建主页、游戏库、商店、下载、游戏详情和设置导航，提供简体中文界面、手柄操作和自适应布局。
- 增加 Steam 中文检索、连接与下载队列调整、游戏启动预检和 JIT 连接管理。
- 修改 Wine、FEX 和 D3D12 运行路径，加入按游戏配置的 MetalFX 时域与空域重建及完成回执。
- 增加本地重签和自动选择网络扩展的部署工具，配套 Swift、Python、图形接口和模拟器测试。

基础补丁及摘要见 [Runtime/Base](Runtime/Base/README.md)，后续引擎增量见 [Runtime](Runtime)。本仓库不包含已签名应用、个人设备配置、游戏、用户存档或实机日志。
