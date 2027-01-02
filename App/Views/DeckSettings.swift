// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

extension EnvironmentValues {
    @Entry var deckFullOptionNotes = true
    @Entry var deckSettingsHasNavigationTitle = false
}

enum DeckSettingsTab: String, CaseIterable, DeckOptionTab {
    case recommended, more, support

    static var previousHint: String { deckText("上一页", "Prev") }
    static var nextHint: String { deckText("下一页", "Next") }

    var title: String {
        switch self {
        case .recommended: deckText("推荐", "Recommended")
        case .more: deckText("更多", "More")
        case .support: deckText("支持", "Support")
        }
    }

    var shortTitle: String {
        self == .recommended ? deckText("推荐", "Quick") : title
    }

    var groups: [BCDSettingsSection.Group] {
        switch self {
        case .recommended:
            [.init(deckText("游戏体验", "Gameplay"), [.graphics, .controls, .memory]),
             .init(deckText("连接与安装", "Connections & Installation"), [.jit, .accounts, .storage])]
        case .more:
            [.init(deckText("配置与外观", "Profiles & Appearance"), [.recommended, .appearance]),
             .init(deckText("Windows 组件", "Windows Components"), [.dock, .dotnet, .vcruntime, .gecko]),
             .init(deckText("高级", "Advanced"), [.all, .developer])]
        case .support:
            [.init(deckText("诊断与支持", "Diagnostics & Support"), [.logs, .feedback]),
             .init(deckText("版本信息", "Version Information"), [.about, .updates])]
        }
    }
}

extension BCDSettingsSection {
    typealias Group = DeckMenuGroup<BCDSettingsSection>

    var directoryTab: DeckSettingsTab {
        DeckSettingsTab.allCases.first { tab in tab.groups.contains { $0.items.contains(self) } } ?? .recommended
    }

    var deckLabel: (String,String) { labels(in: .current) }

    private func labels(in language: DeckLanguage) -> (String, String) {
        switch self {
        case .accounts: (deckText("商店与账号", "Stores & Accounts", in: language),deckText("登录商店、管理账号和云存档", "Store sign-in, accounts and cloud saves", in: language))
        case .storage: (deckText("存储与安装", "Storage & Installation", in: language),deckText("本机与外置存储、存档备份", "Device, external drives and save backups", in: language))
        case .controls: (deckText("控制与输入", "Controls & Input", in: language),deckText("手柄、触控布局、悬浮栏和键鼠", "Gamepads, touch, floating bar and mouse", in: language))
        case .graphics: (deckText("图形与显示", "Graphics & Display", in: language),deckText("分辨率、帧率上限和画面效果", "Resolution, FPS and effects", in: language))
        case .memory: (deckText("内存与性能", "Memory & Performance", in: language),deckText("内存限制、同步、省电模式和后台运行", "Memory, power and background tasks", in: language))
        case .jit: (deckText("JIT 与 VPN", "JIT & VPN", in: language),deckText("选择连接方式，管理设备配对", "Choose a connection method and manage pairing", in: language))
        case .recommended: (deckText("推荐配置", "Recommended Settings", in: language),deckText("查看游戏的兼容性建议", "See game compatibility tips", in: language))
        case .dock: (deckText("Steam 客户端", "Steam Client", in: language),deckText("使用完整的 Windows 客户端启动游戏", "Launch games with the full Windows client", in: language))
        case .dotnet: (deckText(".NET 环境", ".NET Runtime", in: language),deckText("安装或维护游戏需要的 Wine Mono", "Install or maintain Wine Mono for games", in: language))
        case .vcruntime: ("Visual C++",deckText("管理 Windows 游戏常用的运行库", "Manage runtimes used by Windows games", in: language))
        case .gecko: (deckText("网页组件", "Web Components", in: language),deckText("为安装程序提供 Wine Gecko", "Set up Wine Gecko for installers", in: language))
        case .appearance: (deckText("外观与配置", "Appearance & Profiles", in: language),deckText("界面配色和保存的配置", "Colors and saved profiles", in: language))
        case .all: (deckText("高级设置", "Advanced Settings", in: language),deckText("搜索或修改运行环境选项", "Find and change runtime options", in: language))
        case .developer: (deckText("开发者", "Developer", in: language),deckText("Windows 桌面、调试与输入测试", "Windows desktop, debugging and input tests", in: language))
        case .logs: (deckText("日志与诊断", "Logs & Diagnostics", in: language),deckText("自动调优、运行记录和日志导出", "Auto-Tune, session history and log export", in: language))
        case .feedback: (deckText("反馈", "Feedback", in: language),deckText("查看反馈与支持渠道", "Find feedback and support channels", in: language))
        case .updates: (deckText("上游更新", "Upstream Updates", in: language),deckText("查看上游项目发布的版本", "Check releases from the upstream project", in: language))
        case .about: (deckText("关于 GLaDiOS", "About GLaDiOS", in: language),deckText("本机版本、安装自检、项目贡献与开源许可", "App version, installation check, credits and open-source licenses", in: language))
        }
    }

