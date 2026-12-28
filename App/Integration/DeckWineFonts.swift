// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation
import CoreText
import CryptoKit
import Darwin

/// Repair only the font tables while Wine is stopped. The 1023 template has
/// separate 32-bit and 64-bit Fonts keys. Its 32-bit FontLink key is a link
/// to the 64-bit one, which must be left intact.
enum DeckWineFonts {
    static let fonts = DeckLauncherFont.key
    static let wow = #"Software\Wow6432Node\Microsoft\Windows NT\CurrentVersion\Fonts"#
    static let legacy = #"Software\Microsoft\Windows\CurrentVersion\Fonts"#
    static let links = #"Software\Microsoft\Windows NT\CurrentVersion\FontLink\SystemLink"#
    static let aliases = #"Software\Microsoft\Windows NT\CurrentVersion\FontSubstitutes"#
    static let uniscribe = #"Software\Wine\Uniscribe\Fallback"#
    // MS_MAKE_TAG('h','a','n','i') as formatted by Wine's find_fallback_font.
    static let hanTag = "696e6168"
    static let family = "Noto Sans CJK SC"
    static let sample = "中文菜单文件夹补丁安装导入确定取消游戏设置退出日本語"
    static let maxFile = 64 << 20
    static var damaged: DeckFileError { DeckFileError.message(deckText("无法安全更新 Windows 字体。请检查注册表和字体文件是否完整、可写。",
            "Can’t safely update Windows fonts. Check that the registry and font files are intact and writable.")) }
    static var invalid: DeckFileError { DeckFileError.message(deckText("请选择有效的 TTF、OTF 或 TTC 字体，大小不超过 64 MiB。", "Choose a valid TTF, OTF or TTC font up to 64 MiB.")) }

    struct Face {
        let name: String
        let chinese: Bool
    }

