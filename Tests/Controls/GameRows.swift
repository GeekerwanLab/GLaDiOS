// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI
import AppKit
enum BCDDuoFeatures { static let active = false }
enum BCDFocusSteppers { static func step(_ id:String?,_ d:BCDMove)->Bool { false } }
struct DeckFocusReveal:View {
    let key:String
    let animate:Bool
    var body:some View { Color.clear }
}

enum BCDStyle {
    static let lavender = DeckInk.active, text = DeckInk.shell, textSoft = DeckInk.muted
    static let surface = DeckInk.panel, stroke = DeckInk.line, alert = DeckInk.danger
    static let glow = DeckInk.active, onAccent = DeckInk.onAccent
}
enum BCDGameColors { static let amber = DeckInk.warning }
extension EnvironmentValues { @Entry var deckSearchTarget: String? = nil }

// Mount two instances with the same focus ID during a layout transition.
// These rows only record the request. No game, download or account is used.
@MainActor private final class DirectoryProbe: ObservableObject {
    @Published var original: BCDGameRow?
    @Published var replacement: BCDGameRow?
    @Published var detail: BCDGameRow?
}

private struct DirectoryRows: View {
    @ObservedObject var probe: DirectoryProbe

    var body: some View {
        ZStack {
            if let row = probe.original { directory(row) }
            if let row = probe.replacement { directory(row).offset(y: 80) }
            if let row = probe.detail { BCDGameRowView(row: row) }
        }
    }

    private func directory(_ row: BCDGameRow) -> some View {
        DeckGameDirectory(sections: [BCDGameSection(title: deckText("管理", "Manage"), rows: [row])])
    }
}

@main @MainActor enum Probe {
    private static func checkSearchAliases() {
        for (key, terms) in [
            "downloadsize": ["下载大小", "Download Size"],
            "installsize": ["预计占用空间", "Estimated Installed Size"],
            "langinstalled": ["已安装语言", "Installed Language"],
            "findstore": ["在 Steam 中查找", "在 Steam 上查找", "Find on Steam"]
        ] {
            for term in terms {
                precondition(DeckMenuSearch(term).rank(DeckGameAliases.keywords[key] ?? "") == .word, term)
            }
        }
        for (code, zh, en) in [("english", "英语", "English"), ("japanese", "日语", "Japanese")] {
            let action = download(code)
            precondition(action.title == deckText("下载并使用" + zh, "Download & Use " + en))
            precondition(action.value.isEmpty && action.kind == .action)
            let index = action.title + " " + (action.deckSearchAlias ?? "")
            for term in ["下载并使用" + zh, "Download & Use " + en] {
                precondition(DeckMenuSearch(term).matches(index), term)
            }
            for term in ["下载并使用英语", "Download & Use English"] {
                precondition(DeckMenuSearch(term).matches(index) == (code == "english"), term)
            }
        }
    }