    private var keywords: String {
        switch self {
        case .accounts: "账户 登录 登出 注销 云同步 Steam Epic GOG account login log in logout sign in sign out cloud sync"
        case .storage: "磁盘 空间 文件夹 硬盘 路径 下载 disk space folder drive path download internal storage"
        case .controls: "控制器 手柄测试 摇杆 操控 鼠标 按键 映射 触屏 游戏悬浮栏 快捷栏 gamepad controller gamepad test joystick stick mouse buttons mapping touchscreen floating bar shortcuts " + DeckPointerSearch.keywords
        case .graphics: "画面 桌面和工具的屏幕方向 横屏 锁定横屏 横屏锁定 竖屏 自动旋转 跟随设备 帧数 限帧 实验性 超分 帧生成 插帧 性能浮层 screen resolution frame rate limit FPS HUD upscaling frame generation Lossless Scaling MetalFX Metal3 Metal4 Metal 4 experimental landscape desktop and tool orientation lock portrait rotate follow device"
        case .memory: "提高内存上限 内存授权 签名 续签 后台下载 后台声音 电池 Increased Memory Limit entitlement signing renewal RAM CPU sync background activity download audio battery"
        case .jit: "即时编译 配对文件 本机通道 第三方 环回 just in time pairing file LocalDevVPN WireGuard local tunnel third-party loopback"
        case .recommended: "兼容性 推荐设置 compatibility recommendations settings"
        case .dock: "Dock"
        case .dotnet: "运行库 runtime dotnet framework"
        case .vcruntime: "依赖 VC++ vcredist dependencies"
        case .gecko: "运行库 HTML 浏览器 runtime HTML browser"
        case .appearance: "颜色 主题 配置文件 深蓝 瓷白 橙眼 经典紫 color theme profile midnight porcelain orange classic violet"
        case .all: "全部设置 环境变量 仅看已设置 all settings environment variables Show Overrides Only"
        case .developer: "调试 手柄测试 debug gamepad controller test"
        case .logs: "报错 故障 排查 崩溃 自动优化 自动调优 性能探索 稳帧 低帧 error troubleshooting crash auto-tune autotune auto tune performance tuning optimization frame pacing low fps"
        case .feedback: "帮助 问题 help issue"
        case .updates: "上游 发布记录 版本 upstream release notes version"
        case .about: "签名 证书 自检 通知图标 下载通知 许可协议 版本号 signature certificate installation check notification icon download notification licenses version"
        }
    }

    func searchTarget(_ query: String) -> String? {
        let search = DeckMenuSearch(query)
        guard !search.isEmpty else { return nil }
        var matches = [(DeckMenuSearch.Match, String)]()
        for link in DeckSettingsLinks.keywords[self] ?? [] {
            if let rank = search.rank(link.terms) {
                matches.append((rank, BCDSettingsID.control(self, link.key)))
            }
        }
        for topic in DeckSettingsTopic.allCases where topic.section == self {
            if let rank = search.rank(topic.index) { matches.append((rank, topic.id)) }
        }
        return matches.min { $0.0 < $1.0 }?.1
    }

    static func directory(tab: DeckSettingsTab, query:String, developerShown:Bool) -> [Group] {
        let search=DeckMenuSearch(query)
        let pages = search.isEmpty ? [tab] : DeckSettingsTab.allCases
        var titles = [BCDSettingsSection]()
        let matches = pages.flatMap(\.groups).compactMap { group in
            group.keeping { item in
                guard item != .developer || developerShown else { return false }
                guard !search.isEmpty else { return true }
                let zh = item.labels(in: .chinese)
                let en = item.labels(in: .english)
                if search.matches(zh.0 + " " + en.0) {
                    titles.append(item)
                    return false
                }
                let topics = DeckSettingsTopic.allCases.filter { $0.section == item }.map(\.index)
                let aliases = DeckSettingsLinks.keywords[item]?.map(\.terms) ?? []
                return search.matches(([zh.0, en.0, zh.1, en.1, item.keywords, item.rawValue] + topics + aliases).joined(separator: " "))
            }
        }
        return titles.isEmpty ? matches : [Group(deckText("名称匹配", "Matching Names"), titles)] + matches
    }
}

