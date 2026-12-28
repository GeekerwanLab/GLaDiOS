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
        if game != nil { return "管理合集" }
        return renaming == nil ? "新建合集" : "重命名合集"
    }

    var body: some View {
        DeckMenuSheet(title:heading,prefix:prefix,order:order,done:game == nil ? "取消" : "完成") {
            if let game {
                DeckSheetGroup(title:game.title) {
                    if hub.collections.folders.isEmpty {
                        Text("还没有合集，输入名称即可新建。")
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
                TextField(renaming == nil ? "新合集名称" : "合集名称",text:$title)
                    .focused($editing).submitLabel(.done).onSubmit(save)
                    .frame(minHeight:44)
                    .deckFocus(prefix+"name") { editing=true }
                Button(game == nil ? "保存" : "新建并加入",action:save)
                    .deckFocus(prefix+"save",enabled:valid,action:save)
                    .disabled(!valid)
            }
            if !title.isEmpty && !valid {
                Text("名称不能重复或为空，最多 36 个字符。").font(.footnote).foregroundStyle(DeckInk.muted)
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

// The bilingual app uses the concrete deckText overload. The standalone
// Chinese build has no DeckLanguage module.
private func deckText<S: StringProtocol>(_ chinese: S, _ english: S) -> String { String(chinese) }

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
        let installed = hub.query.canFilterInstalled ? ["installed"] : []
        return DeckOrder.allCases.map { "sort." + $0.rawValue } + installed + ["32bit","source.all"] +
            providers.map { "source." + $0.rawValue } + (hub.query.hasFilters ? ["clear"] : [])
    }
    var body: some View {
        @Bindable var hub = hub
        DeckMenuSheet(title:"筛选与排序",prefix:prefix,order:order,
                      initial:"sort."+hub.query.order.rawValue,done:type.isAccessibilitySize ? "完成" : "显示 \(hub.results.count) 款游戏") {
            DeckSheetGroup(title:type.isAccessibilitySize ? "排序 · \(hub.results.count) 款游戏" : "排序") {
                ForEach(DeckOrder.allCases,id:\.self) { value in
                    choice(value.title,"sort."+value.rawValue,selected:hub.query.order == value) {
                        hub.query.order=value
                    }
                }
            }
            DeckSheetGroup(title:"筛选") {
                if hub.query.canFilterInstalled {
                    Toggle(DeckLibrary.installedOnlyTitle,isOn:$hub.query.installedOnly)
                        .deckFocus(prefix+"installed") { hub.query.installedOnly.toggle() }
                }
                Toggle("隐藏 32 位游戏",isOn:$hub.query.hide32Bit)
                    .deckFocus(prefix+"32bit") { hub.query.hide32Bit.toggle() }
                choice("所有来源","source.all",selected:hub.query.source == nil) { hub.query.source=nil }
                ForEach(providers,id:\.self) { value in
                    choice(value == .local ? "本地" : value.title,"source."+value.rawValue,
                           selected:hub.query.source == value.rawValue) { hub.query.source=value.rawValue }
                }
            }
            if hub.query.hasFilters {
                DeckSheetGroup {
                    Button("清除筛选条件",action:clear).deckFocus(prefix+"clear",action:clear)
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
