// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW
import Foundation

/// Single-player, verified game and SDK combinations. A matching app manifest is
/// never evidence of ownership. Select only the ABI and the SDK image here.
struct DeckMacClientProfile: Equatable, Sendable {
    let app: UInt32
    let build: UInt32
    let digest: String

    static func match(_ app: UInt32, build: UInt32) -> Self? {
        let digest: String
        switch (app, build) {
        case (870780, 21225456): digest = "380eb50c2d0fabc5c7e448e89c34c029263769fd04f61136da30e4eae7c9f8d1"
        case (1868140, 27054572): digest = "0951625fc6b6679e2f7acde7d6b0e9ada36fccec478bb6f00a0598e4726e588d"
        case (3117820, 25901963): digest = "13d6664465affc4f9a538455b6fb71ba2239dc6b2e2f7e28461860894111b8cc"
        default: return nil
        }
        return Self(app: app, build: build, digest: digest)
    }

    func image(_ verified: DeckMacTrial.Verified) throws -> String {
        let program = verified.executable
        let contents = URL(fileURLWithPath: program).deletingLastPathComponent().deletingLastPathComponent().path
        if app == 870780 {
            // Northlight calls the SDK through a linked platform library.
            // Both are dependencies of the executable in the verified depot.
            let sdk = contents + "/MacOS/libsteam_api.dylib"
            guard contents.hasSuffix("/Game.app/Contents"), program == contents + "/MacOS/Game",
                  verified.managed.isEmpty,
                  verified.hashes[program] == "e7b87774ca8cdf307777813b13a07385a2b35d3651ae32c4fa3188b8ff596459",
                  verified.hashes[contents + "/MacOS/platform.dylib"] == "7df6736ffc4a272c05608270fb74c50f34bada8018ac78322d6857174e4ef1da",
                  verified.hashes[sdk] == digest,
                  verified.hashes.keys.filter({ $0.hasSuffix("/libsteam_api.dylib") }).count == 1
            else { throw DeckMacTrial.Failure.dependencies }
            return sdk
        }
        let sdk = contents + "/PlugIns/steam_api.bundle/Contents/MacOS/libsteam_api.dylib"
        guard contents.hasSuffix(".app/Contents"), program.hasPrefix(contents + "/MacOS/"),
              verified.hashes[program] != nil, verified.managed.isEmpty,
              verified.hashes[contents + "/Frameworks/UnityPlayer.dylib"] != nil,
              verified.hashes[contents + "/Frameworks/GameAssembly.dylib"] != nil,
              verified.supplemental.contains(sdk), verified.hashes[sdk] == digest,
              verified.hashes.keys.filter({ $0.hasSuffix("/libsteam_api.dylib") }).count == 1
        else { throw DeckMacTrial.Failure.dependencies }
        return sdk
    }

    // Player.GetOwnedGames is sent over the current authenticated CM socket
    // after JIT. No free games, family-library flag or offline cache.
    func request(owner: UInt64) -> Data {
        var query = ProtobufEncoder()
        query.writeUInt64(fieldNumber: 1, value: owner)
        query.writeUInt32(fieldNumber: 4, value: app)
        query.writeInt32Always(fieldNumber: 6, value: 0)
        return query.data
    }

    func confirms(_ body: Data) throws -> Bool {
        guard (1...65536).contains(body.count) else { return false }
        var response = ProtobufDecoder(body), found = false, count: UInt64?
        while let field = try response.readTag() {
            switch (field.fieldNumber, field.wireType) {
            case (1, .varint):
                guard count == nil else { return false }
                count = try response.readVarint()
            case (2, .lengthDelimited):
                guard !found else { return false }
                var game = ProtobufDecoder(try response.readBytes())
                while let tag = try game.readTag() {
                    if tag.fieldNumber == 1 {
                        guard !found, tag.wireType == .varint,
                              try game.readVarint() == UInt64(app) else { return false }
                        found = true
                    } else { try game.skip(wireType: tag.wireType) }
                }
                guard found else { return false }
            default:
                guard field.fieldNumber > 2 else { return false }
                try response.skip(wireType: field.wireType)
            }
        }
        return found && count == 1
    }

    // Publish the app that is about to enter its program. Never ask
    // Steam to disconnect another player using this account.
    var playing: Data { playing(borrowedFrom: nil) }

