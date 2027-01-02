// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI
import UIKit

/// The library, the JIT coordinator and the guest all use the same scene.
/// Keep one opaque window underneath the guest, including the gap between
/// dismissing its launcher and showing the main game window.
@MainActor final class DeckMacLaunch {
    static var checkingVersion: String {
        deckText("正在核对游戏版本与内容清单。", "Checking the game version and file list.")
    }
    static var waitingForWindow: String {
        deckText("正在等待第一个游戏窗口…", "Waiting for the first game window…")
    }
    static func missingInterface(_ name: String) -> String {
        if DeckMacGL.shouldSuggest(for: name) {
            return deckText("游戏需要当前运行环境尚未支持的 macOS 接口（\(name)）。无需重新下载游戏。可在「游戏选项 › 显示」尝试开启「桌面 OpenGL 兼容模式」后再试。请完全退出 GLaDiOS 后再启动其他游戏。",
                            "This game needs an unsupported macOS interface (\(name)). No new download is needed. Try turning on Desktop OpenGL Compatibility under Game Options › Display. Close GLaDiOS in the app switcher before starting another game.")
        }
        return deckText("游戏需要当前运行环境尚未支持的 macOS 接口（\(name)）。无需重新下载游戏。请完全退出 GLaDiOS 后再启动其他游戏。",
                        "This game needs an unsupported macOS interface (\(name)). No new download is needed. Close GLaDiOS in the app switcher before starting another game.")
    }

    private let cover: UIWindow
    private weak var previous: UIWindow?
    private let feed: BCDStartingFeed
    private let started = ProcessInfo.processInfo.systemUptime
    private var timer: Timer?
    private var previousIdle: Bool?
    private var stage: BCDStartStep = .starting
    private var loadingSince: TimeInterval?
    private weak var quitAlert: UIAlertController?
    private var quitPending = false
    private var quitSent = false
    private var waitingLong: Bool {
        guard stage == .loading, let loadingSince else { return false }
        return ProcessInfo.processInfo.systemUptime - loadingSince >= 30
    }

    private var canRequestQuit: Bool {
        #if !IDECK_PREVIEW || DECK_MAC_PREVIEW
        guard waitingLong, !ended, !presented, !canceled, active, !quitPending, !quitSent,
              warning == nil, cover.isKeyWindow, let host = cover.rootViewController,
              host.presentedViewController == nil,
              let owner = NSClassFromString("DeckWaitingGame") as? DeckWaitingApplication.Type else { return false }
        return owner.canAskToQuit()
        #else
        return false
        #endif
    }

    #if DECK_MAC_PREVIEW
    func previewLongWait() {
        loadingSince = ProcessInfo.processInfo.systemUptime - 31
        refresh()
    }
    #endif
    private var detail = ""
    private var failure: String?
    private var cancel: (() -> Void)?
    private var dismissFailure: (() -> Void)?
    private(set) var canceled = false
    private var ended = false
    private var presented = false
    private weak var warning: UILabel?
    var title: String { feed.info.game.title }
    let scene: UIWindowScene

    init(game: BCDGame, scene: UIWindowScene, connecting: Bool, passive: Bool = false) {
        self.scene = scene
        previous = scene.keyWindow
        previous?.endEditing(true)
        cover = UIWindow(windowScene: scene)
        cover.backgroundColor = UIColor(DeckInk.base)
        var info = BCDStartingInfo(game: game)
        info.steps = Self.steps(connecting: connecting)
        info.stepTitle = deckText("正在准备 Mac 版", "Preparing the Mac Version")
        info.tip = deckText("轻点悬浮栏的三横线图标或按 Back + Start 打开菜单。隐藏后可在顶部双指按住半秒。",
                            "Tap the three lines or press Back + Start to open the menu. If the bar is hidden, hold two fingers at the top for half a second.")
        feed = BCDStartingFeed(info)
        let host = UIHostingController(rootView: DeckMacLaunchView(feed: feed) { [weak self] in self?.act($0) })
        host.view.backgroundColor = UIColor(DeckInk.base)
        cover.rootViewController = host
        // Keep the real presentation owner key while the detail sheet
        // dismisses, so BCDLiveStore.settled still checks the right window.
        if passive { cover.isHidden = false }
        else { activate() }
        let clock = Timer(timeInterval: 1, repeats: true) { [weak self] clock in
            MainActor.assumeIsolated {
                guard let self else { clock.invalidate(); return }
                self.refresh()
            }
        }
        timer = clock
        RunLoop.main.add(clock, forMode: .common)
    }

