// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

extension SteamMacCheck {
    @MainActor static func testFamily(_ session: SteamSession, profile: DeckMacClientProfile,
                                      prepare: () async throws -> DeckMacGameClient) async throws {
        typealias Failure = DeckMacTrial.Failure
        let app = profile.app, user = session.steamID
        let notification = "FamilyGroupsClient.NotifyRunningApps#1"
        let owner: UInt64 = 25
        let previous = session.answer
        defer {
            session.deckBorrowed.removeAll()
            session.familyAnswer = nil
            session.playing = nil
            session.answer = previous
            session.result = 1
            session.messages.removeAll()
        }
        precondition(Failure.familyBusy.localizedDescription.contains(deckText("正在使用", "in use")))
        precondition(Failure.familyUnavailable.localizedDescription.contains(deckText("家庭共享", "family sharing")))
        precondition(Failure.familyChild.localizedDescription.contains(deckText("儿童账号", "child account")))
        func packet(_ write: (inout ProtobufEncoder) -> Void) -> Data {
            var record = ProtobufEncoder()
            write(&record)
            return record.data
        }
        let license = packet {
            $0.writeUInt32(fieldNumber: 1, value: 770)
            $0.writeUInt32(fieldNumber: 7, value: 0x4200)
            $0.writeUInt32(fieldNumber: 9, value: 1)
            $0.writeUInt32(fieldNumber: 12, value: 25)
            $0.writeUInt32(fieldNumber: 14, value: 6)
        }
        let record = try CMsgClientLicenseList.deserialize(from: packet { $0.writeBytes(fieldNumber: 2, value: license) })
        let valid = record.licenses[0]
        precondition(valid.ownerID == 25 && DeckMacFamily.eligible(valid))
        for flags: UInt32 in [0, 0x0004, 0x4004, 0x4008, 0x4040, 0x4800, 0x6000, 0x44000, 0x84000] {
            var item = valid
            item.flags = flags
            precondition(!DeckMacFamily.eligible(item))
        }
        var limited = valid
        limited.minuteLimit = 25
        precondition(!DeckMacFamily.eligible(limited))
        func members(role: UInt32 = 1, others: [UInt64] = []) -> Data {
            packet { list in
                for id in [owner, user] + others {
                    list.writeBytes(fieldNumber: 2, value: packet {
                        $0.writeFixed64(fieldNumber: 1, value: id)
                        $0.writeUInt32(fieldNumber: 2, value: id == user ? role : 1)
                    })
                }
            }
        }
        func copies(_ id: UInt32, exclude: UInt32 = 0, type: UInt32 = 1, others: [UInt64] = []) -> Data {
            let entry = packet { row in
                row.writeUInt32(fieldNumber: 1, value: id)
                for id in [owner] + others { row.writeFixed64(fieldNumber: 2, value: id) }
                row.writeUInt32(fieldNumber: 10, value: exclude)
                row.writeUInt32(fieldNumber: 14, value: type)
            }
            return packet { $0.writeBytes(fieldNumber: 1, value: entry) }
        }
        func players(_ id: UInt32, using player: UInt64? = nil, group: UInt64 = 83) -> Data {
            let pair = packet {
                $0.writeFixed64(fieldNumber: 1, value: player ?? 1)
                $0.writeFixed64(fieldNumber: 2, value: owner)
            }
            let activity = packet {
                $0.writeUInt32(fieldNumber: 1, value: id)
                $0.writeBytes(fieldNumber: 3, value: pair)
            }
            return packet {
                $0.writeUInt64(fieldNumber: 1, value: group)
                if player != nil { $0.writeBytes(fieldNumber: 2, value: activity) }
            }
        }
        let library = copies(app)
        let free = players(app), busy = players(app, using: 37), mine = players(app, using: user)
        let unrelated = players(app + 1, using: owner)
        precondition((try? DeckMacFamily.members(members(role: 2), for: user)) == nil)
        precondition((try? DeckMacFamily.members(members(), for: 72)) == nil)
        precondition((try? DeckMacFamily.copies(library, app: app)) == [owner])
        for bad in [library + library, Data(library.dropLast()), copies(app + 1), copies(app, exclude: 7),
                    copies(app, type: 32), Data()] {
            precondition((try? DeckMacFamily.copies(bad, app: app)) == nil)
        }
        precondition((try? DeckMacFamily.players(unrelated, group: 83, app: app))?.isEmpty == true)
        precondition((try? DeckMacFamily.players(busy, group: 84, app: app)) == nil)
        precondition((try? DeckMacFamily.players(mine, group: 83, app: app)) == [owner: user])
        precondition((try? DeckMacFamily.players(mine + busy, group: 83, app: app)) == nil)
        func stop(_ id: UInt32) -> Data {
            packet { $0.writeBytes(fieldNumber: 2, value: packet { $0.writeUInt32(fieldNumber: 1, value: id) }) }
        }
        func verifyStopped(lender: UInt64 = owner) async throws {
            for _ in 0..<100 {
                if session.messages.count == 2 { break }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            precondition(session.messages == [profile.playing(borrowedFrom: lender), Data()])
            precondition(session.deckGame == nil && session.deckFamily == nil)
        }
        var initial = busy, confirmation = mine
        var sharedResult: Int32 = 1
        var role: UInt32?
        var otherOwners = [UInt64]()
        session.familyAnswer = { [weak session] method, body in
            switch method {
            case .familyForUser:
                precondition(body == packet { $0.writeUInt64(fieldNumber: 1, value: user) })
                return (1, packet {
                    $0.writeUInt64(fieldNumber: 1, value: 83)
                    if let role { $0.writeUInt32(fieldNumber: 6, value: role) }
                })
            case .familyApps:
                precondition(body == packet {
                    $0.writeFixed64(fieldNumber: 1, value: 83)
                    $0.writeBool(fieldNumber: 2, value: true)
                    $0.writeFixed64(fieldNumber: 8, value: user)
                })
                return (sharedResult, copies(app, others: otherOwners))
            case .familyGroup:
                precondition(body == packet {
                    $0.writeUInt64(fieldNumber: 1, value: 83)
                    $0.writeBool(fieldNumber: 2, value: true)
                })
                session?.deckFamily?.receive(notification, body: initial)
                return (1, members(others: otherOwners))
            default: preconditionFailure()
            }
        }
        let played = profile.playing(borrowedFrom: owner)
        precondition(played != profile.playing)
        let entry = packet {
            $0.writeFixed64(fieldNumber: 2, value: UInt64(app))
            $0.writeUInt32(fieldNumber: 12, value: UInt32(owner))
            $0.writeUInt32(fieldNumber: 26, value: profile.build)
        }
        precondition(played == packet { $0.writeBytes(fieldNumber: 1, value: entry) })
        session.playing = { [weak session] body in
            if !body.isEmpty {
                precondition(body == played)
                session?.deckFamily?.receive(notification, body: confirmation)
            }
        }
        func denied(_ expected: Failure) async throws {
            let game = try await prepare()
            do {
                try await game.start({ _ in preconditionFailure("Unauthorized binding") }) {}
                preconditionFailure()
            } catch let error as Failure { precondition(error == expected) }
            precondition(!game.online && session.deckGame == nil && session.deckFamily == nil)
        }
        session.deckBorrowed = [770: [25]]
        session.answer = Data()
        try await denied(.license)
        session.answer = Data([8, 0, 8, 0])
        try await denied(.license)
        session.answer = Data([8, 0])
        session.result = 15
        try await denied(.license)
        session.result = 1
        session.deckBorrowed = [771: [25]]
        try await denied(.license)
        session.deckBorrowed = [770: [26]]
        try await denied(.familyUnavailable)
        session.deckBorrowed = [770: [25]]
        sharedResult = 15
        try await denied(.familyUnavailable)
        sharedResult = 1
        try await denied(.familyBusy)
        role = 2
        try await denied(.familyChild)
        role = 7
        try await denied(.familyUnavailable)
        role = 1
        initial = mine
        try await denied(.playingElsewhere)
        initial = Data([0])
        try await denied(.familyUnavailable)
        precondition(session.messages.isEmpty)
        // Someone took the copy between the availability check and the report.
        initial = free
        confirmation = busy
        try await denied(.familyBusy)
        try await verifyStopped()
        session.messages.removeAll()
        // A listing without a server-side allocation is insufficient.
        confirmation = free
        try await denied(.familyUnavailable)
        try await verifyStopped()
        initial = unrelated
        confirmation = mine
        // Losing the foreground or failing to bind after allocation must
        // give Steam the copy back, even though play() never runs.
        for backgrounded in [true, false] {
            session.messages.removeAll()
            let game = try await prepare()
            do {
                try await game.start({ _ in false }) {
                    if backgrounded && !session.messages.isEmpty { throw Failure.changed }
                }
                preconditionFailure()
            } catch let error as Failure {
                precondition(error == (backgrounded ? .changed : .dependencies))
            }
            precondition(!game.online)
            try await verifyStopped()
        }
        for change in 0..<5 {
            session.messages.removeAll()
            let game = try await prepare()
            try await game.start({ _ in true }) {}
            try await game.play()
            precondition(game.online && game.user == user && game.licenseOwner == owner)
            precondition(session.messages == [played])
            session.deckFamily?.receive(notification, body: mine)
            session.deckFamily?.stop(stop(app + 1))
            precondition(game.online)
            switch change {
            case 0: session.deckFamily?.receive("FamilyGroupsClient.NotifyGroupChanged#1", body: packet {
                $0.writeUInt64(fieldNumber: 1, value: 83)
            })
            case 1: session.deckFamily?.receive(notification, body: free)
            case 2: session.deckFamily?.stop(stop(app))
            case 3: session.deckFamily?.stop(Data())
            default: session.deckFamily?.receive(notification, body: Data([0xff]))
            }
            precondition(!game.online)
            game.finish()
            try await verifyStopped()
        }
        // One family copy is in use. The other needs its own package
        // license and a matching Steam report, even if both are listed.
        session.messages.removeAll()
        let second: UInt64 = 28
        otherOwners = [second]
        initial = busy
        try await denied(.familyBusy)
        precondition(session.messages.isEmpty)
        session.deckBorrowed = [770: [25, 28]]
        let both = packet { report in
            report.writeUInt64(fieldNumber: 1, value: 83)
            report.writeBytes(fieldNumber: 2, value: packet { activity in
                activity.writeUInt32(fieldNumber: 1, value: app)
                for (member, lender) in [(UInt64(37), owner), (user, second)] {
                    activity.writeBytes(fieldNumber: 3, value: packet {
                        $0.writeFixed64(fieldNumber: 1, value: member)
                        $0.writeFixed64(fieldNumber: 2, value: lender)
                    })
                }
            })
        }
        session.playing = { [weak session] body in
            guard !body.isEmpty else { return }
            precondition(body == profile.playing(borrowedFrom: second))
            session?.deckFamily?.receive(notification, body: confirmation)
        }
        // The confirmation names a different owner. Release this attempt.
        confirmation = mine
        try await denied(.familyUnavailable)
        try await verifyStopped(lender: second)
        session.messages.removeAll()
        confirmation = both
        let game = try await prepare()
        try await game.start({ _ in true }) {}
        try await game.play()
        precondition(game.online && game.licenseOwner == second)
        session.deckFamily?.receive(notification, body: busy)
        precondition(!game.online)
        game.finish()
        try await verifyStopped(lender: second)
        print("Steam Mac: borrowed package, roster, multiple copies, allocation race, confirmation and revocation passed")
    }
}
