// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UniformTypeIdentifiers

struct DeckFilePanel: View {
    @StateObject private var files: DeckFileModel
    @StateObject private var download = DeckLinkModel()
    @ObservedObject private var inbox = DeckFileInbox.shared
    private let submit: (DeckToolRun) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.dynamicTypeSize) private var typeSize
    private var compact: Bool { vertical == .compact && !typeSize.isAccessibilitySize }
    @State private var picker = false
    @State private var folders = false
    @State private var program: DeckFileItem?
    @State private var awaitingLaunch: DeckToolRun?
    @State private var delta: DeckDeltaSelection?
    @State private var applyDelta: DeckDeltaPackage?
    @State private var showFonts = false
    @State private var showDownload = false
    @State private var leave = false
    @State private var edit: NameEdit?
    @State private var removal: DeckFileItem?
    @State private var restoring: DeckFilePlan?
    @State private var inspecting: DeckFilePlan?
    @State private var copied: String?
    @FocusState private var editingFilter: Bool

    init(_ game: BCDGame, submit: @escaping (DeckToolRun) -> Void) {
        _files = StateObject(wrappedValue: DeckFileModel(game))
        self.submit = submit
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(deckText("游戏文件", "Game Files"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(deckText("完成", "Done")) {
                            if download.hasWork { leave = true } else { dismiss() }
                        }.disabled(files.busy || files.pending != nil)
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        sortMenu.disabled(files.busy || files.problem != nil || files.filter.snapshot.items.isEmpty)
                        options.disabled(files.busy)
                    }
                }
                .fileImporter(isPresented: $picker, allowedContentTypes: folders ? [.folder] : [.data],
                              allowsMultipleSelection: true) { result in
                    switch result {
                    case .success(let urls): files.receive(urls.map(DeckPickedFile.init))
                    case .failure: files.notice = deckText("未能读取所选文件。请先在「文件」中下载到本机。", "Couldn’t read the file. Download it to this device in Files first.")
                    }
                }
                .sheet(item: $program, onDismiss: {
                    if let request = awaitingLaunch {
                        awaitingLaunch = nil
                        submit(request)
                        dismiss()
                    }
                }) { item in
                    DeckToolPanel(files: files, item: item) { request in
                        awaitingLaunch = request
                        program = nil
                    }
                }
                .sheet(isPresented: $showFonts) { DeckFontPanel() }
                .sheet(item: $delta, onDismiss: {
                    if let plan = applyDelta {
                        applyDelta = nil
                        files.stage(.delta) { batch, _ in try plan.apply(to: batch) }
                    }
                }) { selection in
                    DeckDeltaPanel(files: files, selection: selection) { plan in
                        applyDelta = plan
                        delta = nil
                    }
                }
                .sheet(isPresented: $showDownload) { DeckDownloadPanel(download: download, files: files) }
                .alert(deckText("退出文件管理？", "Leave the file manager?"), isPresented: $leave) {
                    Button(deckText("继续管理", "Keep Managing Files"), role: .cancel) {}
                    Button(deckText("丢弃下载并退出", "Discard Download & Exit"), role: .destructive) { download.reset(); dismiss() }
                } message: { Text(deckText("未保存的下载和断点会丢失。", "Unsaved downloads and resume data will be lost.")) }
                .sheet(item: $edit) { edit in
                    DeckNamePanel(title: edit.title, initial: edit.initial, apply: edit.apply)
                }
                .sheet(item: $files.pending) { plan in
                    DeckOverwritePanel(plan: plan, commit: { files.commit(plan, overwrite: true) },
                                       cancel: { files.discard(plan) }).interactiveDismissDisabled()
                }
                .sheet(item: $inspecting) { plan in
                    DeckFileHistory(plan: plan) {
                        inspecting = nil
                        files.removeBackup(plan)
                    }
                }
                .alert(deckText("游戏文件", "Game Files"), isPresented: binding($files.notice), presenting: files.notice) { message in
                    if message.contains("\nSHA-256\n") {
                        Button(deckText("复制 SHA-256", "Copy SHA-256")) { UIPasteboard.general.string = message.components(separatedBy: "\n").last }
                    }
                    Button(deckText("好", "OK"), role: .cancel) {}
                } message: { Text(verbatim: $0) }
                .alert(deckText("移到备份？", "Move to backup?"), isPresented: binding($removal), presenting: removal) { item in
                    Button(deckText("取消", "Cancel"), role: .cancel) {}
                    Button(deckText("删除", "Delete"), role: .destructive) {
                        files.stage(.delete) { batch, _ in try batch.relocate(item, to: nil) }
                    }
                } message: { item in
                    let contents = item.folder ? deckText("及其全部内容", " and all its contents") : ""
                    Text(deckText("将移除「\(item.name)」\(contents)。可从当前游戏的备份恢复，暂不释放空间。",
                            "“\(item.name)”\(contents) will be removed. You can restore it from this game’s backup. This won’t free up space yet."))
                }
                .alert(deckText("恢复到操作之前？", "Restore the previous files?"), isPresented: binding($restoring), presenting: restoring) { plan in
                    Button(deckText("取消", "Cancel"), role: .cancel) {}
                    Button(deckText("恢复", "Restore"), role: .destructive) { files.undo(plan) }
                } message: { plan in
                    Text(deckText("撤销「\(plan.record.displayTitle)」涉及的 \(plan.count) 项更改，移除本次新增文件并放回原件。若文件后来有变化，恢复会停止。",
                            "Undo “\(plan.record.displayTitle)” (\(plan.count) changes), remove new files and restore originals. Recovery will stop if the files have changed since then."))
                }
        }
        .interactiveDismissDisabled(files.busy || files.pending != nil || download.hasWork)
        .task {
            inbox.open = true
            if files.root == nil { files.load() }
        }
        .task(id: files.filter.requestID) { await files.filter.search() }
        .onDisappear { inbox.open = false }
        .onChange(of: files.path) { _,_ in copied = nil }
        .tint(DeckInk.active)
        .labelStyle(.titleAndIcon)
        .deckDarkPresentation()
    }

    private func binding<T>(_ optional: Binding<T?>) -> Binding<Bool> {
        Binding(get: { optional.wrappedValue != nil }, set: { if !$0 { optional.wrappedValue = nil } })
    }

    private var rowInsets: EdgeInsets {
        let space: CGFloat = typeSize.isAccessibilitySize ? 9 : 4
        return EdgeInsets(top: space, leading: 16, bottom: space, trailing: 16)
    }

    private var content: some View {
        ScrollViewReader { list in
            fileList.onChange(of: editingFilter) { _, focused in
                // The editor is an overlay, so List cannot scroll it clear of
                // the keyboard when Dynamic Type pushes the header down.
                if focused { files.cancelReturn() }
                if focused, typeSize.isAccessibilitySize {
                    list.scrollTo("game.files.listing", anchor: .top)
                }
            }
            .onChange(of: files.path) { previous, current in
                // A wrapped path can fill the screen. Show the filter and Up One Level
                // together on entry, leaving recovery notices and return positioning alone.
                if typeSize.isAccessibilitySize, files.writable, !current.isRoot, current.parent == previous {
                    list.scrollTo("game.files.listing", anchor: .top)
                }
            }
            .onChange(of: files.returnTarget) { _, target in
                guard let target, target == files.returnTarget else { return }
                files.cancelReturn()
                // Leave room for the two-line pinned header above the software keyboard.
                list.scrollTo(target, anchor: typeSize.isAccessibilitySize ? .bottom : .center)
            }
            .onChange(of: files.filter.query) { _, query in
                if !query.isEmpty { files.cancelReturn() }
            }
            .onChange(of: files.filter.order) { files.cancelReturn() }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { files.cancelReturn() }
            }
            .onDisappear { files.cancelReturn() }
        }
    }

    private var fileList: some View {
        List {
            Section {
                if compact {
                    HStack(spacing: 24) {
                        path
                        if files.problem == nil, files.history?.interrupted != true {
                            actions.disabled(!files.writable)
                        }
                    }
                } else { path }
                if let issue = files.problem {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(DeckInk.warning)
                    Button(deckText("重新打开游戏目录", "Reopen Game Folder")) { files.load() }
                } else if files.history?.discarding == true {
                    Label(deckText("上次清理备份时中断，当前游戏文件未改动。", "Backup cleanup was interrupted. Current game files are unchanged."), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(DeckInk.warning)
                } else if files.history?.interrupted == true {
                    Label(deckText("上次操作未完成，请先恢复原件。", "The last operation didn’t finish. Restore the originals first."), systemImage: "exclamationmark.triangle").foregroundStyle(DeckInk.warning)
                } else if !compact {
                    actions.disabled(!files.writable)
                }
                if let plan = files.history {
                    Button {
                        if plan.discarding { inspecting = plan } else { restoring = plan }
                    } label: {
                        HStack {
                            Label(plan.discarding ? deckText("继续清理备份", "Resume Backup Cleanup") : plan.interrupted ? deckText("恢复中断的操作", "Recover Interrupted Operation") : deckText("撤销「\(plan.record.displayTitle)」", "Undo “\(plan.record.displayTitle)”"),
                                  systemImage: plan.discarding ? "trash" : "arrow.uturn.backward.circle")
                            Spacer()
                            Text(deckText("\(plan.count) 项", "Changes: \(plan.count)")).foregroundStyle(.secondary)
                        }.font(.subheadline)
                    }.disabled(files.busy)
                }
                if let note = files.feedback {
                    Label(note, systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .listRowInsets(rowInsets)
            .listRowBackground(DeckInk.panel)
            if files.writable {
                if !inbox.items.isEmpty { shared }
                if files.filter.snapshot.hasPatch {
                    Button { delta = .init(single: nil) } label: {
                        Label(deckText("批量应用此文件夹的差分补丁", "Apply Delta Patches in This Folder"), systemImage: "doc.badge.gearshape")
                    }
                }
                if download.hasWork {
                    Button { showDownload = true } label: {
                        Label(download.result == nil ? deckText("查看下载", "View Download") : deckText("将已下载的文件保存到此处", "Save Download Here"), systemImage: "arrow.down.circle")
                    }
                }
                if let clip = files.clipboard { paste(clip) }
            }
            if files.problem == nil { listing.id("game.files.listing") }
        }
        .listStyle(.plain)
        .listSectionSpacing(.compact)
        .deckToolList()
        .scrollDismissesKeyboard(.immediately)
        // List can replace a pinned header when the results change. Keep the
        // editor mounted on the list and let the header supply only its position.
        .overlayPreferenceValue(FilterBounds.self) { bounds in
            if let bounds {
                GeometryReader { proxy in
                    let frame = proxy[bounds]
                    FilterField(filter: files.filter, focused: $editingFilter)
                        .font(typeSize.isAccessibilitySize ? .caption : .headline)
                        .frame(width: frame.width)
                        .position(x: frame.midX, y: frame.midY)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let progress = files.progress {
                HStack {
                    ProgressView()
                    Text(verbatim: progress).font(.subheadline)
                    Spacer()
                    Button(deckText("取消", "Cancel")) { files.stop() }.disabled(!files.canStop)
                }
                .padding().background(.regularMaterial)
            }
        }
    }

    private var path: some View {
        VStack(alignment: .leading, spacing: 7) {
            let stacked = typeSize.isAccessibilitySize
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
            layout {
                Text(verbatim: files.game.title).font(.headline)
                    .lineLimit(stacked ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                if !stacked { Spacer() }
                if let free = files.free {
                    Text(deckText("可用 \(DeckFileModel.size(free))", "\(DeckFileModel.size(free)) available"))
                        .font(.caption).foregroundStyle(DeckInk.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if files.root != nil {
                Button {
                    UIPasteboard.general.string = files.windows
                    copied = files.windows
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: files.windows).font(.footnote.monospaced()).multilineTextAlignment(.leading)
                            .lineLimit(compact ? 2 : nil).truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: copied == files.windows ? "checkmark" : "doc.on.doc")
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .foregroundStyle(DeckInk.active)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(deckText("复制 Windows 路径", "Copy Windows Path"))
                .accessibilityValue(files.windows)
            }
        }
    }

    private var actions: some View {
        Group {
            if typeSize > .large && !compact {
                VStack(alignment: .leading, spacing: 12) { shortcuts }
            } else {
                HStack(spacing: compact ? 22 : 14) { shortcuts }
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.borderless)
        .font(.subheadline.weight(.medium))
        .frame(minHeight: 44)
    }

    @ViewBuilder private var shortcuts: some View {
        shortcut(deckText("导入文件", "Import Files"), icon: "square.and.arrow.down") { pick(false) }
            .accessibilityIdentifier("game.files.import")
        shortcut(deckText("导入文件夹", "Import Folder"), icon: "folder.badge.plus") { pick(true) }
        shortcut(deckText("新建", "New"), icon: "plus") { newFolder() }
            .accessibilityLabel(deckText("新建文件夹", "New Folder"))
    }

    private func shortcut(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(DeckInk.active)
                Text(verbatim: title)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
    }

    private var sortMenu: some View {
        @Bindable var filter = files.filter
        let title = deckText("文件排序", "Sort Files")
        return Menu {
            Picker(title, selection: $filter.order) {
                ForEach(DeckFileFilter.Order.allCases, id: \.self) { order in
                    Text(verbatim: order.label).tag(order)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: filter.order.symbol)
        }
        .menuOrder(.fixed)
        .accessibilityIdentifier("game.files.sort")
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: filter.order.label))
    }

    private var options: some View {
        let up = files.menuUp
        return Menu {
            if let up {
                Button(action: up) {
                    Label(deckText("上一级", "Up One Level"), systemImage: "arrow.turn.up.left")
                }
            }
            Section {
                Button { showDownload = true } label: { Label(deckText("从链接下载文件", "Download from Link"), systemImage: "arrow.down.circle") }
                Button { pick(false) } label: { Label(deckText("导入文件", "Import Files"), systemImage: "square.and.arrow.down") }
                Button { pick(true) } label: { Label(deckText("导入文件夹", "Import Folder"), systemImage: "folder.badge.plus") }
                Button { newFolder() } label: { Label(deckText("新建文件夹", "New Folder"), systemImage: "folder.badge.plus") }
            }.disabled(!files.writable)
            Section {
                if let plan = files.history, !plan.interrupted || plan.discarding {
                    Button { inspecting = plan } label: { Label(deckText("查看上次更改与备份", "Last Changes & Backup"), systemImage: "clock.arrow.circlepath") }
                }
                Button { showFonts = true } label: { Label(deckText("Windows 字体", "Windows Fonts"), systemImage: "character.book.closed") }
                Button { files.load() } label: { Label(deckText("返回游戏安装目录", "Return to Game Folder"), systemImage: "house") }
                Button { files.load(files.path) } label: { Label(deckText("刷新", "Refresh"), systemImage: "arrow.clockwise") }
            }
        } label: { Image(systemName: "ellipsis.circle") }
        .accessibilityLabel(deckText("游戏文件选项", "Game File Options"))
    }

    private var shared: some View {
        Section(deckText("系统分享", "Share")) {
            ForEach(inbox.items) { file in
                HStack {
                    Text(verbatim: file.url.lastPathComponent)
                    Spacer()
                    Button { inbox.remove([file]) } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.borderless).accessibilityLabel(deckText("取消接收 \(file.url.lastPathComponent)", "Cancel Receiving \(file.url.lastPathComponent)"))
                }
            }
            Button(deckText("导入分享文件到此处", "Import Shared Files Here")) { files.receive(inbox.items, shared: true) }
        }
    }

    private func paste(_ clip: DeckFileModel.Clipboard) -> some View {
        Section {
            Text(verbatim: clip.item.name).font(.subheadline)
            Button(clip.moving ? deckText("移动到此处", "Move Here") : deckText("复制到此处", "Copy Here")) {
                if clip.item.path.parent == files.path {
                    edit = NameEdit(title: clip.moving ? deckText("重命名", "Rename") : deckText("副本名称", "Copy Name"), initial: clip.item.name) { files.paste(name: $0) }
                } else { files.paste(name: clip.item.name) }
            }.disabled(clip.item.path.contains(files.path))
            Button(deckText("取消", "Cancel"), role: .cancel) { files.clipboard = nil }
        }
    }

    private var listing: some View {
        let filter = files.filter
        let items = filter.snapshot.items
        return Section {
            if !files.path.isRoot {
                Button { files.up() } label: { Label(deckText("上一级", "Up One Level"), systemImage: "arrow.turn.up.left") }
                    .disabled(files.busy)
            }
            if items.isEmpty && !files.busy {
                Label(deckText("此文件夹为空", "This folder is empty"), systemImage: "folder")
                    .foregroundStyle(DeckInk.muted)
            } else if filter.requestID != nil {
                ProgressView(filter.query.isEmpty ? deckText("正在排序", "Sorting…") : deckText("正在筛选", "Filtering…"))
            } else if !items.isEmpty && filter.rows.isEmpty {
                Text(deckText("没有匹配项", "No Matches")).foregroundStyle(DeckInk.muted)
            } else {
                // Keep the full path as identity without joining its components for every row.
                ForEach(filter.rows, id: \.path) { item in
                    row(item).listRowInsets(rowInsets)
                }
            }
        } header: {
            let stacked = typeSize.isAccessibilitySize
            let count = FileCount(filter)
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                // Size the pinned header for both labels so a search result never moves the editor.
                ZStack(alignment: .leading) {
                    Text(verbatim: count.all).hidden()
                    Text(verbatim: "\(count.total) / \(count.total)").hidden()
                    Text(verbatim: count.text)
                }
                .font(stacked ? .caption.bold() : .headline)
                .textCase(nil).monospacedDigit().lineLimit(1, reservesSpace: true).minimumScaleFactor(0.6)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: count.spoken))
                .accessibilityIdentifier("game.files.count")
                if !items.isEmpty {
                    // Reserve a separate line for the pinned editor at large
                    // sizes, including room for its clear button.
                    Color.clear
                        .frame(minWidth: 128, maxWidth: .infinity, minHeight: stacked ? 52 : 0)
                        .anchorPreference(key: FilterBounds.self, value: .bounds) { $0 }
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                if files.skipped > 0 { Text(deckText("已隐藏 \(files.skipped) 个不受支持的链接、受保护目录或特殊文件。", "Hidden entries (unsupported links, protected folders or special files) · \(files.skipped)")) }
                Text(deckText("右上角可从链接下载文件或修复字体。点 EXE 可选择运行一次，长按文件或点右侧菜单查看更多操作。",
                        "Use the top-right menu to download a file or repair fonts. Tap an EXE to run it once. Press and hold a file or tap its menu for more actions."))
            }
            .font(.footnote)
            .foregroundStyle(DeckInk.muted)
        }
        .listRowBackground(DeckInk.base)
    }

    private struct FilterBounds: PreferenceKey {
        static var defaultValue: Anchor<CGRect>? { nil }
        static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
            value = nextValue() ?? value
        }
    }

    private struct FilterField: View {
        @Bindable var filter: DeckFileFilter
        @FocusState.Binding var focused: Bool
        @Environment(\.dynamicTypeSize) private var typeSize

        var body: some View {
            let stacked = typeSize.isAccessibilitySize
            HStack(spacing: 8) {
                if stacked {
                    Image(systemName: "magnifyingglass").font(.system(size: 20))
                        .foregroundStyle(DeckInk.muted).accessibilityHidden(true)
                }
                let label = deckText("筛选当前目录", "Filter this folder")
                TextField(deckTitle: label, text: $filter.query)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .multilineTextAlignment(stacked ? .leading : .trailing).textCase(nil)
                    .focused($focused)
                if !filter.query.isEmpty {
                    Button { filter.query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(deckText("清空筛选", "Clear Filter"))
                }
            }
            .padding(.horizontal, stacked ? 8 : 0)
            .background {
                if stacked { RoundedRectangle(cornerRadius: 12).fill(DeckInk.panel) }
            }
        }
    }

    private func row(_ item: DeckFileItem) -> some View {
        HStack(spacing: 12) {
            Button {
                if item.folder { files.enter(item) }
                else if item.ext == "exe" { run(item) }
                else if item.patch { delta = .init(single: item) }
                else if item.archive { extract(item) }
                else { files.hash(item) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: icon(item)).font(.title3).foregroundStyle(.tint)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width: typeSize.isAccessibilitySize ? 36 : 25)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: item.name)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                            .foregroundStyle(.primary)
                        if !item.folder {
                            if files.filter.order == .newest {
                                let date = Date(timeIntervalSince1970: TimeInterval(item.stamp.seconds))
                                Text(verbatim: DeckDateLabels.interface().tune(date, seconds: true))
                                    .font(.caption.monospacedDigit()).foregroundStyle(DeckInk.muted)
                            }
                            Text(detail(item)).font(.caption).foregroundStyle(DeckInk.muted)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if item.folder && !typeSize.isAccessibilitySize {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(DeckInk.muted)
                    }
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu { operations(item) } label: {
                Image(systemName: "ellipsis.circle").dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless).accessibilityLabel(deckText("\(item.name) 的操作", "Actions for \(item.name)"))
        }
        .contextMenu { operations(item) }
        .disabled(!files.writable)
    }

    private func icon(_ item: DeckFileItem) -> String {
        if item.folder { return "folder.fill" }
        if item.archive { return "doc.zipper" }
        if item.ext == "exe" { return "app.badge" }
        if item.font { return "textformat" }
        if item.patch { return "doc.badge.gearshape" }
        return "doc"
    }

    private func detail(_ item: DeckFileItem) -> String {
        let size = DeckFileModel.size(item.stamp.size)
        if item.archive { return deckText("\(size) · 解压到此处", "\(size) · Extract Here") }
        if item.ext == "exe" { return deckText("\(size) · 运行其他 EXE", "\(size) · Run Another EXE") }
        if item.patch { return deckText("\(size) · 应用差分补丁", "\(size) · Apply Delta Patch") }
        return deckText("\(size) · 查看 SHA-256", "\(size) · View SHA-256")
    }

    @ViewBuilder private func operations(_ item: DeckFileItem) -> some View {
        if item.patch {
            Button { delta = .init(single: item) } label: { Label(deckText("应用差分补丁", "Apply Delta Patch"), systemImage: "doc.badge.gearshape") }
        }
        if item.ext == "exe" {
            Button { run(item) } label: { Label(deckText("在当前游戏环境中运行", "Run in This Game’s Environment"), systemImage: "play") }
        }
        if item.archive {
            Button { extract(item) } label: { Label(deckText("解压到此处", "Extract Here"), systemImage: "doc.zipper") }
            Button {
                let name = (item.name as NSString).deletingPathExtension
                edit = NameEdit(title: deckText("解压到新文件夹", "Extract to New Folder"), initial: name) { value in
                    files.stage(.extract) { batch, to in
                        let target = try batch.directory(to.child(value), requireNew: true)
                        try batch.extract(item, to: target)
                    }
                }
            } label: { Label(deckText("解压到新文件夹", "Extract to New Folder"), systemImage: "folder.badge.plus") }
        }
        if !item.folder {
            Button { files.hash(item) } label: { Label(deckText("计算 SHA-256", "Calculate SHA-256"), systemImage: "number") }
        }
        Button { UIPasteboard.general.string = files.root?.windowsPath(item.path) } label: {
            Label(deckText("复制 Windows 路径", "Copy Windows Path"), systemImage: "doc.on.doc")
        }
        Divider()
        Button { files.clipboard = .init(item: item, moving: false) } label: { Label(deckText("复制", "Copy"), systemImage: "plus.square.on.square") }
        Button { files.clipboard = .init(item: item, moving: true) } label: { Label(deckText("移动", "Move"), systemImage: "folder") }
        Button {
            edit = NameEdit(title: deckText("重命名", "Rename"), initial: item.name) { name in
                files.stage(.rename) { batch, to in try batch.relocate(item, to: to.child(name)) }
            }
        } label: { Label(deckText("重命名", "Rename"), systemImage: "pencil") }
        Button(role: .destructive) { removal = item } label: { Label(deckText("删除", "Delete"), systemImage: "trash") }
    }

    private func run(_ item: DeckFileItem) {
        if download.hasWork { files.notice = deckText("请先保存或取消本次下载，再运行程序。", "Save or cancel the download before running a program.") }
        else { program = item }
    }

    private func extract(_ item: DeckFileItem) {
        files.stage(.extract) { batch, to in try batch.extract(item, to: to) }
    }

    private func pick(_ folder: Bool) { folders = folder; picker = true }

    private func newFolder() {
        edit = NameEdit(title: deckText("新建文件夹", "New Folder"), initial: "") { name in
            files.stage(.folder) { batch, to in try batch.directory(to.child(name), requireNew: true) }
        }
    }
}

private extension DeckFileFilter.Order {
    var label: String {
        switch self {
        case .name: deckText("按名称", "Name")
        case .newest: deckText("最近修改优先", "Newest First")
        case .largest: deckText("大文件优先", "Largest First")
        }
    }

    var symbol: String {
        switch self {
        case .name: "arrow.up.arrow.down"
        case .newest: "clock"
        case .largest: "chart.bar.fill"
        }
    }
}

private struct FileCount {
    let total, all, text, spoken: String

    @MainActor init(_ filter: DeckFileFilter) {
        let size = filter.snapshot.items.count
        let format = IntegerFormatStyle<Int>.number.locale(DeckLanguage.current.locale)
        total = size.formatted(format)
        all = size == 1 ? deckText("1 项", "1 item") : deckText("\(total) 项", "\(total) items")
        if filter.query.isEmpty || size == 0 {
            text = all
            spoken = all
        } else if filter.requestID != nil {
            text = "… / \(total)"
            spoken = deckText("正在筛选，共 \(total) 项", "Filtering \(total) items")
        } else {
            let matches = filter.rows.count.formatted(format)
            text = "\(matches) / \(total)"
            spoken = deckText("共 \(total) 项，匹配 \(matches) 项", "\(matches) of \(total) matched")
        }
    }
}

private struct DeckFileHistory: View {
    let plan: DeckFilePlan
    let forget: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent(deckText("上次操作", "Last Operation"), value: plan.record.displayTitle)
                    LabeledContent(deckText("时间", "Time"), value: DeckDateLabels.interface().record(plan.record.created))
                    LabeledContent(deckText("备份原件大小", "Backup Size"), value: DeckFileModel.size(plan.savedBytes))
                    Button(plan.discarding ? deckText("继续清理备份", "Resume Backup Cleanup") : deckText("保留当前文件并清理备份", "Keep Current Files & Delete Backup"), role: .destructive) {
                        confirming = true
                    }
                } footer: {
                    Text(deckText("清理会永久删除本次备份中的原件和撤销记录。保留现在的游戏文件及其他备份。",
                            "This permanently deletes the originals and undo history for this backup. Current game files and other backups are kept."))
                }
                Section(deckText("涉及的 \(plan.count) 项", "Affected Items (\(plan.count))")) {
                    ForEach(plan.record.changes.indices, id: \.self) { index in
                        let change = plan.record.changes[index]
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: change.path).font(.subheadline.monospaced())
                            Text(change.from.map { deckText("来自 ", "From ") + $0 } ?? (change.after == nil ? deckText("已删除", "Deleted") :
                                change.before == nil ? deckText("已新增", "Added") : deckText("已替换", "Replaced"))).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .deckToolList()
            .navigationTitle(deckText("上次更改与备份", "Last Changes & Backup")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(deckText("返回", "Back")) { dismiss() } } }
            .alert(deckText("永久清理这次备份？", "Permanently delete this backup?"), isPresented: $confirming) {
                Button(deckText("取消", "Cancel"), role: .cancel) {}
                Button(deckText("永久清理", "Delete Permanently"), role: .destructive, action: forget)
            } message: { Text(deckText("清理后无法再撤销「\(plan.record.displayTitle)」。请确认已保留需要的原件和存档。",
                    "You won’t be able to undo “\(plan.record.displayTitle)”. Make sure you have copies of any originals and saves you need.")) }
        }
    }
}

private struct NameEdit: Identifiable {
    let id = UUID()
    let title: String
    let initial: String
    let apply: (String) -> Void
}

private struct DeckNamePanel: View {
    let title: String
    let initial: String
    let apply: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            Form {
                TextField(String(), text: $name).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().focused($focused)
                    .deckFileLabel(deckText("名称", "Name"))
                if !name.isEmpty, (try? DeckFilePath.component(name)) == nil {
                    Text(DeckFileError.path.localizedDescription).foregroundStyle(DeckInk.danger)
                }
            }
            .onAppear { name = initial; focused = true }
            .deckToolList()
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(deckText("取消", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(deckText("确定", "OK")) { dismiss(); apply(name) }
                        .disabled((name == initial && title != deckText("解压到新文件夹", "Extract to New Folder")) || (try? DeckFilePath.component(name)) == nil)
                }
            }
        }.presentationDetents([.medium, .large])
    }
}

private struct DeckOverwritePanel: View {
    let plan: DeckFilePlan
    let commit: () -> Void
    let cancel: () -> Void
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(deckText("下列 \(plan.conflicts.count) 个同名文件将被替换，原件会先保存在本游戏的备份中。",
                            "Files with matching names will be replaced (\(plan.conflicts.count)). Originals will be backed up for this game first."))
                    Text(deckText("请确认列表中没有要保留的存档。", "Check that the list doesn’t include any saves you want to keep.")).foregroundStyle(DeckInk.warning)
                }
                ForEach(plan.conflicts, id: \.self) { name in
                    Text(verbatim: name).font(.subheadline.monospaced())
                }
            }
            .deckToolList()
            .navigationTitle(deckText("确认覆盖", "Confirm Replacement")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(deckText("取消", "Cancel"), action: cancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(deckText("备份并覆盖", "Back Up & Replace"), role: .destructive, action: commit)
                }
            }
        }
    }
}
