// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if DECK_MAC_PREVIEW
import UIKit
import GameController

@MainActor @objc(DeckWaitingGame) final class DeckWaitingPreview: NSObject, DeckWaitingApplication {
    static var onRequest: (() -> Void)?
    static func canAskToQuit() -> Bool { onRequest != nil }
    static func askToQuit() { onRequest?() }
}

/// No desktop game, JIT, library write or network request. Keep a separate
/// visible game window and count any input that escapes the overlay.
@MainActor enum DeckMacPreview {
    private static var launch: DeckMacLaunch?
    private static var guest: UIWindow?
    private static var virtual: GCVirtualController?

    static func start(_ store: BCDStore) {
        let defaults = UserDefaults.standard
        guard let scenario = defaults.string(forKey: "DeckMacSample"), var game = store.games.first,
              launch == nil else { return }
        game.title = deckText("Mac 游戏演示", "Mac Game Demo")
        game.coverArt = []
        game.heroArt = []
        game.logoArt = []
        game.headerArt = []
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }) else { return }
            let original = scene.keyWindow
            let before = UIApplication.shared.isIdleTimerDisabled
            let turning = scenario == "turnWaiting"
            let settled = scenario == "flow" || scenario == "cancel" || turning
            if settled {
                let sheet = UIViewController()
                sheet.modalPresentationStyle = .fullScreen
                original?.rootViewController?.present(sheet, animated: false)
                try? await Task.sleep(for: .milliseconds(150))
                sheet.dismiss(animated: true)
            }
            let cover = DeckMacLaunch(game: game, scene: scene, connecting: true, passive: settled)
            launch = cover
            if settled {
                let early = scene.windows.filter { !$0.isHidden && $0 !== original && $0.windowLevel == .normal }
                precondition(scene.keyWindow === original && early.count == 1)
                try? await Task.sleep(for: .milliseconds(600))
                precondition(!early[0].isHidden && cover.adopt(game, in: scene, connecting: true))
                precondition(early[0] === scene.keyWindow)
            }
            let curtain = scene.keyWindow
            precondition(curtain != nil && curtain !== original)
            cover.allowCancellation {
                cover.finish()
                precondition(original === scene.keyWindow && UIApplication.shared.isIdleTimerDisabled == before)
            }
            cover.advance(.connecting, DeckMacLaunch.checkingVersion)
            if scenario == "cancel" { return }
            cover.resources(checked: 165 << 20, total: 256 << 20, received: 32 << 20)
            if scenario == "resources" { return }
            let delay = scenario == "flow" ? 750 : 40
            for step in [BCDStartStep.preparing, .launching, .loading] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !cover.canceled else { return }
                cover.advance(step, step == .loading ? DeckMacLaunch.waitingForWindow : "")
                precondition(curtain === scene.keyWindow && cover.active)
                if scenario == "jit" && step == .preparing { return }
                if turning && step == .launching {
                    precondition(scene.interfaceOrientation == .portrait)
                    BCDOrientationLock.shared.begin(.landscape, playing: true)
                }
            }
            if turning {
                // Simulate a delegate that defers the request and keeps
                // advertising quit support, even when re-entered.
                var sent = false
                DeckWaitingPreview.onRequest = {
                    precondition(!sent)
                    sent = true
                    curtain?.accessibilityIdentifier = "mac.wait.sent"
                    cover.command("back")
                }
                cover.previewLongWait()
                while cover.active && !sent {
                    if let curtain, curtain.bounds.size == scene.coordinateSpace.bounds.size,
                       curtain.rootViewController?.view.frame == curtain.bounds,
                       curtain.rootViewController?.transitionCoordinator == nil {
                        switch scene.interfaceOrientation {
                        case .landscapeLeft: curtain.accessibilityIdentifier = "mac.wait.left"
                        case .landscapeRight: curtain.accessibilityIdentifier = "mac.wait.right"
                        default: break
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                return
            }
            if scenario == "delayed" || scenario == "noDelegate" {
                if scenario == "delayed" {
                    DeckWaitingPreview.onRequest = {
                        DeckWaitingPreview.onRequest = nil
                        precondition(cover.showFailure(deckText("已收到退出请求", "Quit request received"), dismiss: {}))
                    }
                }
                cover.previewLongWait()
                return
            }
            if scenario == "failure" {
                cover.stopped(deckText("正在等待运行环境返回。", "Waiting for the runtime to return."))
                precondition(cover.showFailure(DeckMacLaunch.missingInterface("SampleDisplayInterface"), dismiss: {
                    precondition(original === scene.keyWindow && UIApplication.shared.isIdleTimerDisabled == before)
                }))
                return
            }
            try? await Task.sleep(for: .milliseconds(delay))
            precondition(curtain === scene.keyWindow && cover.active)
            let target = DeckMacSampleView()
            target.topTarget = scenario == "recovery" || scenario == "recoveryKeys"
            target.canQuit = scenario != "noquit"
            target.declineQuit = scenario == "declineQuit"
            let controller = scenario == "edgeBar" ? DeckMacEdgePreview() : UIViewController()
            controller.view = UIView(frame: scene.coordinateSpace.bounds)
            target.frame = controller.view.bounds
            target.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            controller.view.addSubview(target)
            let id: UInt32 = scenario == "xbox" ? 1091500 : 42
            let key = "GLaDiOS.mac.pad.v1.\(id)."
            defaults.removeObject(forKey: "GLaDiOS.pointer.v1.mac.\(id)")
            defaults.removeObject(forKey: "GLaDiOS.racing.v1.mac.\(id)")
            defaults.set(!defaults.bool(forKey: "DeckNoPad"), forKey: key + "visible")
            defaults.set(scenario == "recoveryKeys" ? "keyboard" : "controller", forKey: key + "style")
            defaults.removeObject(forKey: "GLaDiOS.mac.hud.v1.\(id)")
            defaults.set(true, forKey: "iDeck.playBar.folded")
            DeckMacPad.setBar(scenario != "notice" && scenario != "hidden" && scenario != "controller", for: id)
            DeckMacPad.setRoute(scenario == "controller" ? .keyboard : (scenario == "xbox" ? .xbox : .native), for: id)
            DeckMacSession.session = DeckMacSessionInfo(id: id, title: game.title, mode: "1210x834", defaults: .off)
            precondition(DeckPlayerScenes().isEmpty)
            DeckMacSession.deckLaunchScene = scene
            precondition(DeckPlayerScenes().first === scene && DeckPlayerScenes().count == 1)
            _ = DeckMacSession.prepareGamepad(for: id)
            DeckMacSession.firstWindow = { cover.windowPresented() }
            if scenario == "steam" || scenario == "notice" || scenario == "hud" { DeckMacSession.updateService(deckText("未找到运行中的桌面 Steam 客户端。", "The Steam desktop client isn’t running."), clientPrompt: true) }
            DeckMacSession.attach(to: controller, input: target)
            let window = UIWindow(windowScene: scene)
            guest = window
            window.windowLevel = .init(rawValue: UIWindow.Level.normal.rawValue + 0.5)
            window.rootViewController = controller
            window.makeKeyAndVisible()
            target.update()
            precondition(DeckMacSession.openedWindow && scene.keyWindow === window)
            if scenario == "xbox" {
                if defaults.bool(forKey: "DeckRecordRace"), let pad = DeckMacGamepad.guestProfile {
                    target.watchPedals(pad)
                }
                target.returnFromGame = { [weak window] in
                    // No window-close notification precedes the main loop's return.
                    DeckMacSession.gameReturned(in: scene)
                    cover.finish()
                    precondition(window?.isHidden == true && scene.keyWindow === original)
                    precondition(DeckMacGamepad.guestProfile == nil && UIApplication.shared.isIdleTimerDisabled == before)
                }
            }
            if scenario == "controller" {
                let config = GCVirtualController.Configuration()
                config.isHidden = true
                config.elements = [GCInputButtonA, GCInputButtonB, GCInputButtonMenu, GCInputButtonOptions,
                                   GCInputLeftShoulder, GCInputRightShoulder]
                let pad = GCVirtualController(configuration: config)
                virtual = pad
                try? await pad.connect()
                try? await Task.sleep(for: .milliseconds(1300))
                pad.setValue(1, forButtonElement: GCInputButtonOptions)
                pad.setValue(1, forButtonElement: GCInputButtonMenu)
                try? await Task.sleep(for: .milliseconds(250))
                pad.setValue(0, forButtonElement: GCInputButtonMenu)
                pad.setValue(0, forButtonElement: GCInputButtonOptions)
            }
            if scenario == "flow" {
                window.isHidden = true
                precondition(curtain?.isHidden == false)
                window.makeKeyAndVisible()
                precondition(window.isKeyWindow)
            }
        }
    }
}

