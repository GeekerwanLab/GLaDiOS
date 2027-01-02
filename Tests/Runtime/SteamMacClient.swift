// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

extension SteamMacCheck {
    private static func testStats() throws {
        let app: UInt32 = 33
        func node(_ key: String, _ data: Data) -> Data { Data([0]) + Data(key.utf8) + Data([0]) + data + Data([8]) }
        func field(_ key: String, _ value: String) -> Data { Data([1]) + Data("\(key)\0\(value)\0".utf8) }
        let integer = node("2", field("type", "1") + field("name", "score"))
        let floating = node("4", field("type", "2") + field("name", "speed"))
        let achievement = node("8", field("type", "4") + node("bits", node("9", field("name", "test"))))
        let schema = node("33", node("stats", integer + floating + achievement))
        var body = ProtobufEncoder()
        body.writeFixed64(fieldNumber: 1, value: UInt64(app))
        body.writeUInt32(fieldNumber: 2, value: 1)
        body.writeBytes(fieldNumber: 4, value: schema)
        for (id, value): (UInt32, UInt32) in [(2, 0xffffffff), (4, Float(1.5).bitPattern), (8, 512)] {
            var item = ProtobufEncoder()
            item.writeUInt32(fieldNumber: 1, value: id)
            item.writeUInt32(fieldNumber: 2, value: value)
            body.writeBytes(fieldNumber: 5, value: item.data)
        }
        let stats = try DeckMacStats.read(body.data, app: app)
        precondition(stats?.integers == ["score": -1])
        precondition(stats?.floats == ["speed": 1.5])
        precondition(stats?.achievements == ["test": true])
        precondition((try? DeckMacStats.read(body.data, app: app + 1)) == nil)
        precondition((try? DeckMacStats.read(Data(body.data.dropLast()), app: app)) == nil)
        precondition((try? DeckMacStats.read(body.data + body.data, app: app)) == nil)
        // A malformed personal row cannot represent a new account.
        for row: [UInt8] in [[8, 3], [16, 1], [8, 3, 8, 4, 16, 1], [8, 3, 16, 1, 16, 2], [8, 2, 16, 2]] {
            var extra = ProtobufEncoder()
            extra.writeBytes(fieldNumber: 5, value: Data(row))
            precondition((try? DeckMacStats.read(body.data + extra.data, app: app)) == nil)
        }
        // A fresh account can receive the title's schema with no personal
        // rows. Defaults apply only to defined integer counters in a
        // successful, explicitly empty Control response.
        func fresh(_ game: UInt32 = 870780, status: UInt32 = 1, checksum: UInt32? = 0,
                   partial: Bool = false) throws -> DeckMacStats? {
            let initial = node("3", field("type", "INT") + field("name", "level") + field("default", "7"))
            let counter = node("6", field("type", "int") + field("name", "visits") + field("default", "2"))
            let invalid = node("5", field("type", "1") + field("name", "bad") + field("default", "invalid"))
            let schema = node(String(game), node("stats", integer + initial + counter + invalid + floating + achievement))
            var reply = ProtobufEncoder()
            reply.writeFixed64(fieldNumber: 1, value: UInt64(game))
            reply.writeUInt32(fieldNumber: 2, value: status)
            if let checksum { reply.writeInt32Always(fieldNumber: 3, value: Int32(checksum)) }
            reply.writeBytes(fieldNumber: 4, value: schema)
            if partial {
                var row = ProtobufEncoder()
                row.writeUInt32(fieldNumber: 1, value: 6)
                row.writeUInt32(fieldNumber: 2, value: 19)
                reply.writeBytes(fieldNumber: 5, value: row.data)
            }
            return try DeckMacStats.read(reply.data, app: game)
        }
        let newPlayer = try fresh()
        precondition(newPlayer?.integers == ["score": 0, "level": 7, "visits": 2])
        precondition(newPlayer?.achievements.isEmpty == true && newPlayer?.floats.isEmpty == true)
        precondition((try? fresh(1868140))?.integers.isEmpty == true)
        precondition((try? fresh(status: 2)) == nil)
        precondition((try? fresh(checksum: nil))?.integers.isEmpty == true)
        precondition((try? fresh(checksum: 1))?.integers.isEmpty == true)
        precondition((try? fresh(partial: true))?.integers == ["visits": 19])

        var info = ProtobufEncoder()
        info.writeString(fieldNumber: 2, value: "ignore")
        info.writeString(fieldNumber: 1, value: "玩家")
        let display = try DeckMacClientProfile.displayName(info.data)
        precondition(display == "玩家")
        precondition((try? DeckMacClientProfile.displayName(Data([10, 2, 65, 0]))) == "")
        for login in [true, false] {
            var server = ProtobufEncoder()
            server.writeString(fieldNumber: 1, value: "test")
            server.writeString(fieldNumber: login ? 21 : 2, value: "jp")
            let region = try DeckMacClientProfile.ipCountry(server.data, login: login)
            precondition(region == "JP")
            precondition((try? DeckMacClientProfile.ipCountry(server.data, login: !login)) == nil)
            precondition((try? DeckMacClientProfile.ipCountry(server.data + server.data, login: login)) == nil)
            for value in ["", "J", "J1", "JPN", "ß", "J\u{0}"] {
                var invalid = ProtobufEncoder()
                invalid.writeString(fieldNumber: login ? 21 : 2, value: value)
                precondition((try? DeckMacClientProfile.ipCountry(invalid.data, login: login)) == nil)
            }
        }
    }

