// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

import Accelerate
import Foundation
import ImageIO
import Synchronization

// check.sh appends the restored loader and decoder to this file.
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
    static let gate = Mutex<DispatchSemaphore?>(nil)
    static func decode(_ data: Data, pixels: CGSize, fit: BCDArt.Fit, shape: CGFloat?) -> (image: CGImage, full: Bool)? {
        precondition(!Thread.isMainThread)
        widths.withLock { $0.append(Int(pixels.width)) }
        let pause = gate.withLock { current in
            defer { current = nil }
            return current
        }
        if let pause { precondition(pause.wait(timeout: .now() + 10) == .success) }
        return ArtworkDecoder.decode(data, pixels: pixels, fit: fit, shape: shape)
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
    }
}

@main enum ArtworkTest {
    static func main() async {
        alarm(25)
        await BCDArt.shared.exercise()
        print("Artwork coalescing, resize, eviction, cancellation, purge, retry and backdrop reuse OK")
    }
}
