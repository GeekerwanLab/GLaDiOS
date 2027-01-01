// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Host-only transport fixtures. No credentials, guest processes or network.
import Foundation

enum DeckMacEngine { typealias BindClient = @convention(c) (CFTypeRef) -> Bool }
enum EMsg: UInt32 { case clientGetUserStats, clientGetUserStatsResponse, clientGamesPlayed }
enum BCDSteamTitleWire {
    static let batch = 48
    static func request(_ titles: [Int]) -> Data? { nil }
    static func parse(_ reply: Data, owned: Set<Int>, catalog: Bool) throws -> [Int: String] { [:] }
}
struct LogStore {
    static let shared = Self()
    func log(_ text: String) {}
}
extension SteamOwnedLibrary { var deckMacOwner: String? { signedIn ? "library" : nil } }
extension DepotDownloader {
    func depotKey(depotID: UInt32, appID: UInt32, refresh: Bool) async throws -> Data {
        preconditionFailure("No DLC in this fixture")
    }
}
final class SteamLibraryFetcher {
    let session: SteamSession
    var deckRequestedApp: UInt32?
    init(session: SteamSession) { self.session = session }
    @MainActor var deckPackages: Set<UInt32> { deckRequestedApp == 870780 ? [770] : [] }
    @MainActor func ownedAppIDs() async throws -> Set<UInt32> { session.licenses }
}
protocol SteamCMSession: AnyObject {}
@MainActor final class SteamSession: SteamCMSession {
    enum State { case authenticated, disconnected }
    enum Service { case localizedStoreItems, getOwnedGames, cloudClientGetAppQuotaUsage, familyForUser, familyGroup, familyApps }
    var steamID: UInt64 = 17
    var connectionState = State.authenticated
    var deckPlayingBlocked = false, isSuspended = false
    var deckIPCountry = "JP", personaName = "Test"
    var deckLicenseRevision: UInt64 = 1
    weak var deckGame: DeckMacGameClient?
    weak var deckFamily: DeckMacFamily?
    var deckBorrowed = [UInt32: Set<UInt32>]()
    var familyAnswer: ((Service, Data) throws -> (Int32, Data))?
    var playing: ((Data) -> Void)?
    var licenses = Set<UInt32>()
    var messages = [Data]()
    var answer = Data()
    var result: Int32 = 1
    var duringRequest: (() -> Void)?
    func ensureConnected() async throws {}
    func callServiceMethodWithResult(method: Service, body: Data, timeout: TimeInterval) async throws -> (eresult: Int32, body: Data) {
        if method == .cloudClientGetAppQuotaUsage { return (2, Data()) }
        if method != .getOwnedGames, let familyAnswer { return try familyAnswer(method, body) }
        precondition(method == .getOwnedGames)
        duringRequest?()
        return (result, answer)
    }
    func sendAndWait(eMsg: EMsg, body: Data, responseEMsg: EMsg, timeout: TimeInterval) async throws -> (rawEMsg: UInt32, body: Data) {
        throw SteamError.disconnected
    }
    func sendMessage(eMsg: EMsg, body: Data) async throws {
        precondition(eMsg == .clientGamesPlayed)
        messages.append(body)
        playing?(body)
    }
}

extension SteamMacCheck {
    @MainActor static func testClientSession() async throws {
        try await testClientSession(DeckMacClientProfile.match(1868140, build: 27054572)!)
        try await testClientSession(DeckMacClientProfile.match(870780, build: 21225456)!)
    }

