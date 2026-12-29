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

enum BCDStyle { static let lavender = Color.orange }
extension EnvironmentValues { @Entry var deckSearchTarget: String? = nil }

@main @MainActor enum Probe {
    static func main() {
        _=NSApplication.shared.setActivationPolicy(.prohibited)
        let sample=Sample(), f=BCDFocus()
        f.openLayer("game.panel.")
        let rows=Rows(model:sample)
        let root=rows.coordinateSpace(name:BCDFocus.space).environmentObject(f)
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
        w.contentView=nil
        w.close()
    }
}
