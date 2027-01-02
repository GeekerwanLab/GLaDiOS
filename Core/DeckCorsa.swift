// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// The Steam game entry names the .NET launcher. The 64-bit simulator reads
/// the next solo session from the driver's Documents folder.
enum DeckCorsa {
    static let app = 244210
    static let swap = "AssettoCorsa.exe=acs.exe"
    static let swapKey = "env.MADEIRA_SPAWN_SWAP"
    static let endKey = "env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT"
    static let librariesKey = "env.MADEIRA_OPTIN_DLLS"

    static func eligible(appID: Int, arguments: String, executable: String?, custom: Bool) -> Bool {
        guard appID == app, !custom, arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        guard let executable else { return true }
        let path = executable.replacingOccurrences(of: "\\", with: "/").lowercased()
        return path == "assettocorsa.exe" || path == "./assettocorsa.exe"
    }

    enum Graphics: String, Codable, CaseIterable, Sendable {
        case balanced, performance, existing
        var label: String {
            switch self {
            case .balanced: deckText("均衡 · 2× 抗锯齿", "Balanced · 2× MSAA")
            case .performance: deckText("流畅 · 关闭抗锯齿", "Performance · No MSAA")
            case .existing: deckText("沿用游戏设置", "Use game settings")
            }
        }
    }
    struct Choice: Equatable, Codable, Sendable {
        var car = "lotus_elise_sc"
        var skin = "solid_yellow"
        var track = "magione"
        var weather = "4_mid_clear"
        var graphics: Graphics = .balanced
    }
    struct Car: Identifiable, Sendable {
        let id, name: String
        let skins: [String]
    }
    struct Track: Identifiable, Sendable {
        let folder, layout, name: String
        var id: String { layout.isEmpty ? folder : folder + "/" + layout }
    }
    struct Catalog: Sendable {
        let cars: [Car]
        let tracks: [Track]
        let weather: [String]

        func resolve(_ saved: Choice?) throws -> Choice {
            guard let firstCar = cars.first, let firstTrack = tracks.first, let firstSky = weather.first else {
                throw DeckFileError.message(deckText("没有找到完整的车辆、赛道或天气文件。请在 Steam 中验证游戏文件。",
                    "No complete car, circuit or weather files were found. Verify the game files in Steam."))
            }
            var choice = saved ?? Choice()
            if !cars.contains(where: { $0.id == choice.car }) { choice.car = firstCar.id }
            if let car = cars.first(where: { $0.id == choice.car }), !car.skins.contains(choice.skin) {
                choice.skin = car.skins.first ?? ""
            }
            if !tracks.contains(where: { $0.id == choice.track }) { choice.track = firstTrack.id }
            if !weather.contains(choice.weather) { choice.weather = firstSky }
            return choice
        }
    }

    /// Folder names also become INI values. A valid Windows path component
    /// alone need not be a safe identifier in the simulator's config syntax.
    static func identifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value == value.trimmingCharacters(in: .whitespaces)
            && (try? DeckFilePath.component(value)) == value
            && value.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || " ._-+()".unicodeScalars.contains($0) }
    }

    /// Edit only the named fields. Preserve a driver's unrelated settings,
    /// the BOM and the file's line endings. Refuse ambiguous duplicate keys.
    static func edit(_ data: Data, _ changes: [String: [String: String]]) throws -> Data {
        // Foundation's UTF-8 decoder can strip an initial BOM before parsing.
        let bom = data.starts(with: [0xef, 0xbb, 0xbf]) ? "\u{feff}" : ""
        guard let text = String(data: data.dropFirst(bom.utf8.count), encoding: .utf8), !text.utf8.contains(0) else {
            throw DeckFileError.message(deckText("无法读取现有的游戏配置，原文件已保留。", "Cannot read the current game configuration. The files were preserved."))
        }
        let eol = text.contains("\r\n") ? "\r\n" : "\n"
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        var result: [String] = []
        var section = "", pending = changes, seen = Set<String>()
        func finish() {
            guard let values = pending.removeValue(forKey: section) else { return }
            for key in values.keys.sorted() { result.append(key + "=" + values[key]!) }
        }
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), let end = trimmed.firstIndex(of: "]") {
                finish()
                section = String(trimmed[..<end].dropFirst()).trimmingCharacters(in: .whitespaces).uppercased()
                if changes[section] != nil, !seen.insert(section).inserted { throw DeckFileError.duplicate }
            } else if let equal = line.firstIndex(of: "=") {
                let key = String(line[..<equal]).trimmingCharacters(in: .whitespaces).uppercased()
                if let value = changes[section]?[key] {
                    guard pending[section]?.removeValue(forKey: key) != nil else { throw DeckFileError.duplicate }
                    result.append(key + "=" + value)
                    continue
                }
            }
            result.append(line)
        }
        finish()
        for name in pending.keys.sorted() {
            result.append("[\(name)]")
            section = name
            finish()
        }
        return Data((bom + result.joined(separator: eol) + eol).utf8)
    }

    static func race(_ choice: Choice, track: Track, template: Data) throws -> Data {
        guard track.id == choice.track, [choice.car, choice.skin, choice.weather, track.folder].allSatisfy(identifier),
              track.layout.isEmpty || identifier(track.layout) else { throw DeckFileError.path }
        return try edit(template, [
            "RACE": ["MODEL":choice.car, "MODEL_CONFIG":"", "TRACK":track.folder, "CONFIG_TRACK":track.layout,
                     "CARS":"1", "RACE_LAPS":"2"],
            "CAR_0": ["MODEL":"-", "MODEL_CONFIG":"", "SKIN":choice.skin, "DRIVER_NAME":"Driver"],
            "SESSION_0": ["TYPE":"1", "NAME":"Practice", "SPAWN_SET":"PIT", "DURATION_MINUTES":"0"],
            "WEATHER": ["NAME":choice.weather],
            "REMOTE": ["ACTIVE":"0"], "REPLAY": ["ACTIVE":"0"],
            "GHOST_CAR": ["LOAD":"0", "PLAYING":"0", "RECORDING":"0"]
        ])
    }

    static func video(_ original: Data, graphics: Graphics, width: Int, height: Int) throws -> Data {
        guard graphics != .existing else { return original }
        guard (640...8192).contains(width), (360...4320).contains(height), width >= height else {
            throw DeckFileError.format
        }
        let balanced = graphics == .balanced
        return try edit(original, [
            "VIDEO": ["WIDTH":String(width), "HEIGHT":String(height), "INDEX":"0", "REFRESH":"60", "FULLSCREEN":"1",
                      "AASAMPLES":balanced ? "2" : "1", "AAQUALITY":"0", "ANISOTROPIC":balanced ? "8" : "4",
                      "SHADOW_MAP_SIZE":balanced ? "1024" : "512", "VSYNC":"0", "FPS_CAP_MS":"0"],
            "ASSETTOCORSA": ["WORLD_DETAIL":balanced ? "3" : "2"],
            "POST_PROCESS": ["ENABLED":"0"], "CUBEMAP": ["SIZE":"256", "FACES_PER_FRAME":"0"],
            "EFFECTS": ["SMOKE":"1", "RENDER_SMOKE_IN_MIRROR":"0", "MOTION_BLUR":"0"],
            "MIRROR": ["SIZE":"512", "HQ":"0"]
        ])
    }
}