    @MainActor private static func testClientSession(_ profile: DeckMacClientProfile) async throws {
        let library = SteamOwnedLibrary.shared
        let prior = library.owned
        defer { library.owned = prior }
        let app = profile.app
        let info = product(id: app)
        library.owned = SteamOwnedGame(info)
        let fields: SteamValue = .object(["appid": .text(String(app)), "buildid": .text(String(profile.build)),
            "installdir": .text("Test"), "stateflags": .text("4"), "ideckplatform": .text("macos"),
            "lastowner": .text("17"), "installeddepots": .object(["44": .object(["manifest": .text("998")])])])
        let record = DeckMacTrial.Record(fields, appID: app, folder: "Test")!
        let request = DeckMacClientRequest(record)!
        let session = SteamSession(), downloader = DepotDownloader()
        let verified: DeckMacTrial.Verified
        if app == 870780 {
            let folder = "/test/Game.app/Contents/MacOS/"
            let exe = folder + "Game", platform = folder + "platform.dylib", sdk = folder + "libsteam_api.dylib"
            let hashes = [
                exe: "e7b87774ca8cdf307777813b13a07385a2b35d3651ae32c4fa3188b8ff596459",
                platform: "7df6736ffc4a272c05608270fb74c50f34bada8018ac78322d6857174e4ef1da",
                sdk: "380eb50c2d0fabc5c7e448e89c34c029263769fd04f61136da30e4eae7c9f8d1"
            ]
            func native(_ files: [String: String]) -> DeckMacTrial.Verified {
                .init(executable: exe, hashes: files, imageBytes: 1, supplemental: [],
                      usesPlayerMenu: false, managed: [:], engine: .generic)
            }
            verified = native(hashes)
            precondition(DeckMacClientProfile.match(app, build: profile.build + 1) == nil)
            precondition((try? profile.image(verified)) == sdk)
            for path in hashes.keys {
                var changed = hashes
                changed[path] = "other"
                precondition((try? profile.image(native(changed))) == nil)
                changed.removeValue(forKey: path)
                precondition((try? profile.image(native(changed))) == nil)
            }
            var duplicate = hashes
            duplicate["/other/libsteam_api.dylib"] = profile.digest
            precondition((try? profile.image(native(duplicate))) == nil)
        } else {
            let files = "/test/Test.app/Contents/"
            let executable = files + "MacOS/Test"
            let sdk = files + "PlugIns/steam_api.bundle/Contents/MacOS/libsteam_api.dylib"
            verified = .init(executable: executable,
                hashes: [executable: "1", files + "Frameworks/UnityPlayer.dylib": "2",
                         files + "Frameworks/GameAssembly.dylib": "3", sdk: profile.digest],
                imageBytes: 1, supplemental: [sdk], usesPlayerMenu: false, managed: [:], engine: .unity)
        }
        let content = DeckMacDLC(info, mounted: record.depots, language: "english")
        func prepare() async throws -> DeckMacGameClient {
            try await request.prepare(verified, content: content, owner: "library")
        }
        func denied(_ reason: DeckMacTrial.Failure, _ attempt: () async throws -> Void) async throws {
            do { try await attempt(); preconditionFailure("Unexpected client authorization") }
            catch let actual as DeckMacTrial.Failure { precondition(actual == reason) }
            precondition(session.deckGame == nil && session.messages.isEmpty)
        }
        try await denied(.session) { _ = try await prepare() }
        request.confirmed(app: app, depot: 45, session: session, downloader: downloader)
        try await denied(.license) { try request.checkDepots(record.depots.keys) }
        request.confirmed(app: app, depot: 44, session: session, downloader: downloader)
        try request.checkDepots(record.depots.keys)
        try await denied(.license) { _ = try await prepare() }
        session.licenses = [app]
        session.deckIPCountry = ""
        if app == 1868140 { try await denied(.region) { _ = try await prepare() } }
        precondition(DeckMacTrial.Failure.region.localizedDescription.contains(deckText("分级", "age rating")))
        precondition(DeckMacTrial.Failure.playingElsewhere.localizedDescription.contains(deckText("其他设备", "another device")))
        precondition(DeckMacTrial.Failure.owner.localizedDescription.contains(deckText("安装记录", "installation")))
        session.deckIPCountry = "JP"
        session.deckPlayingBlocked = true
        try await denied(.playingElsewhere) { _ = try await prepare() }
        session.deckPlayingBlocked = false
        let game = try await prepare()
        let never: DeckMacEngine.BindClient = { _ in preconditionFailure("Bound an invalid session") }
        try await denied(.license) { try await game.start(never) {} }
        var ownership = ProtobufEncoder(), owned = ProtobufEncoder()
        ownership.writeUInt32(fieldNumber: 1, value: 1)
        owned.writeUInt32(fieldNumber: 1, value: app)
        ownership.writeBytes(fieldNumber: 2, value: owned.data)
        session.answer = ownership.data
        session.duringRequest = { [weak session] in session?.steamID = 18 }
        try await denied(.session) { try await game.start(never) {} }
        session.steamID = 17
        session.duringRequest = { [weak session] in session?.deckLicenseRevision += 1 }
        try await denied(.session) { try await game.start(never) {} }
        session.duringRequest = nil
        if app == 870780 { try await testFamily(session, profile: profile, prepare: prepare) }
        let current = try await prepare()
        for selector in ["app", "build", "user", "licenseOwner", "online", "sdk", "sdkDigest", "language", "persona", "ipCountry",
                         "installed", "subscribed", "storeIDs", "storeNames", "saves", "requestStats", "pollStats", "stat:kind:"] {
            precondition(current.responds(to: NSSelectorFromString(selector)))
        }
        try await denied(.changed) { try await current.start(never) { throw DeckMacTrial.Failure.changed } }
        precondition(!current.online && !current.requestStats())
        try await current.start({ _ in true }) {}
        precondition(current.online && session.deckGame === current)
        try await current.play()
        precondition(session.messages == [profile.playing])
        current.revoke()
        precondition(!current.online && !current.requestStats() && current.pollStats() == 0)
        current.finish()
        precondition(session.deckGame == nil)
        print("Steam Mac: ownership, account switch, license change, cancellation, local session and revocation passed")
    }
}
