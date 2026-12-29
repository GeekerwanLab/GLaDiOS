// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

import Accelerate
import CryptoKit
import Foundation
import ImageIO
import os
import Synchronization

// check.sh appends the restored loader and decoder to this file.
enum UIApplication {
    static let didReceiveMemoryWarningNotification = Notification.Name("UIApplicationDidReceiveMemoryWarningNotification")
}

final class UIImage: Sendable {
    let cgImage: CGImage?
    init(cgImage: CGImage) { self.cgImage = cgImage }
    var size: CGSize { CGSize(width: cgImage!.width, height: cgImage!.height) }
}

final class NSCache<Key: AnyObject, Value: AnyObject> {
    let cache = Foundation.NSCache<Key, Value>()
    var totalCostLimit = 0 { didSet { cache.totalCostLimit = totalCostLimit } }
    var evict = false
    var lastCost = 0
    func object(forKey key: Key) -> Value? { cache.object(forKey: key) }
    func removeAllObjects() { cache.removeAllObjects() }
    func setObject(_ object: Value, forKey key: Key, cost: Int) {
        lastCost = cost
        cache.setObject(object, forKey: key, cost: cost)
        if evict { removeAllObjects() }
    }
}

enum BCDArtFiles {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static func name(for url: URL) -> String { url.lastPathComponent }
    static func canCacheDownload(_ data: Data) -> Bool { ArtworkDecoder.canCacheDownload(data) }
    static func download(for url: URL, refresh: Bool) async -> Response {
        precondition(refresh)
        return await fetch(for: url)
    }
    static let png: Data = {
        let canvas = CGContext(data: nil, width: 1024, height: 512, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, canvas.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(dest))
        return data as Data
    }()

    // Even a cancelled read stays blocked until released, to force late completions.
    typealias Response = (data: Data?, absent: Bool)
    @MainActor static var pending: [(URL, CheckedContinuation<Response, Never>)] = []
    @MainActor static var calls = 0
    @MainActor static func fetch(for url: URL) async -> Response {
        calls += 1
        return await withCheckedContinuation { pending.append((url, $0)) }
    }
    @MainActor static func reply(_ url: URL, _ data: Data? = png, absent: Bool = false) async {
        while pending.isEmpty { await Task.yield() }
        let (requested, continuation) = pending.removeFirst()
        precondition(requested == url)
        continuation.resume(returning: (data, absent))
    }

    static let widths = Mutex<[Int]>([])
    static let probes = Mutex<[[URL]]>([])
    static let previewGate = Mutex<DispatchSemaphore?>(nil)
    static let wide: Data = {
        let canvas = CGContext(data: nil, width: 2048, height: 512, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, canvas.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(dest))
        return data as Data
    }()
    static func previewData(_ urls: [URL]) -> Data? {
        precondition(!Thread.isMainThread)
        if let gate = previewGate.withLock({ $0 }) {
            precondition(gate.wait(timeout: .now() + 10) == .success)
        }
        probes.withLock { $0.append(urls) }
        return urls.first?.lastPathComponent == "wide" ? wide : png
    }
    static let gate = Mutex<DispatchSemaphore?>(nil)
    static func decode(_ data: Data, pixels: CGSize, fit: BCDArt.Fit, shape: CGFloat?,
                       preview: Bool = false) -> (image: CGImage, full: Bool, capped: Bool)? {
        precondition(!Thread.isMainThread)
        let pause = gate.withLock { current in
            defer { current = nil }
            return current
        }
        widths.withLock { $0.append(Int(pixels.width)) }
        if let pause { precondition(pause.wait(timeout: .now() + 10) == .success) }
        return ArtworkDecoder.decode(data, pixels: pixels, fit: fit, shape: shape, preview: preview)
    }
}

extension BCDArt {
    static let budget = 8_000_000