    func playing(borrowedFrom owner: UInt64?) -> Data {
        var game = ProtobufEncoder(), request = ProtobufEncoder()
        game.writeFixed64(fieldNumber: 2, value: UInt64(app))
        if let owner { game.writeUInt32(fieldNumber: 12, value: UInt32(truncatingIfNeeded: owner)) }
        game.writeUInt32(fieldNumber: 26, value: build)
        request.writeBytes(fieldNumber: 1, value: game.data)
        return request.data
    }

    // Steam supplies the current IP country in ClientLogonResponse and
    // ClientAccountInfo. Never infer it from the store, locale or language.
    static func ipCountry(_ body: Data, login: Bool) throws -> String? {
        guard body.count <= 65536 else { return nil }
        var info = ProtobufDecoder(body), country: String?
        while let tag = try info.readTag() {
            guard tag.fieldNumber == (login ? 21 : 2) else {
                try info.skip(wireType: tag.wireType)
                continue
            }
            guard country == nil, tag.wireType == .lengthDelimited else { return nil }
            let value = try info.readString()
            guard value.utf8.count == 2,
                  value.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) })
            else { return nil }
            country = value.uppercased()
        }
        return country
    }

    static func displayName(_ body: Data) throws -> String {
        guard body.count <= 8192 else { return "" }
        var info = ProtobufDecoder(body)
        while let tag = try info.readTag() {
            if tag.fieldNumber == 1 && tag.wireType == .lengthDelimited {
                let name = try info.readString()
                return name.utf8.count <= 255 && !name.utf8.contains(0) ? name : ""
            }
            try info.skip(wireType: tag.wireType)
        }
        return ""
    }

    static func blocked(_ body: Data) throws -> Bool {
        var state = ProtobufDecoder(body), blocked: UInt64?
        while let tag = try state.readTag() {
            if tag.fieldNumber == 2 {
                guard blocked == nil, tag.wireType == .varint else { return true }
                blocked = try state.readVarint()
            } else { try state.skip(wireType: tag.wireType) }
        }
        return (blocked ?? 0) != 0
    }
}

/// Steam publishes integer/float stat IDs and a per-game KeyValues schema.
/// Bind names only to the matching read-only response. An unknown stat is
/// unavailable. A new player can have a full schema but no personal rows.
struct DeckMacStats: Sendable {
    var integers = [String: Int32]()
    var floats = [String: Float]()
    var achievements = [String: Bool]()

    static func request(app: UInt32, owner: UInt64) -> Data {
        var request = ProtobufEncoder()
        request.writeFixed64(fieldNumber: 1, value: UInt64(app))
        request.writeInt32Always(fieldNumber: 3, value: -1)
        request.writeFixed64(fieldNumber: 4, value: owner)
        return request.data
    }

