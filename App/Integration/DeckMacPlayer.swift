// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW && canImport(UIKit)
import SwiftUI
import UIKit
import os

/// One guest per GLaDiOS process. The Mac event loop owns its own UIKit
/// windows, so do not create a Windows desktop or run Wine's exit hooks.
@MainActor enum DeckMacPlayer {
    struct Install {
        let match: DeckMacPorts.Match
        let owner: String
        let root: URL
        let entry: LibraryEntry
        let onDemand: Bool

        @MainActor func current() throws -> Bool {
            guard owner == SteamOwnedLibrary.shared.deckMacOwner,
                  let game = SteamGamesModel.shared.games.first(where: { $0.id == Int(match.appID) })
            else { return false }
            let (url, latest, _) = try DeckMacPorts.resolve(game)
            return url == root && latest == match && game.deckMacOnDemand == onDemand
        }

        @MainActor func source() async throws -> DeckMacStream? {
            guard onDemand else { return nil }
            guard match.profile == .baldursGate, try current() else { throw DeckMacStorage.invalid }
            let root = self.root
            let plan = try await SteamOwnedLibrary.shared.deckPackSource()
            return try await Task.detached(priority: .userInitiated) {
                try DeckMacStream(root: root, manifest: plan.manifest) { chunk, seed in
                    try await DepotDownloader.fetchCDNChunk(chunk, plan: plan, path: nil, attempts: 5, seed: seed)
                }
            }.value
        }
    }

    private static var checking = false
    private(set) static var running = false
    static var busy: Bool { checking || running }
    private static var idle: Bool {
        !busy && LibraryModel.shared.current == nil && !LibraryModel.shared.launching &&
            wine_process_is_running() == 0 && wineserver_is_running() == 0 && !StikJITHelper.poolTaken
    }

    struct Prepared {
        let space: DeckMacCodeSpace
        let packs: DeckMacStream?
        let trial: DeckMacTrial.Verified?
    }

    static func check(_ install: Install, ready: @escaping @MainActor (Prepared) -> Void) {
        let library = LibraryModel.shared
        guard idle, library.startingJIT == nil else {
            if !busy && library.startingJIT == nil { library.restartNotice = LibraryModel.restartMessage }
            return
        }
        guard DeckMacEngine.available else {
            library.error = deckText("未找到内置 Mac 运行环境，请重新安装完整版 GLaDiOS。", "The built-in Mac runtime is missing. Reinstall the full version of GLaDiOS.")
            return
        }
        checking = true
        // Dismissing a game detail can restore the search field's keyboard
        // underneath the launch window. Clear focus before requesting JIT.
        UIApplication.shared.bcdAppScenes.first { $0.activationState == .foregroundActive }?.keyWindow?.endEditing(true)
        library.startingJIT = install.entry.id
        Task {
            let session: Prepared
            do {
                session = try await prepare(install)
                guard try install.current() else { throw DeckMacTrial.Failure.changed }
            } catch {
                checking = false
                if library.startingJIT == install.entry.id {
                    library.startingJIT = nil
                    if error is CancellationError { return }
                    if let reason = error as? DeckMacTrial.Failure {
                        LogStore.shared.log("[mac] preparation failed app=\(install.match.appID) reason=\(reason.rawValue)")
                    }
                    if error is DeckMacTrial.Failure || error is DeckMacEngine.Failure || error is SteamFileError {
                        library.error = error.localizedDescription
                    } else if (error as? POSIXError)?.code == .ENOSPC {
                        library.error = deckText("可用空间不足。按需下载要为系统预留 4 GiB。请释放空间后重试。", "Not enough space. On-demand downloads require 4 GiB of free space for the system. Free up space and try again.")
                    } else if !install.onDemand {
                        library.error = DeckMacTrial.Failure.source.localizedDescription
                    } else {
                        library.error = deckText("无法准备 Steam 按需下载。请检查网络、游戏授权和安装文件。已校验的资源会保留。", "Couldn’t prepare on-demand Steam downloads. Check your connection, game license and installation. Verified files were kept.")
                    }
                }
                return
            }
            checking = false
            guard library.startingJIT == install.entry.id else { return }
            library.startingJIT = nil
            guard idle, UIApplication.shared.applicationState == .active else {
                library.error = deckText("请回到前台后重新启动游戏。", "Return to the app and start the game again.")
                return
            }
            ready(session)
        }
    }

