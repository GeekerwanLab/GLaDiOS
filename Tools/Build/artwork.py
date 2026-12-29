"""Unify the capsule across Edition, library, home, pickers and the Duo."""
def adapt(read,files,replace,section):
    _cover_edits(replace, section)
    section("BCDComponents","/// Art for a game no store has a picture of","/// Fades the top few",'''struct BCDArtPlaceholder: View {
    let game: BCDGame
    var kind: BCDGameArt.Kind = .cover
    var showTitle = true
    var body: some View {
        if kind == .hero && !showTitle {
            DeckHeroPlaceholder()
        } else {
            DeckSleeve(title:showTitle ? game.title : "",portrait:kind == .cover,desktop:game.isWindowsDesktop && showTitle)
        }
    }
}

''')
    section("BCDStyle","struct BCDEditionPrint:", "/// Shared semantic palette.",'''struct BCDEditionCover: View {
    let game: BCDGame
    var body: some View { BCDGameArt(game:game).clipped().accessibilityHidden(true) }
}

''')
    for n in range(3):
        replace("BCDHomeView",f'BCDEditionPrint(index: {n})','DeckSleeve(title:"")')
    section("BCDStore","    /// Two colours for the artless", "    var autoTuned", "")
    section("BCDStore","    static func tint(for id:", "\n}\n\nstruct BCDDownload:", "")
    art="BCDArt"
    replace(art,'''    @State private var loaded: BCDArt.Loaded?''','''    @State private var loaded: BCDArt.Loaded?
    @State private var loadedURLs: [URL]
    @State private var preview: UIImage?
    @State private var backing: UIImage?''')
    replace(art,'        _loaded = State(initialValue:', '''        _loadedURLs = State(initialValue: urls)
        _loaded = State(initialValue:''')
    replace(art,'guard let glow, let made = loaded?.glow','guard loadedURLs == urls, let glow, let made = loaded?.glow')
    replace(art,'if loaded == nil { loaded = BCDArt.shared.cached','if loaded == nil { loadedURLs = urls; loaded = BCDArt.shared.cached')
    replace(art,'''            .onDisappear { loaded = nil }''','''            .onDisappear { loadedURLs = []; loaded = nil; preview = nil; backing = nil }''')
    replace(art,'''                guard pixels.width >= 1, pixels.height >= 1 else { return }''','''                guard !Task.isCancelled else { return }
                let prior: [URL]
                if loadedURLs != urls {
                    prior = loaded == nil ? [] : loadedURLs
                    preview = nil
                    backing = nil
                    loaded = BCDArt.shared.cached(urls,glow:glow != nil)
                    loadedURLs = urls
                } else {
                    prior = []
                }
                guard !urls.isEmpty, pixels.width >= 1, pixels.height >= 1 else { return }''')
    replace(art,'''                let result = await BCDArt.shared.load(urls, pixels: pixels, fit: .fill, glow: glow != nil)
                if !Task.isCancelled { loaded = result }''','''                let result = await BCDArt.shared.load(urls, pixels: pixels, fit: .fill, glow: glow != nil, shape: shape, prior: prior) { [self] image in
                    guard loadedURLs == urls, loaded == nil else { return }
                    backing = wrongShape(image)
                        ? BCDArt.shared.backing(for: image, urls: prior, make: DeckLetterbox.make) : nil
                    preview = image
                }
                guard !Task.isCancelled, loadedURLs == urls else { return }
                preview = nil
                guard let result else {
                    if loaded == nil { backing = nil }
                    return
                }
                if loaded?.image !== result.image || backing == nil {
                    backing = wrongShape(result.image)
                        ? BCDArt.shared.backing(for: result.image, urls: urls, make: DeckLetterbox.make) : nil
                }
                loaded = result''')
    replace(art,'if let image = loaded?.image {','''let image = loadedURLs == urls ? loaded?.image ?? preview
            : BCDArt.shared.retained(loaded == nil ? [] : loadedURLs, for: urls)
        if let image {''')
    replace(art,'''                ZStack {
                    Image(uiImage: image).resizable().scaledToFill()
                        .overlay(Color.black.opacity(0.55))
                    Image(uiImage: image).resizable().scaledToFit()
                }''','''                DeckInk.top
                    .overlay {
                        if let backing {
                            Image(uiImage:backing).resizable().interpolation(.high).opacity(0.52)
                        }
                    }
                    .overlay { Image(uiImage:image).resizable().scaledToFit() }''')
    replace(art,"tall cover's place) is shown whole over a dimmed, stretched copy of itself.",'tall cover’s place) is shown whole over a tiny diffuse thumbnail.')


    # Retain lower-priority art while higher-priority URLs recover. Keep the
    # short transient backoff separate from 404 and 410 responses.
    def change(a,b): replace(art,a,b)
    change("import Accelerate", "import Accelerate\nimport CryptoKit\nimport os")
    change("        let full: Bool\n        var glow:", "        let full: Bool\n        let source: URL\n        var backing: UIImage?\n        var glow:")
    change("            return picture + light", """            let background = backing?.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
            return picture + light + background""")
    change("init(image: UIImage, full: Bool, glow: BCDGlow?) {","init(image: UIImage, full: Bool, glow: BCDGlow?, source: URL) {\n            self.source = source")
    section(art, "        /// Whether this copy shows sharp", "    private var generation =", """        func covers(_ frame: Frame) -> Bool {
            full || frame.scale(in: image.size) <= 1.001
        }
    }

    private struct Frame: Equatable {
        let pixels: CGSize
        let fit: Fit
        let shape: CGFloat?

        // Until the first decode reveals the aspect, prefer the largest frame.
        func scale(in size: CGSize?) -> CGFloat {
            guard let size else { return max(pixels.width, pixels.height) }
            let x = pixels.width / size.width, y = pixels.height / size.height
            let fill = fit == .fill && !DeckArtLayout.letterbox(size, in: shape)
            return fill ? max(x, y) : min(x, y)
        }
    }

    private struct Waiter {
        let frame: Frame
        let glow: Bool
        let preview: (@MainActor (UIImage) -> Void)?
        let cancelled: OSAllocatedUnfairLock<Bool>?
        let continuation: CheckedContinuation<Loaded?, Never>

        @MainActor func show(_ image: UIImage) {
            guard let preview, let cancelled, !cancelled.withLock({ $0 }) else { return }
            preview(image)
        }
    }

    private typealias SharedBytes = (data: Data, temporary: Data?)
    private typealias PreviewProof = (frame: Frame, digest: SHA256.Digest, full: Bool)

    @MainActor private final class Flight {
        let key: String
        init(key: String) { self.key = key }

        var waiters: [UUID: Waiter] = [:]
        var task: Task<Void, Never>?
        var previewTask: Task<Void, Never>?
        var preview: (image: UIImage, proof: PreviewProof?)?

        func show(_ image: UIImage, proof: PreviewProof? = nil) {
            preview = (image, proof)
            for waiter in waiters.values { waiter.show(image) }
        }

        func largest(in size: CGSize?) -> (key: UUID, value: Waiter)? {
            waiters.max { $0.value.frame.scale(in: size) < $1.value.frame.scale(in: size) }
        }

        // Wait only for this URL, never for another list's own fallback.
        // Each list decodes the bytes at its own size. During repair, only an
        // unpublished download travels with the original damaged bytes.
        var fetchingURL: URL?
        private(set) weak var supplier: Flight?
        var readers: [ObjectIdentifier: CheckedContinuation<SharedBytes?, Never>] = [:]

        func receive(from owner: Flight) async -> SharedBytes? {
            supplier = owner
            defer { supplier = nil }
            return await withCheckedContinuation { owner.readers[ObjectIdentifier(self)] = $0 }
        }

        func send(_ data: SharedBytes?) {
            for reader in readers.values { reader.resume(returning: data) }
            readers.removeAll()
        }

        func cancel() {
            supplier?.readers.removeValue(forKey: ObjectIdentifier(self))?.resume(returning: nil)
            send(nil)
            task?.cancel()
            previewTask?.cancel()
            preview = nil
            for waiter in waiters.values { waiter.continuation.resume(returning: nil) }
            waiters.removeAll()
        }
    }

    // A large hero can evict even itself while the view still displays it.
    // Remember a few recent sources without retaining any pixels or backing.
    private struct Recent {
        let key: String
        let source: URL
        weak var image: UIImage?
        let full: Bool
        let digest: SHA256.Digest?

        func matching(_ frame: Frame) -> UIImage? {
            guard let image else { return nil }
            let long = max(image.size.width, image.size.height)
            let scale = frame.scale(in: image.size)
            // Keep the decoder's 16-pixel rounding allowance. A much smaller
            // frame should release the old oversized texture after a resize.
            guard (full || scale <= 1.001), long * scale > long - 16 else { return nil }
            return image
        }
    }
    private var recent: [Recent] = []
    private let memory = NSCache<NSString, Box>()
    private var warningObserver: NSObjectProtocol?
    private var running: [String: Flight] = [:]
    // Share only the in-flight read, never the decoded size or a repair request.
    private var fetching: [URL: Flight] = [:]
    private var missing = DeckArtRetry()
    // Only arm a retry after the decoder and the on-disk header both failed.
    private var rejected: [URL: SHA256.Digest] = [:]
    // Distinct URL lists may start with the same damaged image.
    private var repairs: [URL: Flight] = [:]

    // The last view on this list may still be supplying another list.
    // Detaching the last reader also releases an otherwise unused supplier.
    private func stopIfUnused(_ flight: Flight) {
        guard flight.waiters.isEmpty, running[flight.key] === flight else { return }
        flight.previewTask?.cancel()
        flight.preview = nil
        guard flight.readers.isEmpty else { return }
        running[flight.key] = nil
        if let url = flight.fetchingURL, fetching[url] === flight { fetching[url] = nil }
        if !repairs.isEmpty { repairs = repairs.filter { $0.value !== flight } }
        let owner = flight.supplier
        flight.cancel()
        if let owner { stopIfUnused(owner) }
    }
""")
    change("        memory.totalCostLimit = Self.budget", """        memory.totalCostLimit = Self.budget
        // Before Wine starts, the pool does not forward UIKit warnings.
        // Drop cached pixels without cancelling cards that are still loading.
        warningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.memory.removeAllObjects() }
        }""")
    section(art, "    func load(_ urls: [URL]", "        if glow, box.glow == nil", """    func load(_ urls: [URL], pixels: CGSize, fit: Fit, glow: Bool, shape: CGFloat? = nil,
              prior: [URL] = [], preview: (@MainActor (UIImage) -> Void)? = nil) async -> Loaded? {
        guard !Task.isCancelled else { return nil }
        let key = Self.key(urls)
        let frame = Frame(pixels: pixels, fit: fit, shape: shape)
        if let box = memory.object(forKey: key as NSString), box.covers(frame),
           !missing.tryPreferred(before: box.source, in: urls) {
            return loaded(box, key: key, glow: glow)
        }

        let id = UUID()
        let generation = self.generation
        // A second caller can supply a preview synchronously, before the
        // main-actor task that removes a cancelled subscriber gets to run.
        let cancelled = preview == nil ? nil : OSAllocatedUnfairLock(initialState: false)
        let result: Loaded? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard generation == self.generation, !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                let flight = running[key] ?? Flight(key: key)
                if !prior.isEmpty, preview != nil, flight.preview == nil,
                   let image = retained(prior, for: urls) {
                    flight.previewTask?.cancel()
                    flight.show(image)
                }
                // The last view may have stopped its preview while another
                // list kept the download alive. Restart only the preview.
                let starting = flight.task == nil
                if starting || (flight.waiters.isEmpty && flight.fetchingURL != nil) {
                    let candidates = missing.candidates(urls)
                    guard !candidates.isEmpty else { continuation.resume(returning: nil); return }
                    if starting {
                        running[key] = flight
                        flight.task = Task(priority: .utility) {
                            defer { flight.previewTask?.cancel() }
                            await self.run(candidates, key: key)
                        }
                    }
                    if preview != nil, flight.preview == nil, candidates.count > 1, candidates[0].scheme == "https",
                       memory.object(forKey: key as NSString) == nil {
                        flight.previewTask = Task(priority: .utility) {
                            try? await Task.sleep(for: .milliseconds(100))
                            guard !Task.isCancelled, self.running[key] === flight,
                                  let frame = flight.largest(in: nil)?.value.frame else { return }
                            // A remounted card no longer knows its former list. Prefer
                            // the exact cached second source over another disk preview.
                            if let hit = self.recent.last(where: { $0.source == candidates[1] }),
                               let box = self.memory.object(forKey: hit.key as NSString),
                               box.image === hit.image, box.covers(frame),
                               max(box.image.size.width, box.image.size.height) <= 1920 {
                                flight.show(box.image)
                                return
                            }
                            guard let (image, proof) = await PreviewReader.shared.read(candidates, frame: frame),
                                  !Task.isCancelled, self.running[key] === flight else { return }
                            flight.show(UIImage(cgImage: image), proof: proof)
                        }
                    }
                }
                let waiter = Waiter(frame: frame, glow: glow, preview: preview,
                                    cancelled: cancelled, continuation: continuation)
                flight.waiters[id] = waiter
                if let preview = flight.preview { waiter.show(preview.image) }
            }
        } onCancel: {
            cancelled?.withLock { $0 = true }
            Task { @MainActor in
                guard let flight = self.running[key],
                      let waiter = flight.waiters.removeValue(forKey: id) else { return }
                self.stopIfUnused(flight)
                waiter.continuation.resume(returning: nil)
            }
        }
        return generation == self.generation && !Task.isCancelled ? result : nil
    }

    // Catalog enrichment can insert a new cover ahead of the tile already
    // on screen. Keep only the former first choice, never an unrelated hit
    // or a local file. The ordered worker still re-reads the final source.
    func retained(_ prior: [URL], for urls: [URL]) -> UIImage? {
        guard let old = prior.first, old.scheme == "https", urls.count > 1,
              urls[0].scheme == "https", urls[0] != old, urls[1] == old,
              memory.object(forKey: Self.key(urls) as NSString) == nil,
              let box = memory.object(forKey: Self.key(prior) as NSString), box.source == old,
              max(box.image.size.width, box.image.size.height) <= 1920 else { return nil }
        // Apply the retry holds without expiring any entry during view rendering.
        var retry = missing
        guard retry.candidates(Array(urls.prefix(2))).count == 2 else { return nil }
        return box.image
    }

    private typealias Picture = (image: CGImage, full: Bool, glow: BCDGlow?, digest: SHA256.Digest?)
    @concurrent private static func decode(_ data: Data, for frame: Frame, glow: Bool, record: Bool) async -> Picture? {
        guard !Task.isCancelled,
              let picture = BCDArtFiles.decode(data, pixels: frame.pixels, fit: frame.fit, shape: frame.shape),
              !Task.isCancelled else { return nil }
        // Do not add a separate executor hop to a cold load.
        let digest = record ? SHA256.hash(data: data) : nil
        return (picture.image, picture.full, glow ? BCDGlow.make(from: picture.image) : nil, digest)
    }

    // A cache miss may now read different bytes at the same URL. Check them
    // off the main actor and retain only the digest, never the compressed data.
    @concurrent private static func digest(_ data: Data) async -> SHA256.Digest {
        SHA256.hash(data: data)
    }

    private struct Recovery {
        var replacement: (Data, Picture)?
        var temporary: Data?
        var rejected: SHA256.Digest?
        var absent = false
    }

    // A file from an older release can have a frame count but no dimensions.
    // Never remove or replace it. A verified replacement belongs only to this
    // URL and this exact damaged payload. Healthy disk hits do no extra work.
    @concurrent private static func recover(_ bad: Data, for url: URL, retry: SHA256.Digest?,
                                             temporary: Data?, frame: Frame, glow: Bool) async -> Recovery {
        guard !Task.isCancelled, url.scheme == "https", !bad.isEmpty, bad.count <= 2 << 20,
              !BCDArtFiles.canCacheDownload(bad) else { return Recovery() }
        let invalid = SHA256.hash(data: bad)
        let folder = BCDArtFiles.folder
        let name = BCDArtFiles.name(for: url)
        guard !name.contains("/") else { return Recovery() }
        let primary = folder.appendingPathComponent(name)
        let fm = FileManager.default
        func read(_ file: URL) -> Data? {
            guard !Task.isCancelled, let attrs = try? fm.attributesOfItem(atPath: file.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let count = (attrs[.size] as? NSNumber)?.intValue, count > 0, count <= 32 << 20 else { return nil }
            return try? Data(contentsOf: file)
        }
        func unchanged() -> Bool {
            guard let current = read(primary), current.count == bad.count else { return false }
            return SHA256.hash(data: current) == invalid
        }
        // A replacement can itself change during decode. Follow one change,
        // then leave a still-moving file for the next retry.
        func verified(_ file: URL) async -> (Data, Picture)? {
            guard var bytes = read(file) else { return nil }
            for _ in 0..<2 {
                let picture = await decode(bytes, for: frame, glow: glow, record: false)
                guard let current = read(file) else { return nil }
                if current == bytes { return picture.map { (bytes, $0) } }
                bytes = current
            }
            return nil
        }
        guard unchanged() else { return Recovery(replacement: await verified(primary)) }
        let key = SHA256.hash(data: Data(invalid) + Data(url.absoluteString.utf8))
        let path = folder.appendingPathComponent("recovered-" + key.map { String(format: "%02x", $0) }.joined())
        if let existing = await verified(path) {
            guard unchanged() else { return Recovery(replacement: await verified(primary)) }
            return Recovery(replacement: existing)
        }
        if let temporary {
            let picture = await decode(temporary, for: frame, glow: glow, record: false)
            guard unchanged() else { return Recovery(replacement: await verified(primary)) }
            return Recovery(replacement: picture.map { (temporary, $0) })
        }
        guard retry == invalid, !Task.isCancelled else { return Recovery(rejected: invalid) }
        let fresh = await BCDArtFiles.download(for: url, refresh: true)
        guard unchanged() else { return Recovery(replacement: await verified(primary)) }
        guard let data = fresh.data, let picture = await decode(data, for: frame, glow: glow, record: false)
        else { return Recovery(rejected: invalid, absent: fresh.absent) }
        // Publish a complete file without clobbering a concurrent repair.
        let draft = folder.appendingPathComponent(UUID().uuidString)
        let staged = !Task.isCancelled && (try? data.write(to: draft, options: .withoutOverwriting)) != nil
        defer { if staged { try? fm.removeItem(at: draft) } }
        guard unchanged() else { return Recovery(replacement: await verified(primary)) }
        if staged, !Task.isCancelled, (try? fm.linkItem(at: draft, to: path)) != nil {
            return Recovery(replacement: (data, picture))
        }
        let winner = await verified(path)
        guard unchanged() else { return Recovery(replacement: await verified(primary)) }
        if let winner { return Recovery(replacement: winner) }
        return Recovery(replacement: (data, picture), temporary: data)
    }

    // One worker per ordered URL list. Purge and last-waiter cancellation stop that
    // worker, so check cancellation after each suspension before publishing anything.
    private func run(_ candidates: [URL], key: String) async {
        guard !Task.isCancelled, let flight = running[key] else { return }
        for url in candidates {
            guard !flight.waiters.isEmpty else { break }
            // Another list may have just failed this fallback while we waited.
            if url != candidates.first, url.scheme == "https", missing.candidates([url]).isEmpty { continue }
            // A second list can use its fallback, but must not put the
            // preferred URL back on cooldown while its owner is repairing it.
            var recheck = false
            var temporary: Data?
            let bytes: (data: Data?, absent: Bool)
            if !repairs.isEmpty, let owner = repairs[url] {
                guard url == candidates.last else { continue }
                let input = await flight.receive(from: owner)
                bytes = (input?.data, false)
                temporary = input?.temporary
                recheck = true
            } else if let owner = fetching[url] {
                let input = await flight.receive(from: owner)
                guard !Task.isCancelled else { return }
                // Only the producer records a failed request and its retry delay.
                guard let input else { continue }
                bytes = (input.data, false)
            } else {
                if url.scheme == "https" {
                    fetching[url] = flight
                    flight.fetchingURL = url
                }
                bytes = await BCDArtFiles.fetch(for: url)
                // Remove this transfer before decoding or trying another URL.
                if fetching[url] === flight {
                    fetching[url] = nil
                    flight.fetchingURL = nil
                    flight.send(bytes.data.map { ($0, nil) })
                }
            }
            guard !Task.isCancelled else { return }
            guard var data = bytes.data else {
                if !recheck && repairs[url] == nil { missing.failed([url], absent: bytes.absent) }
                continue
            }

            // Stop speculation once the ordered worker has bytes. After a fast
            // 404 the disk image may already be decoding when the delay ends.
            flight.previewTask?.cancel()
            // Pick after I/O. A larger frame joining during decode can reuse these same bytes.
            let previous = memory.object(forKey: key as NSString)
            let checkHero = !recheck && previous == nil && url.scheme == "https" && data.count <= 2 << 20 &&
                flight.waiters.values.contains { !$0.glow && ($0.frame.shape ?? 0) > 2.6 }
            let hit = checkHero ? recent.last(where: { $0.key == key && $0.source == url }) : nil
            // A slow miss may leave a fully decoded fallback on screen. Still
            // re-read it in order and check its bytes before publishing it.
            let verifyPreview = !recheck && url != candidates.first && data.count <= 2 << 20 &&
                flight.preview?.proof != nil
            var digest = verifyPreview || (hit?.digest != nil && hit?.image != nil) ? await Self.digest(data) : nil
            var recovered = false
            guard !Task.isCancelled else { return }
            var size = previous?.source == url ? previous?.image.size : nil
            while let target = flight.largest(in: size) {
                let frame = target.value.frame
                let glow = flight.waiters.values.contains { $0.glow }
                let box: Box
                if !glow, let digest, let hit, hit.digest == digest, let image = hit.matching(frame) {
                    // Reuse an existing view's image without reinserting it into NSCache.
                    box = Box(image: image, full: hit.full, glow: nil, source: url)
                } else if !glow, verifyPreview, let preview = flight.preview, let proof = preview.proof,
                          proof.frame == frame, proof.digest == digest {
                    let decoded = Box(image: preview.image, full: proof.full, glow: nil, source: url)
                    box = store(decoded, key: key, digest: checkHero ? digest : nil)
                } else {
                    var picture = recheck && !recovered ? nil :
                        await Self.decode(data, for: frame, glow: glow, record: checkHero && digest == nil)
                    guard !Task.isCancelled else { return }
                    if picture == nil, !recovered, url.scheme == "https" {
                        // An overlapping flight may have entered the retry window
                        // since this worker collected its original candidates.
                        if let owner = repairs[url] {
                            guard url == candidates.last else { break }
                            let input = await flight.receive(from: owner)
                            guard !Task.isCancelled else { return }
                            guard let input else { break }
                            data = input.data
                            temporary = input.temporary
                            recheck = true
                        }
                        guard !missing.candidates([url]).isEmpty else { break }
                        // Cancellation must not consume a retry that was already due.
                        let retry = recheck ? nil : rejected[url]
                        if retry != nil { repairs[url] = flight }
                        let result = await Self.recover(data, for: url, retry: retry,
                                                        temporary: temporary, frame: frame, glow: glow)
                        guard !Task.isCancelled else { return }
                        if repairs[url] === flight {
                            repairs[url] = nil
                            rejected[url] = nil
                            flight.send(result.replacement == nil ? nil : (data, result.temporary))
                        }
                        guard let replacement = result.replacement else {
                            if recheck { break }
                            missing.failed([url], absent: result.absent)
                            // If the bounded retry table is full, fail closed.
                            if let hash = result.rejected, missing.candidates([url]).isEmpty {
                                if rejected.count >= 32, let victim = rejected.keys.first { rejected[victim] = nil }
                                rejected[url] = hash
                            }
                            break
                        }
                        recovered = true
                        digest = nil
                        (data, picture) = replacement
                    }
                    guard let picture else {
                        if !recovered { missing.failed([url]) }
                        break
                    }
                    let decoded = Box(image: UIImage(cgImage: picture.image), full: picture.full, glow: picture.glow, source: url)
                    box = store(decoded, key: key, digest: checkHero ? (digest ?? picture.digest) : nil)
                }
                if !rejected.isEmpty { rejected[url] = nil }
                size = box.image.size
                // Deliver directly even if NSCache evicts immediately. ImageIO can round a
                // dimension down, so always finish the frame we actually decoded for.
                for (id, waiter) in flight.waiters {
                    guard id == target.key || waiter.frame == frame || box.covers(waiter.frame) else { continue }
                    flight.waiters.removeValue(forKey: id)
                    waiter.continuation.resume(returning: loaded(box, key: key, glow: waiter.glow))
                }
                if flight.waiters.isEmpty {
                    running[key] = nil
                    return
                }
            }
        }
        running[key] = nil
        for waiter in flight.waiters.values { waiter.continuation.resume(returning: nil) }
    }

    // Only the ordered worker can populate caches or change retry state. Serialize
    // speculative reads and decodes, including those still finishing after purge.
    private actor PreviewReader {
        static let shared = PreviewReader()

        func read(_ urls: [URL], frame: Frame) -> (CGImage, PreviewProof?)? {
            guard !Task.isCancelled, let data = BCDArtFiles.previewData(urls), !Task.isCancelled,
                  let picture = BCDArtFiles.decode(data, pixels: frame.pixels, fit: frame.fit,
                                                   shape: frame.shape, preview: true),
                  !Task.isCancelled else { return nil }
            // Do not promote a capped thumbnail or retain the compressed data.
            guard !picture.capped, data.count <= 2 << 20 else { return (picture.image, nil) }
            return (picture.image, (frame, SHA256.hash(data: data), picture.full))
        }
    }

    private func store(_ decoded: Box, key: String, digest: SHA256.Digest?) -> Box {
        var box = decoded
        if let old = memory.object(forKey: key as NSString), old.source == decoded.source {
            if decoded.glow == nil { decoded.glow = old.glow }
            if !decoded.full && old.covers(Frame(pixels: decoded.image.size, fit: .fill, shape: nil)) {
                old.glow = decoded.glow
                box = old
            }
        }
        recent.removeAll { $0.key == key }
        if box.source.scheme == "https" {
            if recent.count == 16 { recent.removeFirst() }
            recent.append(Recent(key: key, source: box.source, image: box.image, full: box.full,
                                 digest: box === decoded ? digest : nil))
        }
        memory.setObject(box, forKey: key as NSString, cost: box.cost)
        return box
    }

    // A suspended view may resume after eviction, a resize or a preferred source replacing a fallback.
    // Share the tiny backdrop only with the exact decoded picture that produced it.
    func backing(for image: UIImage, urls: [URL], make: (UIImage) -> UIImage?) -> UIImage? {
        let key = Self.key(urls) as NSString
        guard let box = memory.object(forKey: key), box.image === image else { return make(image) }
        if let backing = box.backing { return backing }
        guard let backing = make(image) else { return nil }
        // Never reinsert an entry evicted during the draw.
        if memory.object(forKey: key) === box {
            box.backing = backing
            memory.setObject(box, forKey: key, cost: box.cost)
        }
        return backing
    }

    private func loaded(_ box: Box, key: String, glow: Bool) -> Loaded {
""")
    change('        running.removeAll()', '''        for flight in running.values { flight.cancel() }
        running.removeAll()
        recent.removeAll()
        rejected.removeAll()
        repairs.removeAll()
        fetching.removeAll()
        missing.reset()''')
    section(art, "    static func data(for url: URL) async -> Data? {","    /// A stable file name", """    static func data(for url: URL) async -> Data? {
        await fetch(for:url).data
    }
    // Never call fetch here. Even eviction between the check and the read must
    // not turn a speculative lookup into another HTTP request.
    static func previewData(_ urls: [URL]) -> Data? {
        for (index, url) in urls.enumerated() {
            guard !Task.isCancelled else { return nil }
            guard url.isFileURL || url.scheme == "https" else { continue }
            let file = url.isFileURL ? url : folder.appendingPathComponent(name(for: url))
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            guard index != 0 else { return nil }
            if let data = try? Data(contentsOf: file, options: .mappedIfSafe), !data.isEmpty { return data }
        }
        return nil
    }
    @concurrent static func fetch(for url:URL) async -> (data:Data?,absent:Bool) {
        guard !Task.isCancelled else { return (nil,false) }
        if url.isFileURL { return (try? Data(contentsOf:url,options:.mappedIfSafe),false) }
        guard url.scheme == "https" else { return (nil,true) }
        let file = folder.appendingPathComponent(name(for:url))
        if let data = try? Data(contentsOf:file,options:.mappedIfSafe), !data.isEmpty { return (data,false) }
        let received = await download(for: url, refresh: false)
        guard let data = received.data, !Task.isCancelled else { return (nil,received.absent) }
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try? data.write(to:file,options:.atomic)
        return (data,false)
    }

    @concurrent static func download(for url: URL, refresh: Bool) async -> (data: Data?, absent: Bool) {
        guard url.scheme == "https" else { return (nil,true) }
        var request = URLRequest(url:url,timeoutInterval:8)
        if refresh { request.cachePolicy = .reloadIgnoringLocalCacheData }
        guard !Task.isCancelled,let (data,response) = try? await URLSession.shared.data(for:request),
              !Task.isCancelled,let http=response as? HTTPURLResponse else {return (nil,false)}
        guard http.statusCode == 200, canCacheDownload(data)
        else {return (nil,http.statusCode == 404 || http.statusCode == 410)}
        return (data,false)
    }

""")
    change("static func decode(_ data: Data, pixels: CGSize, fit: BCDArt.Fit) -> (image: CGImage, full: Bool)?",
           """static func decode(_ data: Data, pixels: CGSize, fit: BCDArt.Fit, shape: CGFloat? = nil,
                       preview: Bool = false) -> (image: CGImage, full: Bool, capped: Bool)?""")
    change("return (image, long >= native)", "return (image, long >= native, long < target)")
    change("    /// The long side, in pixels,", """    // ImageIO can report a frame for a truncated header. Once written,
    // those bytes would mask every later response, even after a relaunch.
    static func canCacheDownload(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= 32 * 1024 * 1024 else { return false }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return false }
        return width.doubleValue > 0 && height.doubleValue > 0
    }

    /// The long side, in pixels,""")
    change("let long = longSide(of: size, in: pixels, fit: fit)", """let target = longSide(of:size,in:pixels,fit:DeckArtLayout.letterbox(size,in:shape) ? .fit : fit)
        // A wide hero filling a portrait frame can span several screens. Only
        // the temporary image stops at the standard 1920-pixel hero width.
        let long = preview ? min(1920, target) : target""")
    change("Image(uiImage: image).resizable().scaledToFill()","Image(uiImage: image).resizable().scaledToFill()\n                    .offset(x:DeckArtLayout.heroOffset(image:image.size,frame:size,shape:shape))")
    change("""        guard let shape, image.size.height > 0 else { return false }
        return abs(log(image.size.width / image.size.height / shape)) > 0.5""",
           "        DeckArtLayout.letterbox(image.size,in:shape)")



