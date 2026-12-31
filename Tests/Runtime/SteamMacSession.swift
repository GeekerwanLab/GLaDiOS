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
struct SteamLibraryFetcher {
    let session: SteamSession
    @MainActor func ownedAppIDs() async throws -> Set<UInt32> { session.licenses }
}
protocol SteamCMSession: AnyObject {}
@MainActor final class SteamSession: SteamCMSession {
    enum State { case authenticated, disconnected }
    enum Service { case localizedStoreItems, getOwnedGames, cloudClientGetAppQuotaUsage }
    var steamID: UInt64 = 17
    var connectionState = State.authenticated
    var deckPlayingBlocked = false, isSuspended = false
    var deckIPCountry = "JP", personaName = "Test"
    var deckLicenseRevision: UInt64 = 1
    weak var deckGame: DeckMacGameClient?
    var licenses = Set<UInt32>()
    var messages = [Data]()
    var answer = Data()
    var duringRequest: (() -> Void)?
    func ensureConnected() async throws {}
    func callServiceMethodWithResult(method: Service, body: Data, timeout: TimeInterval) async throws -> (eresult: Int32, body: Data) {
        if method == .cloudClientGetAppQuotaUsage { return (2, Data()) }
        precondition(method == .getOwnedGames)
        duringRequest?()
        return (1, answer)
    }
    func sendAndWait(eMsg: EMsg, body: Data, responseEMsg: EMsg, timeout: TimeInterval) async throws -> (rawEMsg: UInt32, body: Data) {
        throw SteamError.disconnected
    }
    func sendMessage(eMsg: EMsg, body: Data) async throws {
        precondition(eMsg == .clientGamesPlayed)
        messages.append(body)
    }
}

extension SteamMacCheck {
    @MainActor static func testClientSession() async throws {
        let library = SteamOwnedLibrary.shared
        let prior = library.owned
        defer { library.owned = prior }
        let profile = DeckMacClientProfile.match(1868140, build: 27054572)!
        let app = profile.app
        let info = product(id: app)
        library.owned = SteamOwnedGame(info)
        let fields: SteamValue = .object(["appid": .text(String(app)), "buildid": .text(String(profile.build)),
            "installdir": .text("Test"), "stateflags": .text("4"), "ideckplatform": .text("macos"),
            "lastowner": .text("17"), "installeddepots": .object(["44": .object(["manifest": .text("998")])])])
        let record = DeckMacTrial.Record(fields, appID: app, folder: "Test")!
        let request = DeckMacClientRequest(record)!
        let session = SteamSession(), downloader = DepotDownloader()
        let files = "/test/Test.app/Contents/"
        let executable = files + "MacOS/Test"
        let sdk = files + "PlugIns/steam_api.bundle/Contents/MacOS/libsteam_api.dylib"
        let verified = DeckMacTrial.Verified(executable: executable,
            hashes: [executable: "1", files + "Frameworks/UnityPlayer.dylib": "2",
                     files + "Frameworks/GameAssembly.dylib": "3", sdk: profile.digest],
            imageBytes: 1, supplemental: [sdk], usesPlayerMenu: false, managed: [:], engine: .unity)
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
        try await denied(.region) { _ = try await prepare() }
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
        let current = try await prepare()
        for selector in ["app", "build", "user", "online", "sdk", "sdkDigest", "language", "persona", "ipCountry",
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
