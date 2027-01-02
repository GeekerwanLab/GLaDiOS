import Foundation

@main
enum ReadinessChecks {
    static let name = "nvlowlatencyvk.dll"

    // Minimal, non-executable PE metadata. Exercise the actual directory scan,
    // including PE32 / PE32+, mixed case and a name found in both tables.
    static func fixture(is64: Bool, regular: Bool, delayed: Bool) -> Data {
        var data = Data(count: 1024)
        func write(_ offset: Int, _ n: Int, bytes: Int = 4) {
            for i in 0..<bytes { data[offset + i] = UInt8(truncatingIfNeeded: n >> (i * 8)) }
        }
        let header = 64, optional = is64 ? 240 : 224, section = header + 24 + optional
        write(0, 0x5a4d, bytes: 2)
        write(60, header)
        write(header, 0x4550)
        write(header + 4, is64 ? 0x8664 : 0x14c, bytes: 2)
        write(header + 6, 1, bytes: 2)
        write(header + 20, optional, bytes: 2)
        write(header + 24, is64 ? 0x20b : 0x10b, bytes: 2)
        write(header + (is64 ? 132 : 116), 16)
        write(section + 8, 512)
        write(section + 12, 0x1000)
        write(section + 16, 512)
        write(section + 20, 512)
        if regular {
            write(header + (is64 ? 144 : 128), 0x1000)
            write(512 + 12, 0x1100)
        }
        if delayed {
            write(header + (is64 ? 240 : 224), 0x1080)
            write(640, 1)
            write(640 + 4, 0x1100)
        }
        let bytes = Data("NvLowLatencyVk.dll".utf8)
        data.replaceSubrange(768..<(768 + bytes.count), with: bytes)
        return data
    }

    static func findings(_ modules: [BCDReadinessModule], files: Set<String> = [],
                         complete: Bool = true, game: Int? = nil) -> [BCDReadinessFinding] {
        BCDReadiness.evaluate(modules: modules, files: files, provided: BCDReadinessProvided(),
                              complete: complete, steamAppID: game)
    }

    static func check(_ root: URL) throws {
        let file = root.appendingPathComponent("SL.Common.dll")
        let direct = BCDReadinessModule(file: "game.exe", is64: true, imports: [name])
        for is64 in [false, true] {
            for (regular, delayed) in [(false, true), (true, false), (true, true)] {
                try fixture(is64: is64, regular: regular, delayed: delayed).write(to: file)
                let scan = BCDReadiness.scan(root)
                precondition(scan.complete && scan.modules.count == 1)
                let module = scan.modules[0]
                precondition(module.is64 == is64 && module.imports == [name])
                precondition(module.delayOnly.contains(name) == !regular)
                precondition(findings(scan.modules).map(\.id) == (regular ? ["nvlowlatency"] : []))
                for game in [3280350, 1174180, 2358720] {
                    let report = regular && !(is64 && game == 2358720)
                    precondition(findings(scan.modules, game: game).map(\.id) == (report ? ["nvlowlatency"] : []))
                    precondition(findings(scan.modules + [direct], game: game).map(\.id) == ["nvlowlatency"])
                }
                var other = module
                other.file = "sl.other.dll"
                precondition(findings([other], game: 2358720).map(\.id) == (regular ? ["nvlowlatency"] : []))
            }
        }
        var optional = BCDReadinessModule(file: "SL.Common.dll", is64: true, imports: [name], delayOnly: [name])
        for filename in ["SL.Common.dll", "other.dll", "custom.exe"] {
            optional.file = filename
            precondition(findings([optional]).isEmpty)
            for modules in [[direct], [optional, direct], [direct, optional]] {
                let warnings = findings(modules)
                precondition(warnings.map(\.id) == ["nvlowlatency"])
                let message = warnings[0].text
                precondition(message.contains("game.exe") && message.contains(name))
                precondition(message.contains(DeckLanguage.isChinese ? "需要" : "needs"))
                precondition(findings(modules, files: [name]).isEmpty)
                precondition(findings(modules, complete: false).isEmpty)
            }
        }
        optional.imports.insert("steam_api64.dll")
        optional.delayOnly.insert("steam_api64.dll")
        let warnings = findings([optional])
        precondition(warnings.map(\.id) == ["steamapi"])
        precondition(warnings[0].text.contains("steam_api64.dll"))
        precondition(findings([optional, direct]).map(\.id) == ["steamapi", "nvlowlatency"])
    }

    @MainActor static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let initial = DeckLanguage.preference
        defer {
            DeckLanguage.select(initial)
            try? FileManager.default.removeItem(at: root)
        }
        for preference in [DeckLanguage.Preference.english, .chinese] {
            DeckLanguage.select(preference)
            precondition(DeckLanguage.isChinese == (preference == .chinese))
            try check(root)
        }
        print("PASS bilingual readiness, mandatory and delay-only imports for every game")
    }
}
