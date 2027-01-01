// Simulator-only, reproducible UI scenarios. No Steam account or entitlement data.
#if IDECK_PREVIEW
import UIKit
import SwiftUI

/// Keep Play offline while exercising the live launch readout for the selected game.
@MainActor @Observable final class DeckCloudPreview {
    static let shared = DeckCloudPreview()
    var game: BCDGame?
    var visibleID: String?
    var progress: Double?

    @ViewBuilder var note: some View {
        if let game, UserDefaults.standard.string(forKey: "DeckFactSample")?.hasPrefix("cloud-") == true,
           let status = sample(game) {
            DeckCloudLaunchNote(game: game.title, status: status,
                                cancel: status.names.front == .epic ? { self.game = nil } : nil)
                .padding(.bottom, 64)
                .onAppear { self.visibleID = game.id; self.progress = status.fraction }
                .onDisappear { self.visibleID = nil; self.progress = nil }
        }
    }

    func sample(_ game: BCDGame) -> DeckCloudStatus? {
        var details = BCDGameDetails()
        DeckFixtures.facts(&details, game: game)
        return details.deckCloudStatus
    }
}

extension BCDGame {
    @MainActor var deckLaunchSaves: DeckCloudStatus? {
        guard let state = DeckCloudPreview.shared.sample(self), state.hasSaves else { return nil }
        return state
    }
}

@MainActor enum DeckFixtures {
    // Simulator status bar overrides don't supply UIDevice readings.
    static var battery: (level: Float, state: UIDevice.BatteryState)? = {
        let settings = UserDefaults.standard
        switch settings.string(forKey: "DeckBatteryTest") {
        case "charging": return (0.09, .charging)
        case "unplugged": return (0.16, .unplugged)
        case "unknown": return (-1, .unknown)
        default: return settings.bool(forKey: "DeckBatteryTest") ? (1, .full) : nil
        }
    }()

    // Advance only when the UI test has read the previous state. Leave the
    // last change unannounced so a foreground refresh has to pick it up.
    static func advanceBattery() {
        guard let sample = battery else { return }
        if sample.state == .charging {
            battery = (sample.level, .unplugged)
            NotificationCenter.default.post(name: UIDevice.batteryStateDidChangeNotification, object: UIDevice.current)
        } else if sample.level == 0.09 {
            battery = (0.08, .unplugged)
            NotificationCenter.default.post(name: UIDevice.batteryLevelDidChangeNotification, object: UIDevice.current)
        } else {
            battery = (0.07, .unplugged)
        }
    }