    private func activate() {
        guard !ended else { return }
        if previousIdle == nil { previousIdle = UIApplication.shared.isIdleTimerDisabled }
        UIApplication.shared.isIdleTimerDisabled = true
        cover.makeKeyAndVisible()
    }

    func adopt(_ game: BCDGame, in scene: UIWindowScene, connecting: Bool) -> Bool {
        guard scene === self.scene, feed.info.game.id == game.id, !ended else { return false }
        var info = feed.info
        info.game = game
        info.steps = Self.steps(connecting: connecting)
        feed.info = info
        activate()
        return true
    }

    private static func steps(connecting: Bool) -> [BCDStartStep] {
        [.starting] + (connecting ? [.connecting] : []) + [.checking, .preparing, .launching, .loading]
    }

    func allowCancellation(_ action: @escaping () -> Void) {
        cancel = action
        refresh()
    }

    func advance(_ step: BCDStartStep, _ note: String = "", progress: Double? = nil) {
        guard !canceled, !presented, !ended, dismissFailure == nil else { return }
        stage = step
        if step == .loading && loadingSince == nil { loadingSince = ProcessInfo.processInfo.systemUptime }
        detail = note
        if step == .preparing || step == .launching || step == .loading { cancel = nil }
        refresh(progress: progress)
    }

    /// A manifest recheck on an existing installation is still part of checking.
    var message: String {
        get { detail }
        set { advance(stage, newValue) }
    }

    func resources(checked: UInt64, total: UInt64, received: UInt64) {
        guard total > 0 else { return }
        let progress = min(1, Double(checked) / Double(total))
        let text = deckText("启动资源 \(checked >> 20) / \(total >> 20) MiB · 已从 Steam 补齐 \(received >> 20) MiB",
                            "Launch files \(checked >> 20) / \(total >> 20) MiB · \(received >> 20) MiB from Steam")
        if text != detail || checked == total { advance(.checking, text, progress: progress) }
    }

    private func act(_ action: BCDStartingAction) {
        guard !ended, !presented else { return }
        switch action {
        case .toggleLog:
            feed.info.logShown.toggle()
            refresh()
        case .close:
            if let dismissFailure {
                finish()
                dismissFailure()
                return
            }
            if canRequestQuit {
                confirmWaitingQuit()
                return
            }
            guard let cancel else { return }
            self.cancel = nil
            canceled = true
            refresh()
            cancel()
        default: break
        }
    }

    private func confirmWaitingQuit() {
        guard canRequestQuit, let host = cover.rootViewController, quitAlert == nil else { return }
        let alert = UIAlertController(
            title: deckText("请求退出这款游戏？", "Ask this game to quit?"),
            message: deckText("游戏尚未显示窗口。它可以拒绝退出。退出后可能需要重新打开 GLaDiOS。",
                              "The game hasn’t opened a window yet. It can decline the request. You may need to reopen GLaDiOS."),
            preferredStyle: .alert)
        quitAlert = alert
        alert.addAction(UIAlertAction(title: deckText("继续等待", "Keep Waiting"), style: .cancel) { [weak self] _ in
            self?.quitAlert = nil
        })
        alert.addAction(UIAlertAction(title: deckText("请求退出", "Request Quit"), style: .destructive) { [weak self] _ in
            self?.submitWaitingQuit()
        })
        host.present(alert, animated: true)
    }