private enum DeckSettingsLinks {
    /// Prefer a specific control over a whole section. These are the original
    /// control IDs, so a search cannot reveal or activate an unavailable row.
    static let keywords: [BCDSettingsSection: [(key: String, terms: String)]] = [
        .graphics:
            [("resolution", "分辨率 画面尺寸 resolution screen size"),
             ("frame-cap", "帧率上限 帧数 限帧 FPS frame rate limit frame cap"),
             ("orientation", "桌面和工具的屏幕方向 横屏 竖屏 自动旋转 跟随设备 锁定横屏 desktop and tool orientation screen orientation landscape portrait rotate"),
             ("metalfx", DeckSpatialSearch.keywords),
             ("hud", "性能浮窗 性能浮层 performance HUD overlay")],
        .controls:
            [("deckBar", DeckBarSearch.keywords),
             ("controller-screen", "手柄 手柄测试 控制器 controller controllers controller test gamepad gamepads gamepad test"),
             ("touch", "触控 触控开关 虚拟手柄 虚拟按键 touch controls virtual controller"),
             ("opacity", "按钮透明度 不透明度 opacity transparency"),
             ("edit", "编辑布局 布局编辑 修改布局 编辑触控布局 edit layout edit controls"),
             ("layout", "触控布局 选择布局 touch layout select layout")],
        .memory:
            [("eco", "省电模式 电池 eco mode battery power saving"),
             ("background-game", "后台 后台运行 游戏后台保持 keep game running in background"),
             ("background-download", "后台下载 background download"),
             ("background-sound", "后台声音 background audio sound"),
             ("background-cpu", "后台处理器限制 background CPU limit")],
        .storage:
            [("backup", "备份 存档 存档备份 备份存档 导出存档 保存进度 back up saves backup export saves"),
             ("restore", "恢复存档 存档恢复 还原存档 导入存档 恢复备份 restore saves import saves")],
        .logs:
            [("autotune", "自动调优 自动优化 性能探索 auto-tune autotune auto tune performance tuning"),
             ("export", "导出日志 日志导出 分享日志 export logs share log"),
             ("shotphotos", "截图 截屏 相册 照片 screenshot screenshots photos"),
             ("live", "实时日志 局域网日志 远程日志 live logs network logging")],
        .all: [("overrides", "仅看已设置 Show Overrides Only")]
    ]
}

private enum DeckPointerSearch {
    static let keywords = "虚拟键鼠 触控方案 手势 自定义 组合键 框选 即时战略 角色扮演 视觉小说 翻页 热切换 卡牌与桌游 卡组 出牌 建造经营 模拟经营 城市建造 点击冒险 点击解谜 格子解谜 推箱子 方向键 回合制战棋 点击移动 点地移动 动作角色扮演 幸存者类 走位 菜单与背包 背包整理 复制到自定义 列表跟手滚动 反转捏合缩放 touch profiles virtual keyboard gestures box select RTS CRPG visual novel swipe hot swap cards & board games deckbuilder building sims city builder management point & click adventure point and click grid puzzles sokoban arrow keys turn-based tactics click to move ARPG survivors WASD movement menus & inventory copy to custom scroll content with finger reverse pinch to zoom"
        + " 博德之门3 博德之门 3 CRPG 辅助键 双指旋转镜头 高亮物品 瞄准 微调 取消瞄准 右键 个人背包 结束回合 BG3 Baldur's Gate 3 CRPG shortcuts twist to rotate highlight loot fine aim cancel right-click personal inventory end turn"
}

private enum DeckBarSearch {
    static let keywords = "显示游戏悬浮栏 悬浮窗 浮动菜单 快捷栏 游戏内菜单 floating bar toolbar shortcuts in-game menu game overlay"
}

private enum DeckSpatialSearch {
    // Technical names are often typed without a space before Chinese text.
    static let keywords = "MetalFX 纯空域超分 空域超分 空域放大 超分辨率 MetalFX超分 MetalFX纯空域超分 MetalFX空域超分 spatial upscaling upscale"
}