    static func read(_ body: Data, app: UInt32) throws -> Self? {
        guard !body.isEmpty, body.count <= 4 << 20 else { return nil }
        var response = ProtobufDecoder(body), game: UInt64?, code: UInt64?, schema: Data?
        var values = [UInt32: UInt32]()
        var checksum: UInt32?
        var hasRecords = false
        while let field = try response.readTag() {
            switch (field.fieldNumber, field.wireType) {
            case (1, .fixed64):
                guard game == nil else { return nil }
                game = try response.readFixed64()
            case (2, .varint):
                guard code == nil else { return nil }
                code = try response.readVarint()
            case (3, .varint):
                guard checksum == nil, let crc = UInt32(exactly: try response.readVarint()) else { return nil }
                checksum = crc
            case (4, .lengthDelimited):
                guard schema == nil else { return nil }
                schema = try response.readBytes()
            case (5, .lengthDelimited):
                hasRecords = true
                guard values.count < 8192 else { return nil }
                var stat = ProtobufDecoder(try response.readBytes()), id: UInt32?, value: UInt32?
                while let key = try stat.readTag() {
                    switch (key.fieldNumber, key.wireType) {
                    case (1, .varint):
                        guard id == nil, let number = UInt32(exactly: try stat.readVarint()) else { return nil }
                        id = number
                    case (2, .varint):
                        guard value == nil, let number = UInt32(exactly: try stat.readVarint()) else { return nil }
                        value = number
                    default: try stat.skip(wireType: key.wireType)
                    }
                }
                guard let id, let value, values.updateValue(value, forKey: id) == nil else { return nil }
            default:
                if field.fieldNumber == 5 || field.fieldNumber == 6 { hasRecords = true }
                try response.skip(wireType: field.wireType)
            }
        }
        guard game == UInt64(app), code == 1, let schema, !schema.isEmpty else { return nil }
        typealias Fields = [String: Any]
        let top = VDFParser.parseBinaryVDF(from: schema)
        guard let root = top[String(app)] as? Fields, let items = root["stats"] as? Fields else { return nil }
        var result = Self()
        func name(_ item: Fields) -> String? {
            guard let key = item["name"] as? String, (1...255).contains(key.utf8.count) else { return nil }
            return key
        }
        // Control uses named types (e.g. INT) in its binary schema. Other
        // games publish the numeric EStatType as a string.
        func isInteger(_ item: Fields) -> Bool {
            guard let type = item["type"] as? String else { return false }
            return type == "1" || type.lowercased() == "int"
        }
        // Only Control's client reads the initial integer counters. A full
        // request with an explicitly empty stats set is distinct from a
        // failed request, a partial reply or an unknown counter. Steamworks
        // specifies zero only when the published stat has no default.
        if app == 870780, checksum == 0, !hasRecords {
            for (id, field) in items {
                guard UInt32(id) != nil, let item = field as? Fields, isInteger(item),
                      let key = name(item) else { continue }
                if let initial = item["default"] {
                    guard let string = initial as? String, let number = Int32(string) else { continue }
                    result.integers[key] = number
                } else {
                    result.integers[key] = 0
                }
            }
        }
        for (id, raw) in values {
            guard let item = items[String(id)] as? Fields, let type = item["type"] as? String else { continue }
            if isInteger(item), let key = name(item) {
                result.integers[key] = Int32(bitPattern: raw)
            } else if type == "2", let key = name(item) {
                let value = Float(bitPattern: raw)
                if value.isFinite { result.floats[key] = value }
            } else if type == "4", let bits = item["bits"] as? Fields {
                for (index, entry) in bits {
                    guard let bit = UInt32(index), bit < 32, let bitInfo = entry as? Fields,
                          let key = name(bitInfo) else { continue }
                    result.achievements[key] = (raw >> bit) & 1 != 0
                }
            }
        }
        return result
    }
}

/// Reuse the public app info that supplied the manifests for this launch.
/// Only complete, matching Mac depot sets are candidates. This information
/// describes content, never the user's license.
struct DeckMacDLC: Sendable {
    let titles: Set<UInt32>
    let candidates: [UInt32: [UInt32]]

    init(_ info: SteamAppInfo, mounted: [UInt32: UInt64], language: String?) {
        titles = info.dlcApps.subtracting([info.appID, 0])
        let product = info.deckMacWithDLC
        let depots = product.dlcDepots(os: "macos", language: language ?? product.depotLanguage)
        candidates = depots.compactMapValues { list in
            guard !list.isEmpty, list.allSatisfy({ depot in
                guard let manifest = depot.publicManifestID else { return false }
                return mounted[depot.depotID] == manifest
            }) else { return nil }
            return list.map(\.depotID)
        }
    }
}

#if canImport(UIKit) || GLADIOS_TEST_GAME_CLIENT
/// The same task that requests fresh depot access identifies the library
/// connection for this launch. Never pass depot keys or credentials to a game.
@MainActor final class DeckMacClientRequest {
    @TaskLocal static var current: DeckMacClientRequest?
    private let profile: DeckMacClientProfile
    private let record: DeckMacTrial.Record
    private weak var session: SteamSession?
    private weak var downloader: DepotDownloader?
    private var confirmedDepots = Set<UInt32>()
    private var account: UInt64 = 0
    private var changed = false

    init?(_ record: DeckMacTrial.Record) {
        guard let profile = DeckMacClientProfile.match(record.appID, build: record.buildID) else { return nil }
        self.record = record
        self.profile = profile
    }

    func confirmed(app: UInt32, depot: UInt32, session connection: SteamCMSession, downloader: DepotDownloader) {
        guard app == profile.app, record.depots[depot] != nil, let live = connection as? SteamSession,
              live.connectionState == .authenticated, live.steamID != 0 else { return }
        if !confirmedDepots.isEmpty && (live !== session || live.steamID != account || downloader !== self.downloader) {
            changed = true
            return
        }
        session = live
        self.downloader = downloader
        account = live.steamID
        confirmedDepots.insert(depot)
    }

