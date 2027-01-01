// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Keep the engine's confirmation, DLC, backup, install and cloud semantics.
/// This surface contains no separate "fast" entry bypassing those checks.
struct DeckDetails: View {
    typealias Choice = BCDGamePagePlan.Choice
    let game: BCDGame
    @ObservedObject var model: BCDGamePageModel
    let embedded: Bool
    let from: String
    let options: Bool
    let close: () -> Void
    let configure: () -> Void
    let cloudSaves: () -> Void
    let tune: () -> Void
    let achievements: (BCDAchievementRoute) -> Void
    let restoreControls: () -> Void
    @EnvironmentObject private var focus: BCDFocus
    @EnvironmentObject private var store: BCDStore
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.dynamicTypeSize) private var type
    @State private var explainEdition=false
    @State private var checkingCPU:Int?
    @State private var cpuNotice:String?
    @State private var hasFX=false
    @State private var memoryGuide=false
    @State private var fxSummary=""
    @State private var fxGuide: String?
    @State private var fxContext: DeckFXSession?
    @State private var issue: String?
    @State private var organize=false
    @State private var filePanel=false
    @State private var windowsFonts=false
    @State private var confirmedTool: DeckToolRun?
    @State private var navigationOwner=UUID()
    @State private var scrolled=false
    @State private var product:DeckSteamLink?
    private var hub: DeckHub { store.deck }
    private var pinned: Bool { hub.collections.favorites.contains(game.id) }
    private func toggle() { hub.changeCollections(from: .details) { $0.toggle(game.id) } }
    private var configured: Bool { game.state.isInstalled }
    private var canUninstall: Bool {
        // Imported games may offer library removal or folder deletion only.
        guard case .uninstall = model.details.removal else { return false }
        return configured && !game.isWindowsDesktop && !model.details.updating
    }
    private func requestUninstall() {
        guard canUninstall, model.pending == nil else { return }
        model.request(.uninstall)
    }
    private func loadFX(open: Bool = false) {
        fxGuide=nil
        guard configured, !game.thirtyTwoBit, !game.isWindowsDesktop else { hasFX=false; return }
        do {
            let session=try DeckFXSession.open(model)
            hasFX=true
            if session.problem(session.saved) == nil,
               let plan = try? session.saved.plan(resolution:session.resolution,screen:session.screen).get() {
                fxSummary=session.saved.friendly+"  ·  "+session.saved.sourceTitle+"  ·  "+plan.labels
                if session.saved.bridged { fxGuide=plan.shortGuide(wukong:session.wukong,path:session.saved.source) }
            } else {
                fxSummary=session.saved.enabled ? deckText("请检查设置", "Check Settings") : deckText("关闭 · 可在「游戏选项 › 推荐 › 超分」选择纯空域超分", "Off · For spatial upscaling alone, open Upscaling on the first tab of Game Options")
            }
            if open { fxContext=session }
        } catch let reason as DeckFXWriteError {
            hasFX=reason != .unsupported
            if hasFX { issue=reason.message }
        } catch { issue=DeckFXWriteError.unavailable.message }
    }

    var body: some View {
        GeometryReader { geo in
            let safe=geo.safeAreaInsets
            let inset=embedded ? 0 : max(safe.leading,safe.trailing)
            let m=DeckMetrics(width:geo.size.width + 2*inset,height:geo.size.height,
                              accessibility:type.isAccessibilitySize,inset:inset)
            let plan=model.plan
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment:.leading, spacing:0) {
                        top(plan,m).id("game.top")
                        VStack(alignment:.leading,spacing:m.compact ? 13 : 20) {
                            if let line=plan.installLine {
                                Text(verbatim:line).font(.callout).foregroundStyle(DeckInk.muted)
                                    .fixedSize(horizontal:false,vertical:true)
                                    .accessibilityIdentifier("detail.installSpace")
                            }
                            if let version=model.details.deckEdition { edition(version,m) }
                            #if !IDECK_PREVIEW
                            if model.details.deckMacCheckAvailable,let id=game.deckSteamID {
                                checkArchitecture(id,m)
                            }
                            #endif
                            if let progress=plan.progress { transfer(progress) }
                            warnings(plan.notes)
                            if m.width - 2*m.margin > 750 && !type.isAccessibilitySize {
                                HStack(alignment:.top,spacing:20) {
                                    tools(plan,m)
                                    facts.frame(width:min(391,m.width*0.36))
                                }
                            } else {
                                tools(plan,m)
                                facts
                            }
                        }
                        .padding(.horizontal,m.margin)
                        .padding(.bottom,29)
                        .padding(.top,8)
                    }
                }
                .scrollIndicators(.hidden)
                .onScrollGeometryChange(for:Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 22 }
                    action: { _,value in scrolled=value }
                .onScrollPhaseChange { _,phase in if phase == .interacting { focus.touched() } }
                .padding(.bottom,focus.controllerActive && !focus.hints.isEmpty ? 48 : 0)
                .overlay(alignment:.top) { floatingBar(m) }
                .onAppear { focus.setNavigator("game.",owner:navigationOwner,move:move) }
                .onDisappear { focus.removeNavigator("game.",owner:navigationOwner) }
                .onChange(of:focus.focused) { _,id in
                    guard focus.controllerActive,focus.ownsLayer("game."),let id,id.hasPrefix("game.") else { return }
                    let top=["game.main","game.options","game.favorite","game.back","game.uninstall"].contains(id)
                    withAnimation(reduce ? nil : DeckInk.quick) {
                        reader.scrollTo(top ? "game.top" : id, anchor:top ? .top : .center)
                    }
                }
            }
            .environment(\.deck,m)
            .ignoresSafeArea(.container,edges:embedded ? [] : .horizontal)
        }
        .background(DeckInk.base.ignoresSafeArea())
        // The options sheet beside this artwork has its own appearance.
        .environment(\.colorScheme, .dark)
        .foregroundStyle(DeckInk.shell)
        .tint(DeckInk.active)
        .statusBarHidden(true)
        .task(id:game.id) {
            explainEdition=false
            checkingCPU=nil
            cpuNotice=nil
            loadFX()
            #if IDECK_PREVIEW
            if UserDefaults.standard.bool(forKey:"DeckFiles"), DeckGameFiles.canOpen(game, model:model) {
                try? await Task.sleep(for:.milliseconds(500))
                if !Task.isCancelled { filePanel=true }
            }
            if UserDefaults.standard.bool(forKey:"DeckFX") {
                try? await Task.sleep(for:.milliseconds(600))
                if !Task.isCancelled { loadFX(open:true) }
            }
            #endif
        }
        .onChange(of:configured) { _,_ in loadFX() }
        .onChange(of:model.settingsShown) { _,now in if !now { loadFX() } }
        .sheet(isPresented:$memoryGuide,onDismiss:restoreControls) {
            DeckMemoryGuide().environmentObject(focus)
        }
        .sheet(item:$fxContext,onDismiss:{
            loadFX()
            restoreControls()
        }) { context in
            DeckFXPanel(context:context)
                .presentationDetents([.large]).presentationDragIndicator(.visible)
                .environmentObject(focus)
        }
        .fullScreenCover(item:$product,onDismiss:{
            focus.enabled=true
            restoreControls()
        }) { destination in
            DeckSteamWebsite(destination:destination).ignoresSafeArea()
        }
        .deckCollectionAlert(hub, from: .details)
        .sheet(isPresented:$organize,onDismiss:restoreControls) {
            DeckOrganize(game:game).environment(hub).environmentObject(focus)
        }
        .sheet(isPresented:$filePanel,onDismiss:{
            focus.enabled=true
            restoreControls()
            if let request=confirmedTool {
                confirmedTool=nil
                close()
                DeckGameFiles.submit(request)
            }
        }) {
            DeckFilePanel(game) { confirmedTool=$0 }
        }
        .sheet(isPresented:$windowsFonts,onDismiss:{ focus.enabled=true; restoreControls() }) {
            DeckFontPanel()
        }
    }

    private func floatingBar(_ m:DeckMetrics) -> some View {
        HStack {
            if !embedded {
                Button(action:close) {
                    Image(systemName:"chevron.left").font(.system(size:19,weight:.semibold))
                        .frame(width:44,height:44).contentShape(Circle())
                }
                .buttonStyle(DeckPress()).deckControlGroup()
                .bcdFocusable("game.back",cornerRadius:22,action:close)
                .accessibilityLabel(deckText("返回", "Back"))
                .accessibilityHint(Text(verbatim:from))
                .accessibilityIdentifier("detail.back")
            }
            Spacer()
            Button(action:toggle) {
                HStack(spacing:8) {
                    if focus.controllerActive {
                        Text(verbatim:"Y").font(.system(size:14,weight:.bold,design:.rounded))
                            .frame(width:22,height:22).foregroundStyle(.black)
                            .background(.yellow,in:Circle()).accessibilityHidden(true)
                    }
                    Image(systemName:pinned ? "star.fill" : "star").font(.system(size:19,weight:.medium))
                        .foregroundStyle(pinned ? DeckInk.active : DeckInk.shell)
                }
                .padding(.horizontal,focus.controllerActive ? 13 : 0)
                .frame(minWidth:44,minHeight:44).contentShape(Capsule())
            }
            .buttonStyle(DeckPress()).deckControlGroup()
            .bcdFocusable("game.favorite",cornerRadius:22,action:toggle)
            .accessibilityLabel(pinned ? deckText("取消收藏", "Remove from Favorites") : deckText("加入收藏", "Add to Favorites"))
            .accessibilityIdentifier("detail.favorite")
            if canUninstall {
                Button(role:.destructive, action:requestUninstall) {
                    HStack(spacing:7) {
                        if !type.isAccessibilitySize {
                            Image(systemName:"trash").accessibilityHidden(true)
                        }
                        Text(verbatim:deckText("卸载", "Uninstall"))
                            .lineLimit(1).minimumScaleFactor(0.5)
                    }
                    .font(.subheadline.bold()).foregroundStyle(DeckInk.danger)
                    .padding(.horizontal,15).frame(minHeight:44).contentShape(Capsule())
                }
                .buttonStyle(DeckPress()).deckControlGroup()
                .bcdFocusable("game.uninstall",cornerRadius:22,action:requestUninstall)
                .accessibilityIdentifier("detail.uninstall")
                .accessibilityHint(deckText("卸载前会请你确认。", "Asks for confirmation before uninstalling."))
            }
        }
        .padding(.horizontal,m.margin)
        .padding(.top,embedded ? 3 : (m.compact ? 8 : 14))
        .background {
            if scrolled {
                // Keep content that has scrolled above the controls out of the status area.
                LinearGradient(stops:[.init(color:DeckInk.base,location:0),
                    .init(color:DeckInk.base,location:0.865),
                    .init(color:.clear,location:1)],startPoint:.top,endPoint:.bottom)
                    .padding(.bottom,-14)
                    .ignoresSafeArea(.container,edges:embedded ? [] : .top)
                    .allowsHitTesting(false)
            }
        }
    }

    // The hero, the action column and the facts column aren't a single
    // geometric grid. Keep all actions reachable even while scrolled.
    private func move(_ direction:BCDMove) -> Bool {
        guard focus.ownsLayer("game."),let current=focus.focused else {return false}
        let live=focus.visibleControls("game.")
        let header=["game.back","game.favorite","game.uninstall"].filter(live.contains)
        let buttons=["game.main","game.options"].filter(live.contains)
        var below=live.filter { $0.hasPrefix("game.fix.") || $0.hasPrefix("game.other.") ||
            ["game.files","game.fonts","game.metalfx","game.tune","game.achievements","game.organize"].contains($0) }
        if live.contains("game.store") { below.append("game.store") }
        let stacked=buttons.count==2 && (focus.frame(of:buttons[0])?.maxY ?? 0) <= (focus.frame(of:buttons[1])?.minY ?? -1)
        let editions=live.filter { $0.hasPrefix("game.edition.") }
        var rows=([header]+(stacked ? buttons.map {[$0]} : [buttons])).filter{!$0.isEmpty}
        if live.contains("game.cloud") { rows.append(["game.cloud"]) }
        for key in editions {
            if let last=rows.last?.last,last.hasPrefix("game.edition."),
               let a=focus.frame(of:last),let b=focus.frame(of:key),abs(a.midY-b.midY)<16 {
                rows[rows.count-1].append(key)
            } else { rows.append([key]) }
        }
        rows += below.map{[$0]}
        guard let y=rows.firstIndex(where:{$0.contains(current)}),let x=rows[y].firstIndex(of:current) else {return false}
        var target=current
        switch direction {
        case .up,.down:
            let next=y+(direction == .up ? -1 : 1)
            if rows.indices.contains(next) { target=rows[next][min(x,rows[next].count-1)] }
        case .left,.right:
            let next=x+(direction == .left ? -1 : 1)
            if rows[y].indices.contains(next) { target=rows[y][next] }
            else if below.contains(current) {
                if current=="game.store",direction == .left {target=below.dropLast().last ?? current}
                else if direction == .right, below.last=="game.store" {target="game.store"}
            }
        }
        if target != current { focus.focused=target }
        return true
    }

    private func gameStatus(stacked:Bool) -> some View {
        let layout=stacked ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)) : AnyLayout(HStackLayout(spacing:10))
        return layout {
            Text(verbatim:game.deckSource.uppercased()).tracking(1.25).foregroundStyle(DeckInk.muted)
            if !type.isAccessibilitySize {
                Image(systemName:game.deckStatusSymbol).foregroundStyle(game.deckStatusColor)
            }
            Text(verbatim:game.deckState).foregroundStyle(game.deckStatusColor)
        }.font(.caption.bold())
    }

    private func top(_ plan:BCDGamePagePlan,_ m:DeckMetrics) -> some View {
        // Give the install estimate and warning space below the actions at large text sizes.
        let tight=m.stackActions && plan.installLine != nil && plan.notes.contains(where:\.warning)
        return VStack(alignment:.leading,spacing:tight ? 8 : m.compact ? 9 : 14) {
            Color.clear.frame(height:44).accessibilityHidden(true)
            if tight {
                ViewThatFits(in:.horizontal) {
                    gameStatus(stacked:false).fixedSize(horizontal:true,vertical:false)
                    gameStatus(stacked:true)
                }
            } else {
                Spacer(minLength:m.compact ? 0 : m.upright ? 51 : 32)
                gameStatus(stacked:type.isAccessibilitySize)
            }
            Text(verbatim:game.title)
                .font(.system(size:m.compact ? 28 : m.upright ? 32 : min(59,0.048*m.width),weight:.bold))
                .frame(maxWidth:m.upright ? .infinity : m.width*0.69,alignment:.leading)
                .shadow(color:.black.opacity(0.45),radius:9,y:3)
                .lineLimit(2).minimumScaleFactor(0.68).accessibilityAddTraits(.isHeader)
            let layout=m.stackActions ? AnyLayout(VStackLayout(alignment:.leading,spacing:10)) : AnyLayout(HStackLayout(spacing:12))
            layout {
                if let main=plan.main { choice(main,id:"game.main",primary:true,small:m.compact || m.upright) }
                if options {
                    DeckAction(name:deckText("游戏选项", "Game Options"),symbol:"slider.horizontal.3",tone:.subdued,small:m.compact || m.upright,action:configure)
                        .bcdFocusable("game.options",cornerRadius:11,action:configure).id("game.options")
                        .accessibilityIdentifier("detail.options")
                }
                if !m.stackActions { Spacer(minLength:0) }
            }
            if configured, let status = model.details.deckCloudStatus {
                cloudButton(status)
            }
            if let fxGuide {
                Label(fxGuide,systemImage:"display.2").font(.footnote.weight(.medium))
                    .foregroundStyle(DeckInk.active).fixedSize(horizontal:false,vertical:true)
                    .accessibilityIdentifier("detail.fx.guidance")
            }
            if let id = game.deckSteamID, DeckLaunchProfile.supported(id) {
                DeckLaunchWatch(steamID:id,expanded:!m.compact)
            }
        }
        .padding(.horizontal,m.margin)
        .padding(.top,embedded ? 3 : 14)
        .padding(.bottom,tight ? 8 : m.compact ? 11 : 24)
        .frame(maxWidth:.infinity,minHeight:tight ? nil : m.compact ? m.height*0.56 : min(470,max(305,m.height*0.485)),alignment:.bottomLeading)
        .background {
            BCDGameArt(game:game,kind:.hero,showTitle:false)
                .overlay(LinearGradient(colors:[DeckInk.base.opacity(0.79),DeckInk.base.opacity(0.06)],startPoint:.leading,endPoint:.trailing))
                .overlay(LinearGradient(colors:[DeckInk.base.opacity(0.05),.clear,DeckInk.base],startPoint:.top,endPoint:.bottom))
                .clipped().accessibilityHidden(true)
        }
    }

    private func cloudButton(_ status: DeckCloudStatus) -> some View {
        Button(action: cloudSaves) {
            HStack(spacing: 10) {
                DeckCloudSaves(status: status)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(DeckInk.muted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 13).padding(.vertical, 9)
            .frame(maxWidth: 480, minHeight: 46)
            .background(DeckInk.inset.opacity(0.9), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(DeckPress())
        .bcdFocusable("game.cloud", cornerRadius: 12, action: cloudSaves)
        .id("game.cloud").accessibilityIdentifier("game.cloud")
        .accessibilityLabel(Text(verbatim: status.title))
        .accessibilityValue(Text(verbatim: status.detail))
        .accessibilityHint(deckText("查看存档详情和同步选项", "Review saves and sync options"))
    }

    private func choice(_ item:Choice,id:String,primary:Bool = false,small:Bool = false) -> some View {
        let run={ model.request(item.action) }
        let play=item.action == .play
        let tone:DeckAction.Tone = play ? .play : (item.action == .cancelDownload ? .danger : primary ? .primary : .subdued)
        return DeckAction(name:translated(item),symbol:item.symbol,tone:tone,small:small,action:run)
            .bcdFocusable(id,cornerRadius:11,action:run).id(id).accessibilityIdentifier(id)
    }
    private func translated(_ item: Choice) -> String {
        switch item.action {
        case .play:
            if model.details.deckMacAttempt { return deckText("尝试运行", "Try Running") }
            return game.isWindowsDesktop ? deckText("进入桌面", "Open Desktop") : deckText("开始游戏", "Play")
        case .install:
            if item.title == "Install",model.details.deckEdition != nil {
                return model.details.deckMacInstall ? deckText("安装 Mac 版", "Install for Mac") : deckText("安装 Windows 版", "Install for Windows")
            }
            return ["Install":deckText("安装", "Install"),"This device":deckText("本机存储", "On This Device"),"External drive":deckText("外置存储", "External Drive")][item.title] ?? item.title
        case .pause: return deckText("暂停", "Pause")
        case .resume: return item.title=="Try again" ? deckText("重试", "Try Again") : deckText("继续下载", "Resume")
        case .repair: return deckText("修复", "Repair")
        case .update: return item.title.replacingOccurrences(of:"Update",with:deckText("更新", "Update"))
        case .cancelDownload: return deckText("停止下载", "Stop Download")
        case .enableJIT: return deckText("开启 JIT", "Enable JIT")
        case .signIn: return deckText("登录", "Sign In")
        case .syncCloud: return deckText("同步存档", "Sync Saves")
        case .turnOnCloud: return deckText("启用云存档", "Enable Cloud Saves")
        default: return item.title
        }
    }
    // Both the shortcut and Options use the same setting and backend.
    // A selection refreshes estimates and DLC. Only Install starts a transfer.
    @ViewBuilder private func edition(_ row:BCDGameSetting,_ m:DeckMetrics) -> some View {
        if row.choices.isEmpty {
            let more={ explainEdition.toggle() }
            VStack(alignment:.leading,spacing:5) {
                if !configured {
                    Label(row.value,systemImage:"lock").font(.subheadline.bold())
                } else {
                    Button(action:more) {
                        HStack(spacing:9) {
                            Image(systemName:"lock").font(.callout)
                            Text(verbatim:row.value).font(.subheadline.bold()).foregroundStyle(.white)
                            Text(deckText("如何切换版本", "How to Switch Versions")).font(.subheadline)
                            Image(systemName:explainEdition ? "chevron.up" : "chevron.down").font(.caption.bold())
                        }.foregroundStyle(DeckInk.active).frame(minHeight:44).contentShape(Rectangle())
                    }
                    .buttonStyle(DeckPress()).bcdFocusable("game.edition.help",cornerRadius:9,action:more)
                    .accessibilityIdentifier("game.edition.help").id("game.edition.help")
                }
                if let note=row.note,explainEdition || !configured {
                    Text(verbatim:note).font(.callout).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
                }
            }
        } else {
            let values=row.choices.filter { $0.value != row.defaultValue }
            let selected=row.isDefault ? (model.details.deckMacInstall ? "macos" : "windows") : row.value
            let stack=type.isAccessibilitySize || (values.count>2 && m.width<680)
            let layout=stack ? AnyLayout(VStackLayout(alignment:.leading,spacing:7)) : AnyLayout(HStackLayout(spacing:8))
            VStack(alignment:.leading,spacing:7) {
                HStack(spacing:10) {
                    Text(deckText("游戏版本", "Game Version")).font(.callout.bold()).fixedSize(horizontal:!type.isAccessibilitySize,vertical:true)
                    if row.isDefault {
                        Text(deckText("自动选择", "Automatic")).font(.subheadline).foregroundStyle(DeckInk.muted)
                    } else {
                        let reset={
                            if focus.controllerActive { focus.focused="game.edition."+selected }
                            model.request(.set(row.id,row.defaultValue))
                        }
                        Button(action:reset) {
                            HStack(spacing:5) {
                                Image(systemName:"arrow.counterclockwise").accessibilityHidden(true)
                                Text(deckText("恢复自动", "Reset to Automatic"))
                            }
                            .font(.subheadline).fixedSize(horizontal:!type.isAccessibilitySize,vertical:true)
                            .foregroundStyle(DeckInk.active).frame(minHeight:44).contentShape(Rectangle())
                        }
                        .buttonStyle(DeckPress()).bcdFocusable("game.edition.auto",cornerRadius:9,action:reset)
                        .accessibilityIdentifier("game.edition.auto").id("game.edition.auto")
                    }
                    Spacer(minLength:0)
                }.frame(minHeight:44)
                layout {
                    ForEach(values) { item in
                        let checked=item.value==selected
                        let id="game.edition."+item.value
                        let choose={ model.request(.set(row.id,item.value)) }
                        Button(action:choose) {
                            HStack(spacing:8) {
                                Image(systemName:checked ? "checkmark.circle.fill" : "circle").accessibilityHidden(true)
                                Text(verbatim:item.label).font(.subheadline.weight(.semibold)).fixedSize(horizontal:false,vertical:true)
                            }
                            .frame(minHeight:44).padding(.horizontal,15)
                            .foregroundStyle(checked ? DeckInk.base : .white)
                            .background(checked ? DeckInk.active : DeckInk.inset,in:RoundedRectangle(cornerRadius:11))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(DeckPress()).bcdFocusable(id,cornerRadius:11,action:choose).id(id)
                        .accessibilityIdentifier(id).accessibilityAddTraits(checked ? [.isSelected] : [])
                        .accessibilityHint(deckText("只切换版本，点安装后才会下载", "Changing versions won’t download anything until you tap Install."))
                    }
                }
                Text(deckText("也可在「游戏选项 › 推荐 › 下载 › 游戏版本」更改。", "You can also select Download › Game Version on the first tab in Game Options.")).font(.footnote)
                    .foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
            }
        }
    }

    #if !IDECK_PREVIEW
    private func checkArchitecture(_ id:Int,_ m:DeckMetrics) -> some View {
        let running=checkingCPU==id
        let check={
            cpuNotice=nil
            checkingCPU=checkingCPU==id ? nil : id
        }
        let layout=m.width<665 || type.isAccessibilitySize ?
            AnyLayout(VStackLayout(alignment:.leading,spacing:5)) : AnyLayout(HStackLayout(spacing:12))
        return layout {
            Button(action:check) {
                HStack(spacing:7) {
                    if running { ProgressView().controlSize(.small) }
                    else { Image(systemName:"cpu").accessibilityHidden(true) }
                    Text(running ? deckText("取消检测", "Cancel Check") : deckText("检测 Mac 架构", "Check Mac Architecture")).font(.subheadline.bold())
                }
                .foregroundStyle(DeckInk.active).frame(minHeight:44).contentShape(Rectangle())
            }
            .buttonStyle(DeckPress()).bcdFocusable("game.edition.check",cornerRadius:9,action:check)
            .id("game.edition.check").accessibilityIdentifier("game.edition.check")
            .accessibilityHint(deckText("从 Steam 读取清单和少量程序数据，不会安装游戏", "Reads a Steam manifest and small parts of the executable without installing the game"))
            Text(verbatim:cpuNotice ?? (running ? deckText("正在读取 Steam 清单和程序头…", "Reading the Steam manifest and executable headers…") :
                deckText("联网读取 Steam 清单和少量程序数据，不会安装游戏。", "Reads a Steam manifest and small parts of the executable online without installing the game.")))
                .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
        }
        .task(id:checkingCPU) {
            guard checkingCPU==id else { return }
            defer { if !Task.isCancelled,checkingCPU==id { checkingCPU=nil } }
            do {
                _ = try await SteamOwnedLibrary.shared.deckCheckMac(id)
                guard !Task.isCancelled,checkingCPU==id else { return }
                if focus.controllerActive,focus.focused=="game.edition.check" { focus.focused="game.main" }
                model.reload()
            } catch {
                guard !Task.isCancelled,checkingCPU==id else { return }
                switch error {
                case DeckMacProbe.Failure.unknown:
                    cpuNotice=deckText("从程序头无法确认架构。可手动选择版本，安装后会再检查。",
                            "Couldn’t identify the architecture from the header. Select a version manually. It will be checked again after installation.")
                case DeckMacProbe.Failure.stale:
                    cpuNotice=deckText("游戏或账号信息已变化。请刷新游戏库后重试。", "Game or account information changed. Refresh your library and try again.")
                default:
                    cpuNotice=deckText("暂时无法连接 Steam 或取得清单。可以重试，也可以手动选择版本。",
                            "Can’t connect to Steam or retrieve the manifest right now. Try again or select a version manually.")
                }
            }
        }
    }
    #endif

    private func transfer(_ item:BCDGamePagePlan.Progress) -> some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text(item.title).font(.headline)
                Spacer()
                Text(item.detail).font(.subheadline.monospacedDigit()).foregroundStyle(DeckInk.muted)
            }
            ProgressView(value:max(0,min(1,item.fraction))).tint(DeckInk.active)
            if let error=item.failed { Text(error).font(.callout).foregroundStyle(DeckInk.danger) }
        }
    }
    @ViewBuilder private func warnings(_ notes:[BCDGamePagePlan.Note]) -> some View {
        ForEach(Array(notes.enumerated()),id:\.offset) { i,note in
            VStack(alignment:.leading,spacing:9) {
                HStack(alignment:.firstTextBaseline,spacing:10) {
                    Image(systemName:note.warning ? "exclamationmark.triangle" : "info.circle")
                    Text(Self.message(note.text)).fixedSize(horizontal:false,vertical:true)
                }
                .font(.callout).foregroundStyle(note.warning && note.fix?.action != .enableJIT ? DeckInk.warning : DeckInk.muted)
                if let fix=note.fix { choice(fix,id:"game.fix.\(i)",small:true) }
                if note.memoryGuide {
                    shortcut("game.fix.memory",symbol:"memorychip",title:deckText("如何提高内存上限", "How to Increase the Memory Limit"),
                             note:deckText("检查当前签名并查看修复步骤", "Check your signature and see how to fix it")) { memoryGuide=true }
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
    }
    private static func message(_ note:String) -> String {
        switch note {
        case "JIT is off. Games need it to start.": deckText("JIT 待开启。已配置自动连接时，可直接启动游戏。", "JIT is off. If automatic connection is set up, you can start the game now.")
        case "Turning on JIT…": deckText("正在开启 JIT…", "Enabling JIT…")
        case "This game needs Wine Mono (.NET). Download it in Settings › .NET Framework.": deckText("本游戏需要 Wine Mono，请前往「设置 › 更多 › .NET 环境」下载。", "This game requires Wine Mono. Download it in Settings › More › .NET Runtime.")
        case "Downloads pause while you play and carry on afterwards.": deckText("游玩时将暂停下载，退出游戏后自动继续。", "Downloads pause while you play and resume when you quit.")
        case "No controller connected. Touch controls are in the game's menu.": deckText("未连接手柄。可在游戏菜单中开启触控。", "No controller connected. You can enable touch controls in the game menu.")
        default: note
        }
    }
    private func tools(_ plan:BCDGamePagePlan,_ m:DeckMetrics) -> some View {
        VStack(alignment:.leading,spacing:12) {
            if !plan.others.isEmpty {
                let choices=ForEach(Array(plan.others.enumerated()),id:\.offset) { i,item in
                    choice(item,id:"game.other.\(i)",small:true)
                }
                if type.isAccessibilitySize {
                    // Register offscreen choices before controller navigation, and leave room for large text.
                    VStack(alignment:.leading,spacing:10) { choices }
                } else {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:165),alignment:.leading)],alignment:.leading,spacing:10) {
                        choices
                    }
                }
            }
            if DeckGameFiles.canOpen(game,model:model) {
                shortcut("game.files",symbol:"folder",title:deckText("管理游戏文件", "Manage Game Files"),note:deckText("导入补丁 · 解压 · 运行其他 EXE", "Import patches · Extract archives · Run another EXE")) {
                    guard !model.details.updating else { issue=DeckFileError.busy.localizedDescription; return }
                    focus.enabled=false
                    filePanel=true
                }
            } else if game.isWindowsDesktop {
                shortcut("game.fonts",symbol:"character.book.closed",title:deckText("Windows 字体", "Windows Fonts"),note:deckText("安装中文字体 · 修复 Wine 字体 · 导入字体", "Install Chinese fonts · Repair Wine fonts · Import fonts")) {
                    focus.enabled=false
                    windowsFonts=true
                }
            }
            if hasFX {
                shortcut("game.metalfx",symbol:"display.2",title:DeckUpscaling.stagedTitle,note:fxSummary) { loadFX(open:true) }
            }
            if configured, !model.details.deckMacInstall, let tuning = model.details.tuning {
                let last = tuning.performance?.latest
                let summary = last?.sample.map { deckText("上次 · ", "Last run · ") + $0.rates } ?? deckText("兼容性修复 · 性能探索", "Compatibility fixes · Performance tuning")
                shortcut("game.tune",symbol:"speedometer",title:deckText("自动调优", "Auto-tune"),
                         note:tuning.on ? summary : deckText("本游戏已关闭", "Off for this game"),run:tune)
            }
            if let issue { Text(verbatim:issue).font(.footnote).foregroundStyle(DeckInk.danger) }
            if let route=BCDAchievementRoute(game) {
                shortcut("game.achievements",symbol:"medal",title:deckText("成就", "Achievements"),note:deckText("查看解锁进度", "View unlock progress")) { achievements(route) }
            }
            let memberships=hub.collections.folders.filter { $0.games.contains(game.id) }
            shortcut("game.organize",symbol:"rectangle.stack",title:deckText("管理合集", "Manage Collections"),
                     note:memberships.isEmpty ? deckText("加入已有合集或新建合集", "Add to an existing collection or create one") : deckText("已加入 \(memberships.count) 个合集", "Collections joined · \(memberships.count)")) {
                organize=true
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
    }
    private func shortcut(_ id:String,symbol:String,title:String,note:String,run:@escaping () -> Void) -> some View {
        Button(action:run) {
            HStack(spacing:14) {
                Image(systemName:symbol).font(.title2).foregroundStyle(DeckInk.active).frame(width:32)
                VStack(alignment:.leading,spacing:6) {
                    Text(verbatim:title).font(.headline)
                    Text(verbatim:note).font(.subheadline.monospacedDigit())
                        .foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
                }
                Spacer(minLength:3)
                Image(systemName:"chevron.right").font(.footnote.bold()).foregroundStyle(DeckInk.dim)
            }
            .padding(15)
            .background(DeckInk.inset,in:RoundedRectangle(cornerRadius:14))
            .contentShape(Rectangle())
        }
        .buttonStyle(DeckPress()).bcdFocusable(id,cornerRadius:14,action:run).id(id)
        .accessibilityIdentifier(id)
    }

    private var facts: some View {
        let rows=BCDGameFact.list(game,model.details)
        return VStack(alignment:.leading,spacing:14) {
            ForEach(rows) { fact in
                if fact.label=="Store", let page=model.details.storePage {
                    let open: () -> Void = {
                        guard let id=game.deckSteamID,let app=UInt32(exactly:id) else { openURL(page);return }
                        focus.enabled=false
                        product = .product(app)
                    }
                    Button(action:open) { factRow(fact,link:true) }
                        .buttonStyle(DeckPress()).bcdFocusable("game.store",cornerRadius:7,action:open)
                        .id("game.store")
                } else {
                    factRow(fact,link:false)
                }
            }
        }.padding(18)
        .frame(maxWidth:.infinity,alignment:.leading)
        .background(DeckInk.inset.opacity(0.62),in:RoundedRectangle(cornerRadius:15))
    }
    private func factRow(_ fact:BCDGameFact,link:Bool) -> some View {
        let title = DeckFactText.title(fact.label)
        let value = DeckFactText.value(fact.value, for:fact.label)
        return HStack(alignment:.firstTextBaseline,spacing:9) {
            Text(verbatim:title).foregroundStyle(DeckInk.muted).fixedSize()
            Spacer(minLength:4)
            if fact.label=="Play time" {
                Text(verbatim:DeckInk.time(max(game.minutesPlayed,model.details.minutesPlayed ?? 0)))
            } else if fact.label=="Last played",let date=game.lastPlayed ?? model.details.lastPlayed {
                Text(verbatim:DeckInk.since(date))
            } else if fact.label=="Program" {
                Text(verbatim:value).lineLimit(2).truncationMode(.middle)
            } else {
                Text(verbatim:value)
                    .multilineTextAlignment(.trailing).foregroundStyle(link ? DeckInk.active : .white)
            }
            if link { Image(systemName:"arrow.up.right").font(.caption).foregroundStyle(DeckInk.active) }
        }.font(.subheadline.weight(.medium))
    }
}
