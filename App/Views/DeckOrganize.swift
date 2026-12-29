import SwiftUI

struct DeckOrganize: View {
    let game: BCDGame?
    let renaming: DeckCollections.Folder?
    @Environment(DeckHub.self) private var hub
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var focus:BCDFocus
    @State private var title:String
    @FocusState private var editing:Bool
    private let prefix="ideck.collection."

    init(game: BCDGame) {
        self.game=game
        renaming=nil
        _title=State(initialValue:"")
    }
    init(renaming: DeckCollections.Folder?) {
        game=nil
        self.renaming=renaming
        _title=State(initialValue:renaming?.name ?? "")
    }

    private var valid:Bool { hub.collections.allows(title,excluding:renaming?.id) }
    private var order: [String] {
        let folders = game == nil ? [] : hub.collections.folders.map(\.id)
        return folders + ["name"] + (valid ? ["save"] : [])
    }
    private var heading:String {
        if game != nil { return deckText("管理合集", "Manage Collections") }
        return renaming == nil ? deckText("新建合集", "New Collection") : deckText("重命名合集", "Rename Collection")
    }

    var body: some View {
        DeckMenuSheet(title:heading,prefix:prefix,order:order,done:game == nil ? deckText("取消", "Cancel") : deckText("完成", "Done")) {
            if let game {
                DeckSheetGroup(title:game.title) {
                    if hub.collections.folders.isEmpty {
                        Text(deckText("还没有合集，输入名称即可新建。", "No collections yet. Enter a name to create one."))
                            .fixedSize(horizontal:false,vertical:true)
                            .foregroundStyle(DeckInk.muted).padding(12)
                            .frame(maxWidth:.infinity,alignment:.leading)
                    }
                    ForEach(hub.collections.folders) { folder in
                        let member=folder.games.contains(game.id)
                        let toggle={hub.changeCollections(from:.organize) { $0.toggle(game.id,in:folder.id) }}
                        Button(action:toggle) {
                            HStack {
                                Label(folder.name,systemImage:"rectangle.stack")
                                Spacer()
                                if member { Image(systemName:"checkmark").foregroundStyle(DeckInk.active).accessibilityHidden(true) }
                            }
                        }
                        .deckFocus(prefix+folder.id,action:toggle)
                        .accessibilityAddTraits(member ? .isSelected : [])
                    }
                }
            }
            DeckSheetGroup {
                TextField(deckTitle: renaming == nil ? deckText("新合集名称", "New collection name") : deckText("合集名称", "Collection name"),text:$title)
                    .focused($editing).submitLabel(.done).onSubmit(save)
                    .frame(minHeight:44)
                    .deckFocus(prefix+"name") { editing=true }
                Button(game == nil ? deckText("保存", "Save") : deckText("新建并加入", "Create & Add"),action:save)
                    .deckFocus(prefix+"save",enabled:valid,action:save)
                    .disabled(!valid)
            }
            if !title.isEmpty && !valid {
                Text(deckText("名称不能重复或为空，最多 36 个字符。", "Enter a unique, nonempty name of up to 36 characters.")).font(.footnote).foregroundStyle(DeckInk.muted)
            }
        }
        .deckCollectionAlert(hub, from: .organize)
        .onAppear { editing = game == nil && !focus.controllerActive }
        .presentationDetents(type.isAccessibilitySize ? [.large] : [.medium,.large])
    }

    private func save() {
        guard valid else {return}
        hub.changeCollections(from: .organize, expecting: renaming) { folders in
            if let renaming { folders.rename(renaming.id,to:title) }
            else { folders.create(title,adding:game?.id) }
        }
        guard hub.collectionFailure == nil else { return }
        editing=false
        if game == nil { dismiss() }
        else { title="" }
    }
}

extension DeckHub.CollectionFailure {
    var message: String {
        switch self {
        case .unreadable:
            deckText("无法读取收藏和合集。原数据未被覆盖，请在数据恢复后重试。",
                     "Couldn’t read favorites and collections. Your existing data was left untouched. Try again when it’s available.")
        case .changed:
            deckText("收藏或合集已更新。请重新打开相关页面，核对后再试。",
                     "Favorites or collections have changed. Reopen the page and review them before trying again.")
        case .unconfirmed:
            deckText("无法确认更改是否已保存。请重新打开应用，核对收藏和合集后再试。",
                     "Couldn’t confirm the save. Reopen the app and check your favorites and collections before trying again.")
        }
    }
}

