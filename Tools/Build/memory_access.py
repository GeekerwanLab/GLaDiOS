"""Show the main program's signing guide across both GLaDiOS interfaces."""


def integrate(replace, section):
    # Reuse the existing best-effort view of the embedded profile. Its
    # contents never leave the process, only a single optional Boolean does.
    checker = 'EntitlementChecker'
    replace(checker, '    private static func profile() -> String {',
            '    static func embeddedProfile() -> [String: Any]? {')
    replace(checker, '        else { return "profile=none" }', '''        else { return nil }
        return plist
    }

    private static func profile() -> String {
        guard let plist = embeddedProfile() else { return "profile=none" }''')

    # Leave the unrelated early pool failure and JIT signing alerts in place.
    rights = 'MemoryRights'
    section(rights, '// Engine side', 'enum MemoryRights {',
            '// Missing memory rights are advisory. The library shows a guide without blocking play.\n')
    section(rights, '    /// The box at start.', '    /// Where a game has just stopped', '')
    section(rights, '    /// The defaults key holding the build', '@MainActor final class MemoryRightsNotice',
            '}\n\n')
    replace(rights, '    private var started = false',
            '    private var started = false\n    @Published private(set) var guideReady = false')
    section(rights, '        title = "内存上限"', '\n    }\n}', '        guideReady = true')

    live = 'BCDLiveFrontEnd'
    replace(live, '    private func presentingSheets<Content: View>', '''    private var memoryGuideReady: Bool {
        memory.guideReady && memory.message == nil && !onboarding.presented && !jit.showSetup &&
            library.current == nil && library.error == nil && steam.error == nil && live.sheet == nil &&
            library.jitNotice == nil && library.cloudNotice == nil && library.restartNotice == nil &&
            live.graphicsTip == nil && update.message == nil && !systemMenu.isOpen && !appSheetPresented
    }

    private func presentingSheets<Content: View>''')
    replace(live, '            .modifier(DeckPartnerPrompt(focus: focus))',
            '''            .modifier(DeckPartnerPrompt(focus: focus))
            .modifier(DeckMemoryStartup(focus: focus, ready: memoryGuideReady, granted: !MemoryRights.lacking))''')

    # A profile and the effective entitlement are separate. Keep the stock
    # memory controls and the small-device warning even with a valid grant.
    replace('BCDSettingsSections', '                BCDSettingsInfoRow(title: "BCD can use",',
            '''                if status.increasedLimit {
                    BCDSettingsInfoRow(title: "提高内存上限", note: "实际可用内存取决于机型和系统状态。",
                                       value: "已授权", valueColor: BCDStyle.mint)
                } else {
                    DeckMemorySettingsAction(section: .memory)
                }
                BCDSettingsInfoRow(title: "BCD can use",''')
    section('BCDSettingsSections', '                BCDSettingsInfoRow(title: "Increased memory limit",',
            '                BCDSettingsInfoRow(title: "Extended address space",', '')
    replace('BCDGamePage', '        var fix: Choice? = nil',
            '        var fix: Choice? = nil\n        var memoryGuide = false')
    section('BCDGamePage', '            if let limit = system.memoryLimitBytes, !system.increasedMemoryLimit {',
            '            } else if let limit = system.memoryLimitBytes, limit <= Self.tinyLimitBytes,',
            '''            if !system.increasedMemoryLimit {
                notes.append(Note(text: "当前签名没有提高内存上限的权限，大型游戏可能提前退出。",
                                  warning: true, memoryGuide: true))
''')
    replace('BCDGamePage', '        // A child cover\'s buttons are in force.',
            '''        guard !focus.ownsLayer(DeckMemoryGuide.prefix) else { return }
        // A child cover's buttons are in force.''')