    static func testGameClient() throws {
        try testStats()
        typealias Profile = DeckMacClientProfile
        precondition(Profile.match(0, build: 0) == nil)
        precondition(Profile.match(1868140, build: 25901963) == nil)
        precondition(Profile.match(3117820, build: 27054572) == nil)
        precondition(Profile.match(3117820, build: 25901964) == nil)
        for (id, build): (UInt32, UInt32) in [(1868140, 27054572), (3117820, 25901963)] {
            let profile = Profile.match(id, build: build)!
            let folder = "/tester/Game.app/Contents/"
            let exe = folder + "MacOS/Game"
            let sdk = folder + "PlugIns/steam_api.bundle/Contents/MacOS/libsteam_api.dylib"
            let runtime = folder + "Frameworks/GameAssembly.dylib"
            let engine = folder + "Frameworks/UnityPlayer.dylib"
            var hashes = [exe: "1", engine: "2", runtime: "3", sdk: profile.digest]
            func image(_ plugins: [String], managed: [String: String] = [:]) -> String? {
                try? profile.image(.init(executable: exe, hashes: hashes, imageBytes: 1, supplemental: plugins,
                                         usesPlayerMenu: false, managed: managed, engine: .unity))
            }
            precondition(image([sdk]) == sdk && image([]) == nil && image([sdk], managed: [exe: "1"]) == nil)
            for path in [exe, engine, runtime, sdk] {
                let hash = hashes.removeValue(forKey: path)
                precondition(image([sdk]) == nil)
                hashes[path] = hash
            }
            hashes["/other/libsteam_api.dylib"] = profile.digest
            precondition(image([sdk]) == nil)
            hashes.removeValue(forKey: "/other/libsteam_api.dylib")
            hashes[sdk] = String(repeating: "f", count: 64)
            precondition(image([sdk]) == nil)

            func reply(_ ids: [UInt32], total: UInt32 = 1, duplicate: Bool = false) -> Data {
                var response = ProtobufEncoder()
                response.writeUInt32(fieldNumber: 1, value: total)
                for app in ids {
                    var game = ProtobufEncoder()
                    game.writeUInt32(fieldNumber: 1, value: app)
                    if duplicate { game.writeUInt32(fieldNumber: 1, value: app) }
                    game.writeUInt32(fieldNumber: 4, value: 200)
                    response.writeBytes(fieldNumber: 2, value: game.data)
                }
                return response.data
            }
            let valid = reply([id])
            precondition((try? profile.confirms(valid)) == true)
            let rejected = [Data(), reply([]), reply([id + 1]), reply([id, id]), reply([id], total: 2),
                            reply([id], total: 0), reply([id], duplicate: true), valid + valid,
                            Data(valid.dropLast()), Data([0x08, 0x01, 0x12, 0x01, 0x08]), Data(count: 65537)]
            for data in rejected { precondition((try? profile.confirms(data)) != true) }
            var request = ProtobufDecoder(profile.request(owner: 9))
            var fields = [UInt32: UInt64]()
            while let tag = try request.readTag() {
                precondition(tag.wireType == .varint && fields[tag.fieldNumber] == nil)
                fields[tag.fieldNumber] = try request.readVarint()
            }
            precondition(fields == [1: 9, 4: UInt64(id), 6: 0])
            var playing = ProtobufDecoder(profile.playing)
            let outer = try playing.readTag()
            var entry = ProtobufDecoder(try playing.readBytes())
            let field = try entry.readTag(), game = try entry.readFixed64()
            let version = try entry.readTag(), number = try entry.readVarint()
            precondition(outer?.fieldNumber == 1 && field?.fieldNumber == 2 && game == UInt64(id))
            precondition(version?.fieldNumber == 26 && number == UInt64(build) && playing.isAtEnd && entry.isAtEnd)
        }
        precondition((try? Profile.blocked(Data([16, 1, 24, 200, 1]))) == true)
        precondition((try? Profile.blocked(Data([16, 0]))) == false)
        precondition((try? Profile.blocked(Data([16, 1, 16, 0]))) == true)
        precondition((try? Profile.blocked(Data([16]))) == nil)
        print("Steam Mac: scoped SDK profiles, ownership, conflicting play sessions and user data checks passed")
    }
}
