// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main enum FileDownloadTests {
    // Set the weak reference once, before start. Finish the stream only when
    // URLSession releases its delegate, so late callbacks are observed too.
    private final class Observer: @unchecked Sendable {
        weak var task: DeckPatchDownload?
        let writer: AsyncStream<DeckPatchDownload.Event>.Continuation
        init(_ writer: AsyncStream<DeckPatchDownload.Event>.Continuation) { self.writer = writer }
        deinit { writer.finish() }
    }

    private static func lifecycle(_ link: String, expected: String) async throws {
        enum Action: CaseIterable { case repeatStart, pauseBeforeStart, pauseHash, cancelProgress, cancelHash }
        let url = try DeckPatchURL.parse(link)
        for action in Action.allCases {
            let (events, writer) = AsyncStream.makeStream(of: DeckPatchDownload.Event.self)
            do {
                let observer = Observer(writer)
                let task = try DeckPatchDownload(url: url) { event in
                    observer.writer.yield(event)
                    // Reenter synchronously while the delegate is still delivering this event.
                    switch (action, event) {
                    case (.repeatStart, .progress): observer.task?.start()
                    case (.pauseHash, .hashing): observer.task?.pause()
                    case (.cancelProgress, .progress), (.cancelHash, .hashing): observer.task?.cancel()
                    default: break
                    }
                }
                observer.task = task
                if action == .pauseBeforeStart { task.pause() }
                task.start()
            }
            var progress = 0, hashing = false
            var completed: URL?
            for await event in events {
                precondition(completed == nil, "Event after completion: \(action)")
                switch event {
                case .progress:
                    precondition(!hashing)
                    progress += 1
                case .hashing:
                    precondition(!hashing)
                    hashing = true
                case .ready(let file):
                    precondition(hashing && file.sha256 == expected)
                    completed = file.url
                case .paused, .failed: fatalError("Unexpected terminal event: \(action)")
                }
            }
            switch action {
            case .cancelProgress: precondition(progress == 1 && !hashing && completed == nil)
            case .cancelHash: precondition(hashing && completed == nil)
            default:
                guard let completed else { fatalError("No completed file: \(action)") }
                if action == .repeatStart { precondition(progress > 0) }
                precondition(!FileManager.default.fileExists(atPath: completed.path))
            }
            print("PASS lifecycle", action)
        }
    }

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
        try await lifecycle(base + "asset", expected: expected)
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
