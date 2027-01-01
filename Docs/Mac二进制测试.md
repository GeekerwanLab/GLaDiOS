# Steam Mac 游戏二进制真机测试

本文介绍独立开发工具，供开发者调试已授权的 Steam Mac 安装。程序在手机或平板上运行。Mac 负责构建、USB 传输、Xcode 调试和取回诊断结果。工具与正式版共享兼容层和触控界面，使用不同的应用和数据目录。正式 IPA 不包含这个调试入口或 USB 资源服务。在 GLaDiOS 中从 Steam 直接安装并启动，请看[游戏库使用说明](Mac游戏.md)。

## 《赛博朋克 2077》在 iPhone 17 上的实测

2026 年 12 月 23 日，iPhone 17（A19，iOS 27.2.1）通过 USB 调试启动 Steam Mac 构建 27201887。手机逐个核对了 98 个文件的 SHA-256，共 79,849,234,780 字节。原程序加载随附的四个动态库，完成 17,680 个初始化函数。原版 Steam 接口报告未连接桌面客户端，游戏仍继续运行。

从手机的 Metal 图层读回了 638 × 402 的游戏画面，依次出现片头、夜之城动画、中文字幕和标题页。将初始键盘焦点交给游戏的内容视图后，空格可以跳过动画，再按一次进入 CD PROJEKT RED 用户协议。测试停在协议页，没有接受或拒绝。**主菜单、实际游戏、存档、音频及持续性能尚未验证。** 游戏早期就会提交名为 MainMenu 的在线状态，这条日志不能证明玩家看到了菜单。

同机型模拟器在 Metal 共享堆及立方体纹理数组上遇到了限制。以上图形结果取自真机。测试授权、JIT 准备及真机可用内存均可能随系统和签名变化。

## 触控和显示

两个测试应用复用 GLaDiOS 游戏工具栏、完整手柄、键盘和鼠标布局。展开顶部工具栏可隐藏控件、切换布局和编辑按键。布局修改保存在各测试应用自己的容器。游戏按钮被遮住时可暂时隐藏控件，直接触摸游戏界面。