    func exercise() async {
        typealias IO = BCDArtFiles
        let cover = URL(fileURLWithPath: "/cover")
        let header = URL(fileURLWithPath: "/header")
        func load(_ side: Int, _ urls: [URL] = [cover], fit: Fit = .fill,
                  glow: Bool = false, shape: CGFloat? = nil) -> Task<Loaded?, Never> {
            Task { await self.load(urls, pixels: CGSize(width: side, height: side), fit: fit, glow: glow, shape: shape) }
        }
        func subscribed(_ count: Int) async {
            while running.values.first?.waiters.count != count || IO.pending.isEmpty { await Task.yield() }
        }
        func check(_ calls: Int, _ widths: [Int]) {
            precondition(running.isEmpty && IO.pending.isEmpty && IO.calls == calls)
            IO.widths.withLock { precondition($0 == widths); $0 = [] }
            IO.calls = 0
        }

        for side in [48, 192] {
            purge()
            memory.evict = side == 48
            let first = load(48)
            await subscribed(1)
            let others = (0..<16).map { load(side, glow: $0.isMultiple(of: 2)) }
            await subscribed(17)
            await IO.reply(cover)
            let initial = await first.value!
            precondition(initial.glow == nil && initial.image.size.height == CGFloat(side))
            for (index, job) in others.enumerated() {
                let result = await job.value!
                precondition(result.image === initial.image && (result.glow != nil) == index.isMultiple(of: 2))
            }
            precondition((cached([cover], glow: true) == nil) == memory.evict)
            check(1, [side])
        }

        // The library can receive a warning before the first game starts.
        // Only the cache should let go. Visible and in-flight cards still work.
        do {
            purge()
            let first = load(48)
            await IO.reply(cover)
            let visible = await first.value!
            precondition(cached([cover], glow: false)?.image === visible.image)
            let next = load(64, [header])
            await subscribed(1)
            NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
            precondition(cached([cover], glow: false) == nil && visible.image.size.height == 48)
            await IO.reply(header)
            let shown = await next.value
            precondition(shown?.image.size.height == 64)
            check(2, [48,64])
        }

        // A card and a hero can repeat the same URL in different lists.
        // Read it once, decode each size, and cancel only after both leave.
        for remaining in 0...2 {
            purge()
            let url = URL(string: "https://example.invalid/shared")!
            let first = load(48, [url, url])
            await subscribed(1)
            let owner = fetching[url]!.task!
            let other = load(96, [url, url, url])
            while fetching[url]?.readers.count != 1 && IO.calls == 1 { await Task.yield() }
            precondition(IO.calls == 1)
            if remaining < 2 {
                first.cancel()
                _ = await first.value
                precondition(!owner.isCancelled)
            }
            if remaining == 0 {
                other.cancel()
                _ = await other.value
                precondition(owner.isCancelled && fetching.isEmpty)
                let fresh = load(64, [url])
                while IO.calls < 2 { await Task.yield() }
                await IO.reply(url) // The cancelled read returns after remount.
                await owner.value
                precondition(fetching[url] != nil)
                await IO.reply(url)
                let image = await fresh.value
                precondition(image?.image.size.height == 64)
                check(2, [64])
            } else {
                await IO.reply(url)
                let small = await first.value, large = await other.value
                precondition(small?.image.size.height == (remaining == 2 ? 48 : nil))
                precondition(large?.image.size.height == 96)
                IO.widths.withLock { $0.sort() }
                check(1, remaining == 2 ? [48, 96] : [96])
            }
            precondition(fetching.isEmpty)
        }

        // A delayed preferred source permits one shared provisional image.
        // It cannot populate the final cache, alter retry state or reach a cancelled waiter.
        purge()
        let remote = URL(string: "https://example.invalid/preferred")!
        let sources = [remote, remote, header]
        var previews = [UIImage]()
        func tile() -> Task<Loaded?, Never> {
            Task {
                await self.load(sources, pixels: CGSize(width: 96, height: 144), fit: .fill, glow: false, shape: 2.0 / 3) {
                    previews.append($0)
                }
            }
        }
        let a = tile(), b = tile()
        await subscribed(2)
        let reader = running.values.first!.previewTask!
        await reader.value
        precondition(previews.count == 2 && previews[0] === previews[1] && previews[0].size.width == 96)
        precondition(cached(sources, glow: false) == nil && missing.candidates(sources) == [remote, header])
        let lateTile = tile()
        await subscribed(3)
        precondition(previews.count == 3 && previews[2] === previews[0])
        await IO.reply(remote)
        let preferredTile = await a.value!, secondTile = await b.value!, lateResult = await lateTile.value!
        precondition(preferredTile.image !== previews[0] && preferredTile.image === secondTile.image && lateResult.image === preferredTile.image)
        check(1, [96, 96])

        for clear in [false, true] {
            purge()
            let pause = DispatchSemaphore(value: 0)
            IO.gate.withLock { $0 = pause }
            let stale = tile()
            await subscribed(1)
            let flight = running.values.first!
            while IO.widths.withLock({ $0.isEmpty }) { await Task.yield() }
            if clear { purge() } else { stale.cancel() }
            let value = await stale.value
            precondition(value == nil && flight.previewTask!.isCancelled)
            let fresh = tile()
            while IO.pending.count < 2 { await Task.yield() }
            await IO.reply(remote, nil, absent: true)
            await IO.reply(remote)
            // Finish the new load before releasing the old preview reader.
            let result = await fresh.value
            pause.signal()
            await flight.previewTask!.value
            await flight.task!.value
            precondition(result != nil && previews.count == 3 && missing.candidates(sources) == [remote, header])
            check(2, [96, 96])
        }
        IO.probes.withLock { precondition($0 == Array(repeating: [remote, header], count: 3)) }

        // A tall viewport asks the wide picture to fill its height. Limit
        // only the preview, including when the same bytes eventually win.
        purge()
        let wide = URL(string: "https://example.invalid/wide")!
        let hero = Task {
            await self.load([wide, header], pixels: CGSize(width: 960, height: 512), fit: .fill, glow: false, shape: 1920.0 / 620) {
                previews.append($0)
            }
        }
        await subscribed(1)
        await running.values.first!.previewTask!.value
        precondition(previews.count == 4 && previews.last?.size == CGSize(width: 1920, height: 480))
        await IO.reply(wide, IO.wide)
        let finalHero = await hero.value
        precondition(finalHero?.image.size == CGSize(width: 2048, height: 512))
        check(1, [960, 960])

        precondition(retained([wide, header], for: [remote, wide]) == nil)

        // Catalog metadata prepends a new URL to a tile already on screen.
        // A new cache key must not make us decode the old picture as a preview.
        let legacy = URL(string: "https://example.invalid/legacy")!
        let prior = [legacy, header], enriched = [remote, legacy, header]
        for fail in [false, true] {
            purge()
            let initial = load(96, prior)
            await IO.reply(legacy)
            let shown = await initial.value!.image
            precondition(retained(prior, for: enriched) === shown)
            precondition(retained(prior, for: [cover, legacy]) == nil)
            precondition(retained(prior, for: [remote, wide, legacy]) == nil)
            precondition(retained(prior, for: [remote, wide]) == nil)
            missing.failed([legacy])
            precondition(retained(prior, for: enriched) == nil)
            missing.reset()
            var received = [UIImage]()
            func enrich() -> Task<Loaded?, Never> {
                Task {
                    await self.load(enriched, pixels: CGSize(width: 96, height: 96), fit: .fill, glow: true, prior: prior) {
                        received.append($0)
                    }
                }
            }
            // A non-visual subscriber may already be waiting for the final image.
            let earlier = fail ? load(96, enriched) : nil
            if earlier != nil { await subscribed(1) }
            let lead = enrich()
            await subscribed(fail ? 2 : 1)
            let follow = enrich()
            await subscribed(fail ? 3 : 2)
            precondition(running.values.first!.previewTask == nil && cached(enriched, glow: false) == nil)
            precondition(received.count == 2 && received.allSatisfy { $0 === shown })
            lead.cancel()
            let cancelled = await lead.value
            precondition(cancelled == nil)
            if fail {
                await IO.reply(remote, nil, absent: true)
                await IO.reply(legacy, IO.wide)
            } else {
                await IO.reply(remote, IO.wide)
            }
            let final = await follow.value!
            if let earlier {
                let same = await earlier.value
                precondition(same?.image === final.image)
            }
            precondition(final.image !== shown && final.image.size.width == 384 && final.glow != nil)
            precondition(cached(enriched, glow: false)?.image === final.image)
            check(fail ? 3 : 2, [96, 96])
            purge()
            precondition(retained(prior, for: enriched) == nil)
        }

        // Joining with a known fallback can deliver a preview in the same
        // main-actor turn as cancellation. Do not yield between the two.
        for cancelFirst in [false, true] {
            purge()
            let warm = load(96, prior)
            await IO.reply(legacy)
            let existing = await warm.value!.image
            // Start without a visual subscriber so the preview timer cannot
            // deliver the warm image before the synchronous join under test.
            let seed = load(96, enriched)
            await subscribed(1)
            var firstPreviews = 0, joinedPreviews = 0
            let size = CGSize(width: 96, height: 96)
            let first = Task {
                await self.load(enriched, pixels: size, fit: .fill, glow: false) { image in
                    precondition(image === existing)
                    firstPreviews += 1
                }
            }
            await subscribed(2)
            precondition(running.values.first!.previewTask == nil)
            seed.cancel()
            await subscribed(1)
            precondition(firstPreviews == 0)
            if cancelFirst { first.cancel() }
            let reply = Task { await IO.reply(remote, IO.wide) }
            let joined = await self.load(enriched, pixels: size, fit: .fill, glow: false, prior: prior) { image in
                precondition(image === existing)
                joinedPreviews += 1
            }
            await reply.value
            let discarded = await seed.value
            precondition(discarded == nil)
            let previous = await first.value
            precondition(firstPreviews == (cancelFirst ? 0 : 1) && joinedPreviews == 1)
            precondition(joined != nil && joined?.image !== existing)
            precondition(cancelFirst ? previous == nil : previous?.image === joined?.image)
            check(2, [96, 96])
        }

        // A remounted card has no prior list. Its second choice is still cached.
        // Use it only as a preview; a replacement on disk must still win on failure.
        purge()
        let oldTile = load(96, prior)
        await IO.reply(legacy)
        let seen = await oldTile.value!.image
        var remounted = [UIImage]()
        let next = Task {
            await self.load(enriched, pixels: CGSize(width: 96, height: 96), fit: .fill, glow: false) {
                remounted.append($0)
            }
        }
        await subscribed(1)
        await running.values.first!.previewTask!.value
        precondition(remounted.count == 1 && remounted.first === seen && cached(enriched, glow: false) == nil)
        await IO.reply(remote, nil)
        await IO.reply(legacy, IO.wide)
        let fresh = await next.value!
        precondition(fresh.image !== seen && fresh.image.size.width == 384)
        check(3, [96, 96])

        // A live hero can survive immediate eviction. Re-read the selected file
        // before reuse, and never promote an old image over different bytes.
        purge()
        memory.evict = true
        let heroRatio: CGFloat = 1920.0 / 620
        let opening = load(128, [remote], shape: heroRatio)
        await IO.reply(remote)
        let originalHero = await opening.value!.image
        let resize = load(127, [remote], shape: heroRatio)
        await IO.reply(remote)
        let resized = await resize.value!
        precondition(resized.image === originalHero && cached([remote], glow: false) == nil)
        let changed = load(127, [remote], shape: heroRatio)
        await IO.reply(remote, IO.wide)
        let replacement = await changed.value!.image
        precondition(replacement !== originalHero && replacement.size.width == 512)
        check(3, [128, 127])
        purge()
        memory.evict = false
        let reopen = load(127, [remote], shape: heroRatio)
        await IO.reply(remote, IO.wide)
        let reopened = await reopen.value!
        precondition(reopened.image !== replacement)
        check(1, [127])

        // A fast 404 hands the file to the regular worker. Holding that
        // decode beyond the preview delay must not start a second copy.
        purge()
        // If the preview timer fires early, hold its disk read until the
        // regular worker has cancelled it and entered the decoder.
        let readPermit = DispatchSemaphore(value: 0)
        IO.previewGate.withLock { $0 = readPermit }
        let holdFallback = DispatchSemaphore(value: 0)
        IO.gate.withLock { $0 = holdFallback }
        let direct = tile()
        await subscribed(1)
        let directFlight = running.values.first!
        await IO.reply(remote, nil, absent: true)
        await IO.reply(header)
        while IO.widths.withLock({ $0.isEmpty }) { await Task.yield() }
        readPermit.signal()
        await directFlight.previewTask!.value
        IO.previewGate.withLock { $0 = nil }
        precondition(directFlight.previewTask!.isCancelled && previews.count == 4)
        holdFallback.signal()
        let fallbackTile = await direct.value
        precondition(fallbackTile != nil)
        check(2, [96])

        // Upgrade after the small preview was delivered. The late subscriber
        // shares it until the single sharp final image is ready.
        purge()
        let firstTile = tile()
        await subscribed(1)
        await running.values.first!.previewTask!.value
        let bigger = Task {
            await self.load(sources, pixels: CGSize(width: 384, height: 576), fit: .fill, glow: true, shape: 2.0 / 3) {
                previews.append($0)
            }
        }
        await subscribed(2)
        precondition(previews.count == 6 && previews[4] === previews[5])
        firstTile.cancel()
        let gone = await firstTile.value
        precondition(gone == nil)
        await IO.reply(remote)
        let upgraded = await bigger.value!
        precondition(upgraded.image.size.width == 384 && upgraded.glow != nil)
        precondition(cached(sources, glow: false)?.image === upgraded.image)
        check(1, [96, 384])

        // ImageIO may finish a cancelled preview after the preferred image.
        purge()
        let holdPreview = DispatchSemaphore(value: 0)
        IO.gate.withLock { $0 = holdPreview }
        let winning = tile()
        await subscribed(1)
        let previewWorker = running.values.first!.previewTask!
        while IO.widths.withLock({ $0.isEmpty }) { await Task.yield() }
        await IO.reply(remote)
        let winner = await winning.value!
        holdPreview.signal()
        await previewWorker.value
        precondition(previews.count == 6 && cached(sources, glow: false)?.image === winner.image)
        check(1, [96, 96])

        // Once decoding starts, choose the most demanding crop using the actual aspect.
        purge()
        let pause = DispatchSemaphore(value: 0)
        IO.gate.withLock { $0 = pause }
        let small = load(64, shape: 0.5)
        await IO.reply(cover)
        while IO.widths.withLock({ $0.isEmpty }) { await Task.yield() }
        let fitted = load(192, fit: .fit)
        let filled = load(128, glow: true)
        while running.values.first?.waiters.count != 3 { await Task.yield() }
        pause.signal()
        let thumbnail = await small.value!, fit = await fitted.value!, fill = await filled.value!
        precondition(thumbnail.image.size.width == 64 && fit.image === fill.image && fill.image.size.width == 256)
        precondition(fit.glow == nil && fill.glow != nil)
        check(1, [64, 128])

        // Native resolution satisfies even a larger frame. Add glow on a cache hit.
        purge()
        let large = load(1024)
        await IO.reply(cover)
        let full = await large.value!, larger = await load(2048, glow: true).value!
        precondition(full.image === larger.image && full.glow == nil && larger.glow != nil)
        check(1, [1024])

        purge()
        let owner = load(192)
        await subscribed(1)
        let follower = load(192), survivor = load(48)
        await subscribed(3)
        owner.cancel()
        follower.cancel()
        let cancelled = await owner.value, left = await follower.value
        precondition(cancelled == nil && left == nil)
        await IO.reply(cover)
        let kept = await survivor.value!
        let evicted = backing(for: kept.image, urls: [cover]) { image in
            self.purge()
            return image
        }
        precondition(evicted === kept.image && cached([cover], glow: false) == nil)
        check(1, [48])

        for clear in [false, true] {
            purge()
            let old = load(192)
            await subscribed(1)
            let worker = running.values.first!.task!
            if clear { purge() } else { old.cancel() }
            let discarded = await old.value
            precondition(discarded == nil && running.isEmpty && worker.isCancelled)
            let fresh = load(48)
            while IO.pending.count != 2 { await Task.yield() }
            await IO.reply(cover, clear ? nil : IO.png, absent: clear)
            await worker.value
            precondition(cached([cover], glow: false) == nil && missing.candidates([cover]) == [cover])
            await IO.reply(cover)
            let result = await fresh.value
            precondition(result?.image.size.height == 48)
            check(2, [48])
        }

        purge()
        let urls = [cover, cover, header]
        let fallback = load(192, urls, glow: true, shape: 0.5)
        await IO.reply(cover, nil, absent: true)
        await IO.reply(header)
        let original = await fallback.value!, hit = await load(192, urls, shape: 0.5).value!
        precondition(hit.image === original.image && original.glow != nil && hit.glow == nil)

        // Each returning tile requests a backdrop again. Reuse only a successful render.
        var draws = [UIImage]()
        func draw(_ image: UIImage) -> UIImage {
            draws.append(image)
            let rect = CGRect(x: 0, y: 0, width: 7, height: 5)
            return UIImage(cgImage: image.cgImage!.cropping(to: rect)!)
        }
        let cost = memory.lastCost
        precondition(backing(for: original.image, urls: urls) { _ in nil } == nil)
        let first = backing(for: original.image, urls: urls, make: draw)!
        precondition(memory.lastCost == cost + first.cgImage!.bytesPerRow * first.cgImage!.height)
        for _ in 0..<16 {
            precondition(backing(for: hit.image, urls: urls, make: draw) === first)
        }
        precondition(draws.count == 1 && draws.first === original.image)

        var later: TimeInterval { ProcessInfo.processInfo.systemUptime + DeckArtRetry.delay + 1 }
        precondition(missing.candidates(urls, now: later) == [header])
        missing.reset() // Simulate expiry without waiting an hour.
        let preferred = load(48, urls)
        await IO.reply(cover)
        let recovered = await preferred.value!
        precondition(recovered.image !== original.image && cached(urls, glow: true)?.glow == nil)
        // A late fallback tile must neither borrow nor overwrite the preferred image's backdrop.
        let second = backing(for: recovered.image, urls: urls, make: draw)!
        precondition(second !== first && draws.last === recovered.image)
        let late = backing(for: original.image, urls: urls, make: draw)!
        precondition(late !== second && draws.last === original.image)
        precondition(backing(for: recovered.image, urls: urls, make: draw) === second && draws.count == 3)
        purge()
        precondition(backing(for: recovered.image, urls: urls, make: draw) !== second && draws.count == 4)
        precondition(cached(urls, glow: false) == nil)
        check(3, [192, 48])

        purge()
        let miss = load(48), joined = load(48)
        await subscribed(2)
        await IO.reply(cover, Data())
        let one = await miss.value, two = await joined.value, retry = await load(48).value
        precondition(one == nil && two == nil && retry == nil)
        precondition(missing.candidates([cover], now: later) == [cover])
        check(1, [48])

        // A bad legacy cache entry must not mask a later working response.
        purge()
        let bad = Data(IO.png.prefix(20))
        let url = URL(string: "https://example.invalid/broken.png")!
        let file = IO.folder.appendingPathComponent(IO.name(for: url))
        try! FileManager.default.createDirectory(at: IO.folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: IO.folder) }
        try! bad.write(to: file)
        let firstRead = load(48, [url])
        await IO.reply(url, bad)
        let failed = await firstRead.value, held = await load(48, [url]).value
        precondition(failed == nil && held == nil)
        check(1, [48])
        missing.reset()
        let retryRead = load(48, [url])
        await IO.reply(url, bad)
        while IO.pending.isEmpty { await Task.yield() }
        let (address, response) = IO.pending.removeFirst()
        precondition(address == url)
        // A different key with no fallback joins the repair. A list with
        // a fallback can display it now and prefer the repair on remount.
        let peer = load(64, [url, url])
        while repairs[url]?.readers.count != 1 { await Task.yield() }
        let backupRead = load(96, [url, header])
        await IO.reply(header)
        let interim = await backupRead.value
        response.resume(returning: (IO.wide, false))
        let restored = await retryRead.value, peerResult = await peer.value
        precondition(restored != nil && (try? Data(contentsOf: file)) == bad)
        precondition(peerResult?.image.size.height == 64 && repairs.isEmpty)
        precondition(missing.candidates([url]) == [url])
        let remount = load(96, [url, header])
        await IO.reply(url, bad)
        let latest = await remount.value
        precondition(latest != nil && latest?.image.size != interim?.image.size)
        check(4, [48,96,48,64,96,96])
        purge()
        let localRead = load(48, [url])
        await IO.reply(url, bad)
        let saved = await localRead.value
        precondition(saved?.image.size == restored?.image.size)
        check(1, [48,48])
        purge()
        let updated = load(48, [url])
        try! IO.png.write(to: file, options: .atomic)
        await IO.reply(url, IO.png)
        let current = await updated.value
        precondition(current != nil && current?.image.size != restored?.image.size)
        check(1, [48])