// Search both languages even when the current label is supplied by a live
// game backend (and therefore absent from the bundled string table).
enum DeckGameAliases {
    static let keywords: [String: String] = [
        "fps": "帧率上限 限帧 帧数 FPS frame rate cap limit",
        "framegen": "帧生成 插帧 frame generation interpolation",
        "deck.options.upscaling": "超分 超分辨率 MetalFX超分 MetalFX 进阶调节 MetalFX进阶调节 upscaling upscale advanced MetalFX",
        "bcd-fx-mode": "MetalFX 分级超分 MetalFX分级超分 时域超分 时域重建 DLSS XeSS two-stage temporal upscaling reconstruction",
        "metalfx-upscale": DeckSpatialSearch.keywords + " 适配屏幕 适应屏幕 only fit to screen",
        "bcd-fx-source": "时域输入 游戏自带时域超分 DLSS XeSS temporal input in-game upscaling",
        "bcd-fx-spatial": "空域倍率 第二段 spatial scale second stage",
        "resolution": "屏幕分辨率 画质 resolution screen size",
        "postfx-preset": "画面滤镜 视觉效果 后处理 预设 visual effects postfx preset filter",
        "postfx-lut": "调色 色彩查找表 滤镜 3D LUT .cube color grading",
        "presentfx": "实时超分 帧生成 插帧 live upscaling frame generation",
        "bcd-fx-input": "渲染分辨率 render resolution",
        "bcd-fx-temporal": "时域倍率 temporal scale",
        "aspect-fix": "画幅修复 宽屏 黑边 比例 aspect ratio fix ultrawide black bars",
        "orientation": "屏幕方向 横屏 竖屏 旋转 orientation landscape portrait rotate",
        "touch": "触控 触屏 虚拟按键 touch controls",
        "deckBar": DeckBarSearch.keywords,
        "deckMacSpatial": DeckSpatialSearch.keywords + " Mac 放大 分辨率 画质 resolution",
        "deckMacGLCompat": "桌面 OpenGL 兼容模式 OpenGL GL 兼容 旧版 图形 报错 立即模式 desktop opengl legacy compatibility",
        "deckMacBar": DeckBarSearch.keywords,
        "deckMacPadKeys": "外接手柄直连 外接手柄映射为键鼠 键盘 鼠标 虚拟手柄 完整手柄 Xbox native controller map controller to keyboard and mouse gamepad full controller",
        "deckMacXbox": "手柄映射为键鼠 键盘 鼠标 虚拟手柄 完整手柄 Xbox map gamepads to keyboard and mouse full controller",
        "deckEarlyPad": "启动时预留玩家 1 手柄 reserve player 1 at launch",
        "hud": "性能浮窗 性能浮层 performance HUD overlay",
        "sound.volume": "游戏音量 声音 sound volume audio",
        "title": "名称 改名 重命名 name rename",
        "cover": "封面 图片 cover picture artwork",
        "downloadsize": "下载大小 Download Size",
        "installsize": "预计占用空间 Estimated Installed Size",
        "langinstalled": "已安装语言 Installed Language",
        "findstore": "在 Steam 中查找 在 Steam 上查找 Find on Steam",
        "language": "游戏语言 语言 game language",
        "startwith": "Steam 启动方式 直接启动 start with direct launch",
        "group.gyro": "陀螺仪 体感 gyro motion",
        "group.binds": "手柄映射 绑定 controller mapping bindings",
        "group.launch": "启动方式与参数 launch options arguments",
        "group.start": "启动规则 start launch rules",
        "group.compat": "兼容性 compatibility",
        "group.turbo": "连发与宏 turbo macros",
        "group.radial": "轮盘 径向菜单 radial menu",
        "group.savebackups": "自动备份 automatic backups",
        "group.saveplace": "存档位置 save location",
        "group.location": "安装位置 文件路径 installation path files",
        "group.version": "游戏版本 game version",
        "group.download": "下载 安装 download install",
        "backup": "备份 导出存档 backup export saves",
        "restore": "恢复 导入存档 restore import saves",
        "repair": "校验 修复 修复游戏文件 verify repair files",
        "cloud": "云存档 同步 cloud saves sync",
        "recommended": "游戏预设 预设 推荐设置 推荐配置 测试配置 恢复默认 game presets recommended tested settings reset defaults",
        "config": "游戏配置 配置文件 game configuration file",
        "tuning": "自动调优 自动优化 auto tune autotune",
        "tuning.performance": "性能探索 帧率对比 卡顿 performance tuning",
        "mods": "模组 mods"
    ]
}

/// Secondary sections share their bilingual search terms with the directory.
/// Folding a section never changes the settings it contains.
enum DeckSettingsTopic: String, CaseIterable {
    case rendering, effects, lossless
    case layouts, pointer, mouse, controller, mapping
    case allocation
    case logAccess, diagnostics

    var id: String { BCDSettingsID.control(section, "expand." + rawValue) }

