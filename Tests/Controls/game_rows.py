# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise the restored app/Madeira game options in a hidden macOS window in both UI languages."""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def span(src,a,b):
    i=src.index(a)
    return src[i:src.index(b,i)]


def whole(src,pattern):
    i=src.index(pattern)
    return src[i:src.index('\n}',i)+2]+'\n'


def focus_source(src):
    # Keep the action registry, geometry and press handler. Omit platform controllers.
    f=src[:src.index('import ')]+'import SwiftUI\n'
    f+=span(src,'enum BCDMove {','enum BCDRailPosition {')
    f+=span(src,'@MainActor final class BCDFocus:', '    var enabled = true {')
    f+='    var enabled = true\n    var steer: ((BCDMove) -> Bool)?\n'
    f+=span(src,'    // MARK: Registration','    // MARK: Controllers')+'}\n'
    f+=span(src,'private struct DeckFocusPlacement:', '    /// A scroll target for the controller')+'}\n'
    return f


def row_source(src):
    # Keep the actual focus modifier, toggle actions, and duplicate-value guard.
    # Use text for the label and in-memory settings for the rest of the game page.
    s=src[:src.index('import ')]+'import SwiftUI\n'
    s+='struct BCDGameQuestion: Equatable {}\n'
    for name in ['struct BCDGameChoice:', 'struct BCDGameChip:', 'enum BCDGameScreen:', 'struct BCDGameSetting:',
                 'struct BCDGameSettingGroup:', 'struct BCDGameRow:']:
        s+=whole(src,name)
    tabs=(ROOT / "App/Views/DeckOptionTabs.swift").read_text()
    s+=whole(src,"struct BCDGameSection:")
    s+=whole(src,"struct BCDGameSwitch:")
    s+=whole((ROOT / "App/Views/DeckKit.swift").read_text(),"struct DeckPress:")
    s+=whole(tabs,"struct DeckGameRowFocus:")
    s+=whole(tabs,"struct DeckGameDirectory:")
    s+='struct BCDGameTuning { var on:Bool; var status:String? }\n'
    s+='struct BCDGameDetails {\n    var groups:[BCDGameSettingGroup]\n    var tuning:BCDGameTuning?\n'
    s+=span(src,'    func setting(_ id: String) -> (group:', '\n}')+'\n}\n'
    s+=span(src,'struct BCDGameRowView: View {','    private var titleText: some View')
    s+='    private var content: some View { Text(row.title + (row.toggle == true ? " 1" : " 0")).frame(width:210,height:38) }\n}\n'
    s+='''
enum Change {case set(String,String), setTuning(Bool)}
@MainActor final class Sample:ObservableObject {
    @Published var details=BCDGameDetails(groups:[BCDGameSettingGroup(id:"items",title:"",symbol:"",settings:[
        BCDGameSetting(id:"external",title:deckText("外部更改","External change"),kind:.toggle,value:"0"),
        BCDGameSetting(id:"zero",title:deckText("初始关闭","Initially off"),kind:.toggle,value:"0"),
        BCDGameSetting(id:"one",title:deckText("初始开启","Initially on"),kind:.toggle,value:"1"),
        BCDGameSetting(id:"locked",title:deckText("已锁定","Locked"),kind:.toggle,value:"0",locked:"temporary")
    ])],tuning:BCDGameTuning(on:false))
    var configDraft:String?
    var messages=[String:String]()
    struct Link { let target: Rows.BCDGameOptionsPage }
    var deckSearchReturn: Link?
    var deckSearchQuery = ""
    var deckSearchEditing: Bool?
    @Published var enabled=true
    var writes=[String]()
    var requests=0
    func request(_ action:Change) {
        requests+=1
'''
    s+=span(src,'        if case .set(let id, let value) = action {','        // A first install')
    s+='''
        switch action {
        case .set(let id,let value):
            let i=details.groups[0].settings.firstIndex { $0.id==id }!
            writes.append(id+"="+value)
            details.groups[0].settings[i].value=value
        case .setTuning(let value):
            writes.append("tuning="+(value ? "1" : "0"))
            details.tuning?.on=value
        }
    }
}
struct Rows:View {
    @ObservedObject var model:Sample
    @EnvironmentObject private var focus:BCDFocus
    enum BCDGameOptionsPage {
        static var main: Self { .root }
        case root, search, tuning, config
    }
    @State private var options:BCDGameOptionsPage? = .tuning
    private func keepConfigDraft() { preconditionFailure() }
'''
    s+=span(src,'    private func showOptions(', '        focus.focused = id ?? BCDGameOptionsList.firstRow')
    s+='''
        focus.focused = id ?? "game.panel.row.tuning"
    }
    func row(_ setting:BCDGameSetting)->BCDGameRow {
        let id=setting.id
        var row=BCDGameRow(id:id,title:setting.title,changed:setting.changed)
        switch setting.kind {
'''
    s+=span(src,'        case .toggle:\n            row.toggle = setting.isOn','        case .text:')
    s+='''
        default:preconditionFailure()
        }
        return row
    }
    var body:some View {
        VStack {
            ForEach(model.details.groups[0].settings) { setting in
                BCDGameRowView(row:row(setting))
            }
            if options == .tuning {
                if let tuning=model.details.tuning { tuningPage(tuning) }
            } else {
                BCDGameRowView(row:BCDGameRow(id:"tuning",title:deckText("自动调优","Auto-tune"),chevron:true,run:{
                    model.writes.append("open")
                    showOptions(.tuning)
                }))
            }
            BCDGameRowView(row:BCDGameRow(id:"action",title:deckText("操作","Action"),enabled:model.enabled,run:{ model.writes.append("action") }))
        }
        .onAppear {
            focus.setHandlers([(BCDHint(button:.b,title:""),{ showOptions(.main,focusing:"game.panel.row.tuning") })])
        }
    }
'''
    # Only the initial switch belongs in this probe. Later rows may vary by game.
    s+=span(src,'    private func tuningPage(_ tuning:', '\n        if ').replace('var rows =','let rows =')
    s+='''
        return VStack {
            ForEach(rows) { BCDGameRowView(row:$0) }
        }
    }
}
'''
    return s


