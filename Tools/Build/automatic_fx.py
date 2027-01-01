"""Select the SR bridge for installed titles at their existing launch boundary."""


def integrate(replace, section):
    # Reuse Steam's actual selection, including non-contiguous option indices.
    # Resolve once, after folder validation and before choosing the display.
    view = 'ContentView'
    replace(view, '''        let profile = originalProfile.map { BCDLocalFXLive.session($0.matchingPanel()) }''',
            '''        let profile: LibraryEntry?
        let installFolder: URL
        let dockLaunch: SteamDirectStart.DockLaunch''')
    replace(view, '''            let installFolder = MadeiraDock.drive.appendingPathComponent(game.library + "/common/" + game.installDir)
''', '')
    replace(view, '''            let dockLaunch = SteamDirectStart.dockLaunch(chosen: profile?.steamLaunchOption, options: options, installFolder: installFolder)
''', '')
    replace(view, '''            try MadeiraDock.validate(game, drive: MadeiraDock.drive)
            try profile?.validate()''', '''            try MadeiraDock.validate(game, drive: MadeiraDock.drive)
            installFolder = MadeiraDock.drive.appendingPathComponent(game.library + "/common/" + game.installDir)
            dockLaunch = SteamDirectStart.dockLaunch(chosen:originalProfile?.steamLaunchOption, options:options, installFolder:installFolder)
            let selected = options?.first { $0.index == dockLaunch.index }
            if let originalProfile {
                profile = BCDLocalFXLive.session(originalProfile.matchingPanel(),option:selected)
            } else {
                // A first Play in Steam settings may have no saved profile yet.
                // Keep the original Dock defaults for every other title.
                let candidate = library.steamEntry(game).matchingPanel()
                let firstPlay = DeckPoolLayout.needsFirstPlayProfile(game.id) && !candidate.startsSteamGameDirectly
                    ? candidate : nil
                if !candidate.startsSteamGameDirectly,
                   BCDLocalFXLive.automatic(candidate,values:GameProfile(windowsPath:candidate.windowsPath).values,option:selected) {
                    let session = BCDLocalFXLive.session(candidate,option:selected)
                    profile = session.config != candidate.config ? session : firstPlay
                } else { profile = firstPlay }
            }
            try profile?.validate()''')

    live = 'BCDPresentFXLive'
    replace(live, '''    static func session(_ original: LibraryEntry) -> LibraryEntry {
        guard original.desktop != true, original.bits == 64 else {return original}
        let values = GameProfile(windowsPath:original.windowsPath).values
        guard let raw = values[FX.key], !raw.isEmpty else {return original}''',
            '''    static func session(_ original: LibraryEntry, option: SteamLaunchOption? = nil) -> LibraryEntry {
        guard original.desktop != true, original.bits == 64 || original.bits == 0 else {return original}
        let file = GameProfile(windowsPath:original.windowsPath)
        guard let url = file.url, let text = try? DeckFXFile.load(url) else {return original}
        let saved = GameProfile.parse(text)
        let component = automaticComponent(original,values:saved,option:option)
        let values = DeckAutomaticFX.effective(saved,component:component)
        guard let raw = values[FX.key], !raw.isEmpty, raw != "off",
              original.bits == 64 || raw == "auto" || (saved[FX.source] == nil && component != nil) ||
              (values[FX.source] == "xess" && component?.source == "xess") else {return original}''')
    replace(live, '        var entry = original', '''        let automatic = raw == "auto" || saved[FX.source] == nil
        let backend = automatic && path == "ngx" && component?.dual == true ? "dual" : path
        var entry = original''')
    replace(live, r'"bcd-fx-backend = \(path)"',r'"bcd-fx-backend = \(backend)"')
    replace(live, '        if path == "ngx" {entry.reportNVIDIA = true}', '''        if path == "ngx" {
            entry.reportNVIDIA = true
            let args = original.programArguments + " " + (option?.arguments ?? "")
            if DeckAutomaticFX.requestNGX(component,arguments:args,api:original.graphicsAPI) {
                entry.arguments += (entry.arguments.isEmpty ? "" : " ") + "-ngxenable"
                LogStore.shared.log("[fx-plan] Unreal DLSS plugin detected, requesting NGX at startup")
            }
        }''')
    replace(live, 'path == "ngx" || path == "native" else {return original}',
            'path == "ngx" || path == "native" || (path == "xess" && permitsXeSS(original,option:option)) else {return original}')
    for value in ('String(req[1])', 'path', 'raw'):
        # Only launch plans and receipt requests can contain dual.
        allowed = '["ngx","xess","native"]' if value == 'raw' else '["ngx","xess","dual","native"]'
        replace(live, '["ngx","native"].contains(' + value + ')', allowed + '.contains(' + value + ')')
    replace(live, 'if path == "ngx" { setenv("DXMT_ENABLE_NVEXT"', 'if path == "ngx" || path == "dual" { setenv("DXMT_ENABLE_NVEXT"')
    replace(live, 'String(cString:path)=="ngx" else', '["ngx","dual"].contains(String(cString:path)) else')
    replace(live, '请在游戏内选择对应的超分选项，按建议调整渲染比例。原分辨率抗锯齿模式可能不提交时域超分帧。',
            '请在游戏内选择对应的超分选项。只有收到时域 GPU 回执，才能确认 MetalFX 时域重建生效。')
    # Keep the legacy per-game controls and the full panel consistent. Clearing
    # an explicit choice must not re-enable automatic detection.
    replace(live, 'if raw.isEmpty { return "" }', 'if raw.isEmpty { return key == FX.key ? "off" : "" }')
    replace(live, '|| raw == "custom") ? raw : nil', '|| ["custom","auto","off"].contains(raw)) ? raw : nil')
    # Keep capability checks, launch selection and GPU receipts in the live
    # adapter. The offline preview exercises the same choices and guidance.
    section(live, '        let values = file.values\n        let mode = values[FX.key]',
            '        var completed = [BCDGameSetting]()', '''        let stored = file.values
        let component = automaticComponent(entry,values:stored,option:nil)
        let values = DeckAutomaticFX.effective(stored,component:component)
        let rows = DeckUpscaling.stages(values, component:component, resolution:entry.resolution,
                                        screen:pixels, canXeSS:permitsXeSS(entry), capability:capability,
                                        wukong:entry.steamAppID == 2358720)
''')
    section(live, '        if mode.isEmpty {return rows + completed}', '        return rows + completed', '')
    replace('BCDGamePageLive', '''        if !fx.isEmpty {
            let index = settings.firstIndex(where: { $0.id == "metalfx-upscale" }) ?? settings.count
            if (profile.get(BCDLocalFX.key) ?? "") != "" {
                settings.removeAll { $0.id == "metalfx-upscale" }
            }
            settings.insert(contentsOf:fx, at:min(index,settings.count))
        }''', '''        DeckUpscaling.install(fx, in: &settings, inherited: MadeiraConfig.get(DeckUpscaling.spatial))''')

    # The automatic plan is deliberately not persisted. Observe its completion
    # even if Steam only determined the architecture at launch. refreshFX
    # checks both the entry hash and this launch's nonce before drawing.
    replace('BCDHUDLive', '''        guard let entry, entry.bits==64, entry.desktop != true else {return}
        let values = GameProfile(windowsPath:entry.windowsPath).values
        guard case .success(let plan?) = BCDLocalFX.plan(values,resolution:entry.resolution,screen:BCDLocalFXLive.pixels) else {return}
        let id=String(format:"%016llx",CoverStore.stableHash(entry.windowsPath.lowercased()))''',
            '''        guard let entry, entry.desktop != true, entry.bits==64 || entry.bits==0 else {return}
        let id=String(format:"%016llx",CoverStore.stableHash(entry.windowsPath.lowercased()))
        defer { observeFX(id) }
        let values = GameProfile(windowsPath:entry.windowsPath).values
        guard case .success(let plan?) = BCDLocalFX.plan(values,resolution:entry.resolution,screen:BCDLocalFXLive.pixels) else {return}''')
    replace('BCDHUDLive', '''        fxObserver=NotificationCenter.default.publisher(for:.init("BCDLocalFXCompleted"))''',
            '''    }

    private func observeFX(_ id:String) {
        fxObserver=NotificationCenter.default.publisher(for:.init("BCDLocalFXCompleted"))''')