    var section: BCDSettingsSection {
        switch self {
        case .rendering, .effects, .lossless: .graphics
        case .layouts, .pointer, .mouse, .controller, .mapping: .controls
        case .allocation: .memory
        case .logAccess, .diagnostics: .logs
        }
    }

    func labels(in language: DeckLanguage) -> (String, String) {
        switch self {
        case .rendering:
            (deckText("兼容性与实验功能", "Compatibility & Experiments", in: language),
             deckText("Direct3D 9、实时超分与帧生成", "Direct3D 9, live upscaling and frame generation", in: language))
        case .effects:
            (deckText("画面滤镜", "Visual Effects", in: language),
             deckText("后处理预设、实时调节和 3D LUT", "Post-FX presets, live tuning and 3D LUTs", in: language))
        case .lossless:
            (deckText("Lossless Scaling 插帧", "Lossless Scaling", in: language),
             deckText("验证购买记录与管理下载", "Verify your purchase and manage the download", in: language))
        case .layouts:
            (deckText("管理触控布局", "Manage Touch Layouts", in: language),
             deckText("新建或删除本机的自定义布局", "Create or delete custom layouts on this device", in: language))
        case .logAccess:
            (deckText("实时日志连接选项", "Live Log Connection", in: language),
             deckText("访问密钥、端口和历史记录大小", "Access key, port and history size", in: language))
        case .diagnostics:
            (deckText("详细日志与性能跟踪", "Detailed Logs & Performance Trace", in: language),
             deckText("调整记录内容和发送前的压缩方式", "Choose what to record and how to reduce log size", in: language))
        case .pointer:
            (deckText("触控指针与视角", "Touch Pointer & Mouse-Look", in: language),
             deckText("指针模式、速度、加速和滚动", "Pointer mode, speed, acceleration and scrolling", in: language))
        case .mouse:
            (deckText("外接鼠标与触控板", "Mouse & Trackpad", in: language),
             deckText("连接状态、灵敏度和指针捕获", "Connection, sensitivity and pointer capture", in: language))
        case .controller:
            (deckText("手柄进阶设置", "Advanced Controller Settings", in: language),
             deckText("输入模式、振动、灯光和右摇杆", "Input mode, rumble, lights and right stick", in: language))
        case .mapping:
            (deckText("键鼠映射表", "Keyboard & Mouse Bindings", in: language),
             deckText("查看手柄按键对应的键盘和鼠标操作", "See which keys and mouse buttons each control sends", in: language))
        case .allocation:
            (deckText("游戏内存分配", "Game Memory Allocation", in: language),
             deckText("显存、交换文件、助手内存与 JIT 代码池", "Video memory, swap file, helper memory and JIT pool", in: language))
        }
    }

    private var keywords: String {
        switch self {
        case .layouts: "新建布局 删除布局 本机布局 自定义布局 new layout delete layout local layouts custom layouts"
        case .logAccess: "更换密钥 保留密钥 日志端口 log port reset key"
        case .diagnostics: "性能追踪 日志压缩 调试 detailed logging performance tracing debugging"
        case .rendering: "图形后端 实验性 插帧 Metal3 Metal4 Metal 4 D3D9 32-bit 32 位 ARM64 interpolation"
        case .effects: "视觉效果 调色 锐化 预设 postfx filter .cube FXAA CAS CRT bloom color"
        case .lossless: "帧生成 插帧 小黄鸭 LSFG frame generation"
        case .pointer: "鼠标视角 准星 跟手 光标 cursor mouse look " + DeckPointerSearch.keywords
        case .mouse: "锁定 鼠标速度 辅助触控 lock mouse speed AssistiveTouch"
        case .controller: "震动 双重输入 键鼠模拟 XInput HID DualSense vibration Xbox gamepad"
        case .mapping: "映射 模板 默认按键 mapping keyboard mouse template"
        case .allocation: "虚拟内存 交换空间 交换范围 助手扩展 VRAM swap coverage helper extension"
        }
    }

    var index: String {
        let zh = labels(in: .chinese), en = labels(in: .english)
        return [zh.0, zh.1, en.0, en.1, keywords].joined(separator: " ")
    }
}

struct DeckSettingsDisclosure<Content: View>: View {
    let topic: DeckSettingsTopic
    var footer: String? = nil
    @ViewBuilder var content: () -> Content
    @EnvironmentObject private var model: BCDSettingsModel
    @State private var override: Bool?
    @Environment(\.deckSearchTarget) private var target