    private func submitWaitingQuit() {
        guard !quitPending, !quitSent, let alert = quitAlert else { return }
        quitPending = true
        Task { @MainActor [weak self, weak alert] in
            for _ in 0..<30 {
                guard alert?.presentingViewController != nil else { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self, self.quitPending else { return }
            self.quitAlert = nil
            guard alert?.presentingViewController == nil else {
                self.quitPending = false
                return
            }
            // Termination can run a nested event loop until the game answers
            // on the main queue. Leave the current main-queue job first.
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated { self?.deliverWaitingQuit() }
            }
        }
    }

    private func deliverWaitingQuit() {
        guard quitPending else { return }
        quitPending = false
        guard canRequestQuit else { return }
        #if !IDECK_PREVIEW || DECK_MAC_PREVIEW
        guard let owner = NSClassFromString("DeckWaitingGame") as? DeckWaitingApplication.Type else { return }
        quitSent = true
        owner.askToQuit()
        #endif
        refresh()
    }

    private func dismissQuitAlert() {
        quitPending = false
        quitAlert?.dismiss(animated: false)
        quitAlert = nil
    }

    private func refresh(progress: Double? = nil) {
        guard !ended, !presented, warning == nil else { return }
        var info = feed.info
        info.seconds = Int(max(0, ProcessInfo.processInfo.systemUptime - started))
        info.preparationButton = dismissFailure != nil
            ? deckText("返回游戏库", "Back to Library")
            : (cancel != nil ? deckText("取消启动", "Cancel Launch") :
                (canRequestQuit ? deckText("请求退出游戏", "Request Quit") : nil))
        info.stepProgress = progress ?? (info.step == stage ? info.stepProgress : nil)
        info.step = stage
        var note = detail
        switch stage {
        case .stopped: info.stepTitle = deckText("启动中断", "Launch Stopped")
        case .starting: info.stepTitle = deckText("正在准备 Mac 版", "Preparing the Mac Version")
        case .connecting: info.stepTitle = deckText("正在连接 Steam", "Connecting to Steam")
        case .checking: info.stepTitle = deckText("正在校验游戏", "Verifying Game Files")
        case .preparing:
            info.stepTitle = deckText("正在启用 JIT", "Enabling JIT")
            #if !IDECK_PREVIEW
            if let status = JITCoordinator.shared.status, !status.isEmpty { note = status }
            #endif
        case .launching:
            info.stepTitle = deckText("正在分配运行内存", "Allocating Memory")
            #if !IDECK_PREVIEW
            if let wait = LibraryModel.shared.poolWait { note = wait }
            #endif
        case .loading: info.stepTitle = deckText("正在加载游戏", "Loading Game")
        default: break
        }
        if canceled {
            info.stepTitle = deckText("正在取消启动…", "Canceling Launch…")
            note = deckText("已校验的文件会保留。", "Verified files will be kept.")
        }
        info.notes = note.isEmpty ? [] : [.init(id: "mac", text: note)]
        if stage == .stopped { info.failure = failure }
        if waitingLong {
            info.notes = [.init(id: "mac", text: deckText("仍在等待游戏窗口。首次启动可能较慢，可查看实时日志。",
                "Still waiting for the game window. The first launch can take longer. Check the live log for details."))]
        }
        #if !IDECK_PREVIEW
        if stage == .loading, !canceled, let issue = DeckMacLaunchObservation.shared.pendingRuntimeIssue {
            info.notes = [.init(id: "mac", text: DeckLanguage.sentences(issue.returnNote, Self.waitingForWindow))]
        }
        info.logLines = info.logShown ? BCDLiveSessionLog.lines(60) : []
        #endif
        if feed.info != info { feed.info = info }
    }

    func command(_ name: String) {
        guard active && cover.isKeyWindow && cover.rootViewController?.presentedViewController == nil else { return }
        if name == "back" || (name == "accept" && dismissFailure != nil) { act(.close) }
        if name == "x" { act(.toggleLog) }
    }

    /// Called only after preflight or the native entry has returned. A
    /// live guest blocked in initialization still owns its stack.
    func showFailure(_ text: String, dismiss: @escaping () -> Void) -> Bool {
        dismissQuitAlert()
        guard active, !presented, cover.isKeyWindow, cover.rootViewController?.presentedViewController == nil else {
            return false
        }
        warning?.superview?.removeFromSuperview()
        warning = nil
        timer?.invalidate()
        timer = nil
        stage = .stopped
        detail = ""
        failure = text
        cancel = nil
        dismissFailure = dismiss
        refresh()
        UIAccessibility.post(notification: .announcement, argument: text)
        return true
    }

    // A JIT shortcut can return one run-loop turn before scene activation.
    // Never start in another scene, or resume an old launch after a long sleep.
    func awaitForeground() async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !ended && scene.activationState != .foregroundActive {
            guard scene.activationState != .unattached, ContinuousClock.now < deadline else { break }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
            if ContinuousClock.now >= deadline { return false }
        }
        return active
    }

