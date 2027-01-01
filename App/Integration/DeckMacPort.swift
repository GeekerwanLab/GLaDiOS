// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// An authorized game port compiled into the signed iOS application.
/// The developer declares an NSObject subclass named @objc(IDeckSteamPort_<appID>).
/// A download cannot register a port or supply a class name.
protocol DeckMacPort: AnyObject {
    static var builds: [DeckMacGame.Build] { get }
    #if canImport(UIKit)
    @MainActor static func player(install: URL, build: DeckMacGame.Build) throws -> UIViewController
    #endif
}

enum DeckMacPorts {
    static func port(_ id: UInt32) -> DeckMacPort.Type? {
        NSClassFromString("IDeckSteamPort_\(id)") as? DeckMacPort.Type
    }

    static func builds(_ id: UInt32) -> [DeckMacGame.Build] {
        var result = port(id)?.builds ?? []
        if let jit = DeckMacJIT(rawValue: id) { result.append(jit.build) }
        return result
    }

    static func supported(_ info: SteamAppInfo) -> [DeckMacGame.Build] {
        info.deckArmMac ? builds(info.appID) : []
    }

    /// Run during the install scan, off the UI thread. A public build can
    /// contain both platforms, so matching only the build number is unsafe.
    static func matches(_ state: SteamValue, appID: Int, folder: String) -> Bool {
        guard let id = UInt32(exactly: appID) else { return false }
        return DeckMacInstall.installedBuild(state, folder: folder, supported: builds(id)) != nil
    }
}

#if canImport(UIKit)
extension DeckMacPorts {
    @MainActor static func installed(_ game: DockGame, owned: SteamOwnedGame?) -> Bool {
        if game.deckMac || game.deckMacReady { return true }
        // Valve's Mac client has no GLaDiOS tag. Use only Mac-specific depot
        // IDs, never a shared data depot, to recognize an imported install.
        guard let ids = owned?.deckMacDepots, !ids.isEmpty else { return false }
        return !game.deckDepotIDs.isDisjoint(with: ids)
    }

    @MainActor static func canInstall(_ game: SteamOwnedGame?) -> Bool {
        game?.deckMacOffer != nil
    }

    @MainActor private static func locked(_ game: SteamOwnedGame, id: UInt32)
        -> (platform: DeckMacGame.Platform, local: DockGame?)? {
        if let existing = SteamGamesModel.shared.games.first(where: { $0.id == game.id }) {
            return (installed(existing, owned: game) ? .macos : .windows, existing)
        }
        return DeckMacInstall.pending(id, steamApps: SteamOwnedLibrary.shared.steamApps(for: game.id)).map { ($0, nil) }
    }

    @MainActor static func setEdition(_ value: String, appID: Int) {
        let demand = value == DeckMacPacks.edition
        let automatic = value == DeckMacInstall.automatic
        guard let id = UInt32(exactly: appID),
              demand || automatic || DeckMacGame.Platform(rawValue: value) != nil else { return }
        let account = SteamOwnedLibrary.shared
        guard let game = account.game(appID), game.deckMacOffer?.hasWindows == true,
              account.downloads[appID] == nil, locked(game, id: id) == nil else { return }
        if id == DeckMacPacks.build.appID {
            guard !demand || (DeckMacStorage.offered(game) && account.branchToDownload(appID) == SteamAppInfo.publicBranch)
            else { return }
            DeckMacStorage.preferOnDemand(demand)
        } else if demand { return }
        DeckMacInstall.preferWindows(automatic ? nil : value == "windows", for: id)
        account.dlc.load(appID, force: true)
    }

    @MainActor private static func onDemand(_ game: SteamOwnedGame) -> Bool {
        guard DeckMacStorage.offered(game) else { return false }
        let account = SteamOwnedLibrary.shared
        return account.branchToDownload(game.id) == SteamAppInfo.publicBranch &&
            (try? DeckMacStorage.choice(in: account.steamApps(for: game.id))) == true
    }

    @MainActor private static func method(_ game: SteamOwnedGame, id: UInt32) -> String? {
        guard let build = game.deckPort, build.valid, build.appID == id, Int(build.buildID) == game.buildID,
              SteamOwnedLibrary.shared.branchToDownload(game.id) == SteamAppInfo.publicBranch else { return nil }
        if port(id)?.builds.contains(build) == true { return deckText("内置 iOS 移植", "Built-in iOS port") }
        return DeckMacJIT.profile(build) == nil ? nil : deckText("内置 Mac 运行环境（需要 JIT，实验性）", "Built-in Mac runtime (experimental, requires JIT)")
    }

