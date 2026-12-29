"""GLaDiOS's controller scope, physical focus order, scrolling and edit affordances."""

def integrate(read,files,replace,section):
    unit="BCDFocus"
    def patch(a,b):replace(unit,a,b)
    # Keep the retiring layer on top until SwiftUI actually removes it. Queued
    # presses must not reach either its old controls or the page underneath.
    patch('    private struct Layer {', '''    private struct Layer {
        var closing = false''')
    patch('    func closeLayer(_ prefix: String) {','''    func endInput(in prefix: String) {
        if let index = layers.lastIndex(where: { $0.prefix == prefix }) { layers[index].closing = true }
    }

    func closeLayer(_ prefix: String) {''')
    for method in ('press(_ button: BCDButton)', 'move(_ direction: BCDMove)'):
        start = '    func ' + method + ' {\n        guard enabled'
        patch(start + ' else { return }', start + ', layers.last?.closing != true else { return }')
    # Every focusable row observes this model. A held direction at a boundary
    # should still reach the route without invalidating the entire page.
    patch('        controllerActive = true\n        if button == .a,',
          '        if !controllerActive { controllerActive = true }\n        if button == .a,')
    patch('        let wasActive = controllerActive\n        controllerActive = true',
          '        let wasActive = controllerActive\n        if !wasActive { controllerActive = true }')
    # Views with matching ids can coexist briefly when switching portrait /
    # landscape. An outgoing view must never overwrite its successor's frame.
    patch('    static let space = "bcd.focus"','    nonisolated static let space = "bcd.focus"')
    patch('    func register(_ id: String, frame: CGRect) { frames[id] = frame }','''    private var pendingBounds:[UUID:(id:String,frame:CGRect)]=[:]
    func register(_ id:String,frame:CGRect,owner:UUID) {
        if owners[id] == owner { frames[id]=frame }
        else { pendingBounds[owner]=(id,frame) }
    }''')
    patch('        if let owner { owners[id] = owner }','''        if let owner {
            if let bounds=pendingBounds.removeValue(forKey:owner),bounds.id==id {
                frames[id]=bounds.frame
            } else if owners[id] != owner { frames[id]=nil }
            owners[id]=owner
        }''')
    patch('        if let owner, let latest = owners[id], latest != owner { return }','''        if let owner {
            if pendingBounds[owner]?.id==id { pendingBounds[owner]=nil }
            if let latest=owners[id],latest != owner {return}
        }''')
    # Only a navigator that knows its live rows can preserve a recycled target.
    patch('    private var navigators: [String: (UUID, (BCDMove) -> Bool)] = [:]', '''    private typealias Navigator = (owner: UUID, move: (BCDMove) -> Bool, recycle: ((String) -> String?)?)
    private var navigators: [String: Navigator] = [:]
    private func navigator(for id: String) -> Navigator? {
        navigators.filter { id.hasPrefix($0.key) }.max { $0.key.count < $1.key.count }?.value
    }''')
    patch('    func setNavigator(_ prefix: String, owner: UUID, move: @escaping (BCDMove) -> Bool) {',
          '''    func setNavigator(_ prefix: String, owner: UUID, recycle: ((String) -> String?)? = nil,
                      move: @escaping (BCDMove) -> Bool) {''')
    patch('        navigators[prefix] = (owner, move)', '        navigators[prefix] = (owner, move, recycle)')
    patch('        if navigators[prefix]?.0 == owner { navigators[prefix] = nil }', '''        guard let current = navigators[prefix], current.owner == owner else { return }
        if current.recycle != nil, let id = focused, id.hasPrefix(prefix), actions[id] == nil { focused = nil }
        navigators[prefix] = nil''')
    patch('        if focused == id { focused = nil }','''        guard focused == id else { return }
        if controllerActive, retainsRow?(id) == true { return }
        // The old action and frame are already gone. Keep only the logical selection.
        let next = controllerActive && enabled ? navigator(for: id)?.recycle?(id) : nil
        if next != id { focused = next }''')
    patch('    @Published var focused: String?', '''    @Published var focused: String?
    @Published var deckAdjusting: String?
    var retainsRow: ((String) -> Bool)?
    var deckRoute: ((String?,BCDMove) -> Bool)?
    func visibleControls(_ prefix:String) -> [String] {
        DeckFocusLayout.visualOrder(frames.filter { actions[$0.key] != nil && reachable($0.key) }, prefix:prefix)
    }
    func hasControl(_ id:String)->Bool {
        reachable(id) && actions[id] != nil && frames[id] != nil
    }
    func activate(_ id:String) {
        if reachable(id) { actions[id]?() }
    }''')
    patch('    func touched() { if controllerActive { controllerActive = false } }','''    func touched() {
        guard controllerActive else { return }
        deckAdjusting=nil
        controllerActive=false
        if let id = focused, actions[id] == nil,
           retainsRow?(id) == true || navigator(for: id)?.recycle != nil { focused = nil }
    }''')
    patch('let route = navigators.first(where: { id.hasPrefix($0.key) }), route.value.1(direction)',
          'let route = navigator(for: id), route.move(direction)')
    section(unit,'private struct BCDFocusFrameKey: PreferenceKey {','private struct BCDFocusable: ViewModifier {','''private struct DeckFocusPlacement: Equatable {
    let id: String
    let frame: CGRect
}

''')
    patch('private struct BCDFocusable: ViewModifier {', '''private struct BCDFocusable: ViewModifier {
    @Environment(\\.deckSearchTarget) private var searchTarget''')
    section(unit,'        let isFocused = focus.controllerActive && focus.focused == id','            .accessibilityAddTraits(.isButton)','''        let isFocused = focus.controllerActive && focus.focused == id
        let row = id.hasPrefix("settings.") || id.hasPrefix("deck.")
        let editing = focus.deckAdjusting == id
        content
            .overlay {
                if isFocused {
                    let edge = editing ? DeckInk.shell : DeckInk.active
                    let ring = RoundedRectangle(cornerRadius:max(0,cornerRadius + (row ? 0 : 3)),style:.continuous)
                    ring.strokeBorder(edge,lineWidth:editing ? 3.25 : 2.75)
                        .background(ring.strokeBorder(DeckInk.base,lineWidth:editing ? 4.75 : 4.25))
                        .padding(row ? 0 : -3)
                        .shadow(color:DeckInk.base.opacity(0.7),radius:2)
                        .background(DeckFocusReveal(key:id,animate:true))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else if !focus.controllerActive && searchTarget == id {
                    let outline = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    outline.fill(BCDStyle.lavender.opacity(0.08))
                        .overlay(outline.strokeBorder(BCDStyle.lavender.opacity(0.8), lineWidth: 1.5))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            // Never alter geometry or preference ordering to draw the ring.
            .onGeometryChange(for:DeckFocusPlacement.self) {
                DeckFocusPlacement(id:id,frame:$0.frame(in:.named(BCDFocus.space)))
            } action:{ place in
                guard place.id==id, !place.frame.isEmpty else {return}
                focus.register(place.id,frame:place.frame,owner:owner)
            }
            .onAppear { focus.setAction(id, action, owner: owner) }
            .onChange(of:id) { old,new in
                focus.unregister(old,owner:owner)
                focus.setAction(new,action,owner:owner)
            }
            .onDisappear { focus.unregister(id, owner: owner) }
''')
    # Focus is shared by buttons, text fields, switches and sliders. Assigning
    # .isButton to a parent overrides the native roles of all its descendants.
    patch('            .accessibilityAddTraits(.isButton)\n','')
    patch('        return rootPrefix.map { id.hasPrefix($0) } ?? true','''        if deckRoute != nil && id.hasPrefix("deck.header.") {return true}
        return rootPrefix.map { id.hasPrefix($0) } ?? true''')
    patch('        if wasActive, let steer, steer(direction) { return }','''        if wasActive, let steer, steer(direction) { return }
        if !layerOpen, (wasActive || focused == nil), let deckRoute, deckRoute(focused,direction) { return }''')
    replace("BCDGamePage",'''        if plan.others.contains(where: { $0.action == .update }) {
            list.append((BCDHint(button: .y, title: "Update"), { model.request(.update) }))
        }''','''        list.append((BCDHint(button:.y,title:"收藏"), { [weak focus] in focus?.activate("game.favorite") }))''')
    replace("BCDGamePage",'''title: onMain ? main.title : "Select"), { model.request(main.action) }''',
            '''title:onMain ? main.title : "选择"), { if onMain { model.request(main.action) } }''')
    # Give the lazy rows a target SwiftUI can resolve before a row exists.
    replace("BCDSettingsAll","case .option(let entry, _, _): return entry.key",
        "case .option(let entry, _, _): return BCDConfigRow.focusID(entry.key)")
    replace("BCDSettingsAll","            if shown.isEmpty && unlisted.isEmpty {",
        "            .scrollTargetLayout()\n            if shown.isEmpty && unlisted.isEmpty {")
    # A deferred transition between list and detail must still belong to this page.
    replace("BCDRecommendedCatalogView","                    guard focus.controllerActive else { return }",
        '''                    guard focus.controllerActive, model.selected == .recommended, openRule == new,
                          focus.ownsLayer("settings.") || focus.ownsRoot("settings.") else { return }''')
    settings(read,files,replace,section)