    @MainActor private final class Preparation: ObservableObject {
        @Published var progress: DeckMacStream.Progress?
        @Published var canceled = false
        @Published var message = deckText("正在准备 Mac 版…", "Preparing the Mac version…")
    }

    private static func prepare(_ install: Install) async throws -> Prepared {
        guard let scene = UIApplication.shared.bcdAppScenes.first(where: { $0.activationState == .foregroundActive })
        else { throw SteamFileError.invalid(deckText("请返回游戏库再启动 Mac 版。", "Return to your library to start the Mac version.")) }
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let state = Preparation()
        let task = Task { () throws -> Prepared in
            try Task.checkCancellation()
            let root = install.root, onDemand = install.onDemand
            if case .trial(let record) = install.match {
                guard scene.activationState == .foregroundActive, try install.current() else { throw DeckMacTrial.Failure.changed }
                state.message = deckText(deckText("正在连接 Steam…", "Connecting to Steam…"), "Connecting to Steam…")
                let (source, manifests) = try await DeckMacTrial.lookup {
                    state.message = deckText("Steam 连接中断，正在重试…", "Steam disconnected. Retrying…")
                    try await Task.sleep(nanoseconds: 1_500_000_000)
                    guard scene.activationState == .foregroundActive, try install.current() else {
                        throw DeckMacTrial.Failure.changed
                    }
                } request: {
                    try await SteamOwnedLibrary.shared.deckTrialSource(record, owner: install.owner)
                }
                try Task.checkCancellation()
                state.message = deckText("正在检查处理器架构和运行库…", "Checking processor architecture and libraries…")
                let check = Task.detached(priority: .userInitiated) {
                    try source.verify(manifests: manifests, in: root, inspect: DeckMacEngine.inspect)
                }
                let verified = try await withTaskCancellationHandler(operation: { try await check.value },
                                                                       onCancel: { check.cancel() })
                try Task.checkCancellation()
                guard let space = DeckMacCodeSpace(imageBytes: verified.imageBytes) else { throw DeckMacTrial.Failure.limit }
                LogStore.shared.log("[mac] verified app=\(record.appID) build=\(record.buildID) files=\(verified.hashes.count) managed=\(verified.managed.count)")
                return Prepared(space: space, packs: nil, trial: verified)
            }
            guard let profile = install.match.profile, let space = DeckMacCodeSpace(imageBytes: profile.imageBytes),
                  await Task.detached(priority: .userInitiated, operation: {
                    profile.verify(in: root, onDemand: onDemand)
                  }).value else {
                throw SteamFileError.invalid(deckText("Mac 程序、动态库或资源与已适配版本不符。请在游戏选项中校验文件。", "The Mac executable, libraries or resources don’t match a supported build. Verify files in Game Options."))
            }
            try Task.checkCancellation()
            guard libraryEntryPending(install) else { throw CancellationError() }
            if onDemand { state.message = deckText(deckText("正在连接 Steam…", "Connecting to Steam…"), "Connecting to Steam…") }
            let packs = try await install.source()
            try await packs?.prepare { status in await MainActor.run { state.progress = status } }
            return Prepared(space: space, packs: packs, trial: nil)
        }
        window.rootViewController = UIHostingController(rootView: Preparing(title: install.entry.title, state: state) {
            state.canceled = true
            task.cancel()
        })
        window.makeKeyAndVisible()
        defer {
            let restore = window.isKeyWindow
            window.isHidden = true
            if restore && previous?.windowScene === scene { previous?.makeKey() }
        }
        let result = await task.result
        guard !state.canceled else { throw CancellationError() }
        guard scene.activationState == .foregroundActive else {
            throw SteamFileError.invalid(deckText("已暂停启动。请回到前台后再点「开始游戏」。", "Launch paused. Return to the app and tap Play again."))
        }
        return try result.get()
    }

    private static func libraryEntryPending(_ install: Install) -> Bool {
        LibraryModel.shared.startingJIT == install.entry.id
    }

