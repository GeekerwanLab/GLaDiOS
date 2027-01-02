// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// Read an installed copy, including external Steam libraries, without
/// following links from mods. Only the single driver's cfg folder is writable.
extension DeckCorsa {
    struct Files: Sendable {
        let game: DeckFileRoot
        let drive: URL
        private let backup = "Assetto Corsa · Quick Drive"

        private func data(_ root: DeckFileRoot, _ path: String, limit: Int = 256 * 1024) throws -> Data? {
            let file = try DeckFilePath(path)
            guard let stamp = try root.stamp(file) else { return nil }
            guard !stamp.directory, stamp.size <= limit else { throw DeckFileError.limit }
            let stream = try root.read(.init(path: file, stamp: stamp))
            defer { try? stream.close() }
            let bytes = try stream.read(upToCount: limit + 1) ?? Data()
            guard bytes.count == stamp.size, try root.stamp(file) == stamp else { throw DeckFileError.changed }
            return bytes
        }

        private func required(_ path: String) throws -> Data {
            guard let bytes = try data(game, path), !bytes.isEmpty else {
                throw DeckFileError.message(deckText("找不到游戏自带的配置文件。请验证游戏文件后重试。",
                    "A default configuration file is missing. Verify the game files and retry."))
            }
            return bytes
        }

        private func installed(_ file: String) -> Bool {
            guard let stamp = try? game.stamp(DeckFilePath(file)) else { return false }
            return !stamp.directory && stamp.size > 0
        }

        private func folders(_ path: String) throws -> [String] {
            let root = try DeckFilePath(path)
            return try game.withFolder(root) { fd in
                let names = try DeckFileRoot.names(fd, limit: 4096, cancellable: true)
                return names.filter {
                    identifier($0) && !$0.hasPrefix(".") && (try? DeckFileRoot.stamp(fd, $0)?.directory) == true
                }.sorted()
            }
        }

        private func title(_ path: String, fallback: String) -> String {
            struct Label: Decodable { let name: String }
            if let bytes = try? data(game, path),
               let name = try? JSONDecoder().decode(Label.self, from: bytes).name.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty, name.count <= 100, name.rangeOfCharacter(from: .controlCharacters) == nil {
                return name
            }
            return fallback.replacingOccurrences(of: "_", with: " ")
        }

        private func hasCarModel(_ dir: String, _ name: String) -> Bool {
            if installed(dir + "/\(name).kn5") { return true }
            guard let entries = try? game.list(DeckFilePath(dir), forDisplay: false).items else { return false }
            return entries.contains {
                $0.ext == "kn5" && $0.stamp.size > 0 && $0.name.lowercased() != "collider.kn5"
            }
        }

        private func car(_ name: String) -> Car? {
            let dir = "content/cars/\(name)"
            guard identifier(name), installed(dir + "/data.acd") || installed(dir + "/data/car.ini"),
                  hasCarModel(dir, name),
                  let skins = try? folders(dir + "/skins"), !skins.isEmpty else { return nil }
            return Car(id: name, name: title(dir + "/ui/ui_car.json", fallback: name), skins: skins)
        }

        private func layouts(_ folder: String) throws -> [Track] {
            guard identifier(folder) else { return [] }
            let dir = "content/tracks/" + folder
            // Unowned DLC also has a ui folder. Require the actual model files.
            let items = try game.list(DeckFilePath(dir), forDisplay: false).items
            let models = Set(items.filter { $0.ext == "kn5" && $0.stamp.size > 0 }.map { $0.name.lowercased() })
            guard !models.isEmpty else { return [] }
            return items.compactMap { item -> Track? in
                let name = item.name
                guard name == "models.ini" || (name.hasPrefix("models_") && name.hasSuffix(".ini")) else { return nil }
                let layout = name == "models.ini" ? "" : String(name.dropFirst(7).dropLast(4))
                guard layout.isEmpty ? name == "models.ini" : identifier(layout),
                      let bytes = try? data(game, item.path.string), let text = String(data: bytes, encoding: .utf8) else { return nil }
                let resources = text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
                    let fields = line.split(separator: "=", maxSplits: 1)
                    guard fields.count == 2, fields[0].trimmingCharacters(in: .whitespaces).uppercased() == "FILE" else { return nil }
                    return fields[1].trimmingCharacters(in: .whitespaces).lowercased()
                }
                guard !resources.isEmpty, resources.allSatisfy(models.contains) else { return nil }
                let sub = layout.isEmpty ? "" : layout + "/"
                guard (try? game.stamp(DeckFilePath(dir + "/" + sub + "data"))?.directory) == true else { return nil }
                let display = title(dir + "/ui/" + sub + "ui_track.json",
                                    fallback: layout.isEmpty ? folder : folder + " · " + layout)
                return Track(folder: folder, layout: layout, name: display)
            }
        }

