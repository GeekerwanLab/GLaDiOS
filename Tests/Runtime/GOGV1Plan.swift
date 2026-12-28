// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
//
// From the repository root with a restored source tree in $src:
// app="$src/app/Madeira" && tmp=$(mktemp -d)
// nice -n 19 xcrun swiftc -O -j 1 -num-threads 1 -parse-as-library \
//   "$app"/BCDContent/BCDContent{Plan,Codec,Journal,Fetch,Engine,Queue,Secrets}.swift \
//   "$app"/BCDGOG/{BCDGOGAuth,BCDGOGCatalog,BCDGOGContent,BCDGOGInstall,GOGInstallScript,GOGSetup,BCDGOGUpdate}.swift \
//   Runtime/Launch/CleanRoom/BCDGOGContentV1.swift Tests/Runtime/GOGV1Plan.swift -o "$tmp/plan" && nice -n 19 "$tmp/plan"
import Foundation

@main enum GOGV1Plan {
    typealias Item = [String: Any]
    typealias Depot = (product: String, language: String, files: [Item])

    static func file(_ path: String, _ text: String, offset: Int) -> Item {
        ["path": path, "size": text.utf8.count, "offset": offset, "hash": BCDHasher.hex(.md5, of: Data(text.utf8))]
    }

    static func plan(_ depots: [Depot], current: BCDGOGContent.Current? = nil) async throws -> (plan: BCDContentPlan, info: BCDGOGPlanInfo) {
        let key = BCDContentKey(store: "gog", id: "100")
        let build = BCDGOGBuild(id: "7", version: "1", link: URL(string: "https://example.invalid/repository.json")!, generation: 1)
        let manifests: [Item] = depots.enumerated().map { index, depot in
            ["manifest": "\(index).json", "gameIDs": [depot.product], "languages": [depot.language],
             "size": depot.files.reduce(0) { $0 + ($1["size"] as? Int ?? 0) }]
        }
        return try await BCDGOGContent.plan(key, title: "Test", build: build, preferred: [current == nil ? "fr-FR" : "en-US"],
                                            containers: false, ownedDLC: ["200", "300"], current: current) { url, _ in
            if url == build.link {
                return ["version": 1, "product": ["rootGameID": "100", "timestamp": "123", "depots": manifests]]
            }
            guard let index = Int(url.deletingPathExtension().lastPathComponent), depots.indices.contains(index) else {
                throw BCDGOGError.badReply("unexpected manifest")
            }
            return ["depot": ["files": depots[index].files]]
        }
    }

    // Each depot is valid in isolation. A matching file can still clash with a directory
    // another depot declares or implies. No plan may reach the merge step.
    static func checkConflicts(_ folder: URL) async throws {
        let pref = folder.appendingPathComponent("pref.dat")
        try Data("OLD".utf8).write(to: pref)
        let parent = folder.appendingPathComponent("Folder")
        let replacement = file("pref.dat", "NEW", offset: 1)
        let top = file("Folder", "old", offset: 5)
        let leaf = file("Folder/child.txt", "older", offset: 5)
        let dir: Item = ["path": "FOLDER/", "directory": true]
        for kind in [BCDGOGJobKind.update, .repair] {
            let current = BCDGOGContent.Current(kind: kind, folder: folder, oldDepots: [], language: "fr-FR")
            for childFirst in [false, true] {
                if childFirst {
                    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                    try Data("final".utf8).write(to: parent.appendingPathComponent("child.txt"))
                } else {
                    try Data("win".utf8).write(to: parent)
                }
                defer { try? FileManager.default.removeItem(at: parent) }
                let first: Depot = ("100", "Neutral", [replacement, childFirst ? leaf : top])
                let overlay: Depot = ("100", "French", [childFirst ? file("folder/child.txt", "final", offset: 20)
                                                                     : file("folder", "win", offset: 20)])
                for clash in childFirst ? [top] : [leaf, dir] {
                    let dlc: Depot = ("200", "Neutral", [clash])
                    for rows in [[first, dlc, overlay], [dlc, first, overlay], [dlc, overlay]] {
                        do {
                            _ = try await plan(rows, current: current)
                            preconditionFailure("Cross-depot file/directory clash reached the download plan")
                        } catch BCDContentError.pathClash {}
                    }
                }
            }
        }
    }

    static func checkDependencyProgress(_ folder: URL) async throws {
        let game = file("line.txt", "tune", offset: 1)
        let dependency = file("setup.bin", "data", offset: 1)
        try Data("data".utf8).write(to: folder.appendingPathComponent("setup.bin"))
        let key = BCDContentKey(store: "gog", id: "100")
        let build = BCDGOGBuild(id: "7", version: "1", link: URL(string: "https://example.invalid/repository.json")!, generation: 1)
        let current = BCDGOGContent.Current(kind: .repair, folder: folder, oldDepots: [], language: "*") { done, total in
            precondition(done == total && (done == 4 || done == 8))
            if done == 8 { withUnsafeCurrentTask { $0?.cancel() } }
        }
        // Cancellation at byte eight also proves the dependency read was still reported.
        let task = Task {
            _ = try await BCDGOGContent.plan(key, title: "Test", build: build, preferred: [], containers: false,
                                            redistributables: true, current: current) { url, _ in
                let hash = "3fa1240a17284533a93f091097563802"
                switch url.lastPathComponent {
                case "repository.json":
                    let depots: [Item] = [["manifest": "a.json", "gameIDs": ["100"], "languages": ["Neutral"]], ["redist": "Mini"]]
                    return ["version": 1, "product": ["rootGameID": "100", "timestamp": "123", "depots": depots]]
                case "a.json": return ["depot": ["files": [game]]]
                case "repository": return ["repository_manifest": "https://cdn.gog.com/dep.json"]
                case "dep.json": return ["depots": [["dependencyId": "Mini", "manifest": hash, "size": 4]]]
                case hash:
                    let chunk: Item = ["md5": dependency["hash"]!, "compressedMd5": hash, "size": 4, "compressedSize": 12]
                    let item: Item = ["type": "DepotFile", "path": "setup.bin", "chunks": [chunk]]
                    return ["depot": ["items": [item]]]
                default: throw BCDGOGError.badReply("unexpected manifest")
                }
            }
        }
        do {
            try await task.value
            preconditionFailure("No progress for the installed dependency")
        } catch is CancellationError {}
    }