    static func main() {
        checkSearchAliases()
        _=NSApplication.shared.setActivationPolicy(.prohibited)
        let sample=Sample(), f=BCDFocus()
        f.openLayer("game.panel.")
        let rows=Rows(model:sample)
        let directory=DirectoryProbe()
        let root=ZStack { rows; DirectoryRows(probe:directory) }
            .coordinateSpace(name:BCDFocus.space).environmentObject(f)
        let host=NSHostingView(rootView:root)
        host.sizingOptions=[]
        let w=NSWindow(contentRect:CGRect(x:0,y:0,width:400,height:400),styleMask:.borderless,backing:.buffered,defer:true)
        w.isReleasedWhenClosed=false
        w.contentView=host
        func settle(_ seconds:TimeInterval = 0.065) {
            let deadline=Date(timeIntervalSinceNow:seconds)
            repeat {
                host.needsLayout=true
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until:min(deadline,Date(timeIntervalSinceNow:0.013)))
            } while Date()<deadline
            precondition(!w.isVisible && !w.isKeyWindow)
        }
        func at(_ id:String) {
            let key="game.panel.row."+id
            f.preview(focused:key)
            settle()
            precondition(f.focused==key && f.hasControl(key))
        }
        func press() {
            let key=f.focused!
            f.press(.a)
            settle()
            precondition(f.focused==key && f.hasControl(key))
        }
        func report(_ label:String) {
            print(label,sample.writes.joined(separator:","),f.focused ?? "?")
            sample.writes=[]
        }
        func expect(_ id:String, _ on:Bool) {
            if id == "tuning" {
                precondition(sample.details.tuning?.on == on)
            } else {
                let setting=sample.details.setting(id)!.setting
                precondition(setting.value == (on ? "1" : "0"))
                precondition(rows.row(setting).toggle == on)
            }
        }
        settle()
        print(DeckLanguage.current.rawValue,rows.row(sample.details.setting("zero")!.setting).title)
        for (id,initial) in [("zero",false),("one",true),("tuning",false)] {
            at(id)
            expect(id,initial)
            press()
            expect(id,!initial)
            press()
            expect(id,initial)
            report("twice-"+id)
        }
        at("locked")
        let before=sample.requests
        press()
        precondition(sample.requests==before)
        expect("locked",false)
        report("locked")
        sample.details.groups[0].settings[3].locked=nil
        settle()
        press()
        expect("locked",true)
        report("unlocked")
        sample.details.groups[0].settings[3].locked="temporary"
        settle()
        let after=sample.requests
        press()
        precondition(sample.requests==after)
        expect("locked",true)
        report("relocked")
        at("external")
        sample.details.groups[0].settings[0].value="1"
        settle()
        expect("external",true)
        press()
        expect("external",false)
        report("changed-to-one")
        at("action")
        sample.enabled=false
        settle()
        press()
        report("disabled-action")
        sample.enabled=true
        settle()
        press()
        report("reenabled-action")
        at("one")
        let setting=sample.details.groups[0].settings[2]
        rows.row(setting).run()
        settle()
        expect("one",false)
        rows.row(sample.details.groups[0].settings[2]).run()
        settle()
        expect("one",true)
        report("rebuilt-button-action")
        at("tuning")
        for on in [true,false] {
            f.press(.b)
            settle(0.08)
            f.press(.a)
            settle(0.35)
            f.press(.a)
            settle()
            expect("tuning",on)
        }
        report("reopened")

        func fileRow(_ token: String, enabled: Bool = true) -> BCDGameRow {
            BCDGameRow(id: "deleteGameFiles", title: deckText("删除游戏和文件", "Delete game & files"),
                       symbol: "trash", tone: .destructive, enabled: enabled,
                       run: { sample.writes.append(token) })
        }
        for locked in [true, false] {
            directory.original = fileRow("first", enabled: !locked)
            settle()
            at("deleteGameFiles")
            press()
            directory.original = fileRow("second", enabled: locked)
            settle()
            press()
            directory.original = fileRow("third", enabled: !locked)
            settle()
            press()
            report(locked ? "directory-unlock" : "directory-lock")
            directory.original = nil
            settle()
            precondition(!f.hasControl("game.panel.row.deleteGameFiles"))
        }

        directory.original = fileRow("stale")
        settle()
        at("deleteGameFiles")
        directory.original = fileRow("updated")
        settle()
        press()
        report("directory-new-action")

        let key = "game.panel.row.deleteGameFiles"
        let originalFrame = f.frame(of: key)
        directory.replacement = fileRow("new-owner")
        settle()
        let replacementFrame = f.frame(of: key)
        precondition(replacementFrame != nil && replacementFrame != originalFrame)
        directory.original = fileRow("old-owner")
        settle()
        press()
        directory.original = nil
        settle()
        precondition(f.frame(of: key) == replacementFrame)
        press()
        report("directory-late-owner")
        directory.replacement = nil
        settle()

        directory.detail = BCDGameRow(id: "sync", title: deckText("同步", "Sync"),
                                      run: { sample.writes.append("sync") })
        settle()
        at("sync")
        directory.detail = BCDGameRow(id: "sync", title: deckText("登录", "Sign In"),
                                      run: { sample.writes.append("sign-in") })
        settle()
        press()
        report("detail-new-action")
        w.contentView=nil
        w.close()
    }
}