def _cover_edits(replace, section):
    # A synthetic first Steam entry can have a different UUID on the second lookup.
    page = "BCDGamePageLive"
    section(page, "    func setCover(from file:", "    nonisolated private static func writeCover(",
            r'''    func setCover(from file: URL, for game: BCDGame) async throws {
        let failure = BCDGameError("BCD couldn't save the picture.")
        guard let old = entry(for: game, readSize: false) else { throw failure }
        let library = LibraryModel.shared
        let saved = library.entries.contains { $0.id == old.id }
        let folder = LibraryModel.documents.appendingPathComponent("bcd-art", isDirectory: true)
        let suffix = "-" + UUID().uuidString + ".jpg"
        let target = folder.appendingPathComponent(old.id.uuidString + suffix)
        var draft: URL? = target
        defer { if let draft { try? FileManager.default.removeItem(at: draft) } }
        try await Task.detached(priority: .userInitiated) {
            try Self.writeCover(from: file, to: target)
        }.value

        // Keep intervening edits, but never restore a removed row or supersede a later cover.
        guard var current = entry(for: game), current.coverFile == old.coverFile,
              !saved || library.entries.contains(where: { $0.id == old.id }) else { throw failure }
        let name = current.id.uuidString + suffix
        if current.id != old.id {
            guard !saved, let app = old.steamAppID, current.steamAppID == app else { throw failure }
            let owned = folder.appendingPathComponent(name)
            try FileManager.default.moveItem(at: target, to: owned)
            draft = owned
        }
        current.coverFile = name
        library.save(current)
        guard library.entries.contains(where: { $0.id == current.id && $0.coverFile == name }) else { throw failure }
        draft = nil
        BCDLiveStore.discardUnusedCover(old)
    }

''')
    replace(page, '        case "storeart": change(game) { $0.coverFile = nil }', '''        case "storeart":
            guard var entry = entry(for: game), entry.coverFile != nil else { return }
            let old = entry
            entry.coverFile = nil
            LibraryModel.shared.save(entry)
            BCDLiveStore.discardUnusedCover(old)''')
    action = "            backend?.set(id, to: value, for: game)"
    replace("BCDGamePage", action, action + '\n            if id == "storeart" { messages["cover"] = nil }')
    store = "BCDLiveStore"
    replace(store, "            LibraryModel.shared.remove(id)", '''            let library = LibraryModel.shared
            let old = library.entries.first { $0.id == id && $0.desktop != true && $0.steamAppID == nil }
            library.remove(id)
            if let old { Self.discardUnusedCover(old) }''')
    anchor = "    /// The cover the player chose (Documents/bcd-art),"
    replace(store, anchor, '''    // save/remove publish only after persistence. A failed edit still references the old file.
    static func discardUnusedCover(_ entry: LibraryEntry) {
        let prefix = entry.id.uuidString + "-"
        guard let name = entry.coverFile, name.hasPrefix(prefix), name.hasSuffix(".jpg") else { return }
        let token = String(name.dropFirst(prefix.count).dropLast(4))
        let legacy = Int(token).map { $0 >= 0 && String($0) == token } ?? false
        guard legacy || UUID(uuidString: token)?.uuidString == token else { return }
        let key = name.lowercased()
        guard !LibraryModel.shared.entries.contains(where: { row in
            row.coverFile.map { ($0 as NSString).lastPathComponent.lowercased() } == key
        }) else { return }
        let url = LibraryModel.documents.appendingPathComponent("bcd-art/" + name)
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return }
        try? FileManager.default.removeItem(at: url)
    }

''' + anchor)
