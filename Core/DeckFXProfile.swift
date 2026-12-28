// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A draft only ever sees the five local controls. Commit them in one replace
/// so the engine never observes a mode and two factors from different edits.
struct DeckFXDraft: Equatable, Sendable {
    typealias FX = BCDLocalFX
    var mode: String
    var source: String
    var input: String
    var temporal: String
    var spatial: String

    init(_ values: [String:String] = [:]) {
        let saved = values[FX.key] ?? ""
        mode = saved == "off" ? "" : saved
        source = values[FX.source] ?? "ngx"
        input = values[FX.input] ?? ""
        temporal = values[FX.temporal] ?? ""
        spatial = values[FX.spatial] ?? ""
    }
    var enabled: Bool { !mode.isEmpty }
    var automatic: Bool { mode == "auto" }
    var custom: Bool { mode == "custom" }
    var ngx: Bool { source == "ngx" }
    var xess: Bool { source == "xess" }
    var bridged: Bool { ngx || xess }
    var sourceTitle: String { xess ? "XeSS" : (ngx ? "DLSS" : deckText("游戏时域", "In-Game Temporal")) }
    var friendly: String {
        if !enabled { return deckText("关闭", "Off") }
        if automatic { return deckText("自动", "Automatic") }
        return FX.presets.first { $0.0 == mode }?.1 ?? (custom ? deckText("自定义", "Custom") : deckText("请重新选择", "Choose Again"))
    }
    var fields: [String:String] {
        func numeric(_ s: String) -> String {
            FX.clean(s).replacingOccurrences(of:"×",with:"x").replacingOccurrences(of:"X",with:"x")
                .replacingOccurrences(of:",",with:".").replacingOccurrences(of:"，",with:".")
        }
        return [FX.key:mode, FX.source:source, FX.input:numeric(input), FX.temporal:numeric(temporal),
                FX.spatial:numeric(spatial)]
    }
    /// Remember the last manual values when choosing a preset. Only a valid
    /// manual draft may write them. No driver options or env.* are managed here.
    var changes: [String:String] {
        guard enabled else { return [FX.key:"off"] }
        // Remove the last manual pin. The preferred API can change when a
        // title is updated, and dual is session-only, never a saved source.
        if automatic { return [FX.key:"auto", FX.source:""] }
        if custom { return fields }
        return [FX.key:mode, FX.source:source]
    }
    func plan(resolution: String, screen: FX.Size) -> Result<FX.Plan?,FX.Issue> {
        if automatic && !bridged { return .failure(.mode) }
        if enabled && !bridged && source != "native" { return .failure(.mode) }
        return FX.plan(fields,resolution:resolution,screen:screen)
    }
    mutating func customize() {
        // Use the preset's exact factors, leaving input automatic. Recomputing
        // them from a rounded even width can invalidate the other dimension.
        if let preset = FX.presets.first(where: { $0.0 == mode }) {
            input = ""
            temporal = FX.factor(preset.2)
            spatial = FX.factor(preset.3)
        }
        mode = "custom"
    }
}

enum DeckFXWriteError: Error, Equatable {
    case malformed, changed, unavailable, unsupported, invalid
    var message: String {
        switch self {
        case .malformed: deckText("配置文件格式异常。请先检查游戏的配置文件。", "Invalid configuration format. Check the game’s configuration file.")
        case .changed: deckText("另一个页面已经修改了超分设置。请重新打开本页确认。", "Upscaling settings changed on another page. Reopen this page to review them.")
        case .unavailable: deckText("无法读写当前游戏的设置，请检查可用存储空间。", "Can’t read or write this game’s settings. Check available storage.")
        case .unsupported: deckText("此设备或当前程序不支持所选的超分方式。", "This device or program doesn’t support the selected upscaler.")
        case .invalid: deckText("请检查渲染分辨率和两段倍率。", "Check the render resolution and both scale factors.")
        }
    }
}

enum DeckFXFile {
    typealias FX = BCDLocalFX
    private static let maxBytes = 4 * 1024 * 1024

