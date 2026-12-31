// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// No signed-in account or UIKit. The owned-game cache, option types and
// choice handlers are the production code extracted by mac_games.sh.
struct BCDGameDetails {
    enum Removal { case uninstall(frees: Int64?) }
    var installWarning: String?
    var deckMacInstall = false
    var deckMacAttempt = false
    var deckMacNeedsJIT = false
    var sizeOnDisk: Int64?
    var program: String?
    var storeNote: String?
    var blockers = [String]()
    var canRepair = false
    var removal: Removal?
}
struct DockGame {
    var id: Int
    var installed = true
    var deckMac = false
    var deckMacReady = false
    var deckMacBuildID: UInt32 = 0
    var deckMacArchitecture: DeckMacBundle.Architecture? = nil
    var deckMacOnDemand = false
    var library = "local"
    var deckDepotIDs = Set<Int>()
}
enum SteamInstallPaths {
    static func isManaged(library: String) -> Bool { library == "local" }
}
@MainActor final class SteamGamesModel {
    static let shared = SteamGamesModel()
    var games = [DockGame]()
}
@MainActor final class SteamOwnedLibrary {
    static let shared = SteamOwnedLibrary()
    static let enabled = true
    var signedIn = true
    var owned: SteamOwnedGame?
    var downloads = [Int: Bool]()
    var folder: URL!
    var dlc: SteamOwnedLibrary { self }
    var refreshes = [Int]()
    func load(_ id: Int, force: Bool) { if force { refreshes.append(id) } }
    func steamApps(for id: Int) -> URL { folder }
    func branchToDownload(_ id: Int) -> String { "public" }
    func game(_ id: Int) -> SteamOwnedGame? { owned?.id == id ? owned : nil }
}

extension SteamMacCheck {
    @MainActor private static func checkLocalPlayOffer() throws {
        let info = product(id: 2868840)
        let game = SteamOwnedGame(info)
        let account = SteamOwnedLibrary.shared
        let previous = account.owned
        let oldChoice = DeckMacInstall.windowsRequested(info.appID)
        defer {
            account.owned = previous
            DeckMacInstall.preferWindows(oldChoice, for: info.appID)
        }
        account.owned = game
        let mode = deckText("本机单人模式", "local single-player")
        DeckMacInstall.preferWindows(false, for: info.appID)
        var download = BCDGameDetails()
        _ = DeckMacPorts.downloadInfo(game, into: &download)
        precondition(download.deckMacInstall && download.installWarning?.contains(mode) == true)
        let choice = try DeckMacInstall.choose(info, steamApps: account.folder)
        precondition(choice?.manifests == [44: 998, 45: 999])
        var installed = DockGame(id: game.id, deckMac: true)
        var page = BCDGameDetails()
        DeckMacPorts.details(installed, bytes: nil, into: &page)
        precondition(page.deckMacAttempt && page.deckMacNeedsJIT && page.storeNote?.contains(mode) == true)
        precondition(page.storeNote?.contains("Steam") == true && page.storeNote?.contains("JIT") == true)
        account.owned = nil
        var missing = BCDGameDetails()
        DeckMacPorts.details(installed, bytes: nil, into: &missing)
        precondition(!missing.blockers.isEmpty && missing.storeNote == nil)
        account.owned = game
        installed.deckMacArchitecture = .intel64
        var intel = BCDGameDetails()
        DeckMacPorts.details(installed, bytes: nil, into: &intel)
        precondition(intel.storeNote?.contains("Intel") == true && intel.storeNote?.contains(mode) == false)
        DeckMacInstall.preferWindows(true, for: info.appID)
        var windows = BCDGameDetails()
        _ = DeckMacPorts.downloadInfo(game, into: &windows)
        precondition(!windows.deckMacInstall && windows.installWarning?.contains(mode) == false)
    }

