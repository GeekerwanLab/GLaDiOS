# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Apply GLaDiOS colors at the upstream style, profile and control boundaries."""


def integrate(read, files, replace, section):
    # On short phones the first-run checklist used to push both ways to
    # proceed below the fold. Keep the same actions and screen-reader order.
    setup = 'BCDSetupView'
    replace(setup, '    private var welcome: some View {\n        VStack(alignment: .leading, spacing: 22) {',
            r'''    @Environment(\.horizontalSizeClass) private var setupWidth
    @Environment(\.verticalSizeClass) private var setupHeight
    private var compactWelcome: Bool { setupWidth == .compact || setupHeight == .compact }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: compactWelcome ? 14 : 22) {''')
    replace(setup, '                VStack(alignment: .leading, spacing: 14) {\n                    ForEach(offered.indices,',
            '                VStack(alignment: .leading, spacing: compactWelcome ? 10 : 14) {\n                    ForEach(offered.indices,')
    replace(setup, '''                primary("开始设置", symbol: "arrow.right") { model.next() }.padding(.top, 6)
                secondary("暂时跳过") { model.skip() }''', '''                if !compactWelcome { welcomeActions }''')
    replace(setup, '                .id(model.step).id(jitPath)', '''                .id(model.step).id(jitPath)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if model.step == .welcome && compactWelcome && OnboardingModel.debuggable {
                        welcomeActions
                            .padding(.horizontal, 24).padding(.vertical, 10)
                            .frame(maxWidth: 560)
                            .frame(maxWidth: .infinity)
                            .background(BCDStyle.ground)
                            .overlay(alignment: .top) { BCDStyle.stroke.frame(height: 0.5) }
                    }
                }''')
    replace(setup, '    private var welcome: some View {', '''    private var welcomeActions: some View {
        let layout = compactWelcome
            ? AnyLayout(HStackLayout(spacing: 12))
            : AnyLayout(VStackLayout(spacing: 10))
        return layout {
            primary("开始设置", symbol: "arrow.right") { model.next() }
                .accessibilityIdentifier("setup.begin")
            secondary("暂时跳过") { model.skip() }
                .fixedSize(horizontal: compactWelcome, vertical: true)
                .frame(minWidth: 96)
                .accessibilityIdentifier("setup.skip")
        }
    }

    private var welcome: some View {''')

    core, store = 'BCDThemeCore', 'BCDTheme'
    # One stock entry in both designs. The old violet profile still lives in
    # BCDThemes.json and is selectable by its original ID, including on upgrade.
    section(core, '    static let original = BCDThemeProfile(', '    /// An opaque tint', '''
    static let edition = BCDThemeProfile(id: "bcd-arcade", name: "Porcelain Orange", colors: DeckPalette.porcelain.profile)
    static let editionDark = BCDThemeProfile(id: "bcd-arcade", name: "Midnight Orange", colors: DeckPalette.midnight.profile)
    static let original = editionDark

''')
    replace(core, '''        let accent = id == Self.edition.id
            ? BCDThemeRGB(red: 0.48, green: 0.39, blue: 0.83)
            : rgb("accentSecondary")''', '''        if id == Self.edition.id { return rgb("groundTop") }
        let accent = rgb("accentSecondary")''')
    # The seed generator darkens its fills for white text. Don't inherit the
    # dark ink needed by the two bright orange stock fills.
    replace(core, '"accent": accent.hex, "accentSecondary": secondary.accessibleFill.hex,',
            '"accent": accent.hex, "accentSecondary": secondary.accessibleFill.hex, "onAccent": white.hex,')
    replace(core, r'"The \(role) color must be a six-digit hex color, such as #7C3AED."',
            r'deckText("颜色字段「\(role)」须使用六位十六进制色值，例如 #FFAD24。", "The \(role) color must be a six-digit hex color, such as #FFAD24.")')
    section(store, '        self.presets = (presets ?? bundled', '        if let data = defaults.data(forKey: Self.storageKey)', '''
        let included = (presets ?? bundled ?? []).compactMap { try? $0.validated() }
        self.presets = [.original] + included.filter { $0.id != BCDThemeProfile.original.id }
''')
    replace(store, 'design.edition && usePaper ? stock : current',
            'design.edition && (usePaper || current.id == BCDThemeProfile.original.id) ? stock : current')
    replace(store, 'design.edition ? [stock] + profiles : profiles',
            'design.edition ? [stock] + profiles.filter { $0.id != stock.id } : profiles')
    replace(store, 'if id == BCDThemeProfile.edition.id { useEditionPalette(true); return }',
            'if design.edition && id == BCDThemeProfile.edition.id { useEditionPalette(true); return }')
    replace(store, 'guard design.edition else { return }\n        usePaper = enabled',
            'guard design.edition, usePaper != enabled else { return }\n        usePaper = enabled')
    replace(store, 'current = presets.first { $0.id == "bcd-violet" } ?? presets[0]',
            '''resetColors()
    }

    func resetColors() {
        current = .original
        useEditionPalette(true)''')
    replace(store, 'railOverride ?? (isDark ? BCDThemeRGB(red: 35/255, green: 37/255, blue: 42/255) : displayed.rgb("accent"))',
            'railOverride ?? (isDark ? displayed.rgb("panel") : displayed.rgb("accent"))')
    # Dark presentation windows can be hosted above the light library. Do not
    # revive the last inactive profile when resolving their UIKit colors.
    section(store, '        guard displayed.id == BCDThemeProfile.edition.id', '    func setMainColor(_ color: Color)', '''        let profile = displayed
        guard design.edition, !design.dark, profile.id == BCDThemeProfile.edition.id else { return profile.rgb(role).color }
        let light = profile.rgb(role).uiColor
        let dark = BCDThemeProfile.editionDark.rgb(role).uiColor
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
''')
    section(store, "/// The app's tint (MadeiraApp)", "/// Keeps Arcade Dark/Light", '''struct BCDThemeTint: ViewModifier {
    func body(content: Content) -> some View {
        content.tint(BCDThemeStore.shared.color("accentSoft"))
    }
}

''')
    appearance = 'BCDSettingsAppearance'
    replace(appearance, '"Use BCD Violet"', 'deckText("恢复 GLaDiOS 默认配色", "Restore GLaDiOS Colors")')
    replace(appearance, 'themes.select("bcd-violet")', 'themes.resetColors()')
    replace(appearance, '"BCD Violet will be selected. Your other profiles will stay available."',
            'deckText("将恢复 GLaDiOS 默认配色，其他配色方案会保留。", "GLaDiOS colors will be restored. Your other profiles will stay available.")')
    # Empty raw values have always meant follow the profile. Keep them intact.
    for unit, label in [('BCDTouchLook', 'BCD violet'), ('BCDSessionFeel', 'Violet')]:
        replace(unit, f'case .violet: return "{label}"',
                'case .violet: return deckText("跟随主题", "Follow Theme")')

    controls(replace, section)
    prompts(replace)
    starting(replace, section)
    # Inline icons and link text require the readable accent, particularly
    # on the white surface. Keep the fill colors for buttons and progress.
    for unit, old, new, expected in (
        ('BCDHomeView', '.foregroundStyle(BCDEdition.blue)', '.foregroundStyle(BCDStyle.lavender)', 4),
        ('BCDModsView', '.foregroundStyle(.orange)', '.foregroundStyle(BCDStyle.amber)', 4),
    ):
        source = read(unit)
        if source.count(old) != expected:
            raise ValueError(f'Unexpected color roles in {unit}')
        files[unit] = source.replace(old, new)