    // Replanning a saved delta must not change its identity merely because a current
    // sibling used another spelling. A duplicate still keeps the first folder spelling.
    static func checkDeltaSpelling(_ folder: URL) async throws {
        let data = folder.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: data.appendingPathComponent("existing"))
        let sibling = file("data/existing", "keep", offset: 20)
        let needed = file("DATA/new", "new", offset: 24)
        let base = file("Audio/V.txt", "base", offset: 30)
        let localized = file("audio/v.txt", "text", offset: 40)
        for kind in [BCDGOGJobKind.update, .repair] {
            let current = BCDGOGContent.Current(kind: kind, folder: folder, oldDepots: [], language: "fr-FR")
            let reference = try await plan([("100", "Neutral", [needed])], current: current)
            let actual = try await plan([("100", "Neutral", [sibling, needed])], current: current)
            precondition(actual.plan.identity == reference.plan.identity)
            precondition(actual.plan.files.map(\.path) == ["DATA/new"] && actual.info.installBytes == 7)
            let overlay: [Depot] = [("100", "Neutral", [base]), ("100", "French", [localized])]
            let fresh = try await plan(overlay)
            let delta = try await plan(overlay, current: current)
            precondition(delta.plan.identity == fresh.plan.identity)
            precondition(delta.plan.files.map(\.path) == ["Audio/v.txt"])
        }
    }

    static func main() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        try await checkDeltaSpelling(folder)
        let line = folder.appendingPathComponent("line.txt")
        let shared = folder.appendingPathComponent("shared.txt")
        try Data("tune".utf8).write(to: line)
        try Data("data".utf8).write(to: shared)

        var support = file("100/app/line.txt", "fallback", offset: 20)
        support["support"] = true
        let depots: [Depot] = [
            ("100", "Neutral", [file("Line.txt", "base", offset: 1), file("shared.txt", "data", offset: 5), support]),
            ("100", "French", [file("/line.TXT", "tune", offset: 10)]),
            ("100", "English", [file("line.txt", "text", offset: 14)]),
            ("200", "Neutral", [file("SHARED.txt", "data", offset: 2)])
        ]
        let install = try await plan(depots)
        precondition(install.plan.totalBytes == 8 && install.plan.chunks.map(\.rangeStart) == [10, 2])
        precondition(install.info.language == "fr-FR" && install.info.dlc == ["200"])

        // The localized file already matches. Neither the base nor support copy should replace it.
        let repair = BCDGOGContent.Current(kind: .repair, folder: folder, oldDepots: [], language: "fr-FR") { done, total in
            precondition(total == 8 && done <= total)
        }
        let unchanged = try await plan(depots, current: repair)
        precondition(unchanged.plan.files.isEmpty && unchanged.plan.chunks.isEmpty)
        precondition(unchanged.info.installBytes == 8 && unchanged.info.supportFiles == 1)

        // The base copy matches but the final one does not. Only the localized file is needed.
        try Data("base".utf8).write(to: line)
        let update = BCDGOGContent.Current(kind: .update, folder: folder, oldDepots: [], language: "fr-FR")
        let changed = try await plan(depots, current: update)
        precondition(changed.plan.files.map(\.path) == ["line.TXT"] && changed.plan.chunks.map(\.rangeStart) == [10])
        precondition(changed.plan.downloadBytes == 4 && changed.info.installBytes == 8)

        // A second DLC replaces the shared file with a split file. Only its manifest is needed.
        try Data("tune".utf8).write(to: line)
        let piece = BCDGOGContent.v1Piece
        let split: Item = ["path": "shared.txt", "size": Int(piece + 1), "offset": 11, "hash": String(repeating: "a", count: 32)]
        let expanded = try await plan(depots + [("300", "Neutral", [split])], current: update)
        precondition(expanded.info.dlc == ["200", "300"] && expanded.info.installBytes == 4 + piece + 1)
        precondition(expanded.plan.chunks.map(\.rangeStart) == [11, 11 + piece] && expanded.plan.parts.map(\.length) == [piece, 1])
        precondition(expanded.plan.chunks.allSatisfy { $0.group == "v1:300:123" })

        // A repeat inside the same manifest has the same precedence rule.
        let repeated = [file("line.txt", "base", offset: 1), file("LINE.TXT", "tune", offset: 5)]
        let local = try await plan([("100", "Neutral", repeated)], current: update)
        precondition(local.plan.files.isEmpty && local.info.installBytes == 4)

        // Cancel on the first verification read in the only depot, including when it is the last read.
        for tail in [0, 128] {
            let files = [file("line.txt", "tune", offset: 1)] + (0..<tail).map { file("extra\($0).txt", "data", offset: 5) }
            let task = Task {
                let current = BCDGOGContent.Current(kind: .repair, folder: folder, oldDepots: [], language: "*") { _, _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                _ = try await plan([("100", "Neutral", files)], current: current)
            }
            do {
                try await task.value
                preconditionFailure("A cancelled repair returned a plan")
            } catch is CancellationError {}
        }
        try await checkConflicts(folder)
        try await checkDependencyProgress(folder)
        print("GOG v1 plan checks passed")
    }
}
