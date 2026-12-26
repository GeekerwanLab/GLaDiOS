// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main enum FileDownloadTests {
    static func run(_ link: String, resume: Data? = nil, pause: Bool = false) async throws -> DeckPatchDownload.Event {
        let url = try DeckPatchURL.parse(link)
        let (events, writer) = AsyncStream.makeStream(of: DeckPatchDownload.Event.self)
        let task = try DeckPatchDownload(url: url) { writer.yield($0) }
        defer { task.cancel(); writer.finish() }
        task.start(resume: resume)
        for await event in events {
            switch event {
            case .progress(let n, _):
                if pause && n >= 64 * 1024 { task.pause() }
            case .hashing: continue
            case .paused, .ready, .failed: return event
            }
        }
        fatalError("No final event")
    }

    static func main() async throws {
        let base = CommandLine.arguments[1]
        let expected = CommandLine.arguments[2]
        if CommandLine.arguments.count == 4 {
            switch try await run(base) {
            case .ready(let value):
                precondition(value.sha256 == expected)
                print("Public release verified",value.name,value.size)
            case .failed(let reason,_): print(reason); exit(1)
            default: fatalError()
            }
            return
        }
        for bad in ["html","missing","loop","partial"] {
            guard case .failed = try await run(base + bad) else { fatalError("Expected refusal") }
        }
        let link = base + "redirect"
        guard case .paused(let data) = try await run(link, pause:true) else { fatalError("Expected pause") }
        guard case .ready(let file) = try await run(link, resume:data) else { fatalError("Expected completed download") }
        precondition(file.sha256 == expected && file.name == "patch.zip")
        print("PASS local redirect, HTML and HTTP errors, redirect limit, pause, retry and digest")
        print(data == nil ? "Restarted (no resume data)" : "Resumed from URLSession data")
    }
}