    func checkDepots(_ required: Dictionary<UInt32, UInt64>.Keys) throws {
        guard !confirmedDepots.isEmpty, !changed, confirmedDepots == Set(required)
        else { throw DeckMacTrial.Failure.license }
    }

    func prepare(_ verified: DeckMacTrial.Verified, content: DeckMacDLC, owner: String) async throws -> DeckMacGameClient {
        let library = SteamOwnedLibrary.shared
        guard let session, let downloader, !confirmedDepots.isEmpty, !changed,
              session.steamID == account, session.connectionState == .authenticated
        else { throw DeckMacTrial.Failure.session }
        let fetcher = SteamLibraryFetcher(session: session)
        func currentLibrary() -> Bool {
            library.deckMacOwner == owner && library.game(Int(profile.app)) != nil &&
            library.downloads[Int(profile.app)] == nil
        }
        let app = profile.app
        guard currentLibrary(),
              app == record.appID, profile.build == record.buildID else { throw DeckMacTrial.Failure.changed }
        let sdk = try profile.image(verified)
        let revision = session.deckLicenseRevision
        try await session.ensureConnected()
        func check() throws {
            try Task.checkCancellation()
            guard currentLibrary(), account != 0, session.steamID == account, !session.isSuspended,
                  session.connectionState == .authenticated, session.deckLicenseRevision == revision
            else { throw DeckMacTrial.Failure.session }
            guard record.lastOwner == account else { throw DeckMacTrial.Failure.owner }
            guard !session.deckPlayingBlocked else { throw DeckMacTrial.Failure.playingElsewhere }
        }
        try check()
        if app == 870780 { fetcher.deckRequestedApp = app }
        let owned = try await fetcher.ownedAppIDs()
        try check()
        guard owned.contains(app) else { throw DeckMacTrial.Failure.license }
        let lenders = fetcher.deckPackages.reduce(into: Set<UInt32>()) { owners, package in
            if let ids = session.deckBorrowed[package] { owners.formUnion(ids) }
        }
        let titles = content.titles
        guard titles.count <= BCDSteamTitleWire.batch else { throw DeckMacTrial.Failure.changed }
        // A shared catalog can contain add-ons from a different copy. Only
        // the verified base title is in scope for the borrowed session.
        let subscribed = lenders.isEmpty ? titles.intersection(owned) : []
        // A public store listing is not a license. Use the catalog for display
        // and availability only, independently of ownership and installation.
        var catalog = [Int: String]()
        if let body = BCDSteamTitleWire.request(titles.sorted().map(Int.init)),
           let listing = try? await session.callServiceMethodWithResult(method: .localizedStoreItems, body: body, timeout: 5),
           listing.eresult == 1 {
            catalog = (try? BCDSteamTitleWire.parse(listing.body, owned: Set(titles.map(Int.init)), catalog: true)) ?? [:]
        }
        try check()
        var installed = Set<UInt32>()
        for id in subscribed.sorted() {
            guard let depots = content.candidates[id] else { continue }
            for depot in depots {
                _ = try await downloader.depotKey(depotID: depot, appID: app, refresh: true)
                try check()
            }
            installed.insert(id)
        }
        try check()
        let selected = record.installedLanguage ?? SteamLanguage.download(for: app)
        guard SteamLanguage.all.contains(where: { $0.code == selected }) else { throw DeckMacTrial.Failure.changed }
        if app == 1868140 && session.deckIPCountry.isEmpty { throw DeckMacTrial.Failure.region }
        var limit: DeckMacSaveLimit?
        if app == 1868140, let reply = try? await session.callServiceMethodWithResult(
            method: .cloudClientGetAppQuotaUsage, body: DeckMacSaveLimit.request(app), timeout: 5),
           reply.eresult == 1 {
            limit = try? DeckMacSaveLimit.read(reply.body)
        }
        try check()
        return DeckMacGameClient(profile, session: session, sdk: sdk, language: selected,
                                 catalog: catalog, subscribed: subscribed, installed: installed, limit: limit,
                                 lenders: lenders)
    }
}

