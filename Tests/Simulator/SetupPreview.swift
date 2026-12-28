// SPDX-License-Identifier: GPL-3.0-only
#if IDECK_PREVIEW
import SwiftUI

// Only the simulator gets these inert services. The wizard, layout, steps,
// alert labels and method selection views are the actual application sources.
// No network access, file import, settings, permissions or device pairing.
@MainActor final class OnboardingModel: ObservableObject {
    static let shared = OnboardingModel()
    static let debuggable = !UserDefaults.standard.bool(forKey: "DeckNotDebuggable")
    let since = UserDefaults.standard.integer(forKey: "DeckSetupSince")
    let steps = OnboardingRules.Step.allCases
    @Published var step = OnboardingRules.Step(rawValue: UserDefaults.standard.string(forKey: "DeckSetupPage") ?? "") ?? .welcome
    func next() { step = OnboardingRules.next(after: step, in: steps) ?? .done }
    func skip() { step = .done }
    func finish() {}
}

enum SigningStatus { static let notDebuggableMessage = deckText("当前签名不支持开启 JIT。", "This signature doesn’t support JIT.") }
enum LocalDevVPN {
    static let isInstalled = false
    static let redownloadHelp = URL(string: "about:blank")!
}
enum JITShortcutFile {
    static let supported = true
    static let url: URL? = nil
    static let iCloudLink = URL(string: "about:blank")!
}
enum LogStore {
    struct Sink { func log(_ text: String) {} }
    static let shared = Sink()
}
enum BCDJITLive { static func pairingRun() -> BCDJITPairingRun { .idle } }
struct BCDSteamSignInSheet: View { var body: some View { EmptyView() } }

@MainActor final class JITCoordinator: ObservableObject {
    static let shared = JITCoordinator()
    enum Method { case automatic, builtIn, stikDebug }
    enum Source { case onDevice, imported }
    @Published var method = Method.automatic
    let pairingSource: Source = UserDefaults.standard.string(forKey: "DeckSetupPath") == "pairing-file" ? .imported : .onDevice
    let pairingImported = UserDefaults.standard.bool(forKey: "DeckPaired")
    let error: String? = nil
    func importPairingFile(_ url: URL) {}
    func refreshPairingStatus() {}
}

@MainActor final class OnDevicePairing: ObservableObject {
    static let shared = OnDevicePairing()
    static let hostName = "GLaDiOS", isSupported = true
    let phase = BCDJITPairingRun.idle
    let isShowingPin = false, active = false
    func start() {}
    func cancel() {}
}
@MainActor final class JITNetworkShortcut: ObservableObject {
    static let shared = JITNetworkShortcut()
    @Published var enabled = false
}
@MainActor final class SteamSignInModel: ObservableObject {
    static let shared = SteamSignInModel()
    let accountName: String? = nil
    func refresh() {}
    func signOut() {}
}
@MainActor final class MadeiraDockModel: ObservableObject {
    static let shared = MadeiraDockModel()
    let clientInstalled = false, preparing = false
    let error: String? = nil
    let progress = ""
    func refresh() {}
    func prepareClient() {}
}
@MainActor final class WineMonoModel: ObservableObject {
    static let shared = WineMonoModel()
    enum Phase { case idle, downloading(Double), installing(Double) }
    let installed = false, phase = Phase.idle
    let status = ""
    let error: String? = nil
    func install() {}
}
@MainActor final class VCRuntime: ObservableObject {
    static let shared = VCRuntime()
    enum Phase { case idle, downloading(Int, Int), installing(Double) }
    let isAvailable = false, isBusy = false, status = Phase.idle
    let sourceDescription = ""
    let lastError: String? = nil
    func install() {}
    func cancel() {}
}
#endif
