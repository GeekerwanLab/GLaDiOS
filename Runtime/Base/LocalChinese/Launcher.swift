// SPDX-License-Identifier: GPL-3.0-only
// BCD 0.1.1023 local launcher, 2026-12-18. Never force quit, never contact Steam.
#if os(iOS)
import UIKit
import Darwin

enum Launcher {
    // One call per process, before the player can start Wine. WineProcessBridge
    // subsequently exports bcd.cfg, then the game's own config with overwrite=1.
    static let start: Bool = {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first,
              let support = try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                        appropriateFor: nil, create: true),
              let cache = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return false }
        let chinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh-Hans") == true
        let available = Bundle.main.url(forResource: "c_936", withExtension: "nls", subdirectory: "nls/extra") != nil
        if chinese && available { setenv("MADEIRA_NLS_EXTRA", "1", 0) }
        // This BCD option matches only a 32-bit Unity Mono DLL. A game's WOW_RWX_PLAIN=0 wins.
        setenv("MADEIRA_WOW_UNITY_PLAIN", "1", 0)
        // Development override is derived anew from the executing device.
        // A missing or failed feature query leaves x86 PAUSE at stock behavior.
        var bcdWFxT: Int32 = 0
        var bcdWidth = MemoryLayout<Int32>.size
        let timedHint = sysctlbyname("hw.optional.arm.FEAT_WFxT", &bcdWFxT, &bcdWidth, nil, 0) == 0 &&
            bcdWidth == MemoryLayout<Int32>.size && bcdWFxT == 1
        setenv("BCD_LOCAL_TIMED_HINT_AVAILABLE", timedHint ? "1" : "0", 1)
        // Local compatibility switches apply on the next cold launch.
        if let enabled = UserDefaults.standard.object(forKey: "BCDLocalTranslationFast") as? Bool, !enabled {
            setenv("MADEIRA_FEX_LOCAL_OFF", "1", 0)
        }
        if let enabled = UserDefaults.standard.object(forKey: "BCDLocalRenderFast") as? Bool, !enabled {
            setenv("MADEIRA_D3D12_STRIDE_BATCH", "0", 0)
            setenv("MADEIRA_D3D12_RENDER_PACK", "0", 0)
            setenv("MADEIRA_D3D12_FENCE_QUEUE", "0", 0)
        }
        let files = LaunchFiles(support: support, documents: docs, boot: Date().timeIntervalSince1970)
        let summary = "edition=1023-local-bk\nzh=\(chinese)\nnlsDefault=\(chinese && available)\nunityDefault=true\n" + WukongCheck.current.summary
        // Probe before our temporary reservation. Release at the end of initial
        // library layout, independent of session or JIT callbacks.
        let hold = EarlySpace.start(support:support, state:WukongCheck.current)
        // Keep UI layout from displacing the future main pool into the lower gap.
        // Both hints may fail without touching an existing mapping.
        let mainHold = EarlySpace.upper(hold.amount != 0)
        if mainHold.amount == 0 { hold.release() }
        let amount = hold.amount
        let stateURL = cache.appendingPathComponent("BCDLauncher.state")
        let initial = summary + "inputMiB=\(hold.requested)\nstagedMiB=\(amount)\nupperHoldMiB=\(mainHold.amount)\n"
        try? Data((initial + "state=starting\n").utf8).write(to:stateURL, options:.atomic)
        DispatchQueue.main.asyncAfter(deadline:.now() + .milliseconds(amount == 0 ? 0 : 1800)) {
            let releasedUpper = mainHold.release()
            let released = hold.release() && releasedUpper
            var extra = "released=\(released)\n"
            if amount != 0 && released {
                let now = WukongCheck.probe()
                extra += "afterLowMiB=\(now.lower)\nafterHighMiB=\(now.upper)\nafterWindowMiB=\(now.held)\n"
            }
            LaunchObserver.shared.install(files, cache:stateURL, summary:initial + extra, chinese:chinese, expansion:hold.requested > 0)
        }
        return hold.requested != 0 && amount == 0
    }()
}

