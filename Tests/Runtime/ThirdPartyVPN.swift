// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import os

// Exercise the real DeckJITNetwork without a device, network or URL handler.
struct DeckTunnel {
    static let available = false
    let link = DeckVPNPlan.Link.disconnected
    let manager: Int? = nil
    func load() async throws { fatalError("Loaded the built-in VPN") }
    func prepare() async throws { fatalError("Installed a VPN") }
    func connect() async throws { fatalError("Connected a VPN") }
    func disconnect() async throws { fatalError("Disconnected a VPN") }
}
struct UIApplication {
    static let shared = Self()
    enum State { case active }
    let applicationState = State.active
    func open(_ url: URL) async -> Bool { fatalError("Opened another app") }
}
@MainActor final class WireGuardLoopback {
    static let shared = WireGuardLoopback()
    var enabled = false
    func ensure() -> Bool { fatalError("Started WireGuard") }
}
struct JITCoordinator {
    enum Method { case builtIn }
    static let shared = Self()
    let busy = false
    let resolvedMethod = Method.builtIn
}
enum LocalDevVPN { static let isInstalled = true }
enum JITPairingFileStore { static let isImported = true }
enum StikJITHelper { static let ready = false }
struct JITNetworkShortcut {
    static let shared = Self()
    var cellularOnly: Bool { fatalError("Entered the automatic VPN flow") }
}
struct LogStore {
    static let shared = Self()
    func log(_ text: String) {}
}

private struct Fixture {
    var address = "198.18.0.1"
    var reflected = true
    var available = true
    var calls: [String] = []
}
private let fixture = OSAllocatedUnfairLock(initialState: Fixture())

enum LoopbackProbe {
    struct Route {
        let interface = "utun9"
        let isVPN = true
        let address: String
    }
    struct Result { let reachable: Bool }
    static func route() -> Route? { fixture.withLock { Route(address: $0.address) } }
    static func check(timeout: Double, completion: (Result) -> Void) { fatalError("Used the default probe") }
}
enum DeckLoopbackProof {
    static func verify(localAddress: String, timeout: Double) -> Bool {
        fixture.withLock {
            precondition($0.address == localAddress)
            $0.calls.append("reflect")
            return $0.reflected
        }
    }
    static func serviceAvailable(localAddress: String, timeout: Double) -> Bool {
        fixture.withLock {
            precondition($0.address == localAddress)
            $0.calls.append("service")
            return $0.available
        }
    }
}

@main @MainActor enum ThirdPartyVPN {
    static func main() async {
        let env = ProcessInfo.processInfo.environment
        precondition(env["CFFIXED_USER_HOME"] != nil && env["HOME"] == env["CFFIXED_USER_HOME"])
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { fatalError("VPN transaction timed out") }
        let defaults = UserDefaults.standard
        let normal = "iDeck.JIT.automatic.v1", pending = "iDeck.JIT.external.deadline"
        defaults.set(true, forKey: normal)
        defaults.set(true, forKey: DeckVPNPlan.automaticKey)
        let link = DeckJITNetwork.shared
        link.refresh()
        precondition(!link.thirdParty && link.automatic && link.conflict)
        WireGuardLoopback.shared.enabled = true
        link.setThirdParty(true)
        precondition(!link.thirdParty && link.usesWireGuard)
        WireGuardLoopback.shared.enabled = false
        link.setThirdParty(true)
        precondition(link.thirdParty && !link.automatic && link.managesPlay && !link.conflict && !link.connected)
        precondition(defaults.bool(forKey: DeckVPNPlan.thirdPartyKey))

        // Stale recovery and controls must not touch the user's tunnel.
        let deadline = Date().timeIntervalSince1970 + 120
        defaults.set(deadline, forKey: pending)
        DeckJITNetwork.bootIfNeeded()
        link.install()
        link.manual(true)
        link.manual(false)
        link.setAutomatic(false)
        precondition(!link.busy && defaults.bool(forKey: normal))
        link.testThirdParty()
        while link.busy { await Task.yield() }
        precondition(link.connected && link.notice == nil)
        link.changed()
        precondition(!link.connected)

        // Cancel before the scheduled task gets a turn. Switching back must
        // never let that task open or manage the regular VPN.
        await withCheckedContinuation { result in
            link.prepare(.play, then: { fatalError("Canceled launch continued") },
                         stopped: { _ in result.resume() })
            link.finish(reason: "launch.canceled")
            link.setThirdParty(false)
        }
        precondition(!link.busy && !link.thirdParty)
        link.setThirdParty(true)

        func prepare(_ purpose: DeckJITNetwork.Purpose, reflected: Bool = true, available: Bool = true) async {
            fixture.withLock { $0 = Fixture(reflected: reflected, available: available) }
            let ready = await withCheckedContinuation { result in
                link.prepare(purpose, then: { result.resume(returning: true) },
                             stopped: { _ in result.resume(returning: false) })
                link.setThirdParty(false)
                precondition(link.thirdParty && link.phase == .testing)
            }
            precondition(fixture.withLock { $0.calls } == (reflected ? ["reflect", "service"] : ["reflect"]))
            precondition(ready == (reflected && available))
            precondition(link.connected == ready && (link.notice == nil) == ready)
            precondition(link.phase == (ready ? .attaching : .idle))
        }

        await prepare(.check, reflected: false)
        await prepare(.check)
        link.finish(reason: "check.finished")
        precondition(!link.busy && link.connected)
        // A prior successful check does not authorize a subsequent JIT request.
        await prepare(.manual, available: false)
        await prepare(.play)
        link.attached(forPlay: true)
        precondition(link.phase == .mapping)
        let detached = await Task.detached { DeckJITNetwork.afterDetach() }.value
        precondition(detached && !link.busy && link.connected)
        await prepare(.manual)
        link.attached(forPlay: false)
        precondition(!link.busy && link.connected)

        // Switching back after a manual attach cannot transfer tunnel ownership.
        fixture.withLock { $0.address = DeckLoopback.host }
        link.setThirdParty(false)
        link.adoptIfNeeded()
        precondition(!link.busy && !link.thirdParty && link.automatic)
        precondition(!defaults.bool(forKey: DeckVPNPlan.thirdPartyKey))
        precondition(defaults.bool(forKey: DeckVPNPlan.automaticKey) && defaults.double(forKey: pending) == deadline)
        print("Third-party loopback validation, JIT handoff and VPN ownership passed")
    }
}