    // Report each setting including its line ending, but keep only the last value per key.
    private static func scan(_ text: String, onSetting: (String, Range<String.Index>) -> Void = { _, _ in })
        -> (values: [String:String], joiner: String) {
        var found: [String:String] = [:]
        var joiner = "\n"
        var start = text.startIndex
        while start < text.endIndex {
            let end = text[start...].firstIndex { $0 == "\n" || $0 == "\r\n" } ?? text.endIndex
            let next = end == text.endIndex ? end : text.index(after:end)
            if end < text.endIndex, text[end] == "\r\n" { joiner = "\r\n" }
            let row = text[start..<end]
            if let pos = row.firstIndex(of:"=") {
                let name = row[..<pos].trimmingCharacters(in:.whitespaces)
                if FX.settings.contains(name) {
                    found[name] = row[row.index(after:pos)...].trimmingCharacters(in:.whitespaces)
                }
                onSetting(name, start..<next)
            }
            start = next
        }
        return (found, joiner)
    }
    static func values(_ text: String) -> [String:String] {
        scan(text).values
    }
    // Both editors share the file. Copy untouched ranges verbatim, including mixed line endings.
    static func removing(_ keys: Set<String>, from text: String) -> (String, String, [String:String]) {
        var kept = ""
        var keepFrom = text.startIndex
        let (found,joiner) = scan(text) { key, range in
            guard keys.contains(key) else { return }
            kept.append(contentsOf:text[keepFrom..<range.lowerBound])
            keepFrom = range.upperBound
        }
        kept.append(contentsOf:text[keepFrom...])
        // An LF by itself would turn a final data byte into part of a CRLF.
        let newline = kept.last == "\r" ? "\r\n" : joiner
        if let last = kept.last, last != "\n", last != "\r\n" { kept += newline }
        return (kept, newline, found)
    }
    static func merged(_ text: String, expected: [String:String], draft: DeckFXDraft,
                       resolution: String, screen: FX.Size) throws -> String {
        let edits = draft.changes
        let (body,joiner,found) = removing(Set(edits.keys), from:text)
        guard found == expected else { throw DeckFXWriteError.changed }
        guard case .success = draft.plan(resolution:resolution,screen:screen) else { throw DeckFXWriteError.invalid }
        for (key,value) in edits {
            guard FX.settings.contains(key), value.utf8.count <= 24,
                  value.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) || $0 == 46 }) else {
                throw DeckFXWriteError.invalid
            }
        }
        var kept = body
        for key in edits.keys.sorted() {
            if let value=edits[key], !value.isEmpty { kept += key+" = "+value+joiner }
        }
        return kept
    }
    static func load(_ url: URL) throws -> String {
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var data = Data()
            while let chunk = try file.read(upToCount: maxBytes + 1 - data.count), !chunk.isEmpty {
                guard chunk.count <= maxBytes - data.count else { throw DeckFXWriteError.malformed }
                data.append(chunk)
            }
            guard let text=String(data:data,encoding:.utf8),
                  !text.utf8.contains(0) else { throw DeckFXWriteError.malformed }
            return text
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // FileHandle can also report .fileNoSuchFile for a directory on macOS.
            guard !FileManager.default.fileExists(atPath: url.path) else { throw DeckFXWriteError.unavailable }
            return ""
        } catch let error as DeckFXWriteError { throw error }
        catch { throw DeckFXWriteError.unavailable }
    }
    @discardableResult
    static func write(_ url: URL, expected: [String:String], draft: DeckFXDraft,
                      resolution: String, screen: FX.Size) throws -> [String:String] {
        let before = try load(url)
        let after = try merged(before,expected:expected,draft:draft,resolution:resolution,screen:screen)
        guard after != before else { return expected }
        try replace(url, with:after)
        return values(after)
    }
    static func write(_ url: URL, frameMode: DeckFrameMode, global: [String:String]) throws {
        let before = try load(url)
        let after = frameMode.updating(before, global:global)
        if after != before { try replace(url, with:after) }
    }
    private static func replace(_ url: URL, with text: String) throws {
        guard text.utf8.count <= maxBytes else { throw DeckFXWriteError.malformed }
        do { try Data(text.utf8).write(to:url,options:.atomic) }
        catch { throw DeckFXWriteError.unavailable }
    }
}