@MainActor private final class LaunchObserver {
    static let shared = LaunchObserver()
    private let io = DispatchQueue(label: "local.bcd.installer", qos: .utility)
    private var source: DispatchSourceFileSystemObject?
    private var files: LaunchFiles!
    private var cache: URL!
    private var summary = ""
    private var chinese = true
    private var expansion = false
    private var notified: Double?
    private var scheduled: Double?
    private var generation = 0
    private var assessedAt: Double?
    private var requestedSize: Int?
    private var effectiveAt: Double?
    private var effectiveSize: Int?
    private var sessionAt: Double?
    private var active: Bool { UIApplication.shared.applicationState == .active }

    func install(_ files: LaunchFiles, cache: URL, summary: String, chinese: Bool, expansion: Bool) {
        self.expansion = expansion
        self.files = files
        self.chinese = chinese
        self.cache = cache
        // Watch marker creation/removal; no repeating timer or continuous log tail while playing.
        let fd = open(files.support.path, O_EVTONLY)
        if fd >= 0 {
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            s.setEventHandler { [weak self] in self?.checkSession() }
            s.setCancelHandler { close(fd) }
            source = s
            s.resume()
        }
        self.summary = summary + "watcher=\(source != nil)\n"
        record("ready")
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(applyWukongMode), name: UIApplication.didBecomeActiveNotification, object: nil)
        applyWukongMode()
        center.addObserver(self, selector: #selector(checkSession), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(pause), name: UIApplication.willResignActiveNotification, object: nil)
        checkSession()
    }
    private func record(_ status: String, requested: Int? = nil) {
        guard let cache else { return }
        let region = requested.map { "codeRequestedMiB=\($0)\n" } ?? ""
        let confirmed = effectiveSize.map { "codeEffectiveMiB=\($0)\n" } ?? ""
        let message = summary + region + confirmed + "state=\(status)\n"
        io.async { try? Data(message.utf8).write(to: cache, options: .atomic) }
    }
    // Only a user preference from Settings. The initial value "keep" never
    // opens a game file. No observers on user files, timers or game callbacks.
    private var lastMode: WukongMode.Choice?
    @objc private func applyWukongMode() {
        guard active, let files else { return }
        let key=WukongMode.key
        let choice=WukongMode.Choice(rawValue:UserDefaults.standard.string(forKey:key) ?? "keep") ?? .keep
        let previous=lastMode
        lastMode=choice
        guard choice != .keep else {return}
        let pass=generation
        io.async {
            let config=WukongMode(documents:files.documents, support:files.support)
            let result=config.apply(choice)
            DispatchQueue.main.async {
                guard self.active, self.generation==pass, self.lastMode==choice else {return}
                if result == .busy && (previous == nil || previous == choice) {return}
                self.showMode(result)
            }
        }
    }
    private func showMode(_ state: WukongMode.Outcome) {
        let hint:String
        switch state {
        case .kept, .unchanged, .missing: return
        case .enabled: hint=tr("《悟空》已启用高帧率模式。若卡顿或闪退，可在系统设置中切回「游戏默认」。",
                                "High frame rate enabled for Wukong. If you see stutter or crashes, choose Game default in Settings.")
        case .restored: hint=tr("《悟空》已恢复游戏默认的显存管理。","Wukong's original memory management has been restored.")
        case .busy: hint=tr("游戏运行中，显存设置未更改。退出游戏后请重新打开 GLaDiOS。","No changes while playing. Reopen GLaDiOS after exiting your game.")
        case .conflict: hint=tr("《悟空》已有自定义配置，未覆盖原文件。","Wukong has a custom configuration. Your file was left untouched.")
        case .failed: hint=tr("无法确认《悟空》的显存设置。请检查可用空间。","Unable to verify Wukong's settings. Check available storage.")
        }
        guard let window=presenter()?.viewIfLoaded?.window else {return}
        let view=UILabel()
        view.text=hint
        view.textColor = .white
        view.numberOfLines=0
        view.textAlignment = .center
        view.backgroundColor=UIColor.black.withAlphaComponent(0.88)
        view.font=UIFont.preferredFont(forTextStyle:.callout)
        view.layer.cornerRadius=12
        view.clipsToBounds=true
        view.isUserInteractionEnabled=false
        view.translatesAutoresizingMaskIntoConstraints=false
        window.addSubview(view)
        let safe=window.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            view.widthAnchor.constraint(equalTo:safe.widthAnchor,multiplier:0.84),
            view.topAnchor.constraint(equalTo:safe.topAnchor,constant:14),
            view.heightAnchor.constraint(greaterThanOrEqualToConstant:66)
        ])
        DispatchQueue.main.asyncAfter(deadline:.now()+5) { [weak view] in view?.removeFromSuperview() }
    }


    @objc private func pause() {
        generation += 1
        scheduled = nil
    }
    @objc private func checkSession() {
        guard active, let files else { return }
        let ticket = generation
        io.async {
            guard let at = files.active() else { return }
            DispatchQueue.main.async {
                guard self.active, self.generation == ticket, self.scheduled != at, self.notified != at else { return }
                self.scheduled = at
                if self.sessionAt != at {
                    self.sessionAt = at
                    self.requestedSize = nil
                    self.effectiveSize = nil
                }
                self.record("session", requested: self.requestedSize)
                for seconds in [2, 6, 12] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds)) {
                        guard self.active, self.generation == ticket, self.scheduled == at, self.assessedAt != at else { return }
                        self.io.async {
                            guard let size = files.wukongRequest(at) else { return }
                            DispatchQueue.main.async {
                                guard self.active, self.generation == ticket, self.scheduled == at, self.assessedAt != at else { return }
                                self.requestedSize = size
                                self.record("session", requested: size)
                                guard self.expansion || LaunchFiles.smallCodeRegion(size) else {
                                    self.assessedAt = at
                                    return
                                }
                                self.reportRequest(size, session: at)
                            }
                        }
                    }
                }
                // A debugger receipt records a request. Wine can still have
                // declined the mapping or allocated only the fallback tail.
                for seconds in [14, 31, 52, 82, 121, 174, 225] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds)) {
                        guard self.active, self.generation == ticket, self.scheduled == at, self.effectiveAt != at else { return }
                        self.io.async {
                            guard let size = files.confirmedCodeMiB(at) else { return }
                            DispatchQueue.main.async {
                                guard self.active, self.generation == ticket, self.scheduled == at, self.effectiveAt != at else { return }
                                self.effectiveAt = at
                                self.effectiveSize = size
                                self.record("session", requested: self.requestedSize)
                                let warned = self.requestedSize.map(LaunchFiles.smallCodeRegion) ?? false
                                if !warned && (size == 0 || LaunchFiles.smallCodeRegion(size)) {
                                    self.reportRequest(size, session: at, confirmed: true)
                                }
                            }
                        }
                    }
                }
                for seconds in [25, 95] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds)) {
                        guard self.active, self.generation == ticket, self.scheduled == at, self.notified != at else { return }
                        self.io.async {
                            guard let issue = files.inspect(at, seconds: seconds) else { return }
                            DispatchQueue.main.async {
                                guard self.active, self.generation == ticket, self.scheduled == at, self.notified != at else { return }
                                self.show(issue)
                            }
                        }
                    }
                }
            }
        }
    }
    // Nonmodal and touch-transparent. Never exits an app or changes a profile.
    private func reportRequest(_ size: Int, session: Double, confirmed: Bool = false) {
        guard let window = presenter()?.viewIfLoaded?.window else { return }
        assessedAt = session
        let label = UILabel()
        let low = size == 0 || LaunchFiles.smallCodeRegion(size)
        if confirmed && size == 0 {
            label.text = tr("《悟空》正在用较小的备用 JIT 代码区，可能严重卡顿。\n建议在进入游戏前重开 GLaDiOS。",
                            "Wukong is using a small fallback JIT cache.\nReopen GLaDiOS before playing to avoid repeated stalls.")
        } else if confirmed && low {
            label.text = tr("《悟空》JIT 代码区实际只有 \(size) MiB。\n若明显卡顿，建议重开 GLaDiOS。",
                            "Wukong has only \(size) MiB of extra JIT space.\nReopen GLaDiOS if you notice repeated stalls.")
        } else if low {
            label.text = tr("《悟空》JIT 代码区申请量仅 \(size) MiB，可能严重卡顿。\n建议在进入游戏前重开 GLaDiOS。",
                            "Wukong requested only \(size) MiB for JIT code.\nReopen GLaDiOS before playing to reduce the risk of stalls.")
        } else {
            let hint = size < 305 ? tr("\n空间偏紧，想争取更大缓存可重开 GLaDiOS。", "\nReopen GLaDiOS to try for a larger cache.") : ""
            label.text = tr("《悟空》本次 JIT 代码区申请 \(size) MiB", "Wukong requested \(size) MiB for JIT code.") + hint
        }
        label.numberOfLines = 0
        label.isUserInteractionEnabled = false
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textAlignment = .center
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.88)
        label.layer.cornerRadius = 12
        label.clipsToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(label)
        let safe = window.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            label.widthAnchor.constraint(equalTo: safe.widthAnchor, multiplier: 0.86),
            label.topAnchor.constraint(equalTo: safe.topAnchor, constant: 10),
            label.heightAnchor.constraint(greaterThanOrEqualToConstant: 70)
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(low ? 10 : 5)) { [weak label] in label?.removeFromSuperview() }
    }
    private func presenter() -> UIViewController? {
        guard active, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              var vc = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return nil }
        while let child = vc.presentedViewController { vc = child }
        guard !(vc is UIAlertController), !vc.isBeingDismissed, vc.viewIfLoaded?.window != nil else { return nil }
        return vc
    }
    private func tr(_ zh: String, _ en: String) -> String { chinese ? zh : en }
    private func show(_ issue: LaunchFiles.Finding) {
        guard let vc = presenter(), let files else { return }
        let text: String
        let dx = tr("本次只需安装 DirectX。命令行报告错误，尚未收到安装开始记录。GLaDiOS 已自带常用 DirectX 组件。",
                    "Only DirectX was scheduled. The command session reported an error before any installer progress. GLaDiOS includes common DirectX libraries.")
        let restart = tr("请从 App 切换器上划关闭 GLaDiOS，重新打开后再启动游戏。", "Swipe GLaDiOS away in the app switcher, reopen it and start the game.")
        switch issue.decision {
        case .waitingForBatch:
            text = tr("超过 90 秒未收到脚本启动记录。如果安装窗口仍有变化，请继续等待。若一直没有进展，可以重开 GLaDiOS，再到这款游戏的 Steam 选项里检查「首次安装组件」。本次未跳过任何组件。",
                      "No batch progress after 90 seconds. Keep waiting if the installer is active. If progress has stopped, reopen GLaDiOS and check One-time installs in this game’s Steam options. Nothing has been skipped.")
        case .waitingForServices:
            text = tr("脚本已启动，仍在准备系统服务。尚未开始安装组件。请先等待，若一直没有进展，可重开 GLaDiOS 再试。",
                      "The script started, but services are still being prepared. No installer has started. Wait for progress or reopen GLaDiOS if it stays here.")
        case .offerDX:
            text = dx + tr("\n\n选择「下次跳过」只影响这款游戏。可在「Steam → 首次安装组件」恢复。\n", "\n\nSkip applies to this game only. Undo in Steam → One-time installs.\n") + restart
        case .retryAlreadyOff:
            text = dx + tr("\n\nGLaDiOS 下次将跳过此项。", "\n\nGLaDiOS will skip it next time. ") + restart
        }
        let alert = UIAlertController(title: tr("首次安装尚无进展", "One-time installs stalled"), message: text, preferredStyle: .alert)
        alert.addAction(.init(title: tr("继续等待", "Keep waiting"), style: .cancel))
        if issue.decision == .offerDX {
            alert.addAction(.init(title: tr("下次跳过", "Skip next time"), style: .default) { _ in
                self.io.async {
                    let saved = files.apply(issue)
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(450)) {
                        guard let host = self.presenter() else { return }
                        let message = saved ? restart : self.tr("安装状态已变化或无法保存，请在游戏选项里确认。", "The state changed or the choice couldn't be saved. Check this game's options.")
                        let done = UIAlertController(title: saved ? self.tr("已设为下次跳过", "Skip saved") : self.tr("请核对设置", "Check settings"), message: message, preferredStyle: .alert)
                        done.addAction(.init(title: self.tr("好", "OK"), style: .default))
                        host.present(done, animated: true)
                    }
                }
            })
        }
        notified = issue.at
        vc.present(alert, animated: true)
    }
}
#endif
