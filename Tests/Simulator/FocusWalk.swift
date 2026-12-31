// SPDX-License-Identifier: GPL-3.0-only
// Test harness only. Never loaded into a device or included by the host build.
#if IDECK_PREVIEW
import SwiftUI

@MainActor enum DeckFocusWalk {
    static var cpuWrites=[String]()
    static var gameWrites=[String]()
    private struct Step:Encodable {
        var cpuWrites:[String]
        var gameWrites:[String]
        var key:String
        var id:String
        var active:Bool
        var editing:Bool
        var playBar:Bool
        var filesOpen:Bool
        var favorites:Int
        var language:String
        var preference:String
        var prompt:String
        var frame:[Int]
        var hints:[String]
        var tuning: [String]?
    }
    private struct Walk:Encodable {
        var steps=[Step]()
        var actions=[String]()
        var frames=[String:[Int]]()
        var initial=[String:[Int]]()
        var viewport=[Int]()
        var shellWidth=0
        var cloudGame: String?
        var cloudProgress: Double?
        var done=false
    }

    static func start(_ focus:BCDFocus,store:BCDStore) {
        let settings=UserDefaults.standard
        guard let keys=settings.string(forKey:"DeckWalk") else {return}
        let seed=settings.string(forKey:"DeckSeed")
        let gap=max(45,min(1200,settings.integer(forKey:"DeckGap")))
        func rect(_ f:CGRect?) -> [Int] {
            guard let f, f.minX.isFinite,f.minY.isFinite else {return []}
            return [f.minX,f.minY,f.width,f.height].map {Int($0.rounded())}
        }
        let file=FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("IDeckWalk.json")
        Task { @MainActor in
            var log=Walk()
            @MainActor func capture(_ key:String) {
                log.actions=focus.testActions
                log.frames=focus.testFrames.mapValues(rect)
                let now=focus.focused ?? ""
                let window=UIApplication.shared.connectedScenes.compactMap{$0 as? UIWindowScene}.first?.keyWindow
                log.viewport=rect(window?.bounds)
                if let window {
                    // The shell's named coordinate space starts at the safe
                    // leading edge even when its art extends under the cutout.
                    let insets=window.safeAreaInsets
                    log.shellWidth=Int((window.bounds.width-insets.left-insets.right).rounded())
                }
                log.steps.append(.init(cpuWrites:cpuWrites,gameWrites:gameWrites,key:key,id:now,active:focus.controllerActive,editing:focus.deckAdjusting != nil,
                    playBar:DeckPlayVisibility.global,filesOpen:DeckFileInbox.shared.open,
                    favorites:store.deck.collections.favorites.count,
                    language:DeckLanguage.current.rawValue,preference:DeckLanguage.preference.rawValue,prompt:DeckJITNetwork.shared.quickPrompt.title,
                    frame:rect(focus.frame(of:now)),hints:focus.hints.map(\.title),tuning:DeckTunePreview.snapshot))
                try? JSONEncoder().encode(log).write(to:file,options:.atomic)
            }
            try? await Task.sleep(for:.milliseconds(1250))
            // A compact phone starts in the directory. Open the selected page
            // before focusing a detail such as the touch profile disclosure.
            if let seed, let page = settings.string(forKey: "DeckSection"),
               seed.hasPrefix("settings." + page + "."), focus.testFrames[seed] == nil,
               focus.testFrames["settings.list." + page] != nil {
                focus.preview(focused: "settings.list." + page)
                focus.move(.right)
                for _ in 0..<16 {
                    if focus.testActions.contains(seed) { break }
                    try? await Task.sleep(for: .milliseconds(80))
                }
            }
            if let seed {focus.preview(focused:seed=="current" ? focus.focused : seed)}
            try? await Task.sleep(for:.milliseconds(260))
            log.initial=focus.testFrames.mapValues(rect)
            capture("initial")
            for key in keys.split(separator:",").prefix(160) {
                switch key {
                case "up":focus.move(.up)
                case "down":focus.move(.down)
                case "left":focus.move(.left)
                case "right":focus.move(.right)
                case "a":focus.press(.a)
                case "b":focus.press(.b)
                case "x":focus.press(.x)
                case "y":focus.press(.y)
                case "lb":focus.press(.leftShoulder)
                case "rb":focus.press(.rightShoulder)
                case "menu":focus.press(.menu)
                case "touch":focus.touched()
                case "resume-sample" where settings.bool(forKey: "DeckInterruptedDownloads"):
                    // Simulate a backend update while the controller is still on this job.
                    if let i = store.downloads.firstIndex(where: { $0.id == "steam.8" }) {
                        store.downloads[i].paused = false
                    }
                case "wait":try? await Task.sleep(for:.milliseconds(500))
                default:break
                }
                try? await Task.sleep(for:.milliseconds(gap))
                capture(String(key))
            }
            try? await Task.sleep(for:.milliseconds(525))
            // A long repeat can still be laying out lazy rows on a small
            // screen. Record the same final frame that a screenshot shows.
            if keys.split(separator: ",").count > 14 {
                var previous = focus.focused.flatMap { focus.testFrames[$0] }
                var stable = 0
                for _ in 0..<10 {
                    try? await Task.sleep(for: .milliseconds(125))
                    let current = focus.focused.flatMap { focus.testFrames[$0] }
                    stable = current != nil && current == previous ? stable + 1 : 0
                    if stable >= 3 { break }
                    previous = current
                }
            }
            log.cloudGame=DeckCloudPreview.shared.visibleID
            log.cloudProgress=DeckCloudPreview.shared.progress
            log.done=true
            capture("settled")
        }
    }
}
#endif