    var body: some View {
        let label = topic.labels(in: .current)
        let id = topic.id
        let expanded = override ?? (target == id)
        let toggle = { override = !expanded }
        BCDSettingsGroup(footer: expanded ? footer : nil) {
            Button(action: toggle) {
                BCDSettingsRowLabel(title: label.0, note: expanded ? nil : label.1) {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .foregroundStyle(BCDStyle.lavender).accessibilityHidden(true)
                }
            }
            .buttonStyle(DeckPress())
            .accessibilityIdentifier(id)
            .accessibilityValue(expanded ? deckText("已展开", "Expanded") : deckText("已收起", "Collapsed"))
            .bcdSettingsControl(id, token: String(expanded), action: toggle)
            if expanded { content() }
        }
        .onChange(of: model.deckQuery) { _, _ in override = nil }
    }
}

/// A live readout is also a shortcut to the full controller test. Giving it
/// a place in the section order keeps it reachable below the last log row.
struct DeckControllerReadout: View {
    let name:String?
    let lines:[String]
    @EnvironmentObject private var model:BCDSettingsModel

    var body:some View {
        Button(action:model.showControllers) {
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Text(verbatim:name ?? deckText("未连接手柄", "No Controller Connected")).font(.headline)
                    Spacer()
                    Image(systemName:"chevron.right").font(.footnote.bold()).accessibilityHidden(true)
                }
                ForEach(lines.indices,id:\.self) { i in
                    Text(verbatim:lines[i]).font(.system(.footnote,design:.monospaced))
                        .foregroundStyle(BCDStyle.textSoft)
                }
            }
            .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
            .padding(14).frame(maxWidth:.infinity,minHeight:46,alignment:.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(DeckPress())
        .accessibilityHint(deckText("打开手柄详情与按键测试", "Open controller details and test buttons"))
        .bcdSettingsControl(BCDSettingsID.control(.developer,"readout"),action:model.showControllers)
    }
}

extension BCDSettingsModel {
    static let directorySearch="settings.directory.search"
    static let advancedSearch="settings.directory.advanced"
    // The right-aligned Done button lies directly above the player chips.
    // Geometric navigation skips the full-width controller switch on phones.
    private static let controllerOrder:[String] = {
        let slots=(0..<BCDPlayerSlots.count).flatMap { slot in
            ["players.\(slot).assign","players.\(slot).rumble"]
        }
        return (["done","watch"]+slots+["players.touch","players.reset","mapping"]).map { "controllers."+$0 }
    }()

    func steerControllers(_ move:BCDMove,focus:BCDFocus) -> Bool {
        guard let id=focus.focused,focus.ownsLayer(Self.controllersLayer) else { return false }
        let order=Self.controllerOrder.filter { focus.hasControl($0) }
        guard let i=order.firstIndex(of:id) else { return false }
        switch move {
        case .up: if i>0 { focus.focused=order[i-1] }
        case .down: if i+1<order.count { focus.focused=order[i+1] }
        case .left,.right: return false
        }
        return true
    }

    var directoryGroups:[BCDSettingsSection.Group] {
        BCDSettingsSection.directory(tab:selected.directoryTab,query:deckQuery,developerShown:developerShown)
    }

    var searchingDirectory: Bool { !DeckMenuSearch(deckQuery).isEmpty }

    func directoryMatch(in order: [String]) -> String? {
        guard let id = selected.searchTarget(deckQuery), order.contains(id) else { return nil }
        return id
    }

    func selectDirectoryTab(_ tab: DeckSettingsTab, focus: BCDFocus) {
        guard let section = tab.groups.first?.items.first else { return }
        if mode == .stacked { selected = section } else { choose(section) }
        focus.focused = BCDSettingsID.list(section)
    }

    func jumpDirectory(_ delta:Int,focus:BCDFocus) {
        guard let id=focus.focused, let current=BCDSettingsID.listSection(id) else {return}
        if searchingDirectory {
            if let target=BCDSettingsSection.Group.jump(from:current,by:delta,in:directoryGroups) {
                focus.focused=BCDSettingsID.list(target)
            }
        } else if let tab = DeckSettingsTab.allCases.nextTab(from: current.directoryTab, by: delta) {
            selectDirectoryTab(tab, focus: focus)
        }
    }

