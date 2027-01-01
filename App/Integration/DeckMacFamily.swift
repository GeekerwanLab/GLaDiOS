// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW && (canImport(UIKit) || GLADIOS_TEST_GAME_CLIENT)
import Foundation

/// One borrowing attempt over the same authenticated connection used for
/// the download. Keep only the chosen game's owners and running players in
/// memory. Neither a library listing nor a cached installation grants play.
@MainActor final class DeckMacFamily {
    typealias Failure = DeckMacTrial.Failure
    private let app: UInt32
    private let user: UInt64
    private var group: UInt64 = 0
    private var running: [UInt64: UInt64]?
    private var activeOwner: UInt64?
    private(set) var failure: Failure?
    weak var game: DeckMacGameClient?

    init(app: UInt32, user: UInt64) {
        self.app = app
        self.user = user
    }

    // Only an existing shared, single-purchase license qualifies. Permit
    // RegionRestrictionExpired and PreferredOwner alongside Borrowed.
    static func eligible(_ license: CMsgClientLicenseList.License) -> Bool {
        license.packageID != 0 && license.ownerID != 0 && license.licenseType == 1 &&
        license.minuteLimit == 0 && license.flags & 0x4000 != 0 &&
        license.flags & ~UInt32(0x4000 | 0x200 | 0x100000) == 0
    }

    func invalidate(_ reason: Failure = .familyUnavailable) {
        if failure == nil { failure = reason }
        game?.revoke()
    }

    func stop(_ body: Data) {
        // A list of affected titles can refer to a different shared game.
        // A global request, malformed message or this title ends this grant.
        do {
            let message = try Fields(body, [2: .lengthDelimited])
            guard let titles = message.rows[2] else { invalidate(); return }
            for entry in titles {
                let id = try Fields(entry, [1: .varint]).one(1)
                if id == 0 || id == UInt64(app) { invalidate(); return }
            }
        } catch { invalidate() }
    }

    func receive(_ name: String, body: Data) {
        guard failure == nil else { return }
        if name == "FamilyGroupsClient.NotifyGroupChanged#1" { invalidate(); return }
        guard name == "FamilyGroupsClient.NotifyRunningApps#1", group != 0 else { return }
        do {
            let report = try Self.players(body, group: group, app: app)
            running = report
            if let activeOwner, report[activeOwner] != user { invalidate() }
        } catch { invalidate() }
    }

