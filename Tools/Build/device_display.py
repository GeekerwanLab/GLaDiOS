"""Wire the same monitor policy into the picker, new entries and the Steam desktop."""
def integrate(replace, section):
    # Changing a fixed camera side to either side need not rotate the
    # session. Re-requesting both sides on a stationary iPad can flip it.
    request = '            if let mask = new.mask ?? (old.locked ? device.orientation.interfaceMask : nil) {'
    replace('BCDOrientation', request, '''            if old.locked, new == .landscape, scene.interfaceOrientation.isLandscape {
                let held = device.orientation
                if !held.isLandscape || held.interfaceMask?.rawValue == 1 << scene.interfaceOrientation.rawValue {
                    continue
                }
            }
''' + request)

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