def prompts(replace):
    # Keep SwiftUI localization keys and the original accessibility labels.
    # The system placeholder ink is too faint on porcelain and midnight.
    for unit, label, field in (
        ('BCDLibraryView', '"Find a game"', '$query'),
        ('BCDRecommendedCatalogView', '"Find a game"', '$query'),
        ('BCDWorkshopView', '"Search the Workshop"', '$query'),
        ('BCDSettingsSections', '"Port"', '$portText'),
        ('BCDModsView', '"Existing folder (optional)"', '$parent'),
        ('BCDModsView', 'draft.isFolder ? "New folder name" : "New filename"', '$name'),
        ('BCDSettingsAppearance', '"方案名称"', '$profileName'),
        ('BCDGamePage', '"游戏名或 AppID"', '$query'),
        ('BCDSettingsAll', 'prompt', 'text'),
        ('BCDAddGame', 'info.title', '$name'),
    ):
        start = f'TextField({label}, text: {field}'
        replace(unit, start + ')', start + f', prompt: Text({label}).foregroundStyle(BCDStyle.textSoft))')
    replace('BCDGamePage', 'TextField(prompt, text: $draft, axis: .vertical)',
            'TextField(prompt, text: $draft, prompt: Text(verbatim: prompt).foregroundStyle(BCDStyle.textSoft), axis: .vertical)')
    replace('BCDSettingsAll', 'TextField(entry.defaultValue.isEmpty ? "默认" : BCDSettingsText.scrub(entry.defaultValue), text: $draft)',
            """let hint = entry.defaultValue.isEmpty ? "默认" : BCDSettingsText.scrub(entry.defaultValue)
            TextField(hint, text: $draft, prompt: Text(verbatim: hint).foregroundStyle(BCDStyle.textSoft))""")


