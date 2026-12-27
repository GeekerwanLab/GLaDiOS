// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// DockReset's unrelated backup naming code also compiles in this fixture.
enum BCDFormat {
    static func compactStamp(_ date: Date) -> String { fatalError("Unexpected reset") }
}

@main enum LauncherFontTest {
    static func main() throws {
        typealias Font = DeckLauncherFont
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        do {
            let file = root.appendingPathComponent("compare.bin")
            let chunk = 256 << 10
            var bytes = Data(repeating: 0x41, count: 2 * chunk + 1)
            bytes[chunk] = 0x42
            bytes[2 * chunk] = 0x43
            try bytes.write(to: file)
            func check(_ body: Data, _ expected: Bool) throws {
                let equal = try DeckWineFonts.matchesInstalledFile(file, body: body)
                precondition(equal == expected)
            }
            try check(bytes, true)
            try check(bytes.dropLast(), false)
            try check(bytes + Data([0]), false)
            for index in [0, chunk - 1, chunk, bytes.count - 1] {
                var changed = bytes
                changed[index] ^= 1
                try check(changed, false)
            }
            try Data().write(to: file)
            do {
                _ = try DeckWineFonts.matchesInstalledFile(file, body: bytes)
                preconditionFailure()
            } catch let error as DeckFileError {
                precondition(error == DeckWineFonts.invalid)
            }
        }

        let prefix = root.appendingPathComponent("wine")
        let fonts = prefix.appendingPathComponent("drive_c/windows/Fonts")
        let path = fonts.appendingPathComponent(Font.filename)
        let reg = prefix.appendingPathComponent("system.reg")
        let original = """
        WINE REGISTRY Version 2
        #arch=win64

        [Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\Fonts] 1600000000
        #time=1
        "Tahoma (TrueType)"="tahoma.ttf"

        [Other]
        "abc"="中文"

        """
        func makeFont(_ id: String) throws -> URL {
            let url = root.appendingPathComponent(id).appendingPathComponent("Madeira.app/fonts-ea/NotoSansCJKsc-Regular.otf")
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("font".utf8).write(to: url)
            return url
        }
        func expect(_ resource: URL?, _ result: Font.Outcome) throws {
            let actual = try Font.prepare(prefix: prefix, resource: resource)
            precondition(actual == result, "Expected \(result), got \(actual)")
        }
        func verify(_ text: String) throws {
            let content = try Data(contentsOf: reg)
            precondition(content == Data(text.utf8))
        }
        try expect(nil, .absent)
        try fm.createDirectory(at: fonts, withIntermediateDirectories: true)
        try Data(original.utf8).write(to: reg)
        let first = try makeFont("one")
        try expect(first, .registered)
        let registered = try String(contentsOf: reg, encoding: .utf8)
        let contents = DockReset.RegText(registered)
        precondition(contents.rawValue(key: Font.key, name: Font.name) == BCDRegValue.string(Font.filename).regText)
        try expect(first, .retained)
        try verify(registered)
        try fm.removeItem(at: first)
        let second = try makeFont("two")
        try expect(second, .retained)
        let actual = try fm.destinationOfSymbolicLink(atPath: path.path)
        precondition(actual == second.path)
        try verify(registered)
        try expect(nil, .removed)
        try verify(original)
        try expect(nil, .absent)
        let remaining = try fm.contentsOfDirectory(atPath: fonts.path)
        precondition(remaining.isEmpty)

        precondition(Font.filename.hasPrefix("GLaDiOS-") && Font.name.hasPrefix("GLaDiOS "))
        let previousLeaf = "iDeck-EA-NotoSansCJKsc-Regular.otf"
        let previousName = "iDeck EA Noto Sans CJK SC (TrueType)"
        let previousLink = fonts.appendingPathComponent(previousLeaf)
        let previousHive = registered.replacingOccurrences(of: Font.filename, with: previousLeaf)
            .replacingOccurrences(of: Font.name, with: previousName)
        try Data(previousHive.utf8).write(to: reg)
        try fm.createSymbolicLink(atPath: previousLink.path, withDestinationPath: first.path)
        try expect(second, .retained)
        try verify(previousHive)
        let retained = try fm.destinationOfSymbolicLink(atPath: previousLink.path)
        precondition(retained == second.path && !fm.fileExists(atPath: path.path))
        try expect(nil, .removed)
        try verify(original)

        try Data("local".utf8).write(to: path)
        try expect(second, .occupied)
        try expect(nil, .absent)
        let kept = try Data(contentsOf: path)
        precondition(kept == Data("local".utf8))
        try verify(original)
        try fm.removeItem(at: path)
        try fm.createSymbolicLink(atPath: path.path, withDestinationPath: "/missing/personal.otf")
        try expect(second, .occupied)
        try expect(nil, .occupied)
        try verify(original)
        try fm.removeItem(at: path)
        let custom = registered.replacingOccurrences(of: Font.filename, with: "personal.otf")
        try Data(custom.utf8).write(to: reg)
        try expect(second, .occupied)
        try verify(custom)
        try Data(original.utf8).write(to: reg)
        try expect(second, .registered)
        try Data(custom.utf8).write(to: reg)
        try expect(nil, .occupied)
        try expect(second, .occupied)
        try verify(custom)
        try fm.removeItem(at: path)
        try Data("invalid".utf8).write(to: reg)
        try expect(second, .occupied)
        try verify("invalid")
        print("PASS EA launcher font registration, upgrade, retraction and user overrides")

        typealias Win = DeckWineFonts
        let old = #"str(7):"GOTHIC.TTC,Japanese\0other.ttf\0""#
        let linked = Win.link(old, filename: "cjk.otf")
        precondition(linked == #"str(7):"GOTHIC.TTC,Japanese\0other.ttf\0cjk.otf\0""#)
        precondition(Win.link(linked, filename: "cjk.otf") == nil)
        precondition(Win.link("hex(7):de,ad", filename: "cjk.otf") == nil)
        if (try? Win.inspect(Data("not an OTF file".utf8))) != nil { fatalError("accepted a bad font") }

        let key = String(repeating: "ab", count: 16)
        let current = "GLaDiOS-\(key).ttf"
        let previous = "iDeck-\(key).ttf"
        for brand in ["GLaDiOS", "iDeck"] {
            for suffix in ["ttf", "otf", "TTC"] {
                let name = "\(brand)-\(key).\(suffix)"
                let match = Win.installedFont(in: [name], key: key, ext: "otf")
                precondition(match?.brand == brand && match?.filename == name)
            }
        }
        let other = "iDeck-\(key).otf"
        for names in [[other, current], [current, other]] {
            precondition(Win.installedFont(in: names, key: key, ext: "ttf")?.filename == current)
            precondition(Win.installedFont(in: names + [previous], key: key, ext: "ttf")?.filename == previous)
            precondition(Win.installedFont(in: names, key: key, ext: "ttc")?.filename == current)
        }
        let ignored = [current + ".bak", "iDeck-\(key).woff", "GLaDiOS-\(String(repeating: "cd", count: 16)).ttf"]
        precondition(Win.installedFont(in: ignored, key: key, ext: "ttf") == nil)

        guard CommandLine.arguments.count >= 2 else { return }
        let template = URL(fileURLWithPath: CommandLine.arguments[1])
        let system = try Data(contentsOf: template.appendingPathComponent("system.reg"))
        let user = try Data(contentsOf: template.appendingPathComponent("user.reg"))
        let userURL = prefix.appendingPathComponent("user.reg")
        try user.write(to: userURL)
        try system.write(to: reg)
        let latin = template.appendingPathComponent("drive_c/windows/Fonts/tahoma.ttf")
        let face = try Win.add(prefix: prefix, from: latin)
        precondition(!face.chinese)
        let once = try Data(contentsOf: reg)
        _ = try Win.add(prefix: prefix, from: latin)
        let twice = try Data(contentsOf: reg)
        precondition(once == twice && once != system)
        let invalid = root.appendingPathComponent("invalid.ttc")
        try Data("ttcf-invalid-header".utf8).write(to: invalid)
        if (try? Win.add(prefix: prefix, from: invalid)) != nil { fatalError("accepted a broken TTC") }
        precondition((try? Data(contentsOf: reg)) == once)
        print("PASS real template, TTF import, missing Chinese glyphs and invalid TTC")
        guard CommandLine.arguments.count >= 3 else { return }
        try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[2]), to: first)
        var hive = DockReset.RegText(String(decoding: once, as: UTF8.self))
        let override = BCDRegValue.string("Custom Font").regText
        hive.setValue(key: Win.aliases, name: "SimSun", raw: override, now: Date())
        let prior = hive.rawValue(key: Win.links, name: "Tahoma")!
        let wow = #"Software\Wow6432Node\Microsoft\Windows NT\CurrentVersion\FontLink"#
        let link = hive.rawValue(key: wow, name: "SymbolicLinkValue")
        try Data(hive.text.utf8).write(to: reg)
        try Win.prepare(prefix: prefix, resource: first)
        let fixed = try Data(contentsOf: reg)
        let userFixed = try Data(contentsOf: userURL)
        var userHive = DockReset.RegText(String(decoding: userFixed, as: UTF8.self))
        precondition(userHive.rawValue(key: Win.uniscribe, name: "696e6168") == BCDRegValue.string(Win.family).regText)
        let oldUser = DockReset.RegText(String(decoding: user, as: UTF8.self))
        precondition(userHive.lines.prefix(oldUser.lines.count).elementsEqual(oldUser.lines))
        hive = DockReset.RegText(String(decoding: fixed, as: UTF8.self))
        for key in [Win.fonts,Win.legacy,Win.wow] {
            precondition(hive.rawValue(key: key, name: Font.name) == BCDRegValue.string(Font.filename).regText)
        }
        precondition(hive.rawValue(key: Win.aliases, name: "SimSun") == override)
        precondition(hive.rawValue(key: Win.links, name: "Tahoma") == Win.link(prior, filename: Font.filename))
        precondition(hive.rawValue(key: wow, name: "SymbolicLinkValue") == link && link != nil)
        try Win.prepare(prefix: prefix, resource: first)
        precondition((try? Data(contentsOf: reg)) == fixed)
        try fm.removeItem(at: path)
        try Win.prepare(prefix: prefix, resource: first)
        precondition((try? Data(contentsOf: reg)) == fixed)
        precondition((try? Data(contentsOf: userURL)) == userFixed)
        userHive.setValue(key: Win.uniscribe, name: Win.hanTag, raw: override, now: Date())
        let userChoice = Data(userHive.text.utf8)
        try userChoice.write(to: userURL)
        try Win.prepare(prefix: prefix, resource: first)
        precondition((try? Data(contentsOf: userURL)) == userChoice)
        let imported = try Win.add(prefix: prefix, from: first)
        precondition(imported.chinese)
        print("PASS Noto CJK glyphs, 32/64-bit registration, recovery, custom aliases and Japanese fallback")
    }
}