    func steerDirectory(_ move:BCDMove,focus:BCDFocus) -> Bool {
        guard let id=focus.focused else {return false}
        if id == DeckLanguagePicker.focusID {
            switch move {
            case .up: break
            case .down: focus.focused = Self.directorySearch
            case .left: DeckLanguagePicker.step(-1)
            case .right: DeckLanguagePicker.step(1)
            }
            return true
        }
        if id==Self.directorySearch {
            if move == .up { focus.focused = DeckLanguagePicker.focusID }
            if move == .down {
                focus.focused=visibleSections.first.map(BCDSettingsID.list) ?? Self.advancedSearch
            }
            return true
        }
        if id==Self.advancedSearch {
            if move == .up { focus.focused=Self.directorySearch }
            return true
        }
        if move == .up,let section=BCDSettingsID.listSection(id),section==visibleSections.first {
            focus.focused=Self.directorySearch
            return true
        }
        return false
    }

    func backEndsSearch(from id: String?) -> Bool {
        if id == Self.directorySearch || id == Self.advancedSearch { return true }
        guard !deckQuery.isEmpty else { return false }
        return id == DeckLanguagePicker.focusID || id.flatMap(BCDSettingsID.listSection) != nil
    }

    func leaveDirectorySearch(focus:BCDFocus) -> Bool {
        let id=focus.focused
        guard backEndsSearch(from: id) else { return false }
        let destination = id.flatMap(BCDSettingsID.listSection) ?? selected
        if mode == .stacked { selected = destination }
        deckQuery=""
        focus.focused=BCDSettingsID.list(destination)
        return true
    }
}

struct DeckSettingsLanguage: View {
    @EnvironmentObject private var model: BCDSettingsModel

    var body: some View {
        DeckLanguagePicker()
            .bcdFocusable(DeckLanguagePicker.focusID, cornerRadius: 12) { DeckLanguagePicker.step(1) }
            .onChange(of: DeckLanguage.current) { _, _ in model.installButtons() }
    }
}