def controls(replace, section):
    style = 'BCDStyle'
    replace(style, 'shape.fill(BCDInterfaceDesign.isEdition ? (tint ?? BCDStyle.surfaceRaised) : BCDStyle.surfaceRaised)',
            'shape.fill(tint ?? BCDStyle.surfaceRaised)')
    # Use the readable text accent for links. The filled controls use a
    # different pair, also for light surfaces and player-defined palettes.
    section(style, '    private static var usesArcadeInk:', '    static var rail: Color', '''    static var blue: Color { profile.rgb("accent").color }
    static var onBlue: Color { profile.rgb("onAccent").color }
''')
    replace(style, 'colorScheme == .dark ? Color(red: 0.12, green: 0.16, blue: 0.27) : Color(red: 0.84, green: 0.88, blue: 0.98)',
            'profile.rgb("surfaceRaised").color')
    replace(style, 'static var orange: Color { Color(red: 1, green: 0.34, blue: 0.12) }',
            'static var orange: Color { profile.rgb("accentSoft").color }')
    replace(style, 'RadialGradient(colors: [BCDStyle.violet.opacity(0.35), .clear]',
            'RadialGradient(colors: [BCDStyle.surfaceRaised.opacity(0.6), .clear]')
    replace(style, '/// The main action: a glowing violet-to-fuchsia capsule.',
            '/// The main action pairs the profile fill with its contrasting ink.')
    replace(style, 'BCDInterfaceDesign.isEdition ? BCDStyle.onAccent : .white', 'BCDStyle.onAccent')
    replace(style, '.background(BCDStyle.highlight, in: RoundedRectangle(cornerRadius: 10, style: .continuous))',
            '.background(BCDStyle.glow, in: Capsule())')
    replace(style, '.shadow(color: BCDStyle.fuchsia.opacity(configuration.isPressed ? 0.15 : 0.35), radius: 14, y: 4)',
            '.shadow(color: DeckInk.base.opacity(0.15), radius: 6, y: 2)')
    replace('BCDSettings', '.foregroundStyle(BCDEdition.blue)', '.foregroundStyle(BCDStyle.lavender)')
    replace('BCDHomeView', 'enabled ? BCDEdition.blue : BCDEdition.secondaryInk',
            'enabled ? BCDStyle.lavender : BCDEdition.secondaryInk')
    replace('BCDLibraryView', '.foregroundStyle(BCDEdition.blue)', '.foregroundStyle(BCDStyle.lavender)')
    replace('BCDModsView', '.foregroundStyle(BCDStyle.violet)', '.foregroundStyle(BCDStyle.lavender)')
    replace('BCDGamePage', 'primary ? BCDEdition.onBlue : BCDEdition.blue', 'primary ? BCDEdition.onBlue : BCDStyle.lavender')
    # A full-screen presentation inherits the library's explicit dark
    # environment. Restore the chosen appearance for the options and DLC
    # panels. DeckDetails sets dark locally for the banner and its controls.
    replace('BCDGamePage', '        .preferredColorScheme(BCDEdition.colorScheme)',
            r'''        .environment(\.colorScheme, BCDEdition.colorScheme)
        .preferredColorScheme(BCDEdition.colorScheme)''')
    # The hint bar may sit on a dark game cover to the left of a porcelain
    # options panel, or across a dimmed confirmation. Match the surface below.
    replace('BCDGamePage', '                hintBar(m, beside: options != nil && !phoneUpright && model.pending == nil)',
            r'''                let beside = options != nil && !phoneUpright && model.pending == nil
                let onGame = beside || model.pending != nil || (options == nil && model.chooser == nil)
                hintBar(m, beside: beside)
                    .environment(\.colorScheme, onGame ? .dark : BCDEdition.colorScheme)''')
    # Reserve actual space for the hints so text and the controller focus
    # ring cannot scroll behind the button labels on portrait phones.
    replace('BCDGamePage', '''                optionsList(game, page)
            }
            .frame(maxWidth: .infinity)''', '''                optionsList(game, page)
                    .padding(.bottom, m.insets.bottom + (m.hints ? 40 : 0))
            }
            .frame(maxWidth: .infinity)''')
    replace('BCDGamePage', '.padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 60)',
            '.padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 20)')
    replace('BCDGamePage', '''                        if embeddedInNavigation {
                            BCDStyle.ground.ignoresSafeArea(edges: .bottom)
                        } else if !panel {
                            LinearGradient(colors: [BCDStyle.ground.opacity(0), BCDStyle.ground.opacity(0.92)],''',
            '''                        if embeddedInNavigation || (phoneUpright && options != nil && model.pending == nil) {
                            BCDStyle.ground.ignoresSafeArea(edges: .bottom)
                                .overlay(alignment: .top) { BCDStyle.stroke.frame(height: 0.5) }
                        } else if !panel {
                            let ground = model.chooser != nil && model.pending == nil ? BCDStyle.ground : DeckInk.base
                            LinearGradient(colors: [ground.opacity(0), ground.opacity(0.92)],''')
    replace('BCDSectionKit', 'case .primary: return .white', 'case .primary: return BCDStyle.onAccent')
    replace('BCDStores/BCDStoreCards', '.font(.system(size: 22, weight: .heavy, design: .rounded)).foregroundStyle(.white)',
            '.font(.system(size: 22, weight: .heavy, design: .rounded)).foregroundStyle(BCDStyle.onAccent)')
    for unit, condition in (
        ('BCDGamePage', 'chosen'), ('BCDGameDLCChooser', 'primary'),
        ('BCDSettingsFeedback', 'chosen'), ('BCDRecommendedCatalogView', 'chosen'),
        ('BCDSession', 'held'), ('BCDExtraKeyBar', 'held'), ('BCDHUDView', 'prominent'),
        ('BCDTouchEditor', 't == tab'), ('BCDTouchEditor', 'on'),
        ('BCDRadialViews', 'open'), ('BCDRadialViews', 'lit'),
    ):
        replace(unit, condition + ' ? Color.white : BCDStyle.', condition + ' ? BCDStyle.onAccent : BCDStyle.')
    replace('BCDRecommendedCatalogView', 'chosen ? Color.white.opacity(0.85)', 'chosen ? BCDStyle.onAccent.opacity(0.85)')
    replace('BCDTouchLayouts', 'prominent ? Color.white : BCDStyle.text',
            'prominent ? (role == .destructive ? DeckInk.shell : BCDStyle.onAccent) : BCDStyle.text')
    replace('BCDTouchLayouts', 'role == .destructive ? AnyShapeStyle(BCDStyle.alert.opacity(0.85))',
            'role == .destructive ? AnyShapeStyle(DeckInk.destructiveFill)')
    replace('BCDTouchEditor', '.font(BCDStyle.label(15)).foregroundStyle(.white)',
            '.font(BCDStyle.label(15)).foregroundStyle(BCDStyle.onAccent)')
    replace('BCDExtraKeyBar', 'Capsule().fill(BCDStyle.violet.opacity(0.55))', 'Capsule().fill(BCDStyle.violet)')
    replace('BCDSession', 'model.secondPage ? AnyShapeStyle(BCDStyle.violet.opacity(0.55))',
            'model.secondPage ? AnyShapeStyle(BCDStyle.violet)')
    replace('BCDSession', '.font(BCDStyle.label(15)).foregroundStyle(BCDStyle.text)\n                    .frame(minWidth: 46',
            '.font(BCDStyle.label(15)).foregroundStyle(model.secondPage ? BCDStyle.onAccent : BCDStyle.text)\n                    .frame(minWidth: 46')
    replace('BCDFrontEnd', 'BCDInterfaceDesign.isEdition && tab == item ? BCDStyle.onAccent', 'tab == item ? BCDStyle.onAccent')
    replace('BCDFrontEnd', '.foregroundStyle(Color.black).padding(.horizontal, 4).frame(minWidth: 17',
            '.foregroundStyle(BCDEdition.onBlue).padding(.horizontal, 4).frame(minWidth: 17')
    replace('BCDFrontEnd', '.background(BCDEdition.orange, in: Capsule())', '.background(BCDEdition.blue, in: Capsule())')
    replace('BCDLibraryView', 'filter == item ? (BCDInterfaceDesign.isEdition ? BCDStyle.onAccent : BCDStyle.text)',
            'filter == item ? BCDStyle.onAccent')
    for unit, name in [('BCDSectionKit', 'isOn'), ('BCDGamePage', 'on'), ('BCDSettings', 'isOn')]:
        replace(unit, 'Circle().fill(.white)', f'Circle().fill({name} ? BCDStyle.onAccent : .white)')