    @MainActor private static func checkIndependentPlay(_ id: UInt32, build: UInt32) throws {
        var game = SteamOwnedGame(product(id: id))
        game.buildID = Int(build)
        let account = SteamOwnedLibrary.shared
        let previous = account.owned, oldChoice = DeckMacInstall.windowsRequested(id)
        defer {
            account.owned = previous
            DeckMacInstall.preferWindows(oldChoice, for: id)
        }
        account.owned = game
        DeckMacInstall.preferWindows(false, for: id)
        let mode = deckText("无需连接 Mac", "without a Mac")
        let limitation = deckText("成就写入", "achievement updates")
        var download = BCDGameDetails()
        _ = DeckMacPorts.downloadInfo(game, into: &download)
        precondition(download.deckMacInstall && download.installWarning?.contains(mode) == true)
        precondition(download.installWarning?.contains(limitation) == true)
        let local = deckText("进度另存于本机", "saved separately on this device")
        precondition(download.installWarning?.contains(local) == (id == 1868140))
        var installed = DockGame(id: game.id, deckMac: true, deckMacBuildID: build)
        var details = BCDGameDetails()
        DeckMacPorts.details(installed, bytes: nil, into: &details)
        precondition(details.deckMacNeedsJIT && details.storeNote?.contains(mode) == true)
        precondition(details.storeNote?.contains(local) == (id == 1868140))
        precondition(details.storeNote?.contains("Steam") == true && details.storeNote?.contains("JIT") == true)
        installed.deckMacBuildID += 1
        var different = BCDGameDetails()
        DeckMacPorts.details(installed, bytes: nil, into: &different)
        precondition(different.storeNote?.contains(mode) == false)
        DeckMacInstall.preferWindows(true, for: id)
        var windows = BCDGameDetails()
        _ = DeckMacPorts.downloadInfo(game, into: &windows)
        precondition(!windows.deckMacInstall && windows.installWarning?.contains(mode) == false)
    }