def search_source(app):
    # Exercise the same action as a managed Steam install. The store supplies
    # the target code, independently of the interface and installed language.
    settings = (ROOT / "App/Views/DeckSettings.swift").read_text()
    steam = (app / "SwiftSteam/Library/SteamAppInfo.swift").read_text()
    live = (app / "BCDGamePageLive.swift").read_text()
    return (whole(settings, "private enum DeckBarSearch {") + whole(settings, "enum DeckGameAliases {")
            + "enum SteamLanguage {\n" + span(steam, "    static var all: [(code: String, name: String)]",
                                              "    /// The setting:") + "}\n"
            + "func download(_ wanted: String) -> BCDGameSetting {\n    var settings = [BCDGameSetting]()\n"
            + span(live, 'settings.append(BCDGameSetting(id: "langdownload"', '\n            }')
            + "\n    return settings[0]\n}\n")


def check(trace):
    expected = [
        "twice-zero zero=1,zero=0 game.panel.row.zero",
        "twice-one one=0,one=1 game.panel.row.one",
        "twice-tuning tuning=1,tuning=0 game.panel.row.tuning",
        "locked  game.panel.row.locked",
        "unlocked locked=1 game.panel.row.locked",
        "relocked  game.panel.row.locked",
        "changed-to-one external=0 game.panel.row.external",
        "disabled-action  game.panel.row.action",
        "reenabled-action action game.panel.row.action",
        "rebuilt-button-action one=0,one=1 game.panel.row.one",
        "reopened open,tuning=1,open,tuning=0 game.panel.row.tuning",
        "directory-unlock second game.panel.row.deleteGameFiles",
        "directory-lock first,third game.panel.row.deleteGameFiles",
        "directory-new-action updated game.panel.row.deleteGameFiles",
        "directory-late-owner new-owner,new-owner game.panel.row.deleteGameFiles",
        "detail-new-action sign-in game.panel.row.sync",
    ]
    if trace.splitlines() != expected:
        raise AssertionError(trace)


def run(app):
    with tempfile.TemporaryDirectory() as folder:
        temp = Path(folder)
        focus, rows, probe = (temp / name for name in ("Focus.swift", "Rows.swift", "probe"))
        ink = whole((ROOT / "App/Views/DeckKit.swift").read_text(), "enum DeckInk {")
        focus.write_text(focus_source((app / "BCDFocus.swift").read_text()) + ink)
        rows.write_text(row_source((app / "BCDGamePage.swift").read_text()) + search_source(app))
        subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-O", "-j", "1", "-num-threads", "1",
                        "-whole-module-optimization", focus, rows, ROOT / "Core/DeckFocusLayout.swift", ROOT / "Core/DeckMenu.swift",
                        ROOT / "Core/DeckLanguage.swift", ROOT / "Core/DeckPalette.swift",
                        Path(__file__).with_name("GameRows.swift"), "-o", probe], check=True)
        for language, title in (("en", "Initially off"), ("zh-Hans", "初始关闭")):
            output = subprocess.check_output([probe, "-GLaDiOS.interfaceLanguage", language], text=True, timeout=30)
            header, _, trace = output.partition("\n")
            if header != f"{language} {title}":
                raise AssertionError(f"Expected {language} {title}, got {header!r}")
            check(trace)
            print(f"Game rows passed ({language})")


if __name__ == "__main__":
    run(Path(sys.argv[1]))
