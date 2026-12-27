// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin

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
        func expect(_ resource: URL?, _ result: Font.Outcome, limit: Int = .max) throws {
            let actual = try Font.prepare(prefix: prefix, resource: resource, registryLimit: limit)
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

        // Use the small UTF-8 fixture's serialized size as the registry limit.
        let limit = registered.utf8.count
        try expect(second, .occupied, limit: limit - 1)
        try verify(original)
        let afterOverflow = try fm.contentsOfDirectory(atPath: fonts.path)
        precondition(afterOverflow.isEmpty)
        try expect(second, .registered, limit: limit)
        try verify(registered)
        try expect(second, .retained, limit: limit)
        try expect(nil, .removed, limit: limit)
        try verify(original)

        precondition(Font.filename.hasPrefix("GLaDiOS-") && Font.name.hasPrefix("GLaDiOS "))
        let previousLeaf = "iDeck-EA-NotoSansCJKsc-Regular.otf"
        let previousName = "iDeck EA Noto Sans CJK SC (TrueType)"
        let previousLink = fonts.appendingPathComponent(previousLeaf)
        let previousHive = registered.replacingOccurrences(of: Font.filename, with: previousLeaf)
            .replacingOccurrences(of: Font.name, with: previousName)
        try fm.createSymbolicLink(atPath: previousLink.path, withDestinationPath: first.path)
        try expect(second, .occupied, limit: previousHive.utf8.count - 1)
        try verify(original)
        let stale = try fm.destinationOfSymbolicLink(atPath: previousLink.path)
        let entries = try fm.contentsOfDirectory(atPath: fonts.path)
        precondition(stale == first.path && entries == [previousLeaf])
        try Data(previousHive.utf8).write(to: reg)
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
        for lines in [[], [""], ["", ""], ["", "中文", "e\u{301}🖋", "abc\r", "", ""]] {
            var hive = DockReset.RegText("")
            hive.lines = lines
            let bytes = Data(hive.text.utf8)
            precondition(Win.registryBytes(hive, limit: bytes.count) == bytes)
            precondition(Win.registryBytes(hive, limit: bytes.count - 1) == nil)
        }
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

        do {
            let upper = "GLaDiOS-\(key).TTF"
            let file = root.appendingPathComponent(upper)
            let lower = root.appendingPathComponent(current)
            let copy = root.appendingPathComponent("copy.bin")
            let body = Data("same bytes".utf8)
            try body.write(to: file)
            try body.write(to: copy)
            func stamp(_ url: URL) throws -> DeckFileStamp {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                return try DeckFileStamp.read(handle.fileDescriptor)
            }
            let installed = try stamp(file)
            let duplicate = try stamp(copy)
            let prior = BCDRegValue.string(current).regText
            let value = BCDRegValue.string(upper).regText
            // A simulator can report ENOENT for a case variant while refusing to create it.
            let fd = Darwin.open(lower.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            let same: Bool
            if fd >= 0 {
                defer { _ = Darwin.close(fd) }
                same = try DeckFileStamp.read(fd) == installed
            } else {
                guard errno == ENOENT else { throw DeckFileError.system }
                same = false
            }
            precondition(Win.matchesRegistration(prior, value: value, verified: (root, installed)) == same)
            precondition(!Win.matchesRegistration(prior, value: value, verified: (root, duplicate)))
            // Reverse the spellings so the registered path always opens, even on a case-sensitive volume.
            precondition(installed.inode != duplicate.inode)
            precondition(Win.matchesRegistration(value, value: prior, verified: (root, installed)))
            precondition(!Win.matchesRegistration(value, value: prior, verified: (root, duplicate)))
            precondition(!Win.matchesRegistration(prior, value: value, verified: nil))
            precondition(!Win.matchesRegistration(#""custom.ttf""#, value: value, verified: (root, installed)))
        }

        guard CommandLine.arguments.count >= 2 else { return }
        let template = URL(fileURLWithPath: CommandLine.arguments[1])
        let system = try Data(contentsOf: template.appendingPathComponent("system.reg"))
        let user = try Data(contentsOf: template.appendingPathComponent("user.reg"))
        let userURL = prefix.appendingPathComponent("user.reg")
        if CommandLine.arguments.count >= 3 {
            try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[2]), to: first)
            try fm.removeItem(at: second)
            let header = "WINE REGISTRY Version 2\n#arch=win64\n#"
            for upgrade in [false, true] {
                let target = upgrade ? previousLink : path
                func reset() throws {
                    try Data(original.utf8).write(to: reg)
                    if upgrade {
                        try fm.createSymbolicLink(atPath: target.path, withDestinationPath: second.path)
                    }
                }
                // Measure the complete edits, including sections created by Wine.
                try reset()
                let minimal = Data((header + "\n").utf8)
                try minimal.write(to: userURL)
                try Win.prepare(prefix: prefix, resource: first)
                let bound = try Data(contentsOf: reg).count
                let room = try Data(contentsOf: userURL).count - minimal.count
                try expect(nil, .removed)
                try reset()

                func fillUser(spare: Int) throws -> Data {
                    let padding = String(repeating: "x", count: bound - minimal.count - spare)
                    let bytes = Data((header + padding + "\n").utf8)
                    try bytes.write(to: userURL)
                    return bytes
                }
                func reject(limit: Int, spare: Int?) throws {
                    let before = try spare.map { try fillUser(spare: $0) }
                    if before == nil { try fm.removeItem(at: userURL) }
                    do {
                        try Win.prepare(prefix: prefix, resource: first, registryLimit: limit)
                        preconditionFailure("accepted an oversized registry")
                    } catch let error as DeckFileError {
                        precondition(error == Win.damaged)
                    }
                    try verify(original)
                    precondition((try? Data(contentsOf: userURL)) == before)
                    let names = try fm.contentsOfDirectory(atPath: fonts.path)
                    precondition(names == (upgrade ? [previousLeaf] : []))
                    if upgrade {
                        precondition((try? fm.destinationOfSymbolicLink(atPath: target.path)) == second.path)
                    }
                }
                try reject(limit: bound - 1, spare: room + 1)
                // A bad system hive takes precedence over a missing user hive.
                try reject(limit: bound - 1, spare: nil)
                try reject(limit: bound, spare: room - 1)
                try reject(limit: bound, spare: 0)
                _ = try fillUser(spare: room)
                try Win.prepare(prefix: prefix, resource: first, registryLimit: bound)
                let installed = try Data(contentsOf: reg)
                let fields = try Data(contentsOf: userURL)
                precondition(installed.count == bound && fields.count == bound)
                precondition((try? fm.destinationOfSymbolicLink(atPath: target.path)) == first.path)
                try Win.prepare(prefix: prefix, resource: first, registryLimit: bound)
                precondition((try? Data(contentsOf: reg)) == installed)
                precondition((try? Data(contentsOf: userURL)) == fields)
                try expect(nil, .removed, limit: bound)
                try expect(nil, .absent)
                precondition((try? fm.contentsOfDirectory(atPath: fonts.path)) == [])
            }
            print("PASS full Wine registry limits, failed and retried upgrades, and launcher retraction")
        }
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