    @MainActor static func testLibrary(in root: URL) throws {
        let account = SteamOwnedLibrary.shared
        account.folder = root.appendingPathComponent("library")
        try checkLocalPlayOffer()
        try checkIndependentPlay(1868140, build: 27054572)
        try checkIndependentPlay(3117820, build: 25901963)
        // No class or Apple Silicon flag required to offer Mac content.
        var info = product(id: 912_345)
        info.deckOSExtended = ""
        let id = Int(info.appID)
        let prior = DeckMacInstall.windowsRequested(info.appID)
        DeckMacInstall.preferWindows(nil, for: info.appID)
        defer { DeckMacInstall.preferWindows(prior, for: info.appID) }
        let data = try JSONEncoder().encode(SteamOwnedGame(info))
        let cached = try JSONDecoder().decode(SteamOwnedGame.self, from: data)
        account.owned = cached
        var old = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        old.removeValue(forKey: "deckMacOffer")
        let legacy = try JSONDecoder().decode(SteamOwnedGame.self, from: JSONSerialization.data(withJSONObject: old))
        precondition(legacy.id == id && legacy.deckMacOffer == nil)
        precondition(!DeckMacPorts.canInstall(legacy) && DeckMacPorts.canInstall(cached))
        // The cached figures here are entirely compressed downloads.
        precondition(cached.installBytes == 73 && cached.deckMacOffer?.install == 45)
        precondition(DeckSteamInstallEstimate(info, os: "windows") == nil)
        precondition(DeckSteamInstallEstimate(info, os: "macos") == nil)
        var sized = info
        for i in sized.depots.indices { sized.depots[i].publicSizeBytes = UInt64(sized.depots[i].depotID) * 10 }
        let windows = DeckSteamInstallEstimate(sized, os: "windows")!
        let native = DeckSteamInstallEstimate(sized, os: "macos")!
        precondition(windows.bytes == 880 && native.bytes == 890)
        precondition(windows.size(for: cached, os: "windows", branch: "beta") == nil)
        precondition(native.size(for: cached, os: "windows", branch: "public") == nil)
        var other = cached
        other.id += 1
        precondition(windows.size(for: other, os: "windows", branch: "public") == nil)
        other = cached
        other.buildID += 1
        precondition(windows.size(for: other, os: "windows", branch: "public") == nil)
        let shared = sized.depots.firstIndex { $0.depotID == 45 }!
        for missing: UInt64 in [0, .max, UInt64(Int64.max) - 1] {
            sized.depots[shared].publicSizeBytes = missing
            precondition(DeckSteamInstallEstimate(sized, os: "windows") == nil)
        }
        sized.depots[shared].fromApp = 54
        sized.depots[shared].manifests = [:]
        precondition(DeckSteamInstallEstimate(sized, os: "macos") == nil)
        // Even an old catalog with no Mac compatibility hint must leave an
        // installed Mac game playable. Authorization still belongs to Steam.
        let installed = DockGame(id: id, deckMac: true)
        for game in [legacy, cached] {
            account.owned = game
            var page = BCDGameDetails()
            DeckMacPorts.details(installed, bytes: 123, into: &page)
            precondition(page.deckMacInstall && page.deckMacAttempt && page.deckMacNeedsJIT && page.blockers.isEmpty)
            precondition(page.storeNote?.contains(deckText("悬浮栏的菜单按钮", "menu on the floating bar")) == true)
            precondition(page.canRepair == (game.deckMacOffer != nil))
        }
        for kind in [DeckMacBundle.Architecture.intel64, .intel32, .script] {
            var details = BCDGameDetails()
            var local = installed
            local.deckMacArchitecture = kind
            DeckMacPorts.details(local, bytes: 123, into: &details)
            precondition(details.blockers.isEmpty && details.deckMacAttempt && details.storeNote?.hasPrefix(kind.reason!) == true)
            precondition(details.storeNote?.contains(deckText("如何切换版本", "How to Switch Versions")) == true)
            precondition(details.storeNote?.isEmpty == false)
        }
        account.signedIn = false
        var offline = BCDGameDetails()
        DeckMacPorts.details(installed, bytes: nil, into: &offline)
        precondition(!offline.blockers.isEmpty && !offline.canRepair)
        account.signedIn = true
        let row = DeckMacPorts.versionRow(cached)!
        precondition(row.isDefault && row.value == "auto" && row.choices.map(\.value) == ["auto", "macos", "windows"])
        precondition(row.choices.first?.label.contains("Windows") == true)
        var details = BCDGameDetails()
        let automatic = DeckMacPorts.downloadInfo(cached, into: &details)
        precondition(automatic.downloadBytes == 73 && automatic.installBytes == nil && !details.deckMacInstall)
        precondition(DeckMacPorts.downloadInfo(cached, estimate: windows, into: &details).installBytes == 880)
        precondition(details.installWarning?.contains(deckText("未标明", "doesn’t specify")) == true && details.installWarning?.contains("Intel") == false)
        let autoInstall = try DeckMacInstall.choose(info, steamApps: account.folder)
        precondition(autoInstall == nil)
        DeckMacPorts.setEdition("macos", appID: id)
        details = BCDGameDetails()
        let mac = DeckMacPorts.downloadInfo(cached, estimate: native, into: &details)
        precondition(mac.installBytes == 890)
        precondition(DeckMacPorts.downloadInfo(cached, estimate: windows, into: &details).installBytes == nil)
        precondition(details.deckMacInstall && DeckMacPorts.versionRow(cached)?.value == "macos")
        precondition(mac.downloadBytes == 45 && details.installWarning?.contains(deckText("尝试运行", "try running")) == true)
        let selected = try DeckMacInstall.choose(info, steamApps: account.folder)
        precondition(selected?.manifests == [44: 998, 45: 999])
        DeckMacPorts.setEdition("windows", appID: id)
        details = BCDGameDetails()
        let win = DeckMacPorts.downloadInfo(cached, into: &details)
        precondition(DeckMacPorts.canInstall(cached))
        precondition(!details.deckMacInstall)
        let switched = try DeckMacInstall.choose(info, steamApps: account.folder)
        precondition(win.downloadBytes == 73 && details.installWarning?.contains("Windows") == true && switched == nil)
        precondition(DeckMacPorts.versionRow(cached)?.value == "windows" && account.refreshes == [id,id])
        account.downloads[id] = true
        DeckMacPorts.setEdition("macos", appID: id)
        precondition(DeckMacPorts.versionRow(cached)?.choices.isEmpty == true && account.refreshes == [id,id])
        precondition(DeckMacPorts.versionRow(cached)?.note?.contains(deckText("停止下载", "Stop Download")) == true)
        account.downloads.removeAll()
        SteamGamesModel.shared.games = [DockGame(id: id, deckDepotIDs: [44, 45])]
        let lock = DeckMacPorts.versionRow(cached)!
        precondition(lock.value == deckText("Mac 版", "Mac version") && lock.choices.isEmpty && lock.note?.contains(deckText("备份存档", "back up your saves")) == true)
        DeckMacPorts.setEdition("auto", appID: id)
        precondition(DeckMacInstall.windowsRequested(info.appID) == true)
        let imported = DeckMacPorts.downloadInfo(cached, into: &details)
        precondition(imported.downloadBytes == 45)
        SteamGamesModel.shared.games.removeAll()
        DeckMacPorts.setEdition("auto", appID: id)
        precondition(DeckMacPorts.versionRow(cached)?.isDefault == true && account.refreshes == [id,id,id])
        precondition(DeckMacInstall.windowsRequested(info.appID) == nil)
        // The lock describes the installed copy, even after a catalog update.
        do {
            let pack = DeckMacPacks.build
            var game = cached
            game.id = Int(pack.appID)
            let games = SteamGamesModel.shared.games
            let downloads = account.downloads
            defer {
                SteamGamesModel.shared.games = games
                account.downloads = downloads
            }
            for current in [true, false] {
                game.buildID = Int(pack.buildID) + (current ? 0 : 1)
                game.deckPort = current ? pack : nil
                account.downloads[game.id] = current ? nil : true
                for demand in [true, false] {
                    let local = DockGame(id: game.id, deckMac: true, deckMacReady: true,
                                         deckMacBuildID: pack.buildID, deckMacOnDemand: demand)
                    SteamGamesModel.shared.games = [local]
                    let row = DeckMacPorts.versionRow(game)!
                    precondition(row.choices.isEmpty && row.value == (demand ? deckText("Mac 版（按需下载）", "Mac (on demand)") : deckText("Mac 版", "Mac version")))
                }
            }
            // An unfinished record still follows the transfer choice.
            SteamGamesModel.shared.games = [DockGame(id: game.id, installed: false, deckMac: true, deckMacOnDemand: true)]
            precondition(DeckMacPorts.versionRow(game)?.value == deckText("Mac 版", "Mac version"))
        }
        var cache = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var oldOffer = cache["deckMacOffer"] as! [String: Any]
        oldOffer.removeValue(forKey: "cpu")
        cache["deckMacOffer"] = oldOffer
        let previous = try JSONDecoder().decode(SteamOwnedGame.self, from: JSONSerialization.data(withJSONObject: cache))
        precondition(previous.deckMacOffer != nil && previous.deckMacOffer?.cpu == nil)
        precondition(DeckMacPorts.versionRow(previous)?.note?.contains(deckText("刷新", "refresh")) == true)
        info.deckOSExtended = "macosapplesilicon"
        let silicon = SteamOwnedGame(info)
        precondition(DeckMacPorts.versionRow(silicon)?.choices.first?.label.contains(deckText("Mac 版", "Mac version")) == true)
        _ = DeckMacPorts.downloadInfo(silicon, into: &details)
        precondition(details.deckMacInstall && details.installWarning?.contains(deckText("Apple 芯片", "Apple silicon")) == true)
        // Recheck the label as well as the actual depot choice. An Intel
        // result must not be followed by a generic promise of local play.
        let hint = "gladios.steam.macCPU.\(info.appID)"
        let savedHint = UserDefaults.standard.object(forKey: hint)
        defer { UserDefaults.standard.set(savedHint, forKey: hint) }
        DeckMacInstall.remember(.intel64, id: info.appID, build: info.buildID)
        account.owned = silicon
        details = BCDGameDetails()
        _ = DeckMacPorts.downloadInfo(silicon, into: &details)
        precondition(!details.deckMacInstall && details.installWarning?.contains("x86_64") == true)
        DeckMacPorts.setEdition("macos", appID: id)
        details = BCDGameDetails()
        _ = DeckMacPorts.downloadInfo(silicon, into: &details)
        let explicitMac = try DeckMacInstall.choose(info, steamApps: account.folder)
        precondition(details.deckMacInstall && explicitMac != nil)
        precondition(details.installWarning?.contains(deckText("可在本机尝试运行", "You can try running this game here")) == false)
        precondition(details.installWarning?.contains("Windows") == true)
        precondition(DeckMacPorts.versionRow(silicon)?.note?.contains("x86_64") == true)
        DeckMacPorts.setEdition(DeckMacInstall.automatic, appID: id)
        let suggested = try DeckMacInstall.choose(info, steamApps: account.folder)
        precondition(suggested == nil && DeckMacPorts.versionRow(silicon)?.isDefault == true)
        DeckMacInstall.remember(.apple, id: info.appID, build: info.buildID)
        details = BCDGameDetails()
        _ = DeckMacPorts.downloadInfo(cached, into: &details)
        precondition(details.deckMacInstall && details.installWarning?.contains("ARM64") == true)
        let recommended = try DeckMacInstall.choose(info, steamApps: account.folder)
        precondition(recommended != nil)
        info.oslist = "macos"
        precondition(DeckMacPorts.canInstall(SteamOwnedGame(info)))
        precondition(DeckMacPorts.versionRow(SteamOwnedGame(info))?.choices.isEmpty == true)
        info.oslist = "windows"
        precondition(!DeckMacPorts.canInstall(SteamOwnedGame(info)))
        precondition(DeckMacPorts.versionRow(SteamOwnedGame(info)) == nil)
        print("Steam library: cache, edition, warning, sizes, manual override and update lock passed")
    }
}