    private struct Preparing: View {
        let title: String
        @ObservedObject var state: Preparation
        let cancel: () -> Void
        var body: some View {
            ZStack {
                DeckInk.base.ignoresSafeArea()
                VStack(spacing: 14) {
                    Text(title).font(.headline)
                    if let p = state.progress, p.total > 0 {
                        Text(deckText("正在校验启动资源", "Verifying launch files")).font(.subheadline)
                        ProgressView(value: Double(p.checked), total: Double(p.total))
                            .frame(maxWidth: 340)
                        Text(deckText("\(p.checked >> 20) / \(p.total >> 20) MiB · 已从 Steam 补齐 \(p.received >> 20) MiB", "\(p.checked >> 20) / \(p.total >> 20) MiB · \(p.received >> 20) MiB fetched from Steam"))
                            .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                        Text(state.message).font(.subheadline)
                    }
                    Button(state.canceled ? deckText("正在取消…", "Canceling…") : deckText("取消启动", "Cancel Launch"), action: cancel)
                        .buttonStyle(.bordered).disabled(state.canceled)
                }
                .foregroundStyle(.white)
                .padding()
            }
            .preferredColorScheme(.dark)
        }
    }

    static func play(_ install: Install, prepared: Prepared, claimSession: () -> Void) {
        let library = LibraryModel.shared
        // The JIT sheet or external helper may have kept the app in the
        // background. Re-read ownership, the transfer state and the ACF.
        guard idle, StikJITHelper.ready, (prepared.packs != nil) == install.onDemand,
              (prepared.trial == nil) == (install.match.profile != nil), (try? install.current()) == true,
              let scene = UIApplication.shared.bcdAppScenes.first(where: { $0.activationState == .foregroundActive })
        else {
            DeckJITNetwork.shared.finish(reason: "mac.canceled")
            library.error = deckText("启动条件已变化。请确认游戏已安装并已登录 Steam，再点开始游戏。", "Launch conditions changed. Check that the game is installed and you’re signed in to Steam, then tap Play.")
            return
        }
        claimSession()
        scene.keyWindow?.endEditing(true)
        running = true
        let previousIdle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        LibraryController.shared.configure(enabled: true, ownsInput: false)
        GamepadInput.shared.beginMacSession()
        SteamOwnedLibrary.shared.sessionChanged(active: true)
        let previousWindow = scene.keyWindow
        let cover = UIWindow(windowScene: scene)
        let progress = DeckMacStarting(game: install.entry.title)
        cover.rootViewController = progress
        // Some games display an NSAlert before creating their first game
        // window. Its UIKit presenter is the scene's key window. A passive
        // cover would leave a perfectly live modal behind the spinner.
        cover.makeKeyAndVisible()
        let id = install.match.appID
        DeckStickPreferences.shared.select("mac." + String(id), pointer: true)
        LogStore.shared.log("[mac] preparing JIT app=\(id) build=\(install.match.buildID)")
        let lock = BCDOrientationLock.shared
        let previousOrientation = lock.choice
        let preference = BCDOrientationLive.choice(for: install.entry)
        // On phones, default to landscape for desktop content. Respect a
        // per-game choice and never persist a temporary lock to Settings.
        let useLandscape = scene.traitCollection.userInterfaceIdiom == .phone &&
            install.entry.orientationLock?.isEmpty != false && BCDOrientationLive.global?.isEmpty != false
        lock.apply(useLandscape ? .landscape : preference)
        Task {
            defer {
                let restoreFocus = cover.isKeyWindow
                cover.isHidden = true
                if restoreFocus && previousWindow?.windowScene === scene { previousWindow?.makeKey() }
                running = false
                lock.apply(previousOrientation)
                UIApplication.shared.isIdleTimerDisabled = previousIdle
                LibraryController.shared.configure(enabled: true, ownsInput: true)
                GamepadInput.shared.endMacSession()
                SteamOwnedLibrary.shared.sessionChanged(active: false)
            }
            do {
                let space = prepared.space
                let pool = try await Task.detached(priority: .userInitiated) { try allocate(space) }.value
                guard scene.activationState == .foregroundActive, try install.current() else {
                    throw SteamFileError.invalid(deckText("游戏安装或前台状态已变化。", "The installation changed or the app left the foreground."))
                }
                let engine = try DeckMacEngine.open(packs: prepared.packs)
                let markPlayed = {
                    var played = install.entry
                    played.lastPlayed = Date()
                    library.save(played)
                }
                if prepared.trial == nil { markPlayed() }
                let panel = scene.screen.nativeBounds.size
                let available = os_proc_available_memory() >> 20
                let compact = install.match.profile == .baldursGate && available > 0 && available < 4096
                let size = DeckMacSession.mode(panel: panel, pixelLimit: compact ? 368_640 : .max)
                let mode = "\(Int(size.width))x\(Int(size.height))"
                LogStore.shared.log("[mac] starting app=\(id) display=\(mode)")
                // Leave the main queue before entering AppKit's nested event
                // loop. GCD cannot drain a second main-queue block from one.
                let status = await engine.launch(id, build: install.match.buildID, root: install.root, pool: pool,
                                                 mode: mode, compact: compact, verified: prepared.trial,
                                                 didOpen: { progress.windowPresented() },
                                                 played: markPlayed, report: { progress.report($0) })
                LogStore.shared.log("[mac] returned status=\(status)")
                if status == 0 && prepared.trial != nil && !DeckMacSession.openedWindow {
                    LogStore.shared.log("[mac] exited before first window")
                    library.error = deckText("Mac 游戏在显示第一个窗口前退出。当前运行环境可能缺少游戏所需的组件。请完全退出 GLaDiOS 后再试。", "The Mac game quit before opening its first window. A required component may be missing. Close GLaDiOS in the app switcher and try again.")
                } else if status == 0 {
                    library.restartNotice = LibraryModel.restartMessage
                } else {
                    if status == 8 || status == 11, let name = engine.missingInterface {
                        LogStore.shared.log("[mac] missing system interface \(name)")
                        library.error = deckText("游戏需要当前运行环境尚未支持的 macOS 接口（\(name)）。无需重新下载游戏。请完全退出 GLaDiOS 后再启动其他游戏。", "The game needs an unsupported macOS interface (\(name)). There’s no need to download the game again. Close GLaDiOS in the app switcher before starting another game.")
                    } else {
                        library.error = failure(status) + deckText(" 请完全退出 GLaDiOS 后再启动其他游戏。", " Close GLaDiOS in the app switcher before starting another game.")
                    }
                }
            } catch {
                library.error = error.localizedDescription + deckText(" 请完全退出 GLaDiOS 后重试。", " Close GLaDiOS in the app switcher and try again.")
            }
        }
    }