/// One lease on the library's real Steam connection. Worker threads can
/// query immutable game data and a synchronized availability flag only.
final class DeckMacGameClient: NSObject {
    private let profile: DeckMacClientProfile
    private let session: SteamSession
    private let revision: UInt64
    private let saveLimit: DeckMacSaveLimit?
    @objc private(set) var saves: DeckMacSaves?
    private let lock = NSLock()
    private var enabled = false
    // Host-only identity. The same account may launch the same build twice.
    let launchID = UUID()
    @MainActor private var heartbeat: Task<Void, Never>?
    @MainActor private var announced = false
    @MainActor private var family: DeckMacFamily?
    private let lenders: Set<UInt32>
    @objc let app: UInt32
    @objc let build: UInt32
    @objc let sdk: String
    @objc let sdkDigest: String
    @objc let user: UInt64
    @objc private(set) var licenseOwner: UInt64
    @objc let language: String
    @objc let persona: String
    @objc let ipCountry: String
    @objc let storeIDs: [NSNumber]
    @objc let storeNames: [String]
    @objc let installed: [NSNumber]
    @objc let subscribed: [NSNumber]
    @objc var online: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled
    }

    private var readingStats = false
    private var statsResult: Int32 = 0
    private var stats: DeckMacStats?

    @objc func requestStats() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard enabled else { return false }
        if readingStats || statsResult != 0 { return true }
        readingStats = true
        Task { @MainActor [weak self] in
            guard let self, online, session.deckGame === self, session.steamID == user else { return }
            var snapshot: DeckMacStats?
            do {
                let reply = try await session.sendAndWait(eMsg: .clientGetUserStats,
                    body: DeckMacStats.request(app: app, owner: user), responseEMsg: .clientGetUserStatsResponse, timeout: 8)
                if reply.rawEMsg == EMsg.clientGetUserStatsResponse.rawValue, session.steamID == user {
                    snapshot = try DeckMacStats.read(reply.body, app: app)
                }
            } catch {}
            received(snapshot)
        }
        return true
    }

    private func received(_ snapshot: DeckMacStats?) {
        lock.lock()
        defer { lock.unlock() }
        readingStats = false
        guard enabled else { return }
        stats = snapshot
        statsResult = snapshot == nil ? 2 : 1
    }

    @objc func pollStats() -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        defer { statsResult = 0 }
        return enabled ? statsResult : 0
    }

    @objc func stat(_ key: String, kind: Int32) -> NSNumber? {
        lock.lock()
        defer { lock.unlock() }
        guard enabled, let stats else { return nil }
        switch kind {
        case 1: return stats.integers[key].map { NSNumber(value: $0) }
        case 2: return stats.floats[key].map { NSNumber(value: $0) }
        case 4: return stats.achievements[key].map { NSNumber(value: $0) }
        default: return nil
        }
    }

    @MainActor init(_ profile: DeckMacClientProfile, session: SteamSession, sdk: String,
                    language: String, catalog: [Int: String], subscribed: Set<UInt32>, installed: Set<UInt32>,
                    limit: DeckMacSaveLimit?, lenders: Set<UInt32> = []) {
        self.profile = profile
        self.session = session
        revision = session.deckLicenseRevision
        saveLimit = limit
        app = profile.app
        build = profile.build
        self.sdk = sdk
        sdkDigest = profile.digest
        user = session.steamID
        licenseOwner = session.steamID
        self.lenders = lenders
        self.language = language
        persona = String(session.personaName.prefix(128))
        ipCountry = session.deckIPCountry
        let listings = catalog.sorted { $0.key < $1.key }
        storeIDs = listings.map { NSNumber(value: $0.key) }
        storeNames = listings.map { $0.value }
        self.subscribed = subscribed.sorted().map { NSNumber(value: $0) }
        self.installed = installed.intersection(subscribed).sorted().map { NSNumber(value: $0) }
    }

    func revoke() {
        lock.lock()
        let disconnected = enabled
        enabled = false
        lock.unlock()
        if disconnected { DeckMacLaunchObservation.shared.disconnected(launchID) }
    }

    @MainActor private func checkSession() throws {
        guard !session.deckPlayingBlocked else { throw DeckMacTrial.Failure.playingElsewhere }
        guard session.deckGame == nil, session.steamID == user, user != 0,
              session.deckLicenseRevision == revision, session.connectionState == .authenticated,
              !session.isSuspended else { throw DeckMacTrial.Failure.session }
    }

    @MainActor func start(_ bind: DeckMacEngine.BindClient, validate: () throws -> Void) async throws {
        try checkSession()
        let reply = try await session.callServiceMethodWithResult(method: .getOwnedGames,
            body: profile.request(owner: user), timeout: 15)
        try checkSession()
        guard reply.eresult == 1 else { throw DeckMacTrial.Failure.license }
        let personal = try profile.confirms(reply.body)
        licenseOwner = user
        if !personal {
            // Steam returns just game_count = 0 for a shared copy. Only the
            // verified Control build has a family-aware client interface.
            guard app == 870780, reply.body == Data([0x08, 0x00]), !lenders.isEmpty,
                  session.deckFamily == nil else { throw DeckMacTrial.Failure.license }
            let copy = DeckMacFamily(app: app, user: user)
            family = copy
            session.deckFamily = copy
            copy.game = self
            do {
                try validate()
                licenseOwner = try await copy.acquire(session: session, licenses: lenders, check: {
                    try Task.checkCancellation()
                    try checkSession()
                }, announce: { owner in
                    try validate()
                    try await session.sendMessage(eMsg: .clientGamesPlayed, body: profile.playing(borrowedFrom: owner))
                    announced = true
                })
                guard copy.failure == nil, session.deckFamily === copy else { throw DeckMacTrial.Failure.familyUnavailable }
            } catch {
                releaseFamily()
                throw error
            }
        }
        defer { if session.deckGame !== self { releaseFamily() } }
        try Task.checkCancellation()
        try validate()
        #if canImport(UIKit)
        if app == 1868140 {
            guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
                  let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            else { throw DeckMacTrial.Failure.saveStorage }
            let steam = MadeiraDock.clientRoot
            do {
                let importing = Task.detached(priority: .userInitiated) { [user, app, saveLimit] in
                    try DeckMacSaves.openStore(documents: documents, support: support, steam: steam,
                                               user: user, app: app, limit: saveLimit)
                }
                saves = try await withTaskCancellationHandler(operation: { try await importing.value },
                                                              onCancel: { importing.cancel() })
            } catch is CancellationError {
                throw CancellationError()
            } catch { throw DeckMacTrial.Failure.saveStorage }
            try Task.checkCancellation()
            try validate()
            LogStore.shared.log("[mac] local saves app=\(app) files=\(saves?.count ?? 0) steam-limit=\(saveLimit != nil)")
        }
        #endif
        try checkSession()
        enable()
        guard bind(self) else { revoke(); throw DeckMacTrial.Failure.dependencies }
        session.deckGame = self
        keepAlive()
    }

    private func enable() {
        lock.lock()
        enabled = true
        lock.unlock()
    }

    @MainActor private func keepAlive() {
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 20_000_000_000)
                    guard let self, online, session.deckGame === self, session.steamID == user,
                          session.connectionState == .authenticated else { return }
                    try await session.ensureConnected()
                } catch {
                    if !Task.isCancelled { self?.revoke() }
                    return
                }
            }
        }
    }

    @MainActor func play() async throws {
        guard online, session.deckGame === self, !session.deckPlayingBlocked,
              session.connectionState == .authenticated, session.steamID == user else { throw DeckMacTrial.Failure.session }
        if let family {
            guard session.deckFamily === family, family.failure == nil, announced,
                  licenseOwner != user else { throw DeckMacTrial.Failure.familyUnavailable }
        } else {
            do { try await session.sendMessage(eMsg: .clientGamesPlayed, body: profile.playing) }
            catch { throw DeckMacTrial.Failure.connection }
            announced = true
        }
        guard !session.deckPlayingBlocked else { throw DeckMacTrial.Failure.playingElsewhere }
        guard online else { throw DeckMacTrial.Failure.session }
        LogStore.shared.log("[mac] single-player session app=\(app) build=\(build) installed-dlc=\(installed.count)")
    }

    @MainActor func finish() {
        revoke()
        heartbeat?.cancel()
        heartbeat = nil
        guard session.deckGame === self else { return }
        session.deckGame = nil
        if family != nil { releaseFamily() } else { stopPlaying() }
    }

    @MainActor private func releaseFamily() {
        guard let family, session.deckFamily === family else { return }
        session.deckFamily = nil
        self.family = nil
        stopPlaying()
    }

    @MainActor private func stopPlaying() {
        guard announced else { return }
        announced = false
        Task { [session, user] in
            guard session.connectionState == .authenticated, session.deckGame == nil,
                  session.deckFamily == nil, session.steamID == user else { return }
            try? await session.sendMessage(eMsg: .clientGamesPlayed, body: Data())
        }
    }
}
#endif
#endif