    private static var trialNote: String { deckText("可在本机尝试运行。需要 ARM64 程序、Steam 登录和 JIT，部分游戏可能无法启动。",
            "You can try running this game here. An ARM64 executable, Steam sign-in and JIT are required. Some games may fail to start.") }

    private static func localPlayNote(_ id: Int, build: UInt32) -> String? {
        if let app = UInt32(exactly: id), DeckMacClientProfile.match(app, build: build) != nil {
            if app == 870780 {
                return deckText("可在本机尝试单人模式。请保持 Steam 在线并开启本机 JIT。GLaDiOS 仅支持成人账号借用空闲的家庭共享副本。游戏内的 Steam 云存档、成就写入和联机服务不可用。",
                                "You can try single-player on this device. Stay online with Steam and enable on-device JIT. GLaDiOS supports borrowing an available family copy on adult accounts only. In-game Steam Cloud, achievement updates and multiplayer are unavailable.")
            }
            let play = deckText("可在本机下载并进入单人模式，无需连接 Mac。请保持联网，登录拥有游戏的 Steam 账号并开启本机 JIT。",
                                "Download and start single-player on this device without a Mac. Stay online, sign in to the Steam account that owns the game and enable on-device JIT.")
            let limits = app == 1868140
                ? deckText("进度另存于本机，不会上传到 Steam 云。成就写入和联机不可用。",
                           "Progress is saved separately on this device and won’t upload to Steam Cloud. In-game achievement updates and multiplayer are unavailable.")
                : deckText("游戏内不支持 Steam 云存档、成就写入或联机。",
                           "In-game Steam Cloud, achievement updates and multiplayer are unavailable.")
            return DeckLanguage.sentences(play, limits)
        }
        guard id == 2868840 else { return nil }
        return deckText("普通版将尝试本机单人模式。启动时需联网验证 Steam 授权并开启 JIT。本地进度可能与 Steam 存档分开。",
                        "The standard build tries local single-player mode. Launching requires an online Steam license check and JIT. Local progress may be separate from Steam saves.")
    }

    @MainActor private static func selection(_ game: SteamOwnedGame, _ offer: DeckMacOffer,
                                             _ id: UInt32) -> DeckMacInstall.Selection {
        let branch = SteamOwnedLibrary.shared.branchToDownload(game.id)
        let build = branch == SteamAppInfo.publicBranch ? UInt32(exactly: game.buildID) ?? 0 : 0
        // Old catalogs of a known Apple Silicon build can still render
        // their existing choice while Steam refreshes in the background.
        return .init(id: id, build: build, windows: offer.hasWindows,
                     cpu: offer.cpu ?? (method(game, id: id) != nil ? .appleSilicon : nil))
    }

    @MainActor static func downloadInfo(_ original: SteamOwnedGame, estimate: DeckSteamInstallEstimate? = nil,
                                        into details: inout BCDGameDetails) -> SteamOwnedGame {
        var game = original
        let branch = SteamOwnedLibrary.shared.branchToDownload(original.id)
        game.installBytes = estimate?.size(for: original, os: "windows", branch: branch)
        guard let offer = original.deckMacOffer, let id = UInt32(exactly: original.id) else { return game }
        let choice = selection(original, offer, id)
        let active = locked(original, id: id)?.platform
        let mac = (active ?? choice.platform) == .macos
        details.deckMacInstall = mac
        let demand = mac && onDemand(original)
        let version = mac ? deckText("Mac 版", "Mac version") : deckText("Windows 版", "Windows version")
        let automatic = choice.explicit == nil && !demand && offer.hasWindows
        let explanation = choice.reason
        let selected = (automatic ? deckText("已自动选择", "Automatically selected ") : deckText("将下载", "Will download ")) + version + deckText("。", ". ")
        let alternative = offer.hasWindows ? deckText("建议改用 Windows 版。", "We recommend switching to the Windows version.") : ""
        if active == nil {
            if demand {
                details.installWarning = deckText("已选择 Mac 版按需下载。需要 JIT 和联网，请额外预留 4 GiB。游玩时会继续下载并缓存资源，最多约 150 GB。",
                        "Mac on-demand downloads selected. JIT and an internet connection are required. Keep an extra 4 GiB free. The game downloads and caches up to about 150 GB as you play.")
            } else if !mac {
                details.installWarning = DeckLanguage.sentences(selected, explanation)
            } else if choice.incompatible {
                details.installWarning = DeckLanguage.sentences(selected, explanation, alternative)
            } else if branch == SteamAppInfo.publicBranch, let note = localPlayNote(original.id, build: UInt32(exactly: original.buildID) ?? 0) {
                details.installWarning = DeckLanguage.sentences(selected, note)
            } else if let method = method(original, id: id) {
                details.installWarning = DeckLanguage.sentences(selected, explanation, deckText("使用\(method)启动。", "Launches with \(method)."))
            } else {
                let needs = choice.recommended == .macos && offer.hasWindows ?
                    deckText("启动仍需 Steam 登录和 JIT，部分游戏可能无法运行。", "Launching requires Steam sign-in and JIT. Some games may fail to start.") : trialNote
                details.installWarning = DeckLanguage.sentences(selected, explanation, needs)
            }
        }
        guard mac else { return game }
        game.installBytes = estimate?.size(for: original, os: "macos", branch: branch)
        game.downloadBytes = offer.download > 0 ? offer.download : nil
        game.depotLanguages = offer.languages
        if demand {
            game.installBytes = game.installBytes.flatMap {
                $0 > DeckMacPacks.bytes ? $0 - DeckMacPacks.bytes + DeckMacPacks.estimatedCache : nil
            }
            game.downloadBytes = nil
        }
        return game
    }