        func catalog() throws -> Catalog {
            guard installed("acs.exe"), installed("AssettoCorsa.exe") else {
                throw DeckFileError.message(deckText("缺少 AssettoCorsa.exe 或 acs.exe。请在 Steam 中验证游戏文件。",
                    "AssettoCorsa.exe or acs.exe is missing. Verify game files in Steam."))
            }
            let cars = try folders("content/cars").compactMap { name -> Car? in
                try Task.checkCancellation()
                return car(name)
            }
            let tracks = try folders("content/tracks").flatMap { folder in
                try Task.checkCancellation()
                return try layouts(folder)
            }
            let sky = try folders("content/weather").filter { installed("content/weather/" + $0 + "/weather.ini") }
            return Catalog(cars: cars.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                           tracks: tracks.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                           weather: sky)
        }

        private func profile(create: Bool) throws -> DeckFileRoot? {
            let users = try DeckFileRoot(base: drive, relative: DeckFilePath("users"), windows: #"C:\users"#)
            let parts = ["mobile", "Documents", "Assetto Corsa"]
            func ensure(_ fd: Int32, _ names: ArraySlice<String>) throws -> Bool {
                guard let name = names.first else { return true }
                if !create, try DeckFileRoot.stamp(fd, name) == nil { return false }
                return try DeckFileRoot.folder(fd, name, create: create) { try ensure($0, names.dropFirst()) }
            }
            guard try users.withRoot({ try ensure($0, parts[...]) }) else { return nil }
            return try DeckFileRoot(base: drive, relative: DeckFilePath("users/mobile/Documents/Assetto Corsa"),
                                    windows: #"C:\users\mobile\Documents\Assetto Corsa"#)
        }

        func latest() throws -> DeckFilePlan? {
            guard let profile = try profile(create: false),
                  let plan = try DeckFilePlan.latest(profile), plan.record.title == backup else { return nil }
            return plan
        }

        /// Delay staging until Steam has finished its preflight. The sheet's
        /// choices are identifiers, never paths to read or save unconditionally.
        func prepare(_ choice: Choice, display: DeckDisplayPolicy.Mode,
                     makeBatch: (DeckFileRoot, String) throws -> DeckFileBatch = {
                         try DeckFileBatch($0, title: $1)
                     }) throws -> DeckFilePlan? {
            let parts = choice.track.split(separator: "/", omittingEmptySubsequences: false)
            guard installed("acs.exe"), installed("AssettoCorsa.exe"),
                  let first = parts.first, parts.count <= 2, identifier(String(first)),
                  let track = try layouts(String(first)).first(where: { $0.id == choice.track }),
                  let car = car(choice.car), car.skins.contains(choice.skin),
                  identifier(choice.weather), installed("content/weather/" + choice.weather + "/weather.ini"),
                  let user = try profile(create: true) else { throw DeckFileError.changed }
            let cfg = try DeckFilePath("cfg")
            let directory = try user.stamp(cfg)
            let batch = try makeBatch(user, backup)
            // A concurrent import must never turn a first-run seed into an
            // overwrite. Reserve a new directory in the plan, not on disk.
            if directory == nil {
                do { try batch.directory(cfg, requireNew: true) }
                catch DeckFileError.duplicate { throw DeckFileError.changed }
            }
            var changed = false
            // Wine can launch the simulator before the .NET launcher has ever
            // initialized Documents. Seed only the game's own missing defaults.
            let keys = ["assists", "audio", "camera_manager", "camera_onboard", "controls", "ff_post_process",
                        "gameplay", "launcher", "oculus", "openvr", "python", "race", "replay", "showroom_start",
                        "time_limited_test", "trackir", "triple_screen", "video"]
            for key in keys {
                try Task.checkCancellation()
                let path = "cfg/\(key).ini"
                let current = directory == nil ? nil : try data(user, path)
                let output: Data
                switch key {
                case "race":
                    // The user's previous race may be online or have opponents.
                    // Build a fresh single-car practice from the installed template.
                    output = try race(choice, track: track, template: required(path))
                case "video":
                    output = try video(current ?? required(path), graphics: choice.graphics,
                                       width: display.w, height: display.h)
                default:
                    // In particular, launcher.ini owns the game language. Copy
                    // its exact template only when the player has no file.
                    guard current == nil, let template = try data(game, path) else { continue }
                    output = template
                }
                guard output != current else { continue }
                try batch.file(DeckFilePath(path), size: Int64(output.count)) { try $0.write(contentsOf: output) }
                // Never apply a result derived from an older file if another
                // writer replaced it during staging. commit also checks stamps.
                guard try user.stamp(cfg) == directory else { throw DeckFileError.changed }
                if directory != nil, try data(user, path) != current { throw DeckFileError.changed }
                changed = true
            }
            return changed ? try batch.finish() : nil
        }
    }
}