def starting(replace, section):
    unit = 'BCDStartingScreen'
    replace(unit, '.background(Color.black)', '.background(DeckInk.base)')
    replace(unit, '                        column(info, pad: pad).frame(maxWidth: pad ? 520 : 440, alignment: .leading)',
            '''                        VStack(alignment: .leading, spacing: 0) {
                            DeckLaunchSignature(pad: pad)
                            column(info, pad: pad)
                        }.frame(maxWidth: pad ? 520 : 440, alignment: .leading)''')
    replace(unit, '                        Spacer(minLength: 0)\n                        if info.logShown { log(info)',
            '                        DeckLaunchSignature(pad: pad)\n                        if info.logShown { log(info)')
    replace(unit, '            BCDGameLogo(game: info.game, titleSize: pad ? 40 : 30, maxWidth: pad ? 420 : 300, maxHeight: pad ? 120 : 84)',
            '''            BCDGameLogo(game: info.game, titleSize: pad ? 40 : 30, maxWidth: pad ? 420 : 300, maxHeight: pad ? 120 : 84)
                .foregroundStyle(DeckInk.shell)''')
    section(unit, '            .overlay(LinearGradient(colors: [.black.opacity(0.25)', '    private func column(',
            '''            .modifier(DeckLaunchShading(wide: wide))
    }

''')
    replace(unit, 'if primary || on { Capsule().fill(BCDStyle.glow) }', 'if primary || on { Capsule().fill(DeckInk.action) }')
    replace(unit, 'primary || on ? BCDStyle.onAccent : .white', 'primary || on ? DeckInk.onAccent : DeckInk.shell')
    replace(unit, 'stopped ? AnyShapeStyle(BCDStyle.alert) : AnyShapeStyle(BCDStyle.glow)',
            'stopped ? AnyShapeStyle(DeckInk.danger) : AnyShapeStyle(DeckInk.action)')
    replace(unit, 'info.step == .stopped ? BCDStyle.alert : BCDStyle.text',
            'info.step == .stopped ? DeckInk.danger : DeckInk.shell')
    replace(unit, '.font(BCDStyle.body(pad ? 16 : 14)).foregroundStyle(BCDStyle.text)',
            '.font(BCDStyle.body(pad ? 16 : 14)).foregroundStyle(DeckInk.shell)')
    replace(unit, 'note.tone == .soft ? BCDStyle.lavender : note.tone.color',
            'note.tone == .soft ? DeckInk.active : note.tone.deckLaunchInk')
    replace(unit, 'note.tone == .soft ? BCDStyle.text.opacity(0.85) : note.tone.color',
            'note.tone.deckLaunchInk')
    replace(unit, '.font(BCDStyle.body(pad ? 14 : 12)).foregroundStyle(BCDStyle.textSoft)',
            '.font(BCDStyle.body(pad ? 14 : 12)).foregroundStyle(DeckInk.muted)')
    replace(unit, r'''.foregroundStyle(BCDStyle.textSoft)
                    .accessibilityLabel("\(info.seconds) seconds")''', r'''.foregroundStyle(DeckInk.muted)
                    .accessibilityLabel(info.seconds == 1 ? deckText("1 秒", "1 second")
                        : deckText("\(info.seconds) 秒", "\(info.seconds) seconds"))''')
    replace(unit, '            .padding(.horizontal, 13).frame(minHeight: 36)',
            '            .padding(.horizontal, 15).frame(minHeight: 44)')
    replace(unit, 'Color.white.opacity(0.14)', 'DeckInk.shell.opacity(0.14)')
    replace(unit, 'Color.black.opacity(0.7), in: RoundedRectangle', 'DeckInk.base.opacity(0.90), in: RoundedRectangle')
    replace(unit, 'struct BCDStepLine: View {', r'''struct BCDStepLine: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion''')
    replace(unit, 'Rectangle().fill(Color.black.opacity(0.55))', 'Rectangle().fill(DeckInk.base.opacity(0.7))')
    replace(unit, '.animation(.easeOut(duration: 0.25), value: progress)',
            '.animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: progress)')