extension View {
    @MainActor func deckCollectionAlert(_ hub: DeckHub, from editor: DeckHub.CollectionEditor) -> some View {
        let message = hub.collectionFailure?.reason.message ?? ""
        return alert(Text(verbatim: deckText("更改未保存", "Changes Not Saved")), isPresented: Binding(
            get: { hub.collectionFailure?.editor == editor },
            set: { if !$0 && hub.collectionFailure?.editor == editor { hub.collectionFailure = nil } }
        )) {
            Button(deckText("好", "OK"), role: .cancel) {}
        } message: {
            Text(verbatim: message)
        }
        // System glass can be light even when the library underneath is dark.
        .tint(Color(uiColor: .label))
    }
}

struct DeckFilterSheet: View {
    @Environment(\.dynamicTypeSize) private var type
    @Environment(DeckHub.self) private var hub
    @EnvironmentObject private var store: BCDStore
    private let prefix = "deck.filter."
    private var providers:[BCDStoreFront] {
        BCDStoreFront.allCases.filter { value in
            hub.query.source == value.rawValue || hub.sources.contains(value) ||
                store.accounts.contains { $0.store == value && $0.available }
        }
    }
    private var order: [String] {
        let scoped: [String]
        if hub.query.canFilterInstalled { scoped = ["installed"] }
        else if hub.query.scope == .installed { scoped = ["history"] }
        else { scoped = [] }
        return DeckOrder.allCases.map { "sort." + $0.rawValue } + scoped + ["32bit","source.all"] +
            providers.map { "source." + $0.rawValue } + (hub.query.hasFilters ? ["clear"] : [])
    }
    var body: some View {
        @Bindable var hub = hub
        DeckMenuSheet(title:deckText("筛选与排序", "Filter & Sort"),prefix:prefix,order:order,
                      initial:"sort."+hub.query.order.rawValue,done:type.isAccessibilitySize ? deckText("完成", "Done") : deckText("显示 \(hub.results.count) 款游戏", "Show Games (\(hub.results.count))")) {
            DeckSheetGroup(title:type.isAccessibilitySize ? deckText("排序 · \(hub.results.count) 款游戏", "Sort Games (\(hub.results.count))") : deckText("排序", "Sort")) {
                ForEach(DeckOrder.allCases,id:\.self) { value in
                    choice(value.title,"sort."+value.rawValue,selected:hub.query.order == value) {
                        hub.query.order=value
                    }
                }
            }
            DeckSheetGroup(title:deckText("筛选", "Filter")) {
                if hub.query.canFilterInstalled {
                    Toggle(DeckLibrary.installedOnlyTitle,isOn:$hub.query.installedOnly)
                        .deckFocus(prefix+"installed") { hub.query.installedOnly.toggle() }
                } else if hub.query.scope == .installed {
                    Toggle(isOn:$hub.query.noPlayHistory) {
                        Text(deckText("无游玩记录", "No Play History"))
                            .fixedSize(horizontal:false, vertical:true)
                    }
                    .deckFocus(prefix+"history") { hub.query.noPlayHistory.toggle() }
                    .accessibilityHint(deckText("仅显示游戏库中没有游玩日期和时长的游戏。",
                                               "Show games with no recorded play date or play time in this library."))
                }
                Toggle(deckText("隐藏 32 位游戏", "Hide 32-bit Games"),isOn:$hub.query.hide32Bit)
                    .deckFocus(prefix+"32bit") { hub.query.hide32Bit.toggle() }
                choice(deckText("所有来源", "All Sources"),"source.all",selected:hub.query.source == nil) { hub.query.source=nil }
                ForEach(providers,id:\.self) { value in
                    choice(value == .local ? deckText("本地", "Local") : value.title,"source."+value.rawValue,
                           selected:hub.query.source == value.rawValue) { hub.query.source=value.rawValue }
                }
            }
            if hub.query.hasFilters {
                DeckSheetGroup {
                    Button(deckText("清除筛选条件", "Clear Filters"),action:clear).deckFocus(prefix+"clear",action:clear)
                }
            }
        }
    }
    private func choice(_ text:String,_ id:String,selected:Bool,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            HStack {
                Text(verbatim:text).foregroundStyle(.primary)
                Spacer()
                if selected { Image(systemName:"checkmark").foregroundStyle(DeckInk.active).accessibilityHidden(true) }
            }.contentShape(Rectangle())
        }.deckFocus(prefix+id,action:action)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
    private func clear() { hub.query.clearFilters() }
}