Mac 游戏默认通过隔离的 GameController 接口把「完整手柄」和当前外接手柄合为一个 Xbox 手柄。游戏不会收到 iOS 的键鼠连接通知。键鼠映射和直连的区别见[手柄输入方式](Mac游戏.md#外接手柄)。

Mac games use a shared Xbox profile by default. The adapter isolates the game from iOS keyboard and mouse connection notifications. See [Controller Input](Mac游戏.md#外接手柄) for per-game alternatives.

启动时根据横屏物理像素确定虚拟显示器的宽高比，沿用 Windows 的 `DeckDisplayPolicy`。显示器、窗口、Metal 画面和触控坐标使用同一组尺寸。分辨率会受像素预算限制。游戏自己播放的固定比例影片仍可能有黑边。

## 准备

- Apple 芯片 Mac、完整 Xcode、Python 3.9 或更高版本及已登录的开发团队。
- 已信任并启用开发者模式的 USB 真机。用独立的开发签名安装 GLaDiOS Lab，Xcode 需要批准调试、扩展虚拟寻址、提高内存上限和调试内存上限。调试内存授权仅用于开发测试。
- Mac 上由 Steam 安装的《赛博朋克 2077》2.5.1，应用构建号 5832355。此次安装包含约 80 GB，实际占用取决于资源包。拷贝时保留足够的额外空间供系统和缓存使用。测试期间暂停更新游戏。
- 测试应用只使用自己的沙盒。游戏库、账号、桌面客户端、用户配置和存档均不迁移。所有随附动态库都来自原安装。遇到需要本人操作的协议、登录或许可确认时，由本人处理。

## 启动《赛博朋克 2077》

在 GLaDiOS 仓库根目录运行。工具会自动选择唯一的开发团队和本机缓存的独立测试目标。首次构建会生成测试应用标识，使用 Xcode 自动配置开发签名。完整命令按顺序构建、安装、传输、读回校验，然后启动一次游戏。

```sh
python3 -B Tools/MacLab/run.py build install copy play --diagnostic
```

多个开发团队或测试应用可用 `--team` 及 `--bundle` 选择。新建目标时标识形如 `com.example.ideck.maclab-dev`。

默认游戏目录是 `~/Library/Application Support/Steam/steamapps/common/Cyberpunk 2077`。其他游戏盘用 `--source "/路径/Cyberpunk 2077"` 指向包含应用包及 `archive`、`engine`、`r6` 的目录。多台真机可用 `--device` 指定目标，标识仅在本地使用。

各步骤也可单独运行。开发签名到期或升级兼容层时，使用相同团队与测试标识，执行 `build install`。本地清单完全一致时可直接再次 `play`。已传完游戏但校验中断时，单独执行 `verify`。请在测试游戏退出后再开始新一轮，以免丢失尚未保存的进度。

```sh
python3 -B Tools/MacLab/run.py verify
python3 -B Tools/MacLab/run.py play --diagnostic
python3 -B Tools/MacLab/run.py log
python3 -B Tools/MacLab/run.py frame
```

`--diagnostic` 仅对本次运行有效。它允许按需采样游戏自己的 Metal 画面，并提供一次一个的操作。按键包括 `space`、`return`、`up`、`down`、`escape`，滚轮包括 `scroll-up`、`scroll-down`。每次请求单独编号并核对回执。传输异常时先取回新画面，避免重复按键。例如，看到游戏的空格提示后执行 `python3 -B Tools/MacLab/run.py space`。没有自动点击或同意协议的逻辑。关闭采样时可省略该参数。

## 《博德之门 3》在 iPhone 17 上的实测

使用 Steam Mac 构建 27290467（4.1.1.7854485）和普通开发签名，iPhone 17 核对了 126 个本地文件，共 6,142,828,312 字节。安装总量为 156,493,656,243 字节，另有 28 个大资源包按需读取。测试保留了《赛博朋克 2077》的安装。

主程序完成 551,366 项重定位和 62,538 项绑定，连同 8 个随包库的计数均与 Xcode 一致。211,818 个初始化函数已返回。使用原版启动器时，真机可以显示 Larian 窗口，Steam 接口报告找不到桌面客户端。

使用直启参数时，A19 加载了 Core、Materials 和 granite 三份 Metal 库。将深度模板附件、管线描述和模板视图适配为 32 位浮点深度后，加载进度从 93% 继续到 100%。首次启动会显示游戏许可协议、内容选项和亮度校准。协议由用户决定是否接受，测试工具不会自动确认。

真机已通过标题页进入可操作的主菜单，触摸 `Options → Video → Back` 返回主菜单后，使用 `Quit Game` 退出。初次记录中，视频设置和 Metal 图层一致显示 638 × 402。此轮未登录 Larian 账号、创建角色或读写游戏存档。游戏世界、联机和持续性能仍需单独验证。

接入 GLaDiOS 控件后，在 2622 × 1206 的面板上以 1566 × 720 显示到标题页。普通签名进程的可用总量约为 3375 MiB，切到主菜单时两次退出。《博德之门 3》在启动时可用内存低于 4 GiB 的情况下限制渲染像素数。复测的 Metal 画面为 892 × 410，按虚拟空格键进入主菜单，收起控件后可以触摸打开设置。此轮未验证长时间运行。

独立的资源测试使用 4 GiB 加 23 字节的合成文件。首次读取传输了 4,194,327 字节。模拟第二块传输中断后，重启只需传输 3,145,751 字节。再次启动时相同范围全部命中缓存。另测了校验失败、空间不足和原有文件保护。

指定 `--game bg3`。测试应用显示为 GLaDiOS BG3，标识和数据目录与 GLaDiOS Lab、正式版 GLaDiOS 各自独立。每次执行命令都要指定游戏。自定义标识请使用 `com.example.ideck.maclab-bg3-dev` 这样的格式。

Mac 端需要 Steam 完成构建 27290467 的安装。默认路径为 `~/Library/Application Support/Steam/steamapps/common/Baldurs Gate 3`。使用其他 Steam 库时，在 `build`、`copy` 和 `play` 中都传入 `--source` 指向该库的 `common/Baldurs Gate 3`。工具会核对 Steam 安装状态、应用签名、ARM64 程序和随附的动态库与框架。下载中的预分配文件无法通过校验。

实测的英文语言包单独提供了 574 字节的 `language.lsx`。遇到这一份未列入签名的偏好文件时，工具先比对 Steam 清单和文件摘要，再在同卷临时 APFS 克隆中分离该文件，严格核验 Larian 签名、所有架构和嵌套框架。原安装始终保留该文件，传到真机时也会校验它。其他未识别的语言文件不会例外放行。

在独立的 Python 环境中安装 USB 连接依赖。下列命令从仓库根目录执行，最后一条会持续提供只读资源，直到真机退出。诊断画面和日志请在另一个终端中使用相同的 Python 环境取回。

```sh
python3 -m venv "$HOME/Library/Caches/GeekerwanLab/iDeck/bg3-usb"
PY="$HOME/Library/Caches/GeekerwanLab/iDeck/bg3-usb/bin/python"
"$PY" -m pip install "pymobiledevice3==11.15.5"
"$PY" -B Tools/MacLab/run.py --game bg3 build install copy
"$PY" -B Tools/MacLab/run.py --game bg3 play --diagnostic
```

默认通过游戏提供的 `-NoLauncher YES` 参数直启，仅对本次进程生效。调试启动器时，在 `play` 命令后加 `--launcher`。两种路径都使用 Steam 原版文件和原游戏接口。若游戏提示文件系统区分大小写，按屏幕提示选择是否继续。测试应用会对找不到的文件重试大小写匹配，仍需在运行中验证资源是否齐全。

如果已具备普通调试签名，尚未取得更高的内存权限，可在上述 `build` 命令中加 `--standard-memory`。该选项仅用于此游戏的诊断，会受系统默认的进程内存上限约束。它不影响《赛博朋克 2077》的内存权限。切换内存选项会更改清单，已有完整安装时先用 `build install verify` 重新校验。

```sh
PY="$HOME/Library/Caches/GeekerwanLab/iDeck/bg3-usb/bin/python"
"$PY" -B Tools/MacLab/run.py --game bg3 log
"$PY" -B Tools/MacLab/run.py --game bg3 window
"$PY" -B Tools/MacLab/run.py --game bg3 frame
```

`window` 用于检查启动器窗口，`frame` 用于检查游戏提交的 Metal 帧。无线数据和本地网络设备发现是两项独立的 iOS 权限。若有提示，请先在手机上自行选择，待应用回到前台再取图。远端启动器网页可能不在窗口采样中，网页和系统弹窗均需在设备界面操作。

仅在看清最新窗口图中的原生控件后，才可用 `"$PY" -B Tools/MacLab/run.py --game bg3 click --at window-编号.png:X:Y` 测试单次点击。替换为刚取回的文件名和相对图像左上角的像素坐标。窗口更换、失去焦点或图像过期时应重新取图。请先检查操作结果，避免重复点击。

- 首次构建会读取整份游戏文件并生成摘要。程序、框架和小文件先通过 USB 完整传输。框架内部的相对链接在真机上按签名清单重建。
- 超过 2 GiB 且路径符合限定的 `.pak` 留在 Mac。真机只在读取相应范围时按 1 MiB 分块请求。Mac 和真机各自核对每块的 SHA-256，不能从手机指定任意 Mac 路径。运行时保持 USB 连接并暂停 Steam 更新。
- 真机缓存使用稀疏文件，每次启动后首次读取时会校验已有块。拷贝前确认本次测试目录已从系统备份中排除。请求资源块前和写盘前均检查空间，尽量为系统保留 10 GiB。断连、校验不符或空间不足时会报错。排除故障后重新执行 `play`，可复用校验通过的块。
- 文件传输完成可单独执行 `verify`。这一步只证明本地文件和索引通过，远端大包要在实际读取时核验。游戏更新后需重新核对版本和清单。

## 如何判定结果

| 观察结果 | 可确认的阶段 |
| --- | --- |
| Xcode 编译和签名通过 | 真机测试应用具备本轮所选的调试和内存授权 |
| 真机校验通过 | 手机读取的游戏文件与这次构建的本地清单逐个匹配 |
| 调试器退出，运行时打印 `arena ready` | 真机完成本次 JIT 运行环境准备 |
| `initializers returned; entering original main` | 原程序完成初始化并准备调用入口 |
| 首张游戏画面 | 已有图形输出，仍需确认画面内容 |
| 可见主菜单，并能选择菜单项进入子页再返回 | 主菜单交互通过，游戏世界、存档与持续性能仍需另测 |

日志、采样画面、构建项目和本地签名保存在 `~/Library/Caches/GeekerwanLab/iDeck/MacLab` 下。只在本机使用。清理手机上的测试数据可删除相应的独立测试应用 GLaDiOS Lab 或 GLaDiOS BG3，先保留需要的测试存档。请勿删除正式版 GLaDiOS。Mac Steam 安装不受影响。

## 实现与回归

- [Tolkara](https://github.com/tolkara/tolkara/tree/08bc661295efdde9737f468c445376972d584511) 提供 ARM64 映像装载、动态链接与 AppKit、Metal、音频等接口适配。测试工具只构建独立运行时和兼容库。Xcode 调试目标仅为本次启动的开发应用。调试器在游戏入口前退出。
- [macos-on-ios-public](https://github.com/zorrobyte/macos-on-ios-public/tree/c2562a333d4de4c08da4ceb4a4f1485bddb84e04/games/cyberpunk) 提供地址范围适配的参考。只识别两种会返回实际起止地址的分配调用。缩小这类超大预留时同步报告实际边界。普通分配不变，原程序文件不改写。
- 对旧式 Mach-O 重定位表，允许最后一条完整的指针操作正好填满按指针宽度对齐的表。截断参数、非法偏移和超出映像容量的计数仍会失败。没有为 Steam、授权或必需的未知接口生成成功返回值。
- 《博德之门 3》在可读写的 `__DATA` 文件范围内使用了部分按 4 字节对齐的指针。单独处理这些传统重定位项，绑定和链式修正仍保留原规则。启动器经由原版 `MainMenu.nib` 创建，原生控件和网页分别由 AppKit 适配器及系统 WebKit 处理。
- 仅对本版本的三份 Metal 库，启动时核对文件摘要，加载时检查容器和各模块摘要。私有映射只调整平台头，保留 AIR 指令和磁盘原件。桌面 Managed 缓冲区对应 iOS 的 Shared 存储，仅对共享缓冲区省去桌面写入通知。
- 构建依赖按提交和 SHA-256 固定，下载后先校验再使用。测试应用内保留[第三方许可证](../Runtime/MacLab/ThirdParty.txt)。工具不会把游戏可执行文件、资源包或本机签名打进通用分发包。

```sh
python3 -B -m unittest discover -s Tests/Deployment -p 'test_mac_*.py'
python3 -B Tests/MacLab/check.py
```

第一组离线检查文件、目标、构建范围和大包读写，包含超过 4 GiB 边界的合成文件。第二组在 Apple 芯片 Mac 上编译合成的重定位、内存分配、管道、窗口坐标和 Metal 文件映射用例，首次运行自动取回并核验开源依赖。

另可在已启动的 iOS 测试模拟器中运行 `bash Tests/MacLab/controls.sh "$SIMULATOR_UDID"`。它用正式布局生成 iPhone 和 iPad 的控件，核对 Mac 键值、摇杆、扳机、多指重复按键和失焦释放。事件只送往测试对象，不会操作游戏或其他应用。

针对《赛博朋克 2077》，有本机原安装和本轮启动日志时，可以运行 `python3 -B Tests/MacLab/compare.py "/路径/Session.log"`。它用 Xcode 的 `dyld_info` 读取五份 ARM64 映像，分文件核对重定位和绑定总数，缺项或数量不符会停止。此检查只验证计数，图形与交互需要另行确认。

针对《博德之门 3》，运行 `python3 -B Tests/MacLab/compare.py --game bg3 "/路径/Session.log"`。工具使用 `llvm-objdump` 统计传统重定位和各类绑定表，使用 `dyld_info` 统计链式修正，逐一核对主程序和八个随包库。
