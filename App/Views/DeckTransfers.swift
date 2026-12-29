import SwiftUI

private extension BCDDownload {
    var activeRate: Double {
        DeckBandwidth.transferRate(bytesPerSecond, done: doneBytes, total: totalBytes,
                                   paused: paused, failed: failed != nil)
    }
}

private extension Array where Element == BCDDownload {
    var rate: Double { reduce(0) { $0 + $1.activeRate } }

    // Commands go to the backend by ID alone. Never guess which duplicate
    // to act on, including when an older confirmation comes back.
    func current(_ job: BCDDownload) -> BCDDownload? {
        let matches = lazy.filter { $0.id == job.id }
        guard let live = matches.first, live.store == job.store, matches.dropFirst().isEmpty else { return nil }
        return live
    }
}

struct DeckTransferList {
    struct Row: Identifiable {
        let job: BCDDownload
        let id: String
        let ambiguous: Bool
    }

    let rows: [Row]
    let controls: [String]
    let targets: [String]
    private let failed, paused: Int
    var canJump: Bool { !targets.isEmpty }

    // An empty list shows Library. A nonempty list of ambiguous jobs only
    // has Storage, even though both lists have zero actionable rows.
    var focusOrder: [String] {
        if rows.isEmpty { return [DeckTransferFocus.library] }
        if controls.isEmpty { return [DeckTransferFocus.storage] }
        return canJump ? controls + [DeckTransferFocus.shortcut] : controls
    }

    init(_ jobs: [BCDDownload]) {
        var seen = Set<String>(), duplicates = Set<String>()
        for job in jobs {
            if !seen.insert(job.id).inserted { duplicates.insert(job.id) }
        }
        var errors = [String](), holds = [String]()
        var failed = 0, paused = 0
        rows = jobs.enumerated().map { index, job in
            let ambiguous = duplicates.contains(job.id)
            let key = ambiguous ? "downloads.duplicate.\(index)" : DeckTransferFocus.row(job.id)
            switch BCDDownloadButton(paused: job.paused, failed: job.failed != nil) {
            case .tryAgain:
                failed += 1
                if !ambiguous { errors.append(key) }
            case .resume:
                paused += 1
                if !ambiguous { holds.append(key) }
            case .pause: break
            }
            return Row(job: job, id: key, ambiguous: ambiguous)
        }
        controls = rows.compactMap { $0.ambiguous ? nil : $0.id }
        targets = jobs.count > 1 ? errors + holds : []
        self.failed = failed
        self.paused = paused
    }

    // Keep the cursor by store-qualified identity, never by list offset.
    func next(after previous: String?) -> String? {
        guard let previous, let i = targets.firstIndex(of: previous) else { return targets.first }
        return targets[(i + 1) % targets.count]
    }

    var summary: String? {
        guard rows.count > 1 else { return nil }
        switch (failed, paused) {
        case (0, 0): return nil
        case (0, _): return deckText("\(paused) 项已暂停", "\(paused) paused")
        case (_, 0): return deckText("\(failed) 项失败", "\(failed) failed")
        default: return deckText("\(failed) 项失败 · \(paused) 项已暂停", "\(failed) failed · \(paused) paused")
        }
    }
}

struct DeckDownloadShortcut: View {
    @EnvironmentObject private var store: BCDStore
    @Environment(DeckNavigation.self) private var nav
    var body: some View {
        if let (first, totalRate) = DeckBandwidth.shortcut(in: store.downloads, rate: \.activeRate) {
            Button { nav.tab = .downloads } label: {
                HStack(spacing:14) {
                    Image(systemName:"arrow.down.circle").font(.title2).foregroundStyle(DeckInk.active)
                    VStack(alignment:.leading,spacing:7) {
                        Text(verbatim:first.title).lineLimit(1)
                        ProgressView(value:first.fraction).tint(DeckInk.active)
                    }
                    Text(verbatim:DeckBandwidth.format(totalRate)).font(.caption.monospacedDigit())
                    Image(systemName:"chevron.right")
                }.padding(17).background(DeckInk.inset,in:RoundedRectangle(cornerRadius:14))
            }.buttonStyle(DeckPress()).bcdFocusable("home.downloads") { nav.tab = .downloads }.id("home.downloads")
        }
    }
}