        // Leave one list with two subscribers. Even when publication is
        // blocked, they should both see the single valid response.
        for cancelAll in [false, true] {
            purge()
            let src = URL(string: "https://example.invalid/join-\(cancelAll).png")!
            let disk = IO.folder.appendingPathComponent(IO.name(for: src))
            try! bad.write(to: disk)
            let seed = load(48, [src])
            await IO.reply(src, bad)
            let blank = await seed.value
            precondition(blank == nil)
            check(1, [48])
            missing.reset()
            let owner = load(48, [src])
            await IO.reply(src, bad)
            while IO.pending.isEmpty { await Task.yield() }
            let (address, response) = IO.pending.removeFirst()
            let producer = repairs[src]!.task!
            let group = [src, src]
            let first = load(64, group), second = load(64, group)
            while repairs[src]?.readers.count != 1 || running[Self.key(group)]?.waiters.count != 2 {
                await Task.yield()
            }
            owner.cancel()
            let gone = await owner.value
            precondition(address == src && gone == nil && !producer.isCancelled)
            if cancelAll {
                first.cancel()
                second.cancel()
                let one = await first.value, two = await second.value
                precondition(one == nil && two == nil && producer.isCancelled)
                precondition(repairs.isEmpty && running.isEmpty && missing.candidates([src]) == [src])
                let rebound = load(48, [src])
                await IO.reply(src, bad)
                while IO.pending.isEmpty { await Task.yield() }
                response.resume(returning: (IO.png, false))
                await producer.value
                await IO.reply(src, IO.wide)
                let fresh = await rebound.value
                precondition(fresh?.image.size == restored?.image.size)
                check(4, [48,48,48])
            } else {
                let hash = SHA256.hash(data: Data(SHA256.hash(data: bad)) + Data(src.absoluteString.utf8))
                let path = IO.folder.appendingPathComponent("recovered-" + hash.map { String(format: "%02x", $0) }.joined())
                try! FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
                response.resume(returning: (IO.wide, false))
                let one = await first.value, two = await second.value
                precondition(one?.image.size.height == 64 && one?.image === two?.image)
                precondition((try? Data(contentsOf: disk)) == bad && repairs.isEmpty)
                check(2, [48,48,64])
            }
        }