    /// The server must report our account playing the selected owner's copy
    /// after ClientGamesPlayed. Never request a kick or replace another player.
    func acquire(session: SteamSession, licenses: Set<UInt32>, check: () throws -> Void,
                 announce: (UInt64) async throws -> Void) async throws -> UInt64 {
        guard !licenses.isEmpty, session.deckFamily === self else { throw Failure.familyUnavailable }
        func validate() throws {
            if let failure { throw failure }
            guard session.deckFamily === self else { throw Failure.session }
            try check()
        }
        var query = ProtobufEncoder()
        query.writeUInt64(fieldNumber: 1, value: user)
        let identity = try await session.callServiceMethodWithResult(method: .familyForUser, body: query.data, timeout: 10)
        try validate()
        guard identity.eresult == 1 else { throw Failure.familyUnavailable }
        let identityFields = try Fields(identity.body, [1: .varint, 2: .varint, 6: .varint])
        group = try identityFields.one(1)
        // A role in this reply must agree with the required adult role in
        // the group roster. The roster is still mandatory if role is absent.
        guard group != 0, try identityFields.one(2, default: 0) == 0 else { throw Failure.familyUnavailable }
        try Self.requireAdult(identityFields.one(6, default: 1))

        var shared = ProtobufEncoder()
        shared.writeFixed64(fieldNumber: 1, value: group)
        shared.writeBool(fieldNumber: 2, value: true)
        shared.writeFixed64(fieldNumber: 8, value: user)
        let library = try await session.callServiceMethodWithResult(method: .familyApps, body: shared.data, timeout: 15)
        try validate()
        guard library.eresult == 1 else { throw Failure.familyUnavailable }
        let listed = try Self.copies(library.body, app: app)
        guard !listed.contains(user) else { throw Failure.familyUnavailable }

        var roster = ProtobufEncoder()
        roster.writeUInt64(fieldNumber: 1, value: group)
        roster.writeBool(fieldNumber: 2, value: true)
        running = nil
        let members = try await session.callServiceMethodWithResult(method: .familyGroup, body: roster.data, timeout: 10)
        try validate()
        guard members.eresult == 1 else { throw Failure.familyUnavailable }
        let accounts = try Self.members(members.body, for: user)
        let owners = listed.intersection(accounts).filter {
            $0 >> 32 == user >> 32 && licenses.contains(UInt32(truncatingIfNeeded: $0))
        }
        guard !owners.isEmpty else { throw Failure.familyUnavailable }
        for _ in 0..<50 {
            if running != nil { break }
            try await Task.sleep(nanoseconds: 100_000_000)
            try validate()
        }
        guard let current = running else { throw Failure.familyUnavailable }
        guard !current.values.contains(user) else { throw Failure.playingElsewhere }
        guard let owner = owners.sorted().first(where: { current[$0] == nil }) else { throw Failure.familyBusy }
        try validate()
        running = nil
        try await announce(owner)
        for _ in 0..<80 {
            try validate()
            if let player = running?[owner] {
                guard player == user else { throw Failure.familyBusy }
                activeOwner = owner
                return owner
            }
            if running?.values.contains(user) == true { throw Failure.familyUnavailable }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw Failure.familyUnavailable
    }

    // Decode only requested wire fields. Reject ambiguous identifiers and
    // mismatched wire types instead of using the first usable value.
    private struct Fields {
        var numbers = [UInt32: [UInt64]]()
        var rows = [UInt32: [Data]]()

        init(_ data: Data, _ types: [UInt32: ProtoWireType], maxRows: Int = 64) throws {
            guard data.count <= 16 << 20 else { throw Failure.familyUnavailable }
            var parser = ProtobufDecoder(data)
            while let field = try parser.readTag() {
                let key = field.fieldNumber
                guard key != 0 else { throw Failure.familyUnavailable }
                guard let expected = types[key] else {
                    try parser.skip(wireType: field.wireType)
                    continue
                }
                guard field.wireType == expected else { throw Failure.familyUnavailable }
                if expected == .lengthDelimited {
                    guard (rows[key]?.count ?? 0) < maxRows else { throw Failure.familyUnavailable }
                    rows[key, default: []].append(try parser.readBytes())
                } else {
                    guard (numbers[key]?.count ?? 0) < 6 else { throw Failure.familyUnavailable }
                    let value = try expected == .fixed64 ? parser.readFixed64() : parser.readVarint()
                    numbers[key, default: []].append(value)
                }
            }
        }

        func one(_ key: UInt32, default value: UInt64? = nil) throws -> UInt64 {
            if numbers[key] == nil, let value { return value }
            guard let values = numbers[key], values.count == 1 else { throw Failure.familyUnavailable }
            return values[0]
        }
    }

    private static func requireAdult(_ role: UInt64) throws {
        if role == 2 { throw Failure.familyChild }
        guard role == 1 else { throw Failure.familyUnavailable }
    }

    static func members(_ data: Data, for user: UInt64) throws -> Set<UInt64> {
        let group = try Fields(data, [2: .lengthDelimited], maxRows: 6)
        var members = Set<UInt64>()
        for row in group.rows[2] ?? [] {
            let info = try Fields(row, [1: .fixed64, 2: .varint])
            let id = try info.one(1), role = try info.one(2)
            guard id != 0, members.insert(id).inserted, role == 1 || role == 2
            else { throw Failure.familyUnavailable }
            if id == user { try requireAdult(role) }
        }
        guard members.contains(user) else { throw Failure.familyUnavailable }
        return members
    }

    static func copies(_ data: Data, app: UInt32) throws -> Set<UInt64> {
        let library = try Fields(data, [1: .lengthDelimited], maxRows: 65536)
        var copies = Set<UInt64>()
        for row in library.rows[1] ?? [] {
            let info = try Fields(row, [1: .varint, 2: .fixed64, 10: .varint, 14: .varint])
            guard try info.one(1) == UInt64(app) else { continue }
            guard copies.isEmpty, try info.one(10, default: 0) == 0, try info.one(14, default: 1) == 1,
                  let owners = info.numbers[2], !owners.isEmpty, !owners.contains(0),
                  owners.count == Set(owners).count else { throw Failure.familyUnavailable }
            copies = Set(owners)
        }
        guard !copies.isEmpty else { throw Failure.familyUnavailable }
        return copies
    }

    static func players(_ data: Data, group: UInt64, app: UInt32) throws -> [UInt64: UInt64] {
        let reply = try Fields(data, [1: .varint, 2: .lengthDelimited])
        guard try reply.one(1) == group else { throw Failure.familyUnavailable }
        var players = [UInt64: UInt64]()
        for row in reply.rows[2] ?? [] {
            let activity = try Fields(row, [1: .varint, 3: .lengthDelimited], maxRows: 6)
            guard try activity.one(1) == UInt64(app) else { continue }
            guard players.isEmpty, let accounts = activity.rows[3] else { throw Failure.familyUnavailable }
            for pair in accounts {
                let entry = try Fields(pair, [1: .fixed64, 2: .fixed64])
                let member = try entry.one(1), owner = try entry.one(2)
                guard member != 0, owner != 0, !players.values.contains(member),
                      players.updateValue(member, forKey: owner) == nil
                else { throw Failure.familyUnavailable }
            }
        }
        return players
    }
}
#endif