// Match the full-screen guest. A visible status bar can consume taps
// above the toolbar before they reach this test window.
private final class DeckMacEdgePreview: UIViewController {
    override var prefersStatusBarHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
}

private final class DeckMacSampleView: UIView, DeckInputTarget {
    private let trace = UILabel()
    private var escape = 0, taps = 0, quits = 0, wheel = 0
    var topTarget = false
    var canQuit = true
    var declineQuit = false
    var returnFromGame: (() -> Void)?
    private var brakeSeen = false
    private var overlap = false

    func watchPedals(_ pad: GCExtendedGamepad) {
        pad.valueChangedHandler = { [weak self] pad, _ in
            let brake = Int(pad.leftTrigger.value * 255)
            let gas = Int(pad.rightTrigger.value * 255)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.brakeSeen = self.brakeSeen || brake > 0
                self.overlap = self.overlap || (gas > 0 && brake > 0)
                self.trace.accessibilityValue = "RT \(gas) LT \(brake) brake \(self.brakeSeen) overlap \(self.overlap)"
            }
        }
    }

    func update() {
        if trace.superview == nil {
            backgroundColor = UIColor(red: 0.12, green: 0.20, blue: 0.29, alpha: 1)
            trace.textColor = .white
            trace.numberOfLines = 2
            trace.accessibilityIdentifier = "mac.trace"
            trace.textAlignment = .center
            trace.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
            addSubview(trace)
        }
        trace.text = deckText("离线操作测试", "Offline input test") + "\nEsc \(escape) · Tap \(taps) · Quit \(quits)"
        if wheel != 0 { trace.text?.append(" · Wheel \(wheel)") }
        trace.frame = bounds
        trace.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if topTarget { setNeedsLayout() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Put both XCTest fingers inside the 72-point recovery strip,
        // clear of the system controls above the safe area.
        if topTarget {
            trace.frame = CGRect(x: bounds.midX - 105, y: safeAreaInsets.top + 14, width: 210, height: 44)
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { taps += 1; update() }
    func canRequestQuit() -> Bool { canQuit && window?.isKeyWindow == true }
    func requestQuit() {
        if let returnFromGame { returnFromGame(); return }
        quits += 1
        update()
        // A reply for some other view must never reach this overlay.
        let sender = declineQuit ? self : UIView()
        NotificationCenter.default.post(name: Notification.Name("GLaDiOSMacQuitDeclined"), object: sender)
    }
    func setControllerActive(_ active: Bool) {}
    // Leave this receiver open so the trace catches any clicks leaking
    // through the controller overlay. TouchInput also tests the guest gate.
    func canPoint() -> Bool { window?.isKeyWindow == true }
    func point(at p: CGPoint) {}
    func touchKey(_ code: UInt16, characters: String, pressed: Bool) {
        if pressed && code == 53 { escape += 1; update() }
    }
    func touchModifier(_ usage: UInt32, pressed: Bool) {}
    func touchButton(_ button: UInt32, pressed: Bool) {
        if button == 0 && pressed { taps += 1; update() }
    }
    func scroll(_ delta: CGPoint) { wheel += Int(delta.y); update() }
    func move(_ delta: CGPoint) {}
    func touchInsertText(_ text: String) {}
}
#endif