        // The file replacing the bad entry may itself change during decode.
        for remove in [false, true] {
            purge()
            let other = url.deletingLastPathComponent().appendingPathComponent("other.png")
            let path = IO.folder.appendingPathComponent(IO.name(for: other))
            try! bad.write(to: path, options: .atomic)
            let changed = load(48, [other])
            await IO.reply(other, bad)
            let start = await changed.value
            precondition(start == nil)
            check(1, [48])
            missing.reset()
            let retry = load(48, [other])
            await IO.reply(other, bad)
            while IO.pending.isEmpty { await Task.yield() }
            let pause = DispatchSemaphore(value: 0)
            IO.gate.withLock { $0 = pause }
            try! IO.png.write(to: path, options: .atomic)
            await IO.reply(other, IO.png)
            while IO.widths.withLock({ $0.count < 2 }) { await Task.yield() }
            if remove { try! FileManager.default.removeItem(at: path) }
            else { try! IO.wide.write(to: path, options: .atomic) }
            pause.signal()
            let final = await retry.value
            precondition(final?.image.size == (remove ? nil : restored?.image.size))
            precondition(cached([other], glow: false)?.image.size == final?.image.size)
            check(2, remove ? [48,48] : [48,48,48])
        }

        // Leaving cancels a tile's preview, but a second list still needs
        // the download. Remounting the tile must get a new preview.
        do {
            purge()
            previews.removeAll()
            let original = tile()
            await subscribed(1)
            let shared = fetching[remote]!
            await shared.previewTask!.value
            let peer = load(64, [remote])
            while shared.readers.isEmpty && IO.calls == 1 { await Task.yield() }
            precondition(IO.calls == 1)
            original.cancel()
            _ = await original.value
            precondition(shared.preview == nil && previews.count == 1)
            let again = tile()
            while shared.waiters.isEmpty { await Task.yield() }
            await shared.previewTask!.value
            precondition(previews.count == 2)
            await IO.reply(remote)
            let restoredTile = await again.value, restoredPeer = await peer.value
            precondition(restoredTile != nil && restoredPeer != nil)
            IO.widths.withLock { $0.sort() }
            check(1, [64, 96, 96, 96])
        }