    var active: Bool {
        !ended && scene.activationState == .foregroundActive && cover.windowScene === scene
    }

    func windowPresented() {
        guard !ended, !presented else { return }
        presented = true
        dismissQuitAlert()
        timer?.invalidate()
        timer = nil
        // Drop the artwork, live log and SwiftUI work behind a memory-hungry
        // game. Keep the dark backing during guest window changes.
        if cover.rootViewController?.presentedViewController == nil {
            let backing = UIViewController()
            backing.view.backgroundColor = .black
            cover.rootViewController = backing
        }
    }

    // Before the first window, a desktop engine may stop pumping events.
    // Paint the failure immediately without waiting for another SwiftUI pass.
    func stopped(_ message: String) {
        guard !presented, !ended, let host = cover.rootViewController else { return }
        dismissQuitAlert()
        timer?.invalidate()
        let label = warning ?? UILabel()
        if label.superview == nil {
            let panel = UIView()
            panel.backgroundColor = UIColor(DeckInk.base)
            panel.frame = host.view.bounds
            panel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.view.addSubview(panel)
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
            label.textAlignment = .center
            label.textColor = UIColor(DeckInk.shell)
            label.translatesAutoresizingMaskIntoConstraints = false
            panel.addSubview(label)
            let safe = panel.safeAreaLayoutGuide
            NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
                label.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -48),
                label.widthAnchor.constraint(lessThanOrEqualToConstant: 540)])
            warning = label
        }
        label.text = message
        host.view.layoutIfNeeded()
        label.layer.displayIfNeeded()
        CATransaction.flush()
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    func finish() {
        guard !ended else { return }
        ended = true
        dismissQuitAlert()
        timer?.invalidate()
        timer = nil
        cancel = nil
        dismissFailure = nil
        let restore = cover.isKeyWindow || scene.keyWindow == nil
        cover.isHidden = true
        cover.rootViewController = nil
        cover.windowScene = nil
        if restore, previous?.windowScene === scene, previous?.isHidden == false { previous?.makeKey() }
        if let previousIdle { UIApplication.shared.isIdleTimerDisabled = previousIdle }
    }
}

private struct DeckMacLaunchView: View {
    let feed: BCDStartingFeed
    let act: (BCDStartingAction) -> Void

    var body: some View {
        GeometryReader { geo in
            BCDStartingScreen(feed: feed, insets: BCDSessionInsets.of(geo), act: act)
                // Pass rotation through to the nested launch layout even when the insets stay the same.
                .frame(width: geo.size.width, height: geo.size.height)
                // Reflow synchronously when notes appear. A progress-line
                // animation must not slide across the new status text.
                .transaction { $0.disablesAnimations = true }
                .accessibilityIdentifier("mac.launch")
        }
        .ignoresSafeArea()
        .environment(\.locale, DeckLanguage.current.locale)
        .deckDarkPresentation()
    }
}
