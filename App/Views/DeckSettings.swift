// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

extension EnvironmentValues {
    @Entry var deckFullOptionNotes = true
}

extension BCDSettingsSection {
    typealias Group = DeckMenuGroup<BCDSettingsSection>
    static var deckGroups: [Group] { [
        Group(deckText("常用设置", "General"),[.accounts,.storage,.controls,.graphics,.memory,.jit]),
        Group(deckText("游戏与兼容性", "Games & Compatibility"),[.recommended,.dock,.dotnet,.vcruntime,.gecko]),
        Group(deckText("应用与高级设置", "App & Advanced"),[.appearance,.all,.developer]),
        Group(deckText("诊断与支持", "Diagnostics & Support"),[.logs,.feedback,.updates,.about])
    ] }

    var deckLabel: (String,String) { labels(in: .current) }

    private func labels(in language: DeckLanguage) -> (String, String) {
        switch self {
        case .accounts: (deckText("商店与账号", "Stores & Accounts", in: language),deckText("连接 Steam、Epic 和 GOG，管理账号与云存档", "Connect Steam, Epic and GOG. Manage accounts and cloud saves.", in: language))
        case .storage: (deckText("存储与安装", "Storage & Installation", in: language),deckText("管理本机与外置存储空间", "Manage internal and external storage", in: language))
        case .controls: (deckText("控制与输入", "Controls & Input", in: language),deckText("手柄、指针、键盘和触控布局", "Controllers, pointer, keyboard and touch layouts", in: language))
        case .graphics: (deckText("图形与显示", "Graphics & Display", in: language),deckText("分辨率和帧率上限。超分可在每款游戏的详情页设置。", "Resolution and frame rate limit. Set upscaling per game.", in: language))
        case .memory: (deckText("内存与性能", "Memory & Performance", in: language),deckText("内存限制、同步、省电模式和后台运行", "Memory limits, sync, power saving and background activity", in: language))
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
        case .accounts: "账户 登录 登出 注销 云同步 account login log in logout sign in sign out cloud sync"
        case .storage: "磁盘 空间 文件夹 硬盘 路径 下载 disk space folder drive path download"
        case .controls: "控制器 手柄测试 摇杆 操控 鼠标 按键 映射 触屏 游戏悬浮栏 快捷栏 虚拟键鼠 触控方案 手势 自定义 组合键 框选 即时战略 角色扮演 视觉小说 翻页 热切换 gamepad controller gamepad test joystick stick mouse buttons mapping touchscreen floating bar shortcuts touch profiles virtual keyboard gestures box select RTS CRPG visual novel swipe hot swap"
        case .graphics: "画面 桌面和工具的屏幕方向 横屏 锁定横屏 横屏锁定 竖屏 自动旋转 跟随设备 帧数 限帧 实验性 screen resolution frame rate limit FPS MetalFX Metal3 Metal4 Metal 4 experimental landscape desktop and tool orientation lock portrait rotate follow device"
        case .memory: "提高内存上限 内存授权 签名 续签 后台下载 后台声音 电池 Increased Memory Limit entitlement signing renewal RAM CPU background download audio battery"
        case .jit: "即时编译 配对文件 本机通道 just in time pairing file LocalDevVPN WireGuard local tunnel"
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

    static func directory(query:String, developerShown:Bool) -> [Group] {
        let search=DeckMenuSearch(query)
        return deckGroups.compactMap { group in
            group.keeping { item in
                guard item != .developer || developerShown else { return false }
                guard !search.isEmpty else { return true }
                let zh = item.labels(in: .chinese)
                let en = item.labels(in: .english)
                return search.matches([zh.0, en.0, zh.1, en.1, item.keywords, item.rawValue].joined(separator: " "))
            }
        }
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
        BCDSettingsSection.directory(query:deckQuery,developerShown:developerShown)
    }

    func jumpDirectory(_ delta:Int,focus:BCDFocus) {
        guard let id=focus.focused,let current=BCDSettingsID.listSection(id),
              let target=BCDSettingsSection.Group.jump(from:current,by:delta,in:directoryGroups) else {return}
        focus.focused=BCDSettingsID.list(target)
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

    func leaveDirectorySearch(focus:BCDFocus) -> Bool {
        let id=focus.focused
        let inSearch=id==Self.directorySearch || id==Self.advancedSearch
        guard inSearch || (!deckQuery.isEmpty && id.flatMap(BCDSettingsID.listSection) != nil) else {return false}
        deckQuery=""
        focus.focused=BCDSettingsID.list(id.flatMap(BCDSettingsID.listSection) ?? selected)
        return true
    }
}

struct DeckSettingsDirectory: View {
    let compact: Bool
    @EnvironmentObject private var model: BCDSettingsModel
    @EnvironmentObject private var focus: BCDFocus
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.dynamicTypeSize) private var type
    @FocusState private var editing:Bool
    @Namespace private var selection

    var body: some View {
        let groups=model.directoryGroups
        VStack(spacing:0) {
            DeckLanguagePicker()
                .bcdFocusable(DeckLanguagePicker.focusID, cornerRadius: 12) { DeckLanguagePicker.step(1) }
                .padding(.horizontal, compact ? 18 : 14)
                .onChange(of: DeckLanguage.current) { _, _ in model.installButtons() }
            search
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment:.leading,spacing:compact ? 7 : 4) {
                        if groups.isEmpty { noResults }
                        ForEach(groups) { group in
                            Text(verbatim:group.title).font(.caption.bold()).tracking(0.8).foregroundStyle(BCDStyle.textSoft)
                                .padding(.leading,12).padding(.top,group.id == groups.first?.id ? 0 : 14)
                                .padding(.bottom,3).accessibilityAddTraits(.isHeader)
                            ForEach(group.items) { item in row(item) }
                        }
                    }
                    .padding(.horizontal,compact ? 18 : 14).padding(.top,10).padding(.bottom,24)
                }
                .scrollDismissesKeyboard(.interactively)
                .onScrollPhaseChange { _,phase in if phase == .interacting { focus.touched() } }
                .onAppear {
                    if model.selected != .accounts { proxy.scrollTo(BCDSettingsID.list(model.selected),anchor:.center) }
                }
                .onChange(of:model.deckQuery) { _,_ in
                    guard let first=groups.first?.items.first else { return }
                    if !model.visibleSections.contains(model.selected) {
                        model.focusMoved(to:BCDSettingsID.list(first))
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
                    focus.focused=model.visibleSections.first.map(BCDSettingsID.list) ?? BCDSettingsModel.advancedSearch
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
            model.openAll(query)
        }
        return VStack(alignment:.leading,spacing:8) {
            Text(deckText("没有匹配的设置页面", "No matching settings pages")).font(.subheadline).foregroundStyle(BCDStyle.textSoft)
            Button(action:open) {
                Label(deckText("在高级设置中搜索", "Search Advanced Settings"),systemImage:"magnifyingglass").frame(minHeight:44)
            }
            .bcdFocusable(id,action:open).id(id)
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
                VStack(alignment:.leading,spacing:5) {
                    Text(verbatim:item.deckLabel.0).font(.body.weight(selected ? .bold : .medium))
                    if compact && !type.isAccessibilitySize {
                        Text(verbatim:item.deckLabel.1).font(.footnote).foregroundStyle(BCDStyle.textSoft)
                    }
                }.fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
                if compact { Image(systemName:"chevron.right").font(.footnote.bold()).foregroundStyle(BCDStyle.textSoft).accessibilityHidden(true) }
            }
            .padding(.horizontal,12).padding(.vertical,compact ? 12 : 5)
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
