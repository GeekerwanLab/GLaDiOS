"""Unify the capsule across Edition, library, home, pickers and the Duo."""
def adapt(read,files,replace,section):
    section("BCDComponents","/// Art for a game no store has a picture of","/// Fades the top few",'''struct BCDArtPlaceholder: View {
    let game: BCDGame
    var kind: BCDGameArt.Kind = .cover
    var showTitle = true
    var body: some View {
        DeckSleeve(title:showTitle ? game.title : "",portrait:kind == .cover,desktop:game.isWindowsDesktop && showTitle)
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
    @State private var backing: UIImage?''')
    replace(art,'        _loaded = State(initialValue:', '''        _loadedURLs = State(initialValue: urls)
        _loaded = State(initialValue:''')
    replace(art,'guard let glow, let made = loaded?.glow','guard loadedURLs == urls, let glow, let made = loaded?.glow')
    replace(art,'''            .onDisappear { loaded = nil }''','''            .onDisappear { loaded = nil; backing = nil }''')
    replace(art,'''                guard pixels.width >= 1, pixels.height >= 1 else { return }''','''                guard !Task.isCancelled else { return }
                if loadedURLs != urls {
                    backing = nil
                    loaded = BCDArt.shared.cached(urls,glow:glow != nil)
                    loadedURLs = urls
                }
                guard !urls.isEmpty, pixels.width >= 1, pixels.height >= 1 else { return }''')
    replace(art,'''                if !Task.isCancelled { loaded = result }''','''                guard !Task.isCancelled, let result else { return }
                if loaded?.image !== result.image || backing == nil {
                    backing = wrongShape(result.image) ? DeckLetterbox.make(result.image) : nil
                }
                loaded = result''')
    replace(art,'if let image = loaded?.image {','if loadedURLs == urls, let image = loaded?.image {')
    replace(art,'''                ZStack {
                    Image(uiImage: image).resizable().scaledToFill()
                        .overlay(Color.black.opacity(0.55))
                    Image(uiImage: image).resizable().scaledToFit()
                }''','''                Color(red:0.11,green:0.15,blue:0.20)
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
    change("        let full: Bool\n        var glow:", "        let full: Bool\n        let source: URL\n        var glow:")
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
        let continuation: CheckedContinuation<Loaded?, Never>
    }

    @MainActor private final class Flight {
        var waiters: [UUID: Waiter] = [:]
        var task: Task<Void, Never>?

        func largest(in size: CGSize?) -> (key: UUID, value: Waiter)? {
            waiters.max { $0.value.frame.scale(in: size) < $1.value.frame.scale(in: size) }
        }

        func cancel() {
            task?.cancel()
            for waiter in waiters.values { waiter.continuation.resume(returning: nil) }
            waiters.removeAll()
        }
    }

    private let memory = NSCache<NSString, Box>()
    private var running: [String: Flight] = [:]
    private var missing = DeckArtRetry()
""")
    section(art, "    func load(_ urls: [URL]", "        if glow, box.glow == nil", """    func load(_ urls: [URL], pixels: CGSize, fit: Fit, glow: Bool, shape: CGFloat? = nil) async -> Loaded? {
        guard !Task.isCancelled else { return nil }
        let key = Self.key(urls)
        let frame = Frame(pixels: pixels, fit: fit, shape: shape)
        if let box = memory.object(forKey: key as NSString), box.covers(frame),
           !missing.tryPreferred(before: box.source, in: urls) {
            return loaded(box, key: key, glow: glow)
        }

        let id = UUID()
        let generation = self.generation
        let result: Loaded? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard generation == self.generation, !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                let flight = running[key] ?? Flight()
                if flight.task == nil {
                    let candidates = missing.candidates(urls)
                    guard !candidates.isEmpty else { continuation.resume(returning: nil); return }
                    running[key] = flight
                    flight.task = Task(priority: .utility) { await self.run(candidates, key: key) }
                }
                flight.waiters[id] = Waiter(frame: frame, glow: glow, continuation: continuation)
            }
        } onCancel: {
            Task { @MainActor in
                guard let flight = self.running[key],
                      let waiter = flight.waiters.removeValue(forKey: id) else { return }
                if flight.waiters.isEmpty {
                    self.running[key] = nil
                    flight.cancel()
                }
                waiter.continuation.resume(returning: nil)
            }
        }
        return generation == self.generation && !Task.isCancelled ? result : nil
    }

    @concurrent private static func decode(_ data: Data, for frame: Frame, glow: Bool) async
        -> (image: CGImage, full: Bool, glow: BCDGlow?)? {
        guard !Task.isCancelled,
              let picture = BCDArtFiles.decode(data, pixels: frame.pixels, fit: frame.fit, shape: frame.shape),
              !Task.isCancelled else { return nil }
        return (picture.image, picture.full, glow ? BCDGlow.make(from: picture.image) : nil)
    }

    // One worker per ordered URL list. Purge and last-waiter cancellation stop that
    // worker, so check cancellation after each suspension before publishing anything.
    private func run(_ candidates: [URL], key: String) async {
        guard !Task.isCancelled, let flight = running[key] else { return }
        for url in candidates {
            let bytes = await BCDArtFiles.fetch(for: url)
            guard !Task.isCancelled else { return }
            guard let data = bytes.data else {
                missing.failed([url], absent: bytes.absent)
                continue
            }

            // Pick after I/O. A larger frame joining during decode can reuse these same bytes.
            let previous = memory.object(forKey: key as NSString)
            var size = previous?.source == url ? previous?.image.size : nil
            while let target = flight.largest(in: size) {
                let frame = target.value.frame
                let glow = flight.waiters.values.contains { $0.glow }
                let picture = await Self.decode(data, for: frame, glow: glow)
                guard !Task.isCancelled else { return }
                guard let picture else {
                    missing.failed([url])
                    break
                }
                let decoded = Box(image: UIImage(cgImage: picture.image), full: picture.full, glow: picture.glow, source: url)
                let box = store(decoded, key: key)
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

    private func store(_ decoded: Box, key: String) -> Box {
        var box = decoded
        if let old = memory.object(forKey: key as NSString), old.source == decoded.source {
            if decoded.glow == nil { decoded.glow = old.glow }
            if !decoded.full && old.covers(Frame(pixels: decoded.image.size, fit: .fill, shape: nil)) {
                old.glow = decoded.glow
                box = old
            }
        }
        memory.setObject(box, forKey: key as NSString, cost: box.cost)
        return box
    }

    private func loaded(_ box: Box, key: String, glow: Bool) -> Loaded {
""")
    change('        running.removeAll()', '''        for flight in running.values { flight.cancel() }
        running.removeAll()
        missing.reset()''')
    section(art, "    static func data(for url: URL) async -> Data? {","    /// A stable file name", """    static func data(for url: URL) async -> Data? {
        await fetch(for:url).data
    }
    @concurrent static func fetch(for url:URL) async -> (data:Data?,absent:Bool) {
        guard !Task.isCancelled else { return (nil,false) }
        if url.isFileURL { return (try? Data(contentsOf:url,options:.mappedIfSafe),false) }
        guard url.scheme == "https" else { return (nil,true) }
        let file = folder.appendingPathComponent(name(for:url))
        if let data = try? Data(contentsOf:file,options:.mappedIfSafe), !data.isEmpty { return (data,false) }
        let request = URLRequest(url:url,timeoutInterval:8)
        guard !Task.isCancelled,let (data,response) = try? await URLSession.shared.data(for:request),
              !Task.isCancelled,let http=response as? HTTPURLResponse else {return (nil,false)}
        guard http.statusCode == 200, !data.isEmpty, data.count <= 32 * 1024 * 1024,
              let source=CGImageSourceCreateWithData(data as CFData,nil), CGImageSourceGetCount(source)>0
        else {return (nil,http.statusCode == 404 || http.statusCode == 410)}
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try? data.write(to:file,options:.atomic)
        return (data,false)
    }

""")
    change("static func decode(_ data: Data, pixels: CGSize, fit: BCDArt.Fit)", "static func decode(_ data: Data, pixels: CGSize, fit: BCDArt.Fit, shape: CGFloat? = nil)")
    change("let long = longSide(of: size, in: pixels, fit: fit)", "let long = longSide(of:size,in:pixels,fit:DeckArtLayout.letterbox(size,in:shape) ? .fit : fit)")
    change("fit: .fill, glow: glow != nil)", "fit: .fill, glow: glow != nil, shape:shape)")
    change("Image(uiImage: image).resizable().scaledToFill()","Image(uiImage: image).resizable().scaledToFill()\n                    .offset(x:DeckArtLayout.heroOffset(image:image.size,frame:size,shape:shape))")
    change("""        guard let shape, image.size.height > 0 else { return false }
        return abs(log(image.size.width / image.size.height / shape)) > 0.5""",
           "        DeckArtLayout.letterbox(image.size,in:shape)")