    @MainActor static func versionRow(_ game: SteamOwnedGame) -> BCDGameSetting? {
        guard let offer = game.deckMacOffer, let id = UInt32(exactly: game.id) else { return nil }
        let choice = selection(game, offer, id)
        let transfer = SteamOwnedLibrary.shared.downloads[game.id] != nil
        let active = locked(game, id: id)
        if active != nil || transfer {
            let mac = (active?.platform ?? choice.platform) == .macos
            // A new catalog can stop offering on-demand content for an existing install.
            let installedMode: Bool? = active?.local.flatMap { $0.installed ? $0.deckMacOnDemand : nil }
            let demand = mac && (installedMode ?? onDemand(game))
            let version = mac ? (demand ? deckText("Mac 版（按需下载）", "Mac (on demand)") : deckText("Mac 版", "Mac version")) : deckText("Windows 版", "Windows version")
            let note: String
            if !offer.hasWindows {
                note = deckText("当前没有可下载的 Windows 版。", "No Windows version is available for download.")
            } else if let installed = active?.local {
                if transfer {
                    note = deckText("更新和修复会保留当前版本。请等任务结束后再更换版本。", "Updates and repairs keep the current version. Wait for the task to finish before switching.")
                } else if SteamInstallPaths.isManaged(library: installed.library) {
                    let other = mac ? deckText("Windows 版", "Windows version") : deckText("Mac 版", "Mac version")
                    note = deckText("如需改用\(other)，请先备份存档，点游戏详情页右上角的「卸载」，确认卸载后再回到详情页选择版本。",
                            "To switch to the \(other), back up your saves, then tap Uninstall at the top right of the game page. After uninstalling, return to the game page to choose a version.")
                } else {
                    note = deckText("此安装由外部游戏库管理。选择其他版本前，请先在原游戏库中处理现有安装。",
                            "An external library manages this installation. Manage it there before selecting another version.")
                }
            } else {
                note = deckText("暂停或续传会保留当前版本。要换版本，请先点「停止下载」，再重新选择。停止会清除已下载的部分。",
                        "Pausing and resuming keeps this version. To switch, tap Stop Download, then select another version. Stopping removes partial downloads.")
            }
            return BCDGameSetting(id: "edition", title: deckText("游戏版本", "Game Version"), kind: .info, value: version, note: note)
        }
        guard offer.hasWindows else {
            return BCDGameSetting(id: "edition", title: deckText("游戏版本", "Game Version"), kind: .info, value: deckText("Mac 版", "Mac version"),
                                  note: deckText("当前没有可下载的 Windows 版。", "No Windows version is available for download."))
        }
        let recommended = choice.recommended == .macos ? deckText("Mac 版", "Mac version") : deckText("Windows 版", "Windows version")
        var choices = [BCDGameChoice(value: DeckMacInstall.automatic, label: deckText("自动选择（\(recommended)）", "Automatic (\(recommended))")),
                       BCDGameChoice(value: "macos", label: deckText("Mac 版", "Mac version"))]
        var note = method(game, id: id).map { deckText("Mac 版使用\($0)。", "The Mac version uses \($0).") } ?? trialNote
        if DeckMacStorage.offered(game), SteamOwnedLibrary.shared.branchToDownload(game.id) == SteamAppInfo.publicBranch {
            choices[1] = BCDGameChoice(value: "macos", label: deckText("Mac 版（完整下载）", "Mac (full download)"))
            choices.append(BCDGameChoice(value: DeckMacPacks.edition, label: deckText("Mac 版（按需下载）", "Mac (on demand)")))
            note = deckText("两种 Mac 版都需要 JIT。按需下载仅限本机存储，请额外预留 4 GiB。游玩时需联网，建议使用无线局域网。",
                    "Both Mac options require JIT. On-demand downloads require internal storage and an extra 4 GiB of free space. Stay online while playing. Wi-Fi is recommended.")
        }
        choices.append(BCDGameChoice(value: "windows", label: deckText("Windows 版", "Windows version")))
        let value = onDemand(game) && choice.platform == .macos ? DeckMacPacks.edition :
            choice.explicit?.rawValue ?? DeckMacInstall.automatic
        return BCDGameSetting(id: "edition", title: deckText("游戏版本", "Game Version"), kind: .choice(choices),
            value: value, defaultValue: DeckMacInstall.automatic,
            note: DeckLanguage.sentences(choice.reason, deckText("建议选择\(recommended)。", "We recommend the \(recommended)."),
                choice.incompatible ? "" : note, deckText("选择仅对这款游戏生效。", "This choice applies only to this game.")))
    }

