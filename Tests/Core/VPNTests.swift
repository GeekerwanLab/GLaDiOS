import XCTest
@testable import DeckCore

final class VPNTests: XCTestCase {
    func testWireGuardShortcutsFollowExistingNames() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Both earlier generations already have named Chinese shortcuts.
        defaults.set(false, forKey: "GLaDiOS.JIT.wireguard.automatic.v1")
        for brand in ["GLaDiOS", "iDeck"] {
            if brand == "iDeck" { defaults.set(false, forKey: "iDeck.JIT.wireguard.automatic.v1") }
            let guide = DeckVPNPlan.shortcutGuide(defaults)
            XCTAssertFalse(guide.contains("iDeck"))
            XCTAssertFalse(DeckVPNPlan.shortcutPair(defaults).contains("iDeck"))
            XCTAssertTrue(guide.contains(brand == "iDeck" ? (DeckLanguage.isChinese ? "保留原名称" : "original names") : "GLaDiOS 连接"))
            for (action, suffix) in [(DeckVPNPlan.Action.connect, "连接"), (.disconnect, "断开")] {
                let url = action.shortcutURL(defaults)
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(items?.first { $0.name == "name" }?.value, brand + " " + suffix)
                XCTAssertEqual(items?.first { $0.name == "x-success" }?.value, "ideckjitreturn://done")
            }
        }
    }
    func testNewShortcutNamesStayFixedAcrossInterfaceSwitches() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        DeckVPNPlan.rememberShortcutLanguage(defaults, current: .english)
        defaults.set(true, forKey: DeckVPNPlan.automaticKey)
        DeckVPNPlan.rememberShortcutLanguage(defaults, current: .chinese)
        XCTAssertEqual(DeckVPNPlan.shortcutLanguage(defaults, current: .chinese), .english)
        for (action, name) in [(DeckVPNPlan.Action.connect,"GLaDiOS Connect"),(.disconnect,"GLaDiOS Disconnect")] {
            XCTAssertTrue(DeckVPNPlan.shortcutGuide(defaults).contains(name))
            let items = URLComponents(url: action.shortcutURL(defaults), resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(items?.first { $0.name == "name" }?.value, name)
        }
    }

    func testLoopbackEndpointConstants() {
        XCTAssertEqual(DeckLoopback.host, "10.7.1.1")
        XCTAssertEqual(DeckLoopback.peer, "10.7.0.1")
        XCTAssertEqual(DeckLoopback.mask, "255.255.255.255")
        XCTAssertEqual(DeckLoopback.lifetime, 120)
    }
    func testPolicy() {
        typealias P = DeckVPNPlan
        for value in 0..<64 {
            func bit(_ i:Int) -> Bool { value & (1 << i) != 0 }
            XCTAssertEqual(P.managesPlay(enabled:bit(0),installed:bit(1),builtIn:bit(2),paired:bit(3),
                wireGuard:bit(4),inContainer:bit(5)), value == 15)
        }
        XCTAssertEqual(P.Route.classify(isVPN:false,address:"10.7.1.1",identified:true), .direct)
        XCTAssertEqual(P.Route.classify(isVPN:true,address:"10.7.1.1",identified:true), .local)
        XCTAssertEqual(P.Route.classify(isVPN:true,address:"10.7.2.2",identified:true), .otherVPN)
        XCTAssertEqual(P.Route.classify(isVPN:true,address:"10.7.1.1",identified:false), .unknown)
    }
    func testNativeOwnershipGate() {
        typealias P = DeckVPNPlan
        for route in [P.Route.local,.otherVPN] {
            XCTAssertEqual(P.nativeStep(link:.disconnected,route:route,requested:false,reachable:true),.conflict)
        }
        XCTAssertEqual(P.nativeStep(link:.disconnected,route:.direct,requested:false,reachable:false),.start)
        XCTAssertEqual(P.nativeStep(link:.connecting,route:.local,requested:true,reachable:true),.wait)
        XCTAssertEqual(P.nativeStep(link:.connected,route:.local,requested:true,reachable:false),.wait)
        XCTAssertEqual(P.nativeStep(link:.connected,route:.local,requested:true,reachable:true),.ready)
        XCTAssertEqual(P.nativeStep(link:.disconnected,route:.direct,requested:true,reachable:false),.ended)
    }
    func testThirdPartyRequiresReflectionAndDeviceService() throws {
        typealias Route = DeckVPNPlan.ReflectedRoute
        let vpn = try XCTUnwrap(Route(interface:"utun9", address:"198.18.0.2", isVPN:true))
        XCTAssertNil(Route(interface:"en0", address:"10.7.1.1", isVPN:false))
        XCTAssertNil(Route(interface:"?", address:"10.7.1.1", isVPN:true))
        XCTAssertNil(Route(interface:"utun9", address:DeckLoopback.peer, isVPN:true))
        XCTAssertThrowsError(try Route.verify(current:{nil}, reflect:{ _ in XCTFail(); return true },
                                               service:{ _ in XCTFail(); return true })) {
            XCTAssertEqual($0 as? Route.Failure, .missingVPN)
        }
        XCTAssertThrowsError(try Route.verify(current:{vpn}, reflect:{ _ in false },
                                               service:{ _ in XCTFail(); return true })) {
            XCTAssertEqual($0 as? Route.Failure, .noReflection)
        }
        XCTAssertThrowsError(try Route.verify(current:{vpn}, reflect:{ _ in true }, service:{ _ in false })) {
            XCTAssertEqual($0 as? Route.Failure, .noService)
        }
        let verified = try Route.verify(current:{vpn}, reflect:{ $0 == vpn.address }, service:{ $0 == vpn })
        XCTAssertEqual(verified, vpn)
        // Success in this mode does not grant the standard flow disconnect rights.
        XCTAssertEqual(DeckVPNPlan.Route.classify(isVPN:true, address:verified.address, identified:true), .otherVPN)
    }
    func testThirdPartyRejectsRouteChangesDuringEitherCheck() throws {
        typealias Route = DeckVPNPlan.ReflectedRoute
        let vpn = try XCTUnwrap(Route(interface:"utun5", address:"198.18.0.2", isVPN:true))
        for replacement in [nil, Route(interface:"utun6", address:vpn.address, isVPN:true),
                            Route(interface:vpn.interface, address:"198.18.0.3", isVPN:true)] {
            var current: Route? = vpn
            XCTAssertThrowsError(try Route.verify(current:{current}, reflect:{ _ in current = replacement; return true },
                                                   service:{ _ in XCTFail(); return true })) {
                XCTAssertEqual($0 as? Route.Failure, .changed)
            }
            current = vpn
            XCTAssertThrowsError(try Route.verify(current:{current}, reflect:{ _ in true },
                                                   service:{ _ in current = replacement; return true })) {
                XCTAssertEqual($0 as? Route.Failure, .changed)
            }
        }
    }
    func testURLCannotActAsProof() throws {
        let url = try XCTUnwrap(URL(string:"ideckjitreturn://"))
        XCTAssertTrue(DeckVPNPlan.isReturn(url))
        XCTAssertFalse(DeckVPNPlan.isReturn(try XCTUnwrap(URL(string:"ideckjitreturn://play?exe=ignored"))))
        XCTAssertEqual(DeckVPNPlan.Action.disconnect.url.absoluteString,"localdevvpn://disable?scheme=ideckjitreturn")
        var x = DeckVPNPlan.Exchange(.connect,now:0)
        XCTAssertEqual(x.next(now:0,active:true,returned:false,route:.direct,reachable:false),.open)
        XCTAssertEqual(x.next(now:0.5,active:false,returned:true,route:.local,reachable:true),.wait)
        XCTAssertEqual(x.next(now:1,active:true,returned:false,route:.local,reachable:true),.wait)
        XCTAssertEqual(x.next(now:1.1,active:true,returned:true,route:.direct,reachable:false),.wait)
        XCTAssertEqual(x.next(now:1.2,active:true,returned:true,route:.local,reachable:false),.wait)
        XCTAssertEqual(x.next(now:1.3,active:true,returned:true,route:.local,reachable:true),.verified)
        XCTAssertEqual(x.requests,1)
    }

    func testExternalStopRetriesOnceAndChecksStability() {
        var x = DeckVPNPlan.Exchange(.disconnect,now:0)
        func step(_ at:Double, _ path:DeckVPNPlan.Route, returned:Bool=true) -> DeckVPNPlan.Decision {
            x.next(now:at,active:true,returned:returned,route:path,reachable:false)
        }
        XCTAssertEqual(step(0,.local,returned:false),.open)
        XCTAssertEqual(step(1,.local),.wait)
        XCTAssertEqual(step(2.3,.local),.open)
        XCTAssertEqual(step(3.4,.local),.wait)
        XCTAssertEqual(step(5.1,.local),.wait)
        XCTAssertEqual(step(5.3,.direct),.wait)
        XCTAssertEqual(step(5.4,.unknown),.wait)
        XCTAssertEqual(step(5.6,.direct),.wait)
        XCTAssertEqual(step(5.9,.direct),.verified)
        XCTAssertEqual(x.requests,2)
    }
    func testForeignVPNAndTimeout() {
        for action in [DeckVPNPlan.Action.connect,.disconnect] {
            var x = DeckVPNPlan.Exchange(action,now:10)
            XCTAssertEqual(x.next(now:11,active:true,returned:true,route:.otherVPN,reachable:true),.conflict)
            XCTAssertEqual(x.requests,0)
            XCTAssertEqual(x.next(now:25,active:false,returned:false,route:.direct,reachable:false),.timedOut)
        }
    }
}

