"""Wire the same monitor policy into the picker, new entries and the Steam desktop."""


def integrate_orientation(replace, section):
    orientation = 'BCDOrientation'
    # Preserve the old values for desktops, tools and installers. A game
    # always allows both landscape sides, including after a settings change.
    section(orientation, '// The screen orientation of a game session', '/// What a session does', '')
    replace(orientation, 'enum BCDOrientationRules {', '''enum BCDOrientationRules {
    // A Dock game without a saved profile uses a temporary desktop entry.
    // Local installers and tools have neither a Dock game nor a play record.
    static func isGame(desktop: Bool, remember: Bool, dock: Bool, installsOnly: Bool) -> Bool {
        dock ? !installsOnly : !desktop && remember
    }

    static func sessionChoice(_ saved: BCDOrientationChoice, playing: Bool) -> BCDOrientationChoice {
        playing ? .landscape : saved
    }
''')
    section(orientation, '    /// Puts `new', '        guard new != choice else {', '''    private(set) var playing = false
    private var gameScenes: Set<ObjectIdentifier>?

    func begin(_ choice: BCDOrientationChoice, playing: Bool) {
        if playing && !self.choice.locked { gameScenes = [] }
        self.playing = playing
        apply(choice)
    }

    func end(restoring previous: BCDOrientationChoice = .free) {
        let returnToMenu = playing && previous == .free
        playing = false
        gameScenes = nil
        apply(previous, returnToMenu: returnToMenu)
    }

    // The delegate keeps both sides available throughout a game.
    private var target: UIInterfaceOrientationMask? {
        let held = UIDevice.current.orientation
        return playing && held.isLandscape ? held.interfaceMask : choice.mask
    }

    // On iPad, skipping the first geometry request when entering a game
    // already in landscape can leave the menu stuck in portrait after exit.
    // Count each scene only once it becomes active, including late activation.
    private func requestMask(_ mask: UIInterfaceOrientationMask, for scene: UIWindowScene,
                             fits: Bool) -> UIInterfaceOrientationMask? {
        guard playing, gameScenes?.insert(ObjectIdentifier(scene)).inserted == true else {
            return fits ? nil : mask
        }
        if fits && mask == .landscape {
            // No horizontal device reading. Keep this scene on its current side.
            return scene.interfaceOrientation == .landscapeLeft ? .landscapeLeft : .landscapeRight
        }
        return mask
    }

    func apply(_ requested: BCDOrientationChoice, returnToMenu: Bool = false) {
        let new = BCDOrientationRules.sessionChoice(requested, playing: playing)
''')
    section(orientation, '            if let mask = new.mask ??',
            '                scene.requestGeometryUpdate(', '''            if new.locked && scene.activationState != .foregroundActive { continue }
            if let desired = target ?? (old.locked ? device.orientation.interfaceMask : nil) {
                let fits = new.locked && BCDOrientationRules.allows(mask: desired.rawValue, interfaceRaw: scene.interfaceOrientation.rawValue)
                // A single orientation can keep iPad menus on that side on the next turn.
                // Ask for the full menu mask once the game has actually entered landscape.
                let releasePad = returnToMenu && device.userInterfaceIdiom == .pad
                    && scene.activationState == .foregroundActive && scene.interfaceOrientation.isLandscape
                guard let mask = requestMask(releasePad ? bcdDeclaredOrientations : desired, for: scene, fits: fits) else { continue }
''')
    replace(orientation, '    private var activeObserver: NSObjectProtocol?', '''    private var activeObserver: NSObjectProtocol?
    private var turnObserver: NSObjectProtocol?''')
    replace(orientation, 'forName: UIApplication.didBecomeActiveNotification',
            'forName: UIScene.didActivateNotification')
    replace(orientation, '            MainActor.assumeIsolated { self?.reassert(reason: "activate") }', '''            MainActor.assumeIsolated { self?.reassert(reason: "activate") }
        }
        turnObserver = NotificationCenter.default.addObserver(forName: UIDevice.orientationDidChangeNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.playing == true { self?.reassert(reason: "turn") }
            }''')
    replace(orientation, '        activeObserver = nil', '''        activeObserver = nil
        if let observer = turnObserver { NotificationCenter.default.removeObserver(observer) }
        turnObserver = nil''')
    replace(orientation, 'guard choice.locked, let mask = choice.mask else',
            'guard choice.locked, let mask = target else')
    replace(orientation, '            guard !fits else { continue }',
            '''            guard scene.activationState == .foregroundActive,
                  let mask = requestMask(mask, for: scene, fits: fits) else { continue }''')
    replace(orientation, '        BCDOrientationLock.shared.supported\n',
            '''        if window?.windowScene?.session.role == .windowExternalDisplayNonInteractive { return bcdDeclaredOrientations }
        return BCDOrientationLock.shared.supported
''')

    live = 'BCDOrientationLive'
    section(live, '// Off, the default,', '    static let key =', '''enum BCDOrientationLive {
''')
    section(live, '    /// What Settings says for every game.', '    static var global:', '')
    section(live, '    /// A library session starts:', '\n}', '''    private static func onMain(_ body: @escaping @MainActor () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated(body) }
        else { DispatchQueue.main.async { body() } }
    }

    static func sessionBegan(_ entry: LibraryEntry, remember: Bool, dock: Bool) {
        onMain {
            let playing = BCDOrientationRules.isGame(desktop: entry.desktop == true, remember: remember,
                                                     dock: dock, installsOnly: dock && DockInstallers.installsOnly)
            let lock = BCDOrientationLock.shared
            lock.onLog = { LogStore.shared.log($0) }
            lock.begin(choice(for: entry), playing: playing)
        }
    }

    static func sessionEnded() {
        onMain { BCDOrientationLock.shared.end() }
    }''')
    section('Library', '        BCDOrientationLive.sessionBegan(entry)', '\n',
            '        BCDOrientationLive.sessionBegan(entry, remember: remember, dock: dock != nil)')
    section('BCDSessionFeelLive', '        orientationAtStart = BCDOrientationLive.choice(for: entry)', '\n',
            '        orientationAtStart = BCDOrientationLock.shared.choice')

    # Retain the setting only where it still has an effect. Never rewrite
    # saved game preferences merely by opening the page or saving a layout.
    # Frame generation replaces the preceding block up to this declaration.
    replace('BCDGamePageLive', '        let fx = BCDLocalFXLive.controls(entry, profile)',
            '''        let fx = BCDLocalFXLive.controls(entry, profile)
        if entry.desktop != true { settings.removeAll { $0.id == "orientation" } }''')
    section('BCDGamePageLive', 'note: "How the screen turns while this game runs.', '\n',
            'note: deckText("选择 Windows 桌面的屏幕方向。", "Choose the screen orientation for the Windows desktop.")),')
    replace('BCDMenuMore', '        let zoom = BCDMagnifierState.nearestZoom(BCDMagnifierCurrent.state.zoom)',
            '''        if BCDOrientationLock.shared.playing { rows.removeAll { $0.id == "mm.turn" || $0.id == "mm.flip" } }
        let zoom = BCDMagnifierState.nearestZoom(BCDMagnifierCurrent.state.zoom)''')
    replace('BCDMenuMore', 'if let choice = BCDOrientationChoice(rawValue: value) {',
            'if model.current != nil, let choice = BCDOrientationChoice(rawValue: value) {')
    replace('BCDMenuMore', 'private static func flipScreen() {',
            'private static func flipScreen() {\n        guard model.current != nil else { return }')
    title = 'Desktop and tool orientation'
    note = 'Applies to the Windows desktop, tools and installers. Games always stay in landscape and turn as you switch sides.'
    section('BCDSettingsSections', 'footer: "A game\'s own choices, on its page, come first:', '\n',
            '''footer: deckText("游戏详情页的分辨率、帧率上限（默认为 60）和 MetalFX 设置优先。",
                                              "Each game’s resolution, frame rate limit (60 by default) and MetalFX settings take priority.")) {''')
    section('BCDSettingsSections', 'BCDSettingsID.control(.graphics, "orientation"), title:', '                                    choices:',
            f'''BCDSettingsID.control(.graphics, "orientation"), title: deckText("桌面和工具的屏幕方向", "{title}"),
                                    note: deckText("仅用于 Windows 桌面、工具和安装程序。游戏始终横屏，左右转动设备时画面会随之转向。", "{note}"),
''')
    replace('ConfigCatalog.generated', 'title: "Screen orientation during a game"', f'title: "{title}"')
    section('ConfigCatalog.generated', 'note: "Unset: the screen follows the way the device', 'choices: [("", "Follow the device")',
            f'note: "{note}", ')