struct DeckTransfers: View {
    @EnvironmentObject private var store: BCDStore
    @EnvironmentObject private var focus: BCDFocus
    @Environment(DeckNavigation.self) private var nav
    @Environment(DeckHub.self) private var hub
    @Environment(\.deck) private var m
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var meter = DeckBandwidth()
    @State private var lastJump: String?
    @State private var reveal: String?
    @AccessibilityFocusState private var reading: String?

    var body: some View {
        let list = DeckTransferList(store.downloads)
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment:.leading,spacing:m.compact ? 13 : 22) {
                    HStack(spacing:10) {
                        heading(list)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        DeckIcon(symbol:"internaldrive",label:deckText("存储空间", "Storage"),size:44,outlined:true) { nav.open(.storage) }
                            .bcdFocusable(DeckTransferFocus.storage) { nav.open(.storage) }.id(DeckTransferFocus.storage)
                    }
                    if !store.downloads.isEmpty {
                        graph
                        ForEach(list.rows) { row in
                            DeckTransferRow(job: row.job, key: row.id, ambiguous: row.ambiguous)
                                .overlay {
                                    if !focus.controllerActive, row.id == lastJump {
                                        RoundedRectangle(cornerRadius: 14).strokeBorder(DeckInk.active, lineWidth: 2)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .accessibilityElement(children: .contain)
                                .accessibilityFocused($reading, equals: row.id)
                                .id(row.id)
                        }
                    } else {
                        VStack(spacing:17) {
                            DeckBlank(title:deckText("下载队列为空", "No downloads queued"),note:deckText("从游戏库选择一款游戏就可以开始安装。", "Choose a game in your library to start installing."),symbol:"arrow.down.circle")
                            DeckAction(name:deckText("打开游戏库", "Open Library"),symbol:"books.vertical",tone:.subdued) { nav.library(hub) }
                                .bcdFocusable(DeckTransferFocus.library) { nav.library(hub) }.id(DeckTransferFocus.library)
                        }.padding(.vertical,m.compact ? 6 : 23)
                    }
                    if !store.finishedToday.isEmpty {
                        let dates = DeckDateLabels.interface(fallback: locale)
                        DeckHeading(text:deckText("今天完成", "Completed Today"),count:store.finishedToday.count)
                        ForEach(store.finishedToday) { job in
                            HStack {
                                Image(systemName:"checkmark.circle.fill").foregroundStyle(DeckInk.success)
                                Text(verbatim:job.title).lineLimit(1)
                                Spacer()
                                Text(verbatim:BCDFormat.bytes(job.bytes)).foregroundStyle(DeckInk.muted)
                                Text(verbatim:dates.finished(job.finished, in: timeZone)).foregroundStyle(DeckInk.muted)
                            }.font(.subheadline)
                        }
                    }
                    storage
                }
                .padding(.horizontal,m.margin).padding(.top,m.compact ? 12 : 23).padding(.bottom,28)
            }
            .onChange(of: reveal) { _, target in
                guard let target else { return }
                reveal = nil
                guard list.targets.contains(target) else { return }
                reading = target
                withAnimation(reduce ? nil : DeckInk.quick) { reader.scrollTo(target, anchor: .center) }
            }
            .onChange(of:focus.focused) { _,id in
                guard focus.controllerActive,let id,id.hasPrefix("downloads.") else { return }
                withAnimation(reduce ? nil : DeckInk.quick) { reader.scrollTo(DeckTransferFocus.primary(id),anchor:.center) }
            }
        }
        .onChange(of: list.focusOrder) { _, order in
            guard focus.ownsRoot("downloads."), let id = focus.focused, id.hasPrefix("downloads."),
                  id != DeckTransferFocus.storage, !order.contains(DeckTransferFocus.primary(id)) else { return }
            focus.focused = order.first
        }
        .onChange(of:store.downloads,initial:true) { _,jobs in
            meter.push(jobs.rate,at:Int(ProcessInfo.processInfo.systemUptime))
        }
        .onChange(of: list.targets) { _, targets in
            if let lastJump, !targets.contains(lastJump) { self.lastJump = nil }
        }
    }

    @ViewBuilder private func heading(_ list: DeckTransferList) -> some View {
        let title = HStack(spacing: 10) {
            Text(verbatim: deckText("下载", "Downloads")).font(.title.bold()).lineLimit(1).minimumScaleFactor(0.72)
            if !store.downloads.isEmpty {
                Text("\(store.downloads.count)").font(.headline.monospacedDigit()).foregroundStyle(DeckInk.muted)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        if let summary = list.summary {
            let layout = m.upright || m.accessibility ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                                                    : AnyLayout(HStackLayout(spacing: 14))
            layout {
                title
                if list.canJump {
                    Button { jump() } label: {
                        HStack(spacing: 6) {
                            Text(verbatim: summary).fixedSize(horizontal: false, vertical: true)
                            Image(systemName: "arrow.down").accessibilityHidden(true)
                        }
                        .font(.subheadline.weight(.medium).monospacedDigit()).foregroundStyle(DeckInk.active)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(DeckInk.active.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(DeckPress())
                    .accessibilityHint(Text(verbatim: deckText("前往下一项失败或暂停的下载。", "Go to the next failed or paused download.")))
                    .bcdFocusable(DeckTransferFocus.shortcut) { jump() }
                    .id(DeckTransferFocus.shortcut)
                } else {
                    Text(verbatim: summary).font(.subheadline.monospacedDigit()).foregroundStyle(DeckInk.muted)
                }
            }
        } else {
            title
        }
    }

    private func jump() {
        // The controller can retain the action from an earlier render.
        guard nav.tab == .downloads, !nav.coversShell, focus.ownsRoot("downloads."),
              let target = DeckTransferList(store.downloads).next(after: lastJump) else { return }
        lastJump = target
        if focus.controllerActive { focus.focused = target }
        else { reveal = target }
    }

    private var graph: some View {
        // Leave room for the first task's Pause / Resume / Retry buttons
        // on a landscape phone, including an error line after a failed job.
        let inline = m.compact && !m.accessibility && m.width - 2 * m.margin >= 500
        let layout = inline ? AnyLayout(HStackLayout(spacing:0))
                            : AnyLayout(VStackLayout(alignment:.leading,spacing:5))
        return layout {
            HStack(alignment:.center,spacing:18) {
                stat(deckText("当前速度", "Current Speed"),DeckBandwidth.format(meter.live))
                Divider().frame(height:32)
                stat(deckText("本页峰值", "Peak This Visit"),DeckBandwidth.format(meter.peak))
                if !inline { Spacer() }
            }
            .padding(.horizontal,19).padding(.top,inline ? 0 : 17)
            .layoutPriority(1)
            Canvas { context,size in
                let points=meter.history
                let scale=max(points.max() ?? 0,1)
                var line=Path()
                let dx=size.width/59
                for (index,value) in points.enumerated() {
                    let p=CGPoint(x:CGFloat(60-points.count+index)*dx,y:size.height*(1-0.92*value/scale))
                    if index==0 { line.move(to:p) } else { line.addLine(to:p) }
                }
                let color=DeckInk.active
                context.stroke(line,with:.color(color),lineWidth:2)
                if points.count<=1, let last=line.currentPoint {
                    context.fill(Path(ellipseIn:CGRect(x:last.x-4,y:last.y-4,width:8,height:8)),with:.color(color))
                } else if !points.isEmpty {
                    line.addLine(to:CGPoint(x:size.width,y:size.height))
                    line.addLine(to:CGPoint(x:CGFloat(60-points.count)*dx,y:size.height))
                    line.closeSubpath()
                    context.fill(line,with:.linearGradient(Gradient(colors:[color.opacity(0.35),color.opacity(0.035)]),
                                                               startPoint:.zero,endPoint:CGPoint(x:0,y:size.height)))
                }
            }.frame(height:m.compact ? 61 : 95).accessibilityHidden(true)
        }
        .background(DeckInk.inset,in:RoundedRectangle(cornerRadius:16))
        .clipShape(RoundedRectangle(cornerRadius:16))
    }
    private func stat(_ title:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(verbatim:title).font(.footnote).foregroundStyle(DeckInk.muted)
            Text(verbatim:value).font(.system(size:m.upright ? 17 : 21,weight:.bold,design:.rounded)).monospacedDigit()
        }.lineLimit(1).minimumScaleFactor(0.7)
    }
    private var storage: some View {
        VStack(alignment:.leading,spacing:11) {
            Divider()
            if let free=store.system.freeDeviceBytes,let total=store.system.totalDeviceBytes,total>0 {
                HStack {
                    Label(deckText("设备存储", "Device Storage"),systemImage:"internaldrive")
                    Spacer()
                    Text(deckText("可用 \(BCDFormat.bytes(free)) / \(BCDFormat.bytes(total))", "\(BCDFormat.bytes(free)) free of \(BCDFormat.bytes(total))"))
                }.font(.subheadline)
                ProgressView(value:min(1,max(0,1-Double(free)/Double(total)))).tint(DeckInk.muted)
            }
            if let free=store.system.freeExternalBytes {
                Label(deckText("外接存储可用 \(BCDFormat.bytes(free))", "External storage · \(BCDFormat.bytes(free)) free"),systemImage:"externaldrive")
            }
            if #available(iOS 26,*) {
                Text(deckText("运行游戏时下载会暂停。系统允许 Steam 后台下载时，可从实时活动查看进度。若下载暂停，请返回 GLaDiOS 继续。",
                        "Downloads pause while you play. If background downloads are available for Steam, follow progress in Live Activities. Return to GLaDiOS to resume paused downloads."))
            } else {
                Text(deckText("离开 GLaDiOS 或运行游戏时下载会暂停。返回后可继续。", "Downloads pause when you leave GLaDiOS or start a game. Return to resume."))
            }
        }.font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
    }
}

private struct DeckTransferRow: View {
    let job: BCDDownload
    @EnvironmentObject private var store: BCDStore
    @Environment(DeckHub.self) private var hub
    @Environment(\.bcdMenu) private var menu
    @Environment(\.deck) private var m
    let key: String
    let ambiguous: Bool
    private var command: BCDDownloadButton { .init(paused:job.paused,failed:job.failed != nil) }
    private var actionTitle: String { job.failed != nil ? deckText("重试", "Try Again") : job.paused ? deckText("继续", "Resume") : deckText("暂停", "Pause") }
    private var eta: String? {
        guard !command.resumes,job.bytesPerSecond.isFinite,job.bytesPerSecond>1,job.totalBytes>job.doneBytes else {return nil}
        let remaining=Double(job.totalBytes)-Double(job.doneBytes)
        let mins=Int(min(1e8,ceil(remaining/job.bytesPerSecond/60)))
        return mins>=60 ? deckText("约 \(mins/60) 小时 \(mins%60) 分钟", "About \(mins/60) hr \(mins%60) min") : deckText("约 \(mins) 分钟", "About \(mins) min")
    }
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(spacing:15) {
                if let item=hub.item(job.id), !m.upright {
                    BCDGameArt(game:item.game,kind:.header)
                        .frame(width:m.narrow ? 111 : 156,height:m.narrow ? 55 : 74)
                        .clipShape(RoundedRectangle(cornerRadius:7))
                }
                VStack(alignment:.leading,spacing:7) {
                    HStack {
                        Text(verbatim:job.title).lineLimit(1).font(.headline)
                        Spacer(minLength:3)
                        Text(DeckBandwidth.displayedFraction(done:job.doneBytes,total:job.totalBytes),
                             format:.percent.precision(.fractionLength(1))).monospacedDigit()
                    }
                    ProgressView(value:job.fraction).tint(job.failed == nil ? DeckInk.active : DeckInk.danger)
                    HStack(spacing:8) {
                        if job.totalBytes > job.doneBytes, job.fraction >= 0.999 {
                            Text(deckText("剩余 \(BCDFormat.bytes(job.totalBytes - job.doneBytes))", "\(BCDFormat.bytes(job.totalBytes - job.doneBytes)) left"))
                        } else {
                            Text("\(BCDFormat.bytes(job.doneBytes)) / \(BCDFormat.bytes(job.totalBytes))")
                        }
                        Spacer(minLength:0)
                        if let eta { Text(verbatim:eta) }
                    }.font(.caption).foregroundStyle(DeckInk.muted).lineLimit(1)
                }
            }
            if let error=job.failed { Text(verbatim:error).font(.footnote).foregroundStyle(DeckInk.danger).textSelection(.enabled) }
            HStack(spacing:12) {
                if let source=job.source,!source.isEmpty {
                    Text(verbatim:source).font(.caption).lineLimit(1).foregroundStyle(DeckInk.muted)
                }
                Spacer(minLength:1)
                DeckAction(name:actionTitle,symbol:command.symbol,tone:.subdued,small:true,action:toggle)
                    .bcdFocusable(key,action:toggle)
                    .disabled(store.windowsRunning && (store.windowsClosing || store.windowsStarting))
                DeckIcon(symbol:"xmark",label:deckText("停止下载", "Stop Download"),size:44,outlined:true,action:ask)
                    .bcdFocusable(key + DeckTransferFocus.cancel,action:ask)
            }.disabled(ambiguous)
        }.padding(17).background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:14))
    }
    private func ask() {
        guard let menu,
              let job = store.downloads.current(self.job),
              let request = DeckTransferQueue.StopRequest(job) else { return }
        menu.confirm(.init(title:deckText("停止下载「\(job.title)」？", "Stop downloading “\(job.title)”?"),
                            message:deckText("新装会清除已下载内容，更新会保留原版本。", "Stopping a new installation removes downloaded files. For updates, the previous version is kept."),
                            confirm:deckText("停止下载", "Stop Download"),destructive:true,defaultCancel:true)) { [weak store] in
            guard let store, request.isCurrent,
                  store.downloads.current(job) != nil else { return }
            store.actions?.cancelDownload(job.id)
        }
    }
    private func toggle() {
        // A registered controller action outlives progress and state changes.
        // Resolve the row at the press, then keep that snapshot for confirmation.
        guard let job = store.downloads.current(self.job) else { return }
        let button = BCDDownloadButton(paused: job.paused, failed: job.failed != nil)
        guard button.resumes else { store.actions?.pauseDownload(job.id); return }
        guard DeckTransferQueue.canResume(job) else { return }
        guard store.windowsRunning else { store.actions?.resumeDownload(job.id); return }
        guard !store.windowsStarting, !store.windowsClosing else { return }
        menu?.confirm(.init(title:deckText("停止 Windows 并继续下载？", "Stop Windows and resume downloads?"),message:deckText("所有 Windows 程序都将关闭，未保存的更改会丢失。", "All Windows programs will close. Unsaved changes will be lost."),
                             confirm:deckText("停止 Windows", "Stop Windows"),destructive:true,defaultCancel:true)) { [weak store] in
            guard let store, let live = store.downloads.current(job),
                  live.paused == job.paused, live.failed == job.failed, DeckTransferQueue.canResume(job),
                  !store.windowsStarting, !store.windowsClosing, let actions = store.actions else { return }
            let wasRunning = store.windowsRunning
            actions.resumeDownload(job.id)
            if wasRunning && store.windowsRunning && !store.windowsStarting && !store.windowsClosing { store.stopWindows?() }
        }
    }
}