    @MainActor static func details(_ game: DockGame, bytes: Int64?, into details: inout BCDGameDetails) {
        let account = SteamOwnedLibrary.shared
        let owned = account.game(game.id)
        let eligible = canInstall(owned)
        details.sizeOnDisk = bytes
        details.deckMacInstall = true
        details.program = deckText("Mac 版", "Mac version")
        let profile = UInt32(exactly: game.id).flatMap(DeckMacJIT.init(rawValue:))
        // A profile selects optimisations. The live install and signed-in
        // product determine compatibility when the player starts the game.
        details.deckMacAttempt = !game.deckMacReady
        details.deckMacNeedsJIT = details.deckMacAttempt || profile != nil
        if !account.signedIn || owned == nil {
            details.blockers = [signIn]
        } else if details.deckMacAttempt {
            details.program = deckText("Mac 版 · 尝试运行", "Mac · Try Running")
            let issue = DeckMacTrial.Startup.current.lastIssue(game.id, build: game.deckMacBuildID)
            if let reason = game.deckMacArchitecture?.reason ?? issue?.note {
                let alternative = owned?.deckMacOffer?.hasWindows == true &&
                    SteamInstallPaths.isManaged(library: game.library)
                details.storeNote = DeckLanguage.sentences(reason, alternative ? deckText("想试 Windows 版，请点「如何切换版本」。", "To try the Windows version, tap How to Switch Versions.") : "")
            } else {
                details.storeNote = DeckLanguage.sentences(localPlayNote(game.id, build: game.deckMacBuildID) ?? trialNote,
                    deckText("点悬浮栏的菜单按钮，可调整操控或查看运行帮助。",
                             "Tap the menu on the floating bar to adjust controls or get help."))
            }
        } else if profile != nil {
            details.program = deckText("Mac 版 · JIT", "Mac · JIT")
            details.storeNote = deckText("使用内置 Mac 运行环境（实验性）。点开始游戏时自动请求 JIT。", "Uses the built-in Mac runtime (experimental). Tapping Play requests JIT automatically.")
            if game.deckMacOnDemand {
                details.program = deckText("Mac 版 · 按需下载 · JIT", "Mac · On Demand · JIT")
                details.storeNote = deckText("Mac 版 · 按需下载 · 需要 JIT。游玩时会从 Steam 下载并缓存资源，请保持联网并预留空间。",
                        "Mac · On demand · Requires JIT. Stay online and keep storage free for Steam files downloaded as you play.")
            }
        } else {
            details.storeNote = deckText("使用 Mac 版资源和 iOS 原生移植，无需开启 JIT。", "Uses Mac assets and a native iOS port. No JIT required.")
        }
        if SteamInstallPaths.isManaged(library: game.library), account.downloads[game.id] == nil {
            details.canRepair = SteamOwnedLibrary.enabled && eligible && account.signedIn
            details.removal = .uninstall(frees: bytes)
        }
    }

    /// Called before either Windows launch path performs Steam or JIT setup.
    /// Once the install is identified as Mac, even a failed start is handled
    /// here. Its directory must never be passed to the Windows client.
    @MainActor static func handle(_ game: DockGame, launch: (DeckMacPlayer.Install) -> Void) -> Bool {
        guard installed(game, owned: SteamOwnedLibrary.shared.game(game.id)) else { return false }
        start(game, launch: launch)
        return true
    }