    static func inspect(_ data: Data) throws -> Face {
        guard data.count > 12, data.count <= maxFile,
              [Data([0,1,0,0]),Data("OTTO".utf8),Data("ttcf".utf8),Data("true".utf8)].contains(data.prefix(4)),
              let fonts = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor],
              !fonts.isEmpty, fonts.count <= 64 else { throw invalid }
        let units = Array(sample.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        var first: Face?
        for descriptor in fonts {
            let font = CTFontCreateWithFontDescriptor(descriptor, 16, nil)
            let name = CTFontCopyFamilyName(font) as String
            guard !name.isEmpty, name.utf16.count < 256,
                  !name.unicodeScalars.contains(where: { $0.value < 32 }) else { throw invalid }
            let covers = CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count)
            let face = Face(name: name, chinese: covers && !glyphs.contains(0))
            if face.chinese { return face }
            if first == nil { first = face }
        }
        guard let first else { throw invalid }
        return first
    }

    private static func data(_ url: URL, limit: Int) throws -> Data {
        try withFile(url, limit: limit) { file, info in
            guard let bytes = try file.read(upToCount: limit + 1), bytes.count == info.size else { throw invalid }
            return bytes
        }
    }

    private static func withFile<T>(_ url: URL, limit: Int, _ read: (FileHandle, DeckFileStamp) throws -> T) throws -> T {
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw DeckFileError.system }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let info = try DeckFileStamp.read(fd)
        guard !info.directory, info.size > 0, info.size <= limit else { throw invalid }
        let result = try read(file, info)
        guard try DeckFileStamp.read(fd) == info else { throw invalid }
        return result
    }

    static func matchesInstalledFile(_ url: URL, body: Data) throws -> Bool {
        try matchingStamp(url, body: body) != nil
    }

    private static func matchingStamp(_ url: URL, body: Data) throws -> DeckFileStamp? {
        try withFile(url, limit: maxFile) { file, info in
            let size = info.size
            var equal = body.count == size
            var offset = 0
            try body.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                try DeckFileRoot.forEachChunk(of: file, sizeHint: size) { chunk in
                    guard offset + chunk.count <= size else { throw invalid }
                    // Finish reading even after a mismatch so read errors still propagate.
                    if equal {
                        equal = memcmp(bytes.baseAddress! + offset, chunk.baseAddress!, chunk.count) == 0
                    }
                    offset += chunk.count
                }
            }
            guard offset == size else { throw invalid }
            return equal ? info : nil
        }
    }

    private static func folder(_ prefix: URL) throws -> URL {
        var url = prefix
        for part in ["", "drive_c", "windows", "Fonts"] {
            if !part.isEmpty { url.appendPathComponent(part, isDirectory: true) }
            guard try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory
                else { throw damaged }
        }
        return url
    }

    /// Edit small sections in isolation instead of repeatedly parsing the full
    /// hive for each fallback name. Unknown value encodings are left untouched.
    static func edit(_ hive: inout DockReset.RegText, key: String,
                     action: (inout DockReset.RegText) throws -> Void) throws {
        let matches = hive.sections().filter { $0.path == key.lowercased() }
        guard matches.count <= 1 else { throw damaged }
        if let range = matches.first?.range {
            guard !hive.lines[range].contains("#link") else { return }
            var section = DockReset.RegText("")
            section.lines = Array(hive.lines[range])
            try action(&section)
            hive.lines.replaceSubrange(range, with: section.lines)
        } else {
            var section = DockReset.RegText("")
            try action(&section)
            if !section.text.isEmpty { hive.lines += section.lines }
        }
    }

    static func link(_ raw: String?, filename: String) -> String? {
        let opening = "str(7):\""
        let suffix = filename + "\\0\""
        guard let raw else { return opening + suffix }
        guard raw.hasPrefix(opening), raw.utf8.count < 1760,
              !raw.localizedCaseInsensitiveContains(filename) else { return nil }
        if raw == opening + "\"" || raw == opening + "\\0\"" { return opening + suffix }
        guard raw.hasSuffix("\\0\"") || raw.hasSuffix("\\x0000\"") else { return nil }
        return String(raw.dropLast()) + suffix
    }

    static func registryData(_ url: URL) throws -> Data {
        try data(url, limit: BCDRegistryEdit.maxFileBytes)
    }

    // Match RegText.text's LF separators without allocating a joined String.
    static func registryBytes(_ hive: DockReset.RegText, limit: Int) -> Data? {
        let size = hive.lines.reduce(max(0, hive.lines.count - 1)) { $0 + $1.utf8.count }
        guard size <= limit else { return nil }
        var result = Data(capacity: size)
        for (index, line) in hive.lines.enumerated() {
            if index > 0 { result.append(0x0a) }
            result.append(contentsOf: line.utf8)
        }
        return result
    }

    private struct RegistryUpdate {
        let url: URL
        let original: Data
        let result: Data

        func save() throws {
            guard try registryData(url) == original else { throw damaged }
            try result.write(to: url, options: .atomic)
        }
    }

    private static func plan(_ url: URL, limit: Int, edit: (inout DockReset.RegText) throws -> Void) throws -> RegistryUpdate? {
        let original = try registryData(url)
        guard original.count <= limit else { throw damaged }
        guard let text = String(data: original, encoding: .utf8), text.hasPrefix("WINE REGISTRY Version 2\n")
            else { throw damaged }
        var hive = DockReset.RegText(text)
        try edit(&hive)
        guard let result = registryBytes(hive, limit: limit) else { throw damaged }
        guard original != result else { return nil }
        return RegistryUpdate(url: url, original: original, result: result)
    }

    static func matchesRegistration(_ prior: String, value: String, verified: (folder: URL, stamp: DeckFileStamp)?) -> Bool {
        if prior == value { return true }
        // Only a case variant of the generated, quoted ASCII name can refer to the verified file.
        guard let verified, prior.utf8.count == value.utf8.count, prior.utf8.allSatisfy({ $0 < 128 }),
              prior.lowercased() == value.lowercased() else { return false }
        let url = verified.folder.appendingPathComponent(String(prior.dropFirst().dropLast()))
        return (try? withFile(url, limit: maxFile) { _, info in info }) == verified.stamp
    }

    private static func merge(_ hive: inout DockReset.RegText, prefix: URL, filename: String,
                              label: String, builtIn: Bool,
                              verified: (folder: URL, stamp: DeckFileStamp)? = nil) throws {
        let now = Date()
        // DeckLauncherFont has already checked and edited the primary Fonts key.
        if !builtIn, hive.sectionRange(of: fonts) == nil { throw damaged }
        for key in builtIn ? [wow, legacy] : [fonts, wow, legacy] {
            try edit(&hive, key: key) { section in
                let value = BCDRegValue.string(filename).regText
                if let prior = section.rawValue(key: key, name: label) {
                    guard matchesRegistration(prior, value: value, verified: verified) else { throw damaged }
                } else {
                    section.setValue(key: key, name: label, raw: value, now: now)
                }
            }
        }
        if builtIn {
            try edit(&hive, key: links) { section in
                for name in ["Tahoma","Tahoma Bold","Segoe UI","Segoe UI Bold","Microsoft Sans Serif",
                             "MS Sans Serif","MS Shell Dlg","MS Shell Dlg 2","Arial","Arial Bold",
                             "Times New Roman","Courier New","Verdana","Lucida Sans Unicode"] {
                    if let value = link(section.rawValue(key: links, name: name), filename: filename) {
                        section.setValue(key: links, name: name, raw: value, now: now)
                    }
                }
            }
            // Don't redirect western or Japanese fonts, an installed CJK
            // family, or an alias already chosen by the owner of the prefix.
            let contents = try FileManager.default.contentsOfDirectory(atPath: folder(prefix).path)
            let registered = [fonts,wow,legacy].compactMap { hive.sectionRange(of: $0) }
                .flatMap { Array(hive.lines[$0]) }.joined(separator: "\n").lowercased()
            try edit(&hive, key: aliases) { section in
                for (name, file) in [("SimSun","simsun"),("NSimSun","simsun"),("SimHei","simhei"),
                                     ("Microsoft YaHei","msyh"),("Microsoft YaHei UI","msyh")] {
                    guard !registered.contains("\"" + name.lowercased() + " "),
                          !contents.contains(where: { $0.lowercased().hasPrefix(file + ".") }),
                          section.rawValue(key: aliases, name: name) == nil else { continue }
                    section.setValue(key: aliases, name: name, raw: BCDRegValue.string(family).regText, now: now)
                }
            }
        }
    }

    /// Wine's EDIT controls shape text via Uniscribe. They ask for a Han
    /// fallback directly, even when GDI SystemLink already draws labels.
    /// Preserve every user override and leave other scripts and locales alone.
    private static func prepareTextFields(_ prefix: URL, limit: Int) throws -> RegistryUpdate? {
        try plan(prefix.appendingPathComponent("user.reg"), limit: limit) { hive in
            try edit(&hive, key: uniscribe) { section in
                guard section.rawValue(key: uniscribe, name: hanTag) == nil else { return }
                section.setValue(key: uniscribe, name: hanTag, raw: BCDRegValue.string(family).regText, now: Date())
            }
        }
    }

    static func prepare(prefix: URL, resource: URL, registryLimit: Int = .max) throws {
        let face = try inspect(data(resource, limit: maxFile))
        guard face.chinese, face.name == family else { throw invalid }
        let limit = min(registryLimit, BCDRegistryEdit.maxFileBytes)
        var user: RegistryUpdate?
        let result = try DeckLauncherFont.prepare(prefix: prefix, resource: resource, registryLimit: limit, beforeLink: {
            user = try prepareTextFields(prefix, limit: limit)
        }) { hive, name, filename in
            try merge(&hive, prefix: prefix, filename: filename, label: name, builtIn: true)
        }
        guard result == .registered || result == .retained else { throw damaged }
        try user?.save()
    }

    private static let fontExtensions = ["ttf", "otf", "ttc"]

    static func installedFont(in names: [String], key: String, ext: String) -> (brand: String, filename: String)? {
        let old = "ideck-\(key)."
        let current = "gladios-\(key)."
        let candidates = Set(fontExtensions.flatMap { [old + $0, current + $0] })
        var matches = [String: String]()
        for name in names {
            let lower = name.lowercased()
            guard candidates.contains(lower) else { continue }
            matches[lower] = min(matches[lower] ?? name, name)
        }
        // Prefer the requested extension, then use a fixed order. iDeck wins ties.
        let order = [ext] + fontExtensions.filter { $0 != ext }
        for suffix in order {
            if let name = matches[old + suffix] { return ("iDeck", name) }
            if let name = matches[current + suffix] { return ("GLaDiOS", name) }
        }
        return nil
    }

    /// Never install into the system, and never copy the file under a name
    /// supplied by the picker. Re-import of identical bytes is idempotent.
    static func add(prefix: URL, from source: URL) throws -> Face {
        let ext = source.pathExtension.lowercased()
        guard source.isFileURL, fontExtensions.contains(ext) else { throw invalid }
        let body = try data(source, limit: maxFile)
        let face = try inspect(body)
        let key = SHA256.hash(data: body).prefix(16).map { String(format: "%02x", $0) }.joined()
        let fonts = try folder(prefix)
        let names = try FileManager.default.contentsOfDirectory(atPath: fonts.path)
        let installed = installedFont(in: names, key: key, ext: ext)
        let brand = installed?.brand ?? "GLaDiOS"
        let filename = installed?.filename ?? "\(brand)-\(key).\(ext)"
        let url = fonts.appendingPathComponent(filename)
        let exists = installed != nil
        var verified: (folder: URL, stamp: DeckFileStamp)?
        if exists {
            guard let stamp = try matchingStamp(url, body: body) else { throw damaged }
            verified = (fonts, stamp)
        } else {
            try body.write(to: url, options: .withoutOverwriting)
        }
        do {
            let update = try plan(prefix.appendingPathComponent("system.reg"), limit: BCDRegistryEdit.maxFileBytes) { hive in
                try merge(&hive, prefix: prefix, filename: filename, label: "\(brand) \(key) (TrueType)",
                          builtIn: false, verified: verified)
            }
            try update?.save()
        } catch {
            if !exists, (try? matchesInstalledFile(url, body: body)) == true {
                try? FileManager.default.removeItem(at: url)
            }
            throw error
        }
        return face
    }
}
#endif