    // Exercise BCDGameFact.list with the same English model values the live adapter supplies.
    static func facts(_ details: inout BCDGameDetails, game: BCDGame, values: [String:String] = [:]) {
        let sample = UserDefaults.standard.string(forKey: "DeckFactSample")
        if let index = details.groups.firstIndex(where: { $0.id == "display" }) {
            upscaling(&details.groups[index].settings, game: game, sample: sample, values: values)
        }
        guard game.id == (sample == "cloud-epic" ? "epic.lantern" : "steam.2358720") else { return }
        switch sample {
        case "tuning", "tuningEmpty", "tuningAsk", "tuningReplaced", "tuningFEX", "tuningFEX32":
            details.tuning = DeckTunePreview.tuning
            details.program = "\(DeckTunePreview.bits)-bit · Direct3D 12"
        case "download":
            details.downloadBytes = 12_340_000_000
            if UserDefaults.standard.string(forKey: "DeckSpaceSample") != "unknown" {
                details.installBytes = 17_500_000_000
            }
        case "unmanaged":
            details.removal = .none
        case "updating":
            details.updating = true
        case "custom":
            details.settings = "Your own"
            details.program = "32-bit · Direct3D 9"
        case "automatic":
            details.settings = "Auto-tune on"
            details.program = "64-bit · Direct3D 12"
        case "cloud-checking":
            details.cloud = .checking
        case "cloud-download":
            details.cloud = .moving(up: false, done: 7, total: 12)
        case "cloud-upload":
            details.cloud = .moving(up: true, done: 3, total: 5)
        case "cloud-epic":
            details.cloudNames = BCDCloudNames(store: "Epic Games", cloud: "Epic Cloud", front: .epic, optIn: true)
            details.cloud = .moving(up: false, done: 3, total: 4)
        case "cloud-empty":
            details.cloud = .synced(matching: 0)
        case "cloud-synced":
            details.cloud = .synced(matching: 4)
        case "cloud-failed":
            details.cloud = .failed(deckText("网络连接中断，请重试。", "Connection lost. Try again."))
        case "cloud-conflict":
            details.cloud = .differ(2)
        case "cloud-off":
            details.cloud = .off
        case "cloud-unsupported":
            details.cloud = .unsupported
        case "mac-spatial":
            details.groups = [DeckGameOptions.macDisplay(2358720), DeckGameOptions.macControls(2358720)]
            if let value = values["deckMacSpatial"] { details.groups[0].settings[0].value = value }
        case "limited-options":
            for i in details.groups.indices {
                details.groups[i].settings.removeAll {
                    ["fps", "framegen", "hud", "sound.volume"].contains($0.id) || DeckGameSubmenu.upscaling.contains($0.id)
                }
                if let j = details.groups[i].settings.firstIndex(where: { $0.id == "touch" }) {
                    details.groups[i].settings[j].locked = deckText("此游戏已锁定触控。", "Touch is locked for this game.")
                }
                if let j = details.groups[i].settings.firstIndex(where: { $0.id == "resolution" }) {
                    details.groups[i].settings[j].locked = deckText("此游戏已锁定分辨率。", "This game locks the resolution.")
                }
            }
        case "xbox-options", "native-pad-options":
            let cyberpunk = sample == "xbox-options"
            var group = DeckGameOptions.macControls(cyberpunk ? 1091500 : 1145350)
            for i in group.settings.indices {
                if let value = values[group.settings[i].id] { group.settings[i].value = value }
            }
            details.groups = [group]
        case "detail-options":
            // Use real option names so text layout and search are exercised
            // even when the simulator cannot bring up the renderer.
            for i in details.groups.indices {
                let rows: [(String, String)]
                switch details.groups[i].id {
                case "controls":
                    rows = [("deckBar", deckText("游戏悬浮栏", "Floating Bar")),
                            ("size", deckText("触控按键大小", "Touch Control Size")),
                            ("deckEarlyPad", deckText("启动时预留玩家 1 手柄", "Reserve Player 1 at Launch"))]
                case "display":
                    rows = [("presentfx", deckText("实时超分与帧生成（实验性）", "Live Upscaling & Frame Generation (Experimental)")),
                            ("postfx-preset", deckText("画面滤镜", "Visual Effects (Post-FX)"))]
                default: continue
                }
                for (key, label) in rows where !details.groups[i].settings.contains(where: { $0.id == key }) {
                    let choice = BCDGameChoice(value: "", label: deckText("默认", "Default"))
                    details.groups[i].settings.append(BCDGameSetting(id: key, title: label, kind: .choice([choice])))
                }
            }
        case "menus":
            // The live backend may expose these groups together. The standard
            // sample supplies only Start, so exercise the paired launch pages.
            for (id,name) in [("launch",deckText("启动方式", "Launch Method")),("desktop",deckText("Wine 桌面", "Wine Desktop")),
                              ("savebackups",deckText("自动备份", "Automatic Backups")),("dlc","DLC"),("version",deckText("版本", "Version"))] {
                guard !details.groups.contains(where:{ $0.id==id }) else { continue }
                let item=BCDGameSetting(id:"sample."+id,title:name,kind:.info,value:deckText("示例", "Sample"))
                details.groups.append(BCDGameSettingGroup(id:id,title:name,symbol:"gearshape",settings:[item]))
            }
        default:
            details.program = "64-bit · Direct3D 12"
        }
    }

    /// Model the same two real keys and preset list as the installed game.
    /// The simulator has no MetalFX renderer or GPU completion receipts.
    private static func upscaling(_ settings: inout [BCDGameSetting], game: BCDGame,
                                  sample: String?, values: [String:String]) {
        guard let i = settings.firstIndex(where: { $0.id == DeckUpscaling.spatial }) else { return }
        var choices = settings[i].choices
        if !choices.contains(where: { $0.value == BCDUpscale.fit }) {
            choices.insert(BCDGameChoice(value: BCDUpscale.fit, label: DeckUpscaling.fit), at: 1)
        }
        let scale = settings[i].value
        if !choices.contains(where: { $0.value == scale }) {
            choices.append(BCDGameChoice(value: scale, label: scale))
        }
        settings[i].kind = .choice(choices)
        var stages: [BCDGameSetting] = []
        if !game.thirtyTwoBit && !game.isWindowsDesktop && sample != "custom" && sample != "tuningFEX32" {
            let pixels = UIScreen.main.nativeBounds.size
            let mode = DeckDisplayPolicy.recommended(pixels)
            let panel = DeckDisplayPolicy.landscape(pixels) ?? mode
            let noXeSS = sample == "stale-xess"
            let component: DeckAutomaticFX.Component? = !noXeSS && scale.isEmpty ? .unrealDual : nil
            var selected = values
            if noXeSS {
                selected[BCDLocalFX.key] = selected[BCDLocalFX.key] ?? "balanced"
                selected[BCDLocalFX.source] = selected[BCDLocalFX.source] ?? "xess"
            }
            if selected[BCDLocalFX.key] == nil { selected[BCDLocalFX.key] = sample == "automatic" ? "auto" : "off" }
            stages = DeckUpscaling.stages(DeckAutomaticFX.effective(selected, component: component),
                component: component, resolution: mode.value, screen: .init(panel.w, panel.h), canXeSS: !noXeSS,
                capability: (true, true), wukong: game.deckSteamID == 2358720)
        }
        DeckUpscaling.install(stages, in: &settings, inherited: sample == "global-fit" ? BCDUpscale.fit : nil)
    }