    private static var signIn: String { deckText("请登录拥有这款游戏的 Steam 账号并刷新游戏库。", "Sign in to the Steam account that owns this game and refresh your library.") }

    enum Match: Equatable, Sendable {
        case supported(DeckMacGame.Build)
        case trial(DeckMacTrial.Record)

        var appID: UInt32 {
            switch self {
            case .supported(let build): build.appID
            case .trial(let record): record.appID
            }
        }
        var buildID: UInt32 {
            switch self {
            case .supported(let build): build.buildID
            case .trial(let record): record.buildID
            }
        }
        var profile: DeckMacJIT? {
            guard case .supported(let build) = self else { return nil }
            return DeckMacJIT.profile(build)
        }
    }

    @MainActor static func resolve(_ game: DockGame) throws -> (URL, Match, SteamOwnedGame) {
        let account = SteamOwnedLibrary.shared
        guard game.installed, account.downloads[game.id] == nil, GameMover.shared.moving == nil else {
            throw SteamFileError.invalid(deckText("请等待安装、移动或更新完成后再开始游戏。", "Wait for installation, transfer or update to finish before starting the game."))
        }
        guard account.signedIn, let owned = account.game(game.id) else {
            throw SteamFileError.invalid(signIn)
        }
        guard !game.customExecutables, let id = UInt32(exactly: game.id) else {
            throw DeckMacTrial.Failure.unsupported
        }
        let apps = try ExternalDrives.nativeURL(game.library)
        guard DeckMacInstall.pending(id, steamApps: apps) == nil else {
            throw SteamFileError.invalid(deckText("游戏文件还没有更新完成，请先继续下载或校验文件。", "The update is incomplete. Resume the download or verify the game files."))
        }
        guard let record = SteamInstallFiles.record(appID: game.id, steamApps: apps) else {
            throw DeckMacTrial.Failure.installation
        }
        guard try DeckMacStorage.existing(record) == game.deckMacOnDemand else { throw DeckMacStorage.invalid }
        let match: Match
        if let build = DeckMacInstall.installedBuild(record, folder: game.installDir, supported: builds(id)) {
            match = .supported(build)
        } else if !game.deckMacOnDemand,
                  let trial = DeckMacTrial.Record(record, appID: id, folder: game.installDir,
                                                  macDepots: owned.deckMacDepots ?? []) {
            match = .trial(trial)
        } else {
            throw DeckMacTrial.Failure.installation
        }
        guard !game.deckMacOnDemand || (match == .supported(DeckMacPacks.build) && game.library == SteamInstallPaths.libraryRelative)
        else { throw DeckMacStorage.invalid }
        let root = try ExternalDrives.nativeURL(game.library + "/common/" + game.installDir)
        try DeckMacFiles.checkRoot(root)
        if case .supported(let build) = match { try DeckMacInstall.validate(build, at: root) }
        return (root, match, owned)
    }

    @MainActor private static func start(_ game: DockGame, launch: (DeckMacPlayer.Install) -> Void) {
        let library = LibraryModel.shared
        guard library.current == nil, !library.launching, !DeckMacPlayer.busy else { return }
        do {
            let (root, match, owned) = try resolve(game)
            guard case .supported(let build) = match, let port = port(build.appID), port.builds.contains(build) else {
                guard let owner = SteamOwnedLibrary.shared.deckMacOwner else { throw SteamFileError.invalid(signIn) }
                launch(.init(match: match, owner: owner, root: root, entry: library.steamEntry(game, title: owned.catalogName),
                             onDemand: game.deckMacOnDemand))
                return
            }
            guard let scene = UIApplication.shared.bcdAppScenes.first(where: { $0.activationState == .foregroundActive }),
                  let presenter = scene.keyWindow?.rootViewController, presenter.presentedViewController == nil else {
                throw SteamFileError.invalid(deckText("请返回游戏库后再开始游戏。", "Return to your library before starting the game."))
            }
            let player = try port.player(install: root, build: build)
            let host = UINavigationController(rootViewController: player)
            host.modalPresentationStyle = .fullScreen
            player.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction {
                [weak host] _ in host?.dismiss(animated: true)
            })
            presenter.present(host, animated: true) {
                var played = library.steamEntry(game, title: owned.catalogName)
                played.lastPlayed = Date()
                library.save(played)
            }
        } catch {
            library.error = error.localizedDescription
        }
    }
}
#endif
#endif
