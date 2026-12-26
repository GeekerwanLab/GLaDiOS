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
    replace(art,'''    /// Addresses that answered with nothing usable this session (a store without that size).
    private var missing = Set<URL>()''','''    private var missing = DeckArtRetry()''')
    replace(art,'let candidates = urls.filter { !missing.contains($0) }','let candidates = missing.candidates(urls)')
    replace(art,'missing.formUnion(result.misses)', 'if !task.isCancelled { missing.failed(result.misses) }')
    replace(art,'        running.removeAll()','''        for task in running.values { task.cancel() }
        running.removeAll()
        missing.reset()''')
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
    change("        var misses: [URL] = []\n    }","        var misses: [URL] = []\n        var absent: [URL] = []\n        var source: URL?\n    }")
    change("        func covers(_ pixels: CGSize, _ fit: Fit) -> Bool", "        func covers(_ pixels: CGSize, _ fit: Fit, shape: CGFloat? = nil) -> Bool")
    change("            return (fit == .fill ? max(x, y) : min(x, y)) <= 1.001",
           "            let fill = fit == .fill && !DeckArtLayout.letterbox(image.size,in:shape)\n            return (fill ? max(x,y) : min(x,y)) <= 1.001")
    change("    func load(_ urls: [URL], pixels: CGSize, fit: Fit, glow: Bool)", "    func load(_ urls: [URL], pixels: CGSize, fit: Fit, glow: Bool, shape: CGFloat? = nil)")
    s=read(art)
    assert s.count("sharp(key, pixels, fit, glow)")==2
    files[art]=s.replace("sharp(key, pixels, fit, glow)","sharp(key, pixels, fit, glow, urls, shape)")
    change("            var misses: [URL] = []\n            for url", "            var misses: [URL] = [], absent: [URL] = []\n            for url")
    change("                guard let data = await BCDArtFiles.data(for: url) else {\n                    if Task.isCancelled { break }\n                    misses.append(url)", """                let bytes = await BCDArtFiles.fetch(for:url)
                guard let data = bytes.data else {
                    if Task.isCancelled { break }
                    if bytes.absent { absent.append(url) } else { misses.append(url) }""")
    change("BCDArtFiles.decode(data, pixels: pixels, fit: fit)", "BCDArtFiles.decode(data, pixels:pixels, fit:fit, shape:shape)")
    change(": nil, misses: misses)",": nil, misses: misses, absent: absent, source: url)")
    change("return Decoded(misses: misses)","return Decoded(misses: misses, absent: absent)")
    change("""        if !task.isCancelled { missing.failed(result.misses) }
        guard let image = result.image else { return nil }
        let box = Box(image: UIImage(cgImage: image), full: result.full, glow: result.glow)
        if let old = memory.object(forKey: key as NSString) {""","""        guard !task.isCancelled else { return nil }
        missing.failed(result.misses)
        missing.failed(result.absent,absent:true)
        guard let image = result.image, let winning = result.source else { return nil }
        let box = Box(image: UIImage(cgImage: image), full: result.full, glow: result.glow, source:winning)
        if let old = memory.object(forKey:key as NSString), old.source == winning {""")
    change("""    private func sharp(_ key: String, _ pixels: CGSize, _ fit: Fit, _ glow: Bool) -> Loaded? {
        guard let box = memory.object(forKey: key as NSString), box.covers(pixels, fit) else { return nil }""","""    private func sharp(_ key: String, _ pixels: CGSize, _ fit: Fit, _ glow: Bool, _ urls:[URL], _ shape:CGFloat?) -> Loaded? {
        guard let box = memory.object(forKey:key as NSString), box.covers(pixels,fit,shape:shape),
              !missing.tryPreferred(before:box.source,in:urls) else { return nil }""")
    section(art, "    static func data(for url: URL) async -> Data? {","    /// A stable file name", """    static func data(for url: URL) async -> Data? {
        await fetch(for:url).data
    }
    static func fetch(for url:URL) async -> (data:Data?,absent:Bool) {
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