    // Optional private simulator fixtures exercise UI rendering while a
    // storefront is unreachable. No fallback to these files in the phone app.
    static func shop(term:String) throws -> DeckShowcase? {
        if let reason=UserDefaults.standard.string(forKey:"DeckShopFailure") {
            switch reason {
            case "timeout": throw URLError(.timedOut)
            case "offline": throw URLError(.notConnectedToInternet)
            case "server": throw DeckShopError.service(503)
            default: throw DeckShopError.response
            }
        }
        if UserDefaults.standard.bool(forKey:"DeckShopSynthetic") {
            let items=(1...13).map { index in
                DeckOffer(id:UInt32(index),title:deckText("测试商品 \(index)", "Sample Game \(index)"),images:[],quote:nil)
            }
            return DeckShowcase(groups:[.hot:items])
        }
        guard UserDefaults.standard.bool(forKey:"DeckShopFixture") else { return nil }
        let path=FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("TestShop")
        let file=term.isEmpty ? "featured.json" : "search.json"
        var page=try DeckShowcase.parse(Data(contentsOf:path.appendingPathComponent(file)),search:!term.isEmpty)
        for (key,items) in page.groups {
            page.groups[key]=items.map {
                let art=path.appendingPathComponent(String($0.id)+".jpg")
                return DeckOffer(id:$0.id,title:$0.title,images:FileManager.default.fileExists(atPath:art.path) ? [art] : [],quote:$0.quote)
            }
        }
        return page
    }
    // Match the real library refresh without resetting installed state or
    // overwriting an edited title. Only these fixtures have paired aliases.
    static func refreshLanguage(_ sample: BCDStore) {
        var games = sample.games
        for i in games.indices {
            let labels = games[i].searchAliases
            guard labels.count >= 2, labels.prefix(2).contains(games[i].title) else { continue }
            games[i].title = deckText(labels[0], labels[1])
        }
        sample.games = games
    }

