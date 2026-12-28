// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Run with python3 -B Tests/Runtime/gog_resume.py <restored source root>.
import Foundation

@MainActor final class Replies {
    typealias Item = [String: Any]
    var generation = 1, buildID = "7"
    var omitOverlay = false, failOwned = false
    var queries = [URL]()

    func json(_ url: URL, signedIn: Bool, limit: Int) async throws -> Item {
        queries.append(url)
        if url == BCDGOGContent.buildsURL("100") {
            return ["items": [["generation": generation, "build_id": buildID, "link": "https://cdn.gog.com/test.json"] as Item]]
        }
        if url == BCDGOGContent.ownedURL {
            if failOwned { throw URLError(.timedOut) }
            return ["owned": ["100"]]
        }
        func file(_ path: String, _ text: String, _ offset: Int) -> Item {
            ["path": path, "size": text.utf8.count, "offset": offset, "hash": BCDHasher.hex(.md5, of: Data(text.utf8))]
        }
        let hash = String(repeating: "a", count: 32)
        switch url.lastPathComponent {
        case "test.json" where generation == 2:
            return ["version": 2, "baseProductId": "100", "depots": [["manifest": hash, "productId": "100"]]]
        case hash:
            let chunk: Item = ["md5": hash, "compressedMd5": hash, "size": 1, "compressedSize": 9]
            return ["depot": ["items": [["type": "DepotFile", "path": "a", "chunks": [chunk]] as Item]]]
        case "test.json":
            let depots: [Item] = ["Neutral", "French"].map { ["manifest": $0 + ".json", "gameIDs": ["100"], "languages": [$0]] }
            return ["version": 1, "product": ["rootGameID": "100", "timestamp": "123", "depots": depots]]
        case "Neutral.json":
            return ["depot": ["files": [file("a", "A", 0), file("voice", "NEU", 1), file("b", "B", 4)]]]
        case "French.json":
            return ["depot": ["files": omitOverlay ? [] : [file("voice", "FRA", 5)]]]
        default: throw BCDGOGError.badReply("unexpected fixture request")
        }
    }
}

@main @MainActor final class Driver: BCDContentDriver {
    struct Record {
        let hostFolder: URL?
        let language = "fr-FR", depots = [String](), dlc = [String]()
    }
    enum DockInstallers { static let bundleHasMsiexec = false }
    enum Locale { static let preferredLanguages = ["fr-FR"] }
    static let dlc = true, containers = false, redistributables = false
    static var folder: URL!
    let store = "gog", storeTitle = "GOG", api = Replies()
    let key = BCDContentKey(store: "gog", id: "100")
    var installs = [String: Record](), requested = [String: BCDGOGJobKind]()
    unowned let queue: BCDContentQueue
    init(_ queue: BCDContentQueue) { self.queue = queue }

    func product(_ id: String) -> BCDGOGProduct? { nil }
    func blocker(_ key: BCDContentKey) -> String? { nil }
    func root(for key: BCDContentKey) -> BCDInstallRoot { .init(drive: "C", folder: "Games") }
    func options(for plan: BCDContentPlan) -> BCDContentOptions { .init() }
    func finish(_ plan: BCDContentPlan, stage: URL) async throws { preconditionFailure() }
    func cancelled(_ key: BCDContentKey) { preconditionFailure() }
    func source(for plan: BCDContentPlan) async throws -> BCDChunkSource {
        // Stop after the real queue has compared identities and saved the plan, before any transfer.
        queue.pause(plan.key)
        throw CancellationError()
    }

    func resume() async throws -> BCDContentPlan {
        api.queries.removeAll()
        queue.enqueue(key, title: "Test")
        while queue.hasWork { try await Task.sleep(nanoseconds: 1_000_000) }
        if api.failOwned {
            guard case .failed = queue.job(key)?.state else { preconditionFailure("Expected a retryable query failure") }
        } else {
            precondition(queue.job(key)?.state == .paused)
        }
        return queue.loadPlan(key)!
    }

    func check(_ generation: Int, _ kind: BCDGOGJobKind) async throws {
        api.generation = generation
        let delta = generation == 1 && kind != .install
        if kind != .install {
            installs[key.id] = Record(hostFolder: Self.folder)
            requested[key.id] = kind
            try Data("FRA".utf8).write(to: Self.folder.appendingPathComponent("voice"))
        }
        // Seed the old planner's wrong result, including an identity binding when the driver writes one.
        api.omitOverlay = delta
        let old = try await resume()
        requested.removeAll()
        api.omitOverlay = false
        let plan = try await resume()
        let builds = BCDGOGContent.buildsURL(key.id)
        guard delta else {
            precondition(api.queries == [builds] && plan.identity == old.identity)
            api.buildID = "8"
            let newer = try await resume()
            precondition(newer.version == "8" && newer.identity != old.identity)
            return
        }
        precondition(old.files.map(\.path) == ["a", "voice", "b"])
        precondition(plan.files.map(\.path) == ["a", "b"] && plan.identity != old.identity, "Reused a stale generation-1 plan")
        precondition(pending(key.id)?.kind == kind && pending(key.id)?.installBytes == 5)

        // The next resume must recheck even the new plan. A timeout must preserve the completed first chunk.
        let stage = queue.stage(key, root: root(for: key))!
        let part = stage.appendingPathComponent("a")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        try Data("A".utf8).write(to: part)
        let journal = queue.jobFolder(key).appendingPathComponent("journal")
        _ = try BCDContentJournal(url: journal, identity: plan.identity, keep: [0])
        let saved = try Data(contentsOf: pendingURL(key.id))
        for failing in [true, false] {
            api.failOwned = failing
            let next = try await resume()
            precondition(next.identity == plan.identity)
            precondition(api.queries.prefix(2) == [builds, BCDGOGContent.ownedURL])
            precondition(failing ? api.queries.count == 2 : api.queries.last?.lastPathComponent == "French.json")
            if failing { precondition((try? Data(contentsOf: pendingURL(key.id))) == saved) }
            precondition((try? Data(contentsOf: part)) == Data("A".utf8))
            precondition(BCDContentJournal.load(journal, identity: plan.identity, chunkCount: plan.chunks.count) == [0])
        }
    }

    static func main() async throws {
        let tmp = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        BCDInstallRoot.hostDrive = { _ in folder }
        for generation in [1, 2] {
            for kind in [BCDGOGJobKind.update, .repair, .install] {
                folder = tmp.appendingPathComponent("\(generation)-\(kind.rawValue)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let queue = BCDContentQueue(folder: folder.appendingPathComponent("queue"))
                let driver = Driver(queue)
                queue.register(driver)
                try await driver.check(generation, kind)
                precondition(!queue.hasWork)
            }
        }
        print("GOG resume checks passed")
    }
}