struct DeckSettingsDirectory: View {
    let compact: Bool
    var showsLanguage = true
    @EnvironmentObject private var model: BCDSettingsModel
    @EnvironmentObject private var focus: BCDFocus
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.verticalSizeClass) private var vertical
    @FocusState private var editing:Bool
    @Namespace private var selection

    var body: some View {
        let groups=model.directoryGroups
        let shortResults = vertical == .compact && model.searchingDirectory && groups.count == 1
        VStack(spacing:0) {
            if showsLanguage {
                DeckSettingsLanguage().padding(.horizontal, compact ? 18 : 14)
            }
            search
            if !model.searchingDirectory {
                DeckOptionTabs(tabs: DeckSettingsTab.allCases, selected: model.selected.directoryTab,
                               prefix: "settings.directory.tab.") { tab in
                    editing = false
                    model.selectDirectoryTab(tab, focus: focus)
                }
                .padding(.horizontal, compact ? 18 : 14)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment:.leading,spacing:4) {
                        if groups.isEmpty { noResults }
                        ForEach(groups) { group in
                            if !shortResults {
                                Text(verbatim:group.title).font(.caption.bold()).tracking(0.8).foregroundStyle(BCDStyle.textSoft)
                                    .padding(.leading,12).padding(.top,group.id == groups.first?.id ? 0 : 8)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            ForEach(group.items) { item in row(item) }
                        }
                    }
                    .padding(.horizontal,compact ? 18 : 14).padding(.top,shortResults ? 2 : 10).padding(.bottom,24)
                }
                .scrollDismissesKeyboard(.interactively)
                .onScrollPhaseChange { _,phase in if phase == .interacting { focus.touched() } }
                .onAppear {
                    if model.selected != groups.first?.items.first {
                        proxy.scrollTo(BCDSettingsID.list(model.selected),anchor:.center)
                    }
                }
                .onChange(of: model.selected.directoryTab) { _, _ in
                    guard !model.searchingDirectory else { return }
                    proxy.scrollTo(BCDSettingsID.list(model.selected), anchor: .center)
                }
                .onChange(of:model.deckQuery) { _,_ in
                    guard let first=groups.first?.items.first else { return }
                    if !model.searchingDirectory {
                        proxy.scrollTo(BCDSettingsID.list(model.selected),anchor:.center)
                        return
                    }
                    proxy.scrollTo(BCDSettingsID.list(first),anchor:.top)
                }
                .onChange(of:focus.focused) { _,id in
                    if id != BCDSettingsModel.directorySearch { editing=false }
                    guard let id,focus.controllerActive,BCDSettingsID.listSection(id) != nil || id==BCDSettingsModel.advancedSearch else {return}
                    withAnimation(reduce ? nil : DeckInk.quick) { proxy.scrollTo(id,anchor:.center) }
                }
            }
        }
    }

    private var search: some View {
        let id=BCDSettingsModel.directorySearch
        return HStack(spacing:7) {
            TextField(deckText("搜索设置", "Search settings"),text:$model.deckQuery,
                      prompt:Text("\(Image(systemName:"magnifyingglass"))  \(deckText("搜索设置", "Search settings"))").foregroundColor(BCDStyle.textSoft))
                .accessibilityIdentifier(id)
                .focused($editing)
                .padding(.leading,12)
                .frame(minHeight:44)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit {
                    editing=false
                    if model.searchingDirectory, !compact, !focus.controllerActive, let first = model.visibleSections.first {
                        // A committed touch search can change the split view's
                        // detail. Typing alone must not dismiss an active page.
                        model.choose(first)
                    } else {
                        focus.focused=model.visibleSections.first.map(BCDSettingsID.list) ?? BCDSettingsModel.advancedSearch
                    }
                }
            if !model.deckQuery.isEmpty {
                Button {
                    model.deckQuery=""
                    editing=true
                } label: {
                    Image(systemName:"xmark.circle.fill").frame(width:44,height:44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(deckText("清空设置搜索", "Clear Settings Search"))
            }
        }
        .padding(.trailing,4).frame(minHeight:44)
        .background(BCDStyle.surfaceRaised,in:RoundedRectangle(cornerRadius:12))
        .contentShape(Rectangle())
        .onTapGesture { editing=true }
        .bcdFocusable(id,cornerRadius:12) { editing=true }
        .padding(.horizontal,compact ? 18 : 14).padding(.vertical,5)
        .onChange(of:model.deckSearchRequest) { _,_ in editing=true }
        .onChange(of:editing) { _,active in if active { focus.focused=id } }
    }

    private var noResults: some View {
        let id=BCDSettingsModel.advancedSearch
        let open={
            editing=false
            let query=model.deckQuery.trimmingCharacters(in:.whitespacesAndNewlines)
            model.deckQuery=""
            // A typed directory search belongs to this visit. Keep the
            // engine's persistent "more options" shortcut separate.
            model.openAll("")
            model.optionFilter.fromDirectory = true
            model.optionFilter.query = query
        }
        return VStack(alignment:.leading,spacing:8) {
            Text(deckText("没有匹配的设置页面", "No matching settings pages")).font(.subheadline).foregroundStyle(BCDStyle.textSoft)
            Button(action:open) {
                Label(deckText("在高级设置中搜索", "Search Advanced Settings"),systemImage:"magnifyingglass").frame(minHeight:44)
            }
            .bcdFocusable(id,action:open).id(id).accessibilityIdentifier(id)
        }.padding(.horizontal,8).padding(.top,8)
    }

    private func row(_ item:BCDSettingsSection) -> some View {
        let id=BCDSettingsID.list(item)
        let selected=item==model.selected && !compact
        return Button {
            editing=false
            withAnimation(reduce ? nil : DeckInk.quick) { model.choose(item) }
        } label: {
            HStack(spacing:12) {
                if !type.isAccessibilitySize {
                    Image(systemName:item.symbol)
                        .font(.system(size:17,weight:.medium))
                        .foregroundStyle(selected || compact ? BCDStyle.lavender : BCDStyle.textSoft).frame(width:24)
                        .accessibilityHidden(true)
                }
                VStack(alignment:.leading,spacing:2) {
                    Text(verbatim:item.deckLabel.0).font(.body.weight(selected ? .bold : .medium))
                    if compact && !type.isAccessibilitySize {
                        Text(verbatim:item.deckLabel.1).font(.footnote).foregroundStyle(BCDStyle.textSoft)
                    }
                }.fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
                if compact { Image(systemName:"chevron.right").font(.footnote.bold()).foregroundStyle(BCDStyle.textSoft).accessibilityHidden(true) }
            }
            .padding(.horizontal,12).padding(.vertical,compact ? 7 : 5)
            .frame(maxWidth:.infinity,minHeight:45,alignment:.leading)
            .foregroundStyle(BCDStyle.text)
            .contentShape(Rectangle())
            .background {
                if selected {
                    RoundedRectangle(cornerRadius:11).fill(BCDStyle.violet.opacity(0.13))
                        .matchedGeometryEffect(id:"settings.active",in:selection)
                } else if compact {
                    RoundedRectangle(cornerRadius:13).fill(BCDStyle.surfaceRaised)
                }
            }
        }
        .buttonStyle(DeckPress()).bcdFocusable(id,cornerRadius:12) { editing=false; model.open(item) }
        .id(id).accessibilityIdentifier(id).accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(Text(verbatim:compact && !type.isAccessibilitySize ? "" : item.deckLabel.1))
    }
}