    static func prepare(_ sample: BCDStore) {
        if UserDefaults.standard.bool(forKey: "DeckInterruptedDownloads") {
            sample.downloads = (1...60).map { n in
                let title = deckText("测试游戏 \(n)", "Sample Game \(n)")
                let failure = n == 57 ? deckText("下载中断", "Interrupted") : nil
                return BCDDownload(id: "steam.\(n)", title: title, store: .steam,
                                   doneBytes: 10_000_000, totalBytes: 100_000_000, bytesPerSecond: 0,
                                   paused: n == 8, failed: failure)
            }
            sample.finishedToday = []
        }
        if UserDefaults.standard.string(forKey: "DeckMemoryProfile") != nil {
            let access = DeckMemoryAccess.current()
            sample.system.increasedMemoryLimit = access.granted
            sample.system.memoryLimitBytes = access.limitMiB.map { Int64($0) << 20 }
        }
        if UserDefaults.standard.bool(forKey:"DeckArtCheck") { Task {await DeckArtCheck.run()} }
        guard !sample.games.isEmpty else { return }
        if UserDefaults.standard.bool(forKey:"DeckJITOff") { sample.system.jit = .off }
        let now = Date()
        var others=sample.games
        func steam(_ id:String, _ zh:String, _ en:String, _ age:Double, _ minutes:Int, mac:Bool = false) -> BCDGame {
            func file(_ name:String, _ ext:String) -> [URL] {
                Bundle.main.url(forResource:name,withExtension:ext,subdirectory:"PreviewArt/"+id).map { [$0] } ?? []
            }
            return BCDGame(id:"steam."+id,title:deckText(zh,en),searchAliases:[zh,en,id],store:.steam,state:.ready,
                          lastPlayed:now.addingTimeInterval(-age),minutesPlayed:minutes,
                          coverArt:file("library_600x900","jpg"),headerArt:file("header","jpg"),
                          heroArt:file("library_hero","jpg"),logoArt:file("logo","png"),hasMacVersion:mac)
        }
        let featured = [
            steam("2358720","黑神话：悟空","Black Myth: Wukong",162,522),
            steam("1044620","苍之彼方的四重奏","Aokana - Four Rhythms Across the Blue",310,218),
            steam("620","传送门 2","Portal 2",443,98,mac:true),
            steam("367520","空洞骑士","Hollow Knight",510,192,mac:true),
            steam("271590","Grand Theft Auto V","GTA V",620,392),
            steam("894020","死亡之门","Death's Door",692,65),
            steam("4115450","影之刃零","Phantom Blade Zero",2511,25)
        ]
        others.removeAll { item in featured.contains { $0.id==item.id } }
        var shown=featured+others
        // Show the same original, offline artwork in the library and at launch.
        // Only the simulator reads the optional PreviewArt/9100001 directory.
        if UserDefaults.standard.bool(forKey: "DeckBrandSample") {
            shown.insert(steam("9100001", "远星回响", "Distant Echoes", 125, 370), at: 0)
        }
        if UserDefaults.standard.bool(forKey:"DeckMacStores") {
            shown.append(BCDGame(id:"gog.901",title:deckText("星际探险", "Star Explorer"),searchAliases:["星际探险", "Star Explorer"],store:.gog,state:.notInstalled,hasMacVersion:true))
            shown.append(BCDGame(id:"epic.Forest",title:deckText("森林漫游", "Forest Walk"),searchAliases:["森林漫游", "Forest Walk"],store:.epic,state:.notInstalled,hasMacVersion:true))
            shown.append(BCDGame(id:"epic.Stars",title:deckText("星际探险", "Star Explorer"),searchAliases:["星际探险", "Star Explorer"],store:.epic,state:.notInstalled))
        }
        if UserDefaults.standard.bool(forKey:"DeckHistorySample") {
            let name = deckText("星港", "Starport")
            shown += [
                BCDGame(id:"local.port",title:name,store:.local,state:.ready,size:2_000_000_000),
                BCDGame(id:"epic.port",title:name,store:.epic,state:.ready,size:3_000_000_000,minutesPlayed:15),
                BCDGame(id:"local.night",title:deckText("夜航", "Night Flight"),store:.local,state:.ready,size:12_000_000_000)
            ]
        }
        if UserDefaults.standard.bool(forKey:"DeckTestSleeves") {
            for i in shown.indices {
                shown[i].coverArt=[]
                if i%3 != 0 { shown[i].headerArt=[] }
            }
        }
        if UserDefaults.standard.bool(forKey: "DeckNoArtwork") {
            for i in shown.indices {
                shown[i].coverArt = []
                shown[i].headerArt = []
                shown[i].heroArt = []
                shown[i].logoArt = []
            }
        }
        if UserDefaults.standard.bool(forKey:"DeckLongName") {
            shown[0].title=deckText("黑神话：悟空 · Black Myth: Wukong · 长标题滚动测试", "Black Myth: Wukong · Long Title Scrolling Test")
        }
        if UserDefaults.standard.string(forKey:"DeckFactSample") == "download" {
            shown[0].state = .notInstalled
            shown[0].size = nil
            shown[0].lastPlayed = nil
            shown[0].minutesPlayed = 0
            if let scenario = UserDefaults.standard.string(forKey: "DeckSpaceSample") {
                shown[0].title = deckText("示例游戏", "Sample Game")
                shown[0].size = 12_340_000_000 // ambiguous fallback must not become the estimate
                sample.system.freeDeviceBytes = 14_000_000_000
                if scenario == "external" {
                    sample.system.installsToExternal = true
                    sample.system.externalDriveName = "USB"
                    sample.system.freeExternalBytes = nil
                }
            }
        }
        sample.games=shown
        if UserDefaults.standard.bool(forKey:"DeckNoDownloads") { sample.downloads=[];sample.finishedToday=[] }
        if UserDefaults.standard.bool(forKey:"DeckMockProgress") {
            let rate: [Double]=[4,8,15,25,28,32,40,31,38,32,34,32,30,28,31,35,36,36,39,34,31,28,30,32,34,36,30,31,33,37,39]
            Task { @MainActor [weak sample] in
                for n in rate {
                    try? await Task.sleep(for:.seconds(1))
                    guard let sample,!sample.downloads.isEmpty else { return }
                    sample.downloads[0].bytesPerSecond=n*1048576
                }
            }
        }
    }
}
#endif