final class DeckJITPromptTests: XCTestCase {
    func testThirdPartyUsesVerificationInsteadOfConnectOrDisconnect() {
        func choice(paired:Bool = true, busy:Bool = false) -> DeckJITPrompt {
            .action(builtIn:true, paired:paired, busy:busy, connected:false,
                    automatic:true, available:true, conflict:true, manualProvider:false, thirdParty:true)
        }
        XCTAssertEqual(choice(), .enable)
        XCTAssertEqual(choice(paired:false), .pair)
        XCTAssertEqual(choice(busy:true), .busy)
    }
    func testManualEntryAndSetupActions() {
        func choice(_ builtIn:Bool=true,paired:Bool=true,busy:Bool=false,connected:Bool=false,
                    automatic:Bool=true,available:Bool=true,conflict:Bool=false,manual:Bool=false) -> DeckJITPrompt {
            .action(builtIn:builtIn,paired:paired,busy:busy,connected:connected,
                    automatic:automatic,available:available,conflict:conflict,manualProvider:manual)
        }
        XCTAssertEqual(choice(),.connectAutomatically)
        XCTAssertEqual(choice(automatic:false),.connectOnce)
        XCTAssertEqual(choice(paired:false),.pair)
        XCTAssertEqual(choice(busy:true),.busy)
        XCTAssertEqual(choice(connected:true),.enable)
        XCTAssertEqual(choice(connected:true,automatic:false),.enable)
        XCTAssertEqual(choice(available:false),.needsVPN)
        XCTAssertEqual(choice(conflict:true),.occupied)
        XCTAssertEqual(choice(automatic:false,manual:true),.needsVPN)
        XCTAssertEqual(choice(false,paired:false),.enable)
    }
}