def settings(read,files,replace,section):
    unit="BCDSettings"
    def patch(a,b):replace(unit,a,b)
    patch('''    var navigator: BCDSettingsNavigator {
        BCDSettingsNavigator(mode: mode, sections: visibleSections, selected: selected, pushed: pushed, order: order,
                             adjustable: Set(steppers.keys), hasDone: !retainsDetail)
    }''','''    private var recommendedList:Bool {
        // Only the recommended list publishes search first, even with no matches.
        // A rule's detail uses ordinary cards and keeps their visual order.
        selected == .recommended && order.first == BCDSettingsID.control(.recommended, "search")
    }
    private func retainsLazyRow(_ id:String) -> Bool {
        if selected == .all { return id.hasPrefix(BCDConfigRow.focusID("")) && order.contains(id) }
        return recommendedList && id.hasPrefix(BCDSettingsID.control(.recommended, "rule.")) && order.contains(id)
    }
    // Virtualized pages publish an explicit order including unmaterialized rows.
    // Ordinary cards use laid-out frames, unaffected by nested subview groups.
    var navigationOrder:[String] {
        if selected == .all || recommendedList { return order }
        let rows=focus?.visibleControls("settings."+selected.rawValue+".") ?? []
        return rows.isEmpty ? order : rows
    }
    var navigator: BCDSettingsNavigator {
        BCDSettingsNavigator(mode:mode, sections:visibleSections, selected:selected, pushed:pushed,
            order:navigationOrder, adjustable:[], hasDone:false)
    }
    func adjusting(_ id:String?) -> Bool {
        id != nil && focus?.deckAdjusting == id && steps(id)
    }
    func controllerAction(_ id:String, action:() -> Void) {
        guard let focus,focus.controllerActive,steps(id) else {action();return}
        focus.deckAdjusting=adjusting(id) ? nil : id
        installButtons()
    }''')
    patch('        self.close = close\n        focus.steer', '''        self.close = close
        if !retainsDetail { focus.openLayer("settings.") }
        focus.retainsRow = { [weak self] id in self?.retainsLazyRow(id) == true }
        focus.steer''')
    patch('        focus.steer = nil\n        focus.setHandlers([])','''        focus.steer = nil
        focus.retainsRow = nil
        focus.deckAdjusting=nil
        focus.setHandlers([])
        if !retainsDetail { focus.closeLayer("settings.") }''')
    patch('''        order = ids
        guard focusFirst, let first = ids.first else { return }''','''        // A filter or the detail page can remove a recycled row without another onDisappear.
        if let focus, let id = focus.focused, retainsLazyRow(id), !ids.contains(id) {
            // In the overrides list the add form is hidden. Resetting a
            // focused row removes it. Stay on the next row, the previous one
            // at the end, or the switch when the last override is gone.
            let filter = BCDSettingsID.control(.all, "overrides")
            if selected == .all, focus.controllerActive, ids.contains(filter),
               !ids.contains(BCDSettingsID.control(.all, "add")), let index = order.firstIndex(of: id) {
                focus.focused = ids[min(index, ids.count - 1)]
            } else {
                focus.focused = nil
            }
        }
        order = DeckFocusLayout.unique(ids)
        guard focusFirst, let first = directoryMatch(in: navigationOrder) ?? navigationOrder.first else { return }''')
    patch('        if covered != nil { return coveredLayer == nil }',
          '''        if coveredLayer == Self.controllersLayer,let focus { return steerControllers(move,focus:focus) }
        if covered != nil { return coveredLayer == nil }''')
    patch('''        return apply(navigator.move(move, from: focus?.focused))''','''        if let focus,steerDirectory(move,focus:focus) { return true }
        if let focus, let id=focus.focused, adjusting(id) {
            switch move {
            case .left,.right:
                steppers[id]?(move == .left ? -1 : 1)
                return true
            case .up,.down:
                focus.deckAdjusting=nil
                installButtons()
            }
        }
        return apply(navigator.move(move, from: focus?.focused))''')
    patch('        if let inner = BCDSettingsSectionBack.shared.inner, inner() { return }\n        apply(navigator.back(from: focus?.focused))', '''        if let focus,focus.deckAdjusting != nil {
            focus.deckAdjusting=nil
            installButtons()
            return
        }
        if let focus,leaveDirectorySearch(focus:focus) { return }
        if let inner = BCDSettingsSectionBack.shared.inner, inner() { return }
        apply(navigator.back(from: focus?.focused))''')
    patch('    func focusMoved(to id: String?) {','''    func focusMoved(to id: String?) {
        if focus?.deckAdjusting != id { focus?.deckAdjusting=nil }''')
    patch('        .bcdFocusable(BCDSettingsID.done, cornerRadius: 22, action: close)\n','')
    patch('''            .bcdFocusable(id, cornerRadius: cornerRadius, action: action)
            .id(id)''','''            .bcdFocusable(id, cornerRadius: cornerRadius) { model.controllerAction(id,action:action) }
            .id(id)''')
    patch('''        focus.setAction(id, action)
        model.register(id, step: step, reset: reset)''','''        focus.setAction(id) { model.controllerAction(id, action:action) }
        model.register(id, step: step, reset: reset)''')
    patch('''        } else {
            let onList = id.flatMap(BCDSettingsID.listSection) != nil''','''        } else if adjusting(id) {
            list=[(BCDHint(button:.a,title:"完成调整"),{}),
                  (BCDHint(button:.b,title:"退出调整"),{ [weak self] in self?.back() })]
        } else {
            let onList = id.flatMap(BCDSettingsID.listSection) != nil''')
    patch('title: onList ? "Open" : steps(id) ? "Next" : "Choose"', 'title:onList ? "打开" : steps(id) ? "调整" : "选择"')
    patch('title: navigator.back(from: id) == .close ? "关闭" : "Back"',
          'title:backEndsSearch(from: id) ? "退出搜索" : navigator.back(from:id) == .close ? "关闭" : "返回"')
    patch('            if let id, resetters[id] != nil {','''            if onList && (!searchingDirectory || directoryGroups.count>1) {
                list.append((BCDHint(button:.leftShoulder,title:searchingDirectory ? "上一组" : DeckSettingsTab.previousHint), { [weak self,weak focus] in
                    if let focus { self?.jumpDirectory(-1,focus:focus) }
                }))
                list.append((BCDHint(button:.rightShoulder,title:searchingDirectory ? "下一组" : DeckSettingsTab.nextHint), { [weak self,weak focus] in
                    if let focus { self?.jumpDirectory(1,focus:focus) }
                }))
            }
            if onList || id==Self.advancedSearch {
                list.append((BCDHint(button:.y,title:"搜索"), { [weak self,weak focus] in
                    focus?.focused=Self.directorySearch
                    self?.deckSearchRequest += 1
                }))
            } else if let id, resetters[id] != nil {''')
    patch('if covered == nil && confirm == nil && reading == nil, let tabCycle {',
          '''if covered == nil && confirm == nil && reading == nil, let tabCycle,
           !list.contains(where: { $0.0.button == .leftShoulder }) {''')
    old_hints='''            // Upright there is room for three: Menu's Close goes (B closes from the list too).
            ForEach(focus.hints.filter { layout != .phonePortrait || $0.button != .menu }) {
                BCDHintView(hint: $0).fixedSize()
            }'''
    # Full-screen and embedded Settings each have a hint bar.
    assert read(unit).count(old_hints)==2
    files[unit]=read(unit).replace(old_hints,'''            DeckHintStrip(hints: focus.hints.filter { hint in
                if hint.button == .menu { return layout != .phonePortrait && !focus.hints.contains { $0.button == .b && $0.title == hint.title } }
                return true
            }, switchingGroups: model.searchingDirectory)''')
    patch('        .onChange(of: mode) { _, new in model.layoutChanged(to: new) }','''        .onChange(of: mode) { _, new in model.layoutChanged(to: new) }
        .onChange(of: model.deckQuery) { _,_ in model.installButtons() }''')
    patch('            custom().id(section)','''            custom().id(section)
                .onScrollPhaseChange { _,phase in if phase == .interacting { focus.touched() } }
                .task(id:section) {
                    await Task.yield()
                    guard !Task.isCancelled,model.selected == section else {return}
                    model.orderChanged([])
                }''')
    patch('            .onPreferenceChange(BCDSettingsOrderKey.self) { ids in','''            .onScrollPhaseChange { _,phase in
                if phase == .interacting { focus.touched() }
                // Recheck the final target after overlapping scrolls recycle variable-height rows.
                if phase == .idle, section == .all { keepRingInView(proxy) }
            }
            .environment(\\.deckSearchTarget, section.searchTarget(model.deckQuery))
            .task(id: model.deckQuery) {
                guard let target = section.searchTarget(model.deckQuery) else { return }
                await Task.yield()
                guard !Task.isCancelled, model.selected == section else { return }
                proxy.scrollTo(target, anchor: .top)
            }
            .onPreferenceChange(BCDSettingsOrderKey.self) { ids in''')
    patch('        let anchor: UnitPoint','''        // A queued layout correction may belong to a previous row or page.
        if section == .all || section == .recommended {
            guard model.selected == section, focus.controllerActive, focus.focused == id, model.order.contains(id),
                  focus.ownsLayer("settings.") || focus.ownsRoot("settings.") else { return }
        }
        let anchor: UnitPoint''')
    s=read(unit)
    files[unit]=s.replace('if model.steps(focus.focused) {','if model.adjusting(focus.focused) {').replace('Text("Change").font','Text("调整").font')


    # On rotation a new row can register before the outgoing view disappears.
    # Tie each stepper to its live owner, just like the A button in BCDFocus.
    patch('    private var steppers: [String: (Int) -> Void] = [:]', '''    private var steppers: [String: (Int) -> Void] = [:]
    private var rowOwners: [String:UUID] = [:]''')
    patch('    func register(_ id: String, step: ((Int) -> Void)?, reset: (() -> Void)?) {','''    func register(_ id:String, step: ((Int) -> Void)?,reset:(() -> Void)?,owner:UUID) {
        rowOwners[id]=owner
        let couldStep=steps(id)''')
    patch('if focus?.focused == id && hadReset != (reset != nil)', 'if focus?.focused == id && (hadReset != (reset != nil) || couldStep != steps(id))')
    patch('    func unregister(_ id: String) {','''    func unregister(_ id:String,owner:UUID) {
        guard rowOwners[id]==owner else { return }
        rowOwners[id]=nil''')
    patch('''    let reset: (() -> Void)?
    let action: () -> Void

    func body(content: Content)''','''    let reset: (() -> Void)?
    let action: () -> Void
    @State private var owner=UUID()

    func body(content: Content)''')
    patch('            .onDisappear { model.unregister(id) }','''            .onChange(of:id) { old,_ in model.unregister(old,owner:owner);take() }
            .onDisappear { model.unregister(id,owner:owner) }''')
    patch('        model.register(id, step: step, reset: reset)','        model.register(id,step:step,reset:reset,owner:owner)')
    s=read(unit)
    assert s.count("model.controllerAction(id,action:action)")==1
    files[unit]=s.replace("model.controllerAction(id,action:action)", "performControllerAction()").replace("focus.setAction(id) { model.controllerAction(id, action:action) }", "focus.setAction(id) { performControllerAction() }")
    patch('    private func take() {','''    private func performControllerAction() {
        if step != nil && !model.steps(id) { take() }
        model.controllerAction(id,action:action)
    }
    private func take() {''')
    patch('step: step, action: cycle)', 'step:enabled ? step : nil, action:cycle)')