    private static func failure(_ status: Int32) -> String {
        switch status {
        case 2: deckText("JIT 内存或助手释放状态异常。", "A problem occurred with JIT memory or helper cleanup.")
        case 3: deckText("游戏目录不可用。请检查安装文件和外置存储的连接。", "Game folder unavailable. Check the installation and external drive connection.")
        case 4: deckText("内置 Mac 运行环境没有完整载入。", "The built-in Mac runtime didn’t finish loading.")
        case 5: deckText("无法加载 Mac 程序或其依赖库。这个版本可能需要额外适配。", "Can’t load the Mac executable or a required library. This version may need additional support.")
        case 6: deckText("Mac 游戏报告启动失败。部分游戏需要桌面 Steam 服务。", "The Mac game failed to start. Some games require Steam desktop services.")
        case 7: deckText("启动前文件已变化。请校验 Mac 版安装。", "Files changed before launch. Verify the Mac installation.")
        case 8, 9: deckText("游戏需要的 macOS 接口或动态库暂不兼容。无需重新下载游戏。", "A required macOS interface or library isn’t supported yet. There’s no need to download the game again.")
        case 11: deckText("Mac 游戏在启动时调用了不兼容的系统接口。无需重新下载游戏。", "The Mac game called an unsupported system interface at startup. There’s no need to download it again.")
        case 12: deckText("本次 USB 测试未能连接到配对的 Mac。请核对测试版本和游戏，并在电脑上重新开始本次连接。", "Couldn’t connect to the paired Mac for this USB test. Check the build and game, then restart the connection on the Mac.")
        case 10: deckText("无法为这款游戏准备连续的 JIT 内存，或所需的动态库未能全部载入。", "Couldn’t reserve contiguous JIT memory or load all required libraries.")
        default: deckText("Mac 游戏启动中止（\(status)）。", "Mac game launch stopped (\(status)).")
        }
    }