def integrate(replace, section):
    integrate_orientation(replace, section)

    guest = 'GuestDisplay'
    replace(guest, 'import Foundation\n', 'import Foundation\n#if canImport(CoreGraphics)\nimport CoreGraphics\n#endif\n')
    section(guest, '/// ml1172: the Resolution choices', 'enum ResolutionChoices {',
            '/// Use the physical panel for the default, and keep every explicit PC mode.\n')
    section(guest, '    /// Pixel counts of the screen-shaped choices:', '    static let widescreen',
            '''    // The default has its own device policy. Other choices remain available.
    static let lightBudget = 944 * 656
''')
    section(guest, '        s.points.height > 0 ?', '    /// The screen', '''        if let panel = DeckDisplayPolicy.landscape(s.pixels) {
            return Double(panel.w) / Double(panel.h)
        }
        let a = max(s.points.width, s.points.height), b = min(s.points.width, s.points.height)
        return b > 0 && a.isFinite && a <= b * 3 ? Double(a / b) : 16.0 / 9
    }

''')
    section(guest, '    static func defaultSize(for s: Screen', '    static var defaultValue:',
            '''    static func defaultSize(for s: Screen = screen) -> (w: Int, h: Int) {
        let mode = DeckDisplayPolicy.recommended(s.pixels)
        return (mode.w, mode.h)
    }
''')
    section(guest, '    /// madeira-bcd: this screen\'s shape at 720 lines', '    static func screen720(for',
            '    /// Extra mode for games requiring at least 720 lines on constrained screens.\n')
    section(guest, '        let native = (w: Int(s.pixels.width)', '        var out = [Group', r'''        let native = DeckDisplayPolicy.landscape(s.pixels) ?? DeckDisplayPolicy.fallback
        var own: [Choice] = []
        func add(_ size: (w: Int, h: Int), _ label: String) {
            guard size.w <= 3840, size.h <= 2160, !own.contains(where: { $0.w == size.w && $0.h == size.h }) else { return }
            own.append(Choice(w: size.w, h: size.h, label: "\(size.w)×\(size.h) · \(label)"))
        }
        let recommended = defaultSize(for: s)
        let light = shape(s, pixels: lightBudget)
        if light.w < recommended.w && light.h < recommended.h { add(light, "light") }
        add(recommended, "default")
        if let lines = screen720(for: s) { add(lines, "720 lines") }
        let high = shape(s, pixels: 1920 * 1080)
        if high.w < native.w && high.h < native.h { add(high, "≈1080p") }
        add((native.w, native.h), "native")
''')
    replace(guest, '        let d = defaultSize(for: s), l = lines(s, 720), native = Int(s.pixels.width) * Int(s.pixels.height)\n        return d.h < 720 && l.w * l.h < native ? l : nil',
            '''        guard let panel = DeckDisplayPolicy.landscape(s.pixels), panel.h > 720 else { return nil }
        return defaultSize(for: s).h < 720 ? lines(s, 720) : nil''')
    # A stored 1408x648 can be a deliberate user setting. Never infer intent from its value.
    replace('Library', '        resetPhoneResolution()\n', '')
    section('Library', '    /// ml1172: every new entry used to get', '    private var flagAnnounced', '')
    section('Library', '    /// desktop size. ml1172: new entries', '    var resolution = ResolutionChoices.defaultValue',
            '    /// desktop size. Only new entries inherit the panel recommendation.\n')
    section('ContentView', '            // ml1185: without desktop-size', '            // A Steam game', '''            let monitor = DeckDisplayPolicy.desktop(MadeiraConfig.get("desktop-size"),
                automatic: DeckDisplayPolicy.recommended(ResolutionChoices.screen.pixels))
            var (width, height) = (monitor.w, monitor.h)
''')
    replace('BCDSettingsSections', 'label: "Standard · " + Self.size(backend.defaultResolution)',
            'label: "设备推荐 · " + Self.size(backend.defaultResolution)')
    section('BCDArt', '    /// What BCDArt keeps decoded', '    /// The picture already decoded', r'''    /// Cache cost is bounded separately from the visible artwork.
    static var budget: Int {
        let screen = UIApplication.shared.bcdAppScenes.map(\.screen).first ?? UIScreen.main
        return DeckDisplayPolicy.artBudget(screen.nativeBounds.size)
    }

''')
    replace('MadeiraApp', '        _ = ResolutionChoices.screen',
            '''        _ = ResolutionChoices.screen
        DeckDeviceReport.writeIfRequested()''')

    # Old builds persist a literal size, with no way to tell an old default
    # from a deliberate selection. Only follow a marker paired with that exact
    # size. A write by a preset, the FX session copy or the user unpins auto.
    replace('Library', '    var resolution = ResolutionChoices.defaultValue\n', '''    var resolution = ResolutionChoices.defaultValue {
        didSet { iDeckAutomaticResolution = nil }
    }
    var iDeckAutomaticResolution: String? = ResolutionChoices.defaultValue
    var followsPanel: Bool { iDeckAutomaticResolution == resolution }
    var resolutionChoice: String { followsPanel ? DeckDisplayPolicy.followPanel : resolution }

    mutating func chooseResolution(_ value: String) {
        if value == DeckDisplayPolicy.followPanel {
            resolution = ResolutionChoices.defaultValue
            iDeckAutomaticResolution = resolution
        } else {
            resolution = value
        }
    }

    func matchingPanel() -> Self {
        guard followsPanel, resolution != ResolutionChoices.defaultValue else { return self }
        var local = self
        local.chooseResolution(DeckDisplayPolicy.followPanel)
        return local
    }
''')
    replace('Library', '                entries = doc.entries\n',
            '                entries = doc.entries.map { $0.matchingPanel() }\n')
    replace('Library', '''        let size = resolution.split(separator: "x").compactMap { Int($0) }
        guard size.count == 2, (320...4096).contains(size[0]), (240...4096).contains(size[1]),''',
            '''        guard DeckDisplayPolicy.game(resolution) != nil,''')
    replace('ContentView', '        var entry = prepared\n', '        var entry = prepared.matchingPanel()\n')
    replace('ContentView', '        let profile = originalProfile.map { BCDLocalFXLive.session($0) }',
            '        let profile = originalProfile.map { BCDLocalFXLive.session($0.matchingPanel()) }')

    # The Wine desktop and monitor share the resolved size. Do not reapply
    # the base mode over an NGX/MetalFX intermediate size.
    section(guest, '    /// Chooses the session\'s virtual monitor', '        setenv("MADEIRA_SCREEN_W",',
            '''    /// The caller supplies physical pixels for the automatic mode.
    /// A title-specific mode (including a transient FX plan) takes precedence.
    @discardableResult
    static func configureSessionDefault(view: CGSize, knob: String?) -> (w: Int, h: Int, source: String) {
        let requested = DeckDisplayPolicy.game(knob)
        let mode = requested ?? DeckDisplayPolicy.recommended(view)
        let source = requested == nil ? "panel" : "knob"
''')
    for spaces in (16, 8):
        pad = ' ' * spaces
        replace('Library', '\n'+pad+'GuestDisplay.configureSessionDefault(view: CGSize(width: 1280, height: 720), knob: resolution)',
                '\n'+pad+'GuestDisplay.configureSessionDefault(view: ResolutionChoices.screen.pixels, knob: followsPanel ? nil : resolution)')
    replace('ContentView', '''            if let size = profile?.resolution.split(separator: "x").compactMap({ Int($0) }), size.count == 2 {
                width = size[0]; height = size[1]
            }''',
            '''            if let size = DeckDisplayPolicy.game(profile?.resolution) {
                width = size.w; height = size.h
            }''')
    section('ContentView', '            setenv("MADEIRA_SCREEN_W", String(width), 1)', '            MadeiraDock.requestLaunch(',
            r'''            GuestDisplay.configureSessionDefault(view: ResolutionChoices.screen.pixels, knob: "\(width)x\(height)")
''')

    section(guest, '    /// Standard modes a session default is chosen from',
            '    /// The caller supplies physical pixels', '')
    page = 'BCDGamePageLive'
    section(page, '        let groups = ResolutionChoices.groups()', '        var rates: [BCDGameChoice] = []', '')
    section(page, '            BCDGameSetting(id: "resolution", title: "Resolution",', '            BCDGameSetting(id: "scaling",',
            '''            DeckResolutionPicker.setting(entry.resolutionChoice,
                metalFX: entry.metalFXUpscale == 1.5 || profile.get("metalfx-upscale") == "1.5"),
''')
    section(page, "    /// BCD's names for the engine's sizes", '    private static let scaling', '')
    replace(page, '        case "resolution": change(game) { $0.resolution = value }',
            '        case "resolution": change(game) { $0.chooseResolution(value) }')
    section(page, '    /// Night round 2026-11-11 (T2 S-PERF1;', '    /// madeira-bcd (KosmicKrisp):', '')