        // A slow miss still reads the fallback. Reuse its preview only
        // when the ordered read confirms the bytes, never after a change.
        for changed in [false, true] {
            purge()
            previews.removeAll()
            let request = tile()
            await subscribed(1)
            await running.values.first!.previewTask!.value
            precondition(previews.count == 1 && cached(sources, glow: false) == nil)
            await IO.reply(remote, nil, absent: true)
            await IO.reply(header, changed ? IO.wide : IO.png)
            let result = await request.value!
            precondition((result.image === previews[0]) == !changed)
            precondition(result.image.size == CGSize(width: 96, height: changed ? 24 : 48))
            precondition(cached(sources, glow: false)?.image === result.image)
            check(2, changed ? [96, 96] : [96])
        }

        // Matching fallback bytes do not authorize using a capped preview.
        purge()
        let banner = Task {
            await self.load([wide, header], pixels: CGSize(width: 960, height: 512), fit: .fill,
                            glow: false, shape: heroRatio) { previews.append($0) }
        }
        await subscribed(1)
        await running.values.first!.previewTask!.value
        precondition(previews.last?.size.width == 1920)
        await IO.reply(wide, nil)
        await IO.reply(header, IO.wide)
        let sharp = await banner.value!
        precondition(sharp.image.size.width == 2048)
        check(2, [960, 960])
    }
}

@main enum ArtworkTest {
    static func main() async {
        alarm(25)
        for (image, length) in [(BCDArtFiles.png, 20), (BCDArtFiles.wide, 33)] {
            precondition(ArtworkDecoder.canCacheDownload(image))
            // Neither the PNG header nor this JPEG prefix contains a complete size.
            precondition(!ArtworkDecoder.canCacheDownload(Data(image.prefix(length))))
        }
        await BCDArt.shared.exercise()
        print("Artwork coalescing, resize, eviction, cancellation, purge, retry and backdrop reuse OK")
    }
}