    // Use the same signed JIT helper and network cleanup as a Windows
    // launch. No additional debugger, port, pairing or desktop app.
    nonisolated private static func allocate(_ profile: DeckMacCodeSpace) throws -> DeckMacEngine.Pool {
        let caption = StikJITHelper.announceRiskyRequest()
        let pool = StikJITHelper.allocatePool(poolSize: profile.poolBytes)
        if caption { StikJITHelper.clearRequestCaption() }
        StikJITHelper.detachDebugger()
        WireGuardLoopback.stopRelayAsync()
        guard DeckJITNetwork.afterDetach() else {
            throw SteamFileError.invalid(deckText("JIT 连接未正常结束。", "The JIT connection didn’t close cleanly."))
        }
        JITNetworkShortcut.restoreBlocking()
        guard let pool else {
            throw SteamFileError.invalid(StikJITHelper.poolFailure ?? deckText("无法为 Mac 游戏准备 JIT 内存。", "Couldn’t prepare JIT memory for the Mac game."))
        }
        guard profile.fits(pool: pool.size, gap: StikJITHelper.poolHole?.off,
                           secondGap: StikJITHelper.poolHole2?.off) else {
            throw SteamFileError.invalid(deckText("可用的连续 JIT 内存不足。", "Not enough contiguous JIT memory."))
        }
        return .init(rx: pool.rx, rw: pool.rw, length: profile.imageBytes)
    }
}

/// A desktop player can stop pumping events on a failed initial allocation.
/// Update the existing passive cover synchronously from the main thread, so
/// the user is not left looking at an indefinite spinner. Never unwind the
/// guest's stack or assume it is safe to start another game in this process.
private final class DeckMacStarting: UIViewController {
    private let game: String
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let status = UILabel()

    init(game: String) {
        self.game = game
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = UIColor(DeckInk.base)
        let heading = UILabel()
        heading.text = game
        heading.font = .preferredFont(forTextStyle: .headline)
        heading.accessibilityTraits.insert(.header)
        heading.numberOfLines = 2
        heading.textAlignment = .center
        heading.adjustsFontForContentSizeCategory = true
        status.text = deckText("正在启动 Mac 版…", "Starting the Mac version…")
        status.textAlignment = .center
        status.numberOfLines = 0
        status.textColor = .secondaryLabel
        status.font = .preferredFont(forTextStyle: .body)
        status.adjustsFontForContentSizeCategory = true
        spinner.startAnimating()
        let stack = UIStackView(arrangedSubviews: [spinner, heading, status])
        stack.axis = .vertical
        stack.spacing = 16
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let safe = view.safeAreaLayoutGuide
        let width = stack.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -48)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
                                     stack.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
                                     stack.widthAnchor.constraint(lessThanOrEqualToConstant: 540), width,
                                     status.widthAnchor.constraint(equalTo: stack.widthAnchor)])
    }

    // The cover stays below AppKit so that interim modal windows retain
    // their UIKit presenter. Stop its animation as soon as the actual
    // game is visible. The same cover can briefly reappear at shutdown.
    func windowPresented() {
        guard isViewLoaded else { return }
        spinner.stopAnimating()
        spinner.isHidden = true
        status.text = deckText("Mac 游戏已启动。退出游戏时 GLaDiOS 也可能关闭，重新打开即可回到游戏库。", "Mac game started. GLaDiOS may close when you quit the game. Reopen it to return to your library.")
    }

    func report(_ issue: DeckMacTrial.Startup.Issue) {
        let reason: String
        switch issue {
        case .codeSpace: reason = deckText("系统拒绝了游戏引擎额外申请的可执行内存。", "The system denied the game engine’s request for more executable memory.")
        case .coreCodeSpace: reason = deckText("系统拒绝了额外的 JIT 内存请求，游戏的 .NET 运行时初始化失败。", "The system denied a request for more JIT memory, so the game’s .NET runtime couldn’t start.")
        case .coreCLR: reason = deckText("游戏的 .NET 运行时初始化失败。", "The game’s .NET runtime couldn’t start.")
        case .steamClient, .steamInit, .desktopGL: return
        case .managedEntry: reason = deckText("无法载入游戏的 .NET 入口。", "Couldn’t load the game’s .NET entry point.")
        case .interface: reason = deckText("游戏需要的 macOS 接口或动态库暂不兼容。", "A required macOS interface or library isn’t supported yet.")
        case .interrupted, .unity, .monoLoading: return
        }
        guard isViewLoaded, view.window?.isHidden == false else { return }
        spinner.stopAnimating()
        spinner.isHidden = true
        status.textColor = .label
        status.text = reason + deckText("如果启动停在这里，请从应用切换器关闭 GLaDiOS，再打开游戏详情查看说明。", "If startup stalls here, close GLaDiOS in the app switcher, then reopen the game page for details.")
        view.layoutIfNeeded()
        status.layer.displayIfNeeded()
        CATransaction.flush()
        UIAccessibility.post(notification: .announcement, argument: status.text)
    }
}
#endif
