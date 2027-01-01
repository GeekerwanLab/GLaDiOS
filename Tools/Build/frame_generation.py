# SPDX-License-Identifier: GPL-3.0-only
"""Bind one choice to the existing three independent frame interpolation backends."""


def integrate(replace, section):
    page = 'BCDGamePageLive'
    replace(page, '            Self.line("metalfx-upscale",',
            '''            DeckFrameLive.setting(entry, profile),
            Self.line("metalfx-upscale",''')
    section(page, '            // madeira-bcd (Porthole port): Lossless Scaling frame generation,',
            '            // madeira-bcd (Porthole port): env.MADEIRA_PRESENT_FX', '')
    section(page, '        // MetalFX frame interpolation needs iOS 26;', '        let fx = BCDLocalFXLive.controls', '')
    # The gamepad adapter inserts a setting before "padauto". Remove only the
    # obsolete frame-generation setter, including neither of its neighbours.
    replace(page, '''        case BCDLossless.key:
            // madeira-bcd: Lossless Scaling frame generation, a plain line in the game's own file like the choices above.
            setLine(game, setting, value)
''', '')
    section(page, '        case BCDVTInterp.key:', '        case BCDOpenGL.key:', '')
    section(page, '        case "framegen":', '        case "presentfx":',
            '''        case "framegen":
            guard let entry = entry(for: game),
                  DeckFrameLive.choose(value, for: entry, inSession: false) else { return }
            if !LibraryModel.shared.entries.contains(where: { $0.id == entry.id }) { LibraryModel.shared.save(entry) }
''')
    menu = 'BCDMenuMore'
    section(menu, '            insert(frameGenSection, after: nil)', '            insert(heatSection, after: nil)',
            '            insert(DeckFrameLive.section(model.activeEntry), after: "fps")\n')
    section(menu, '    /// madeira-bcd: Lossless Scaling frame generation (BCDLossless.swift).',
            '    private static var heatSection:', '')
    section(menu, '        case "mm.fgen":', '        case "mm.lsfg.flow":',
            '''        case "mm.frames":
            if let entry = model.activeEntry { DeckFrameLive.choose(value, for: entry, inSession: true) }
''')
    replace('BCDSettingsSections', 'title: "Live upscaling and frame generation",',
            'title: "实时切换 MetalFX 超分与帧生成",')
    replace('BCDSettingsSections', 'BCDSettingsGroup(title: "Lossless Scaling",',
            'BCDSettingsGroup(title: "其他帧生成方式 · Lossless Scaling",')
    replace('BCDSettingsSections', 'title: "使用已购买的 Lossless Scaling 插帧",',
            'title: "配置已购买的 Lossless Scaling",')
    replace('BCDFrameGen', '"Live upscaling and frame generation (experimental)"',
            '"实时超分与帧生成（实验性）"')
    section('BCDFrameGen', '    static let switchNote = ', '    static let guardDetail = ',
            '''    static let switchNote = "允许在游戏菜单的「显示」中实时调整纯空域超分和帧生成。此开关不会自动启用两项功能。请在「游戏选项 › 推荐」中分别选择「超分」或「帧生成」。"
''')
