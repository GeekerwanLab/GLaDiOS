"""Give back GLaDiOS's exact PROT_NONE leases before the original pool census.

The small lead is never usable on its own. Keep the upstream A/B/C placement,
hole handling, alias checks and retry, with a full-size B or a full single A.
"""
def integrate(read, replace):
    name = 'StikJITHelper'
    def edit(old, new):
        replace(name, old, new)
    # The library can occupy the start of Wine's high band long before the
    # JIT request. Stage the *same* inaccessible mapping that Wine expects.
    # Ownership passes to the existing alias machinery without an unmap gap.
    edit('    private static var scHoldTaken = false', '''    private static var scHoldTaken = false
    private static var scHoldStaged = false

    // Called once, before artwork, Steam metadata and SwiftUI start allocating.
    // An installed game is only a hint. The effective launch settings below
    // still decide whether Wine can use this range.
    static func stageSocialClubSpace() {
        guard !scHoldStaged, !scHoldTaken,
              let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let steam = docs.appendingPathComponent("wine/drive_c/Program Files (x86)/Steam/steamapps")
        // EA Desktop also uses layout 2. Even the first page of this range
        // being occupied can make its browser allocator abort on launch.
        let manifests = ["appmanifest_1174180.acf", "appmanifest_3240220.acf", "appmanifest_1328660.acf"]
        guard manifests.contains(where: { FileManager.default.fileExists(atPath: steam.appendingPathComponent($0).path) })
        else { return }
        var address = scLayout2Hold
        guard vm_allocate(mach_task_self_, &address, scLayout2HoldSize, VM_FLAGS_FIXED) == KERN_SUCCESS else { return }
        guard address == scLayout2Hold,
              vm_protect(mach_task_self_, address, scLayout2HoldSize, 0, VM_PROT_NONE) == KERN_SUCCESS else {
            vm_deallocate(mach_task_self_, address, scLayout2HoldSize)
            return
        }
        scHoldStaged = true
    }''')
    edit('        guard v.hasPrefix("2") else { return 0x7000000000 }', '''        if scHoldStaged {
            if v.hasPrefix("2") {
                scHoldStaged = false
                scHoldTaken = true
                LogStore.shared.log("[sc-cef] layout 2: adopted early libcef hold before JIT allocation")
                return scLayout2Alias
            }
            // Give other games, the desktop and installers their normal first fit.
            let kr = vm_deallocate(mach_task_self_, scLayout2Hold, scLayout2HoldSize)
            if kr == KERN_SUCCESS { scHoldStaged = false }
            else { LogStore.shared.log("[sc-cef] early libcef hold release failed", level: .error) }
        }
        guard v.hasPrefix("2") else { return 0x7000000000 }''')
    # This value comes from the real game call site. It is nil for a
    # dependencies-only session, standalone installs and the Windows desktop.
    replace('ContentView', '                profile.applyEnvironment()',
            '                profile.applyEnvironment(dockGame: keepInstallScript ? nil : dockGame)')
    # Engine.ini belongs to the game. Only an explicit Display action may
    # change it, never a launch, a profile reset or an automatic tuning trial.
    display = '        DeckUpscaling.install(fx, in: &settings, inherited: MadeiraConfig.get(DeckUpscaling.spatial))'
    replace('BCDGamePageLive', display, display + '''
        if let lighting = DeckStellarBladeDisplay.setting(entry) { settings.append(lighting) }''')
    setter = '    func set(_ setting: String, to value: String, for game: BCDGame) {'
    replace('BCDGamePageLive', setter, setter + '''
        if setting == DeckStellarBladeDisplay.key {
            guard appID(game) == DeckPoolLayout.stellarBladeID, let entry = entry(for: game, readSize: false) else { return }
            DeckStellarBladeDisplay.apply(value, for: entry)
            return
        }''')
    replace('Library', '    func applyEnvironment() {', '    func applyEnvironment(dockGame: Int? = nil) {')
    replace('Library','            let pairs = try MadeiraConfig.applyGame(gameConfigText)', '''            let applied: String?
            if DeckPoolLayout.usesLaunchDefaults(steamAppID, dockGame: dockGame) {
                let active = getenv("MADEIRA_CFG_GAME").map { URL(fileURLWithPath: String(cString: $0)) }
                applied = DeckPoolLayout.settings(gameConfigText, steamID: steamAppID,
                                                  active: active, global: MadeiraConfig.url, dockGame: dockGame,
                                                  ds2Mini: DeckPoolLayout.supportsDS2(steamAppID, dockGame: dockGame))
            } else { applied = gameConfigText }
            let pairs = try MadeiraConfig.applyGame(applied, fexKeys: DeckFEXOptions.configurationKeys,
                                                     onFailure: { gameConfigReady = false }) {
                guard !temporary else { return nil }
                guard let url = GameProfile(windowsPath: windowsPath).url else { gameConfigReady = false; return nil }
                // Desktop and games can both have files that were skipped by
                // the LF-only reader. A tuning layer can hide a failed read too.
                let exported = getenv("MADEIRA_CFG_GAME").map { String(cString: $0) }
                guard exported != url.path else { return nil }
                do {
                    let text = try String(contentsOf: url, encoding: .utf8)
                    return exported != nil || GameProfile.parse(text).isEmpty ? text : nil
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
                catch { gameConfigReady = false; return nil }
            }
            if !pairs.isEmpty && getenv("MADEIRA_CFG_GAME") == nil { gameConfigReady = false }''')
    replace('ContentView', 'StikJITHelper.allocatePool(poolSize: poolSizeMB * 1024 * 1024)',
            '''StikJITHelper.allocatePool(poolSize: poolSizeMB * 1024 * 1024,
                steamID: DeckPoolLayout.launchID(profile?.steamAppID, dockGame: dockGame, installing: keepInstallScript))''')
    edit('func allocatePool(poolSize requestedPoolSize: Int = 128 * 1024 * 1024)',
         'func allocatePool(poolSize requestedPoolSize: Int = 128 * 1024 * 1024, steamID: Int? = nil, macSinglePlayer: Bool = false)')
    edit('        func overlapsExeWindow(_ base: vm_address_t, _ len: vm_address_t) -> Bool {',
         '''        var macWindowReturned = false
        func overlapsExeWindow(_ base: vm_address_t, _ len: vm_address_t) -> Bool {
            if macWindowReturned { return false }''')
    edit('        var windowHeld = false', '''        // With no constructor head, give back any temporary 128 MiB
        // repair before the original allocator tries the exact base again.
        let earlyReturn = madeira_early_window_base == 0 ? DeckPoolLayout.handBack() : nil
        var windowHeld = false''')
    edit('        let earlyPoolBase = vm_address_t(madeira_early_pool_base)', '''        // Hand back the launcher's reservations even when the player picks another game.
        let stagedPair = earlyReturn ?? DeckPoolLayout.handBack()
        var shortLead = false
        let firstMacRequest = macSinglePlayer && steamID == nil && !earlyPoolReleased
            && !poolTaken && !taggedPool && bcd_pool_res_built == 0
        let earlyPoolBase = vm_address_t(madeira_early_pool_base)''')
    # Only native, verified single-player launches can give back the unused
    # constructor window. Keep the normal single-pool placement and all size
    # checks. Re-scan after the return instead of assuming the run is free.
    source = read(name)
    start = source.index('            var holes: [(base: vm_address_t, size: vm_address_t)] = []',
                         source.index('        var censusLargest:'))
    census = source[start:source.index('            let desc = holes.map', start)]
    edit(census, '''            func measureRuns() -> [(base: vm_address_t, size: vm_address_t)] {
''' + ''.join('    ' + line for line in census.splitlines(keepends=True)) + '''                return holes
            }
            var holes = measureRuns()
            if firstMacRequest, windowHeld, earlyPoolReleased, exeWinSize == 128 << 20,
               madeira_early_window_base == UInt(exeWinBase), madeira_early_window_size == UInt(exeWinSize),
               DeckPoolLayout.needsMacWindow(requested: requestedPoolSize, earlyBase: earlyPoolBase,
                                             earlySize: earlyPoolSize, runs: holes),
               DeckPoolLayout.isPrivateReservation(base: exeWinBase, size: vm_size_t(exeWinSize)),
               releasePoolMapping(exeWinBase, vm_size_t(exeWinSize)) == KERN_SUCCESS {
                madeira_early_window_base = 0
                madeira_early_window_size = 0
                unsetenv("WINE_IOS_EXE_WINDOW")
                windowHeld = false
                macWindowReturned = true
                holes = measureRuns()
                LogStore.shared.log("[mac] returned unused 128 MiB Windows reservation for contiguous code")
            }
''')
    edit('            if windowCutOn && !windowHeld {',
         '            if windowCutOn && !windowHeld && !macWindowReturned {')
    edit('0x7000000000) with the window held: ", goodLow)',
         '0x7000000000) %@: ", goodLow, macWindowReturned ? "after returning the Windows reservation" : "with the window held")')
    # The default census and its 64 MiB minimum are unchanged. The side scan
    # inspects only the band above this game's window after its successful widening.
    edit('            if ["1", "on", "true", "yes"].contains(splitValue) && windowHeld && !pairOff && singleFit < vm_address_t(poolSize) {',
         '''            let aboveImage = exeWinBase + exeWinSize
            let lead = vm_address_t(DeckPoolLayout.prefix) << 20
            let continuation = vm_address_t(DeckPoolLayout.suffix) << 20
            if stagedPair.split, steamID == 2358720, pageFit, pairHigh, !pairOff, windowHeld, !taggedPool,
               explicitWindowMB == DeckPoolLayout.window, exeWinSize == (vm_address_t(DeckPoolLayout.window) << 20),
               requestedPoolSize == DeckPoolLayout.main << 20, singleFit == vm_address_t(requestedPoolSize),
               MadeiraConfig.gameValue("pool-low") == "1", MadeiraConfig.gameValue("pool-low-margin") == "32" {
                let upper = freeRuns(aboveImage, ceiling, minSize: lead)
                shortLead = DeckPoolLayout.pair(above: aboveImage, ceiling: ceiling, runs: upper)
            }
            let lowEnabled = pageFit && pairHigh && !taggedPool
                && MadeiraConfig.gameValue("pool-low") == "1"
                && MadeiraConfig.gameValue("pool-low-margin") == "32"
            let considerTie = lowEnabled &&
                DeckPoolLayout.preferUpperPair(steamID: steamID, imageBytes: exeWinSize,
                    requested: requestedPoolSize, single: singleFit,
                    below: holes.contains { $0.base < exeWinBase && $0.size >= singleFit && $0.size <= exeWinBase - $0.base })
            if ["1", "on", "true", "yes"].contains(splitValue) && windowHeld && !pairOff && (shortLead || considerTie || singleFit < vm_address_t(poolSize)) {''')
    # Make the existing first-fit steering and region C logic usable even
    # when no second upper run exists. Never replace an A+B selection.
    above = '            let aboveFits = holes.contains { $0.base + $0.size > earlyPoolBase && $0.size >= vm_address_t(poolSize) }'
    edit(above, '''            if pairA == nil, !pairOff, pageFit, windowHeld, !floorOff, !taggedPool,
               exeWinBase == 0x140000000, exeWinSize == 128 << 20,
               let upper = DeckPoolLayout.gtaUpperRun(steamID: steamID, requested: requestedPoolSize,
                    single: poolSize, earlyBase: earlyPoolBase, earlySize: earlyPoolSize, runs: holes),
               MadeiraConfig.gameValue("pool-low") == "1",
               (MadeiraConfig.gameValue("pool-low-margin") ?? MadeiraConfig.get("pool-low-margin") ?? "128") == "128" {
                poolSize = upper
                LogStore.shared.log("[ideck-space] GTA V Enhanced: using the 608 MiB upper run to leave room for region C")
            }
''' + above)
    edit('                        if bFit >= 64 << 20 && aFit + bFit > best {',
         '''                        let sameTotal = considerTie && pairA == nil && aFit + bFit == singleFit
                            && s.base < exeWinBase && s.size <= exeWinBase - s.base
                        if bFit >= 64 << 20 && (aFit + bFit > best || sameTotal) {''')
    edit('                        pairSingle = Int(singleFit)',
         '''                        if considerTie {
                            // As with the small Wukong lead, never publish A on its own.
                            shortLead = true
                            LogStore.shared.log("[ideck-space] 完整主池分段置于游戏上方，保留下方代码区")
                        }
                        pairSingle = Int(singleFit)''')
    edit('                    for run in holes where run.base >= exeWinBase + exeWinSize && run.base < ceiling {',
         '''                    if shortLead {
                        pairA = (base: aboveImage, size: lead)
                        best = lead + continuation
                        LogStore.shared.log("[ideck-space] 28 + 252 MiB planned above the 708 MiB window")
                    } else if lowEnabled, stagedPair.phantomLargeTail,
                              DeckPoolLayout.phantomLayout(steamID: steamID, imageBytes: exeWinSize, requested: requestedPoolSize),
                              DeckPoolLayout.phantomLargeTail(above: aboveImage, ceiling: ceiling, runs: holes) {
                        // B must be placed in full, with the same alias checks
                        // and single-run rollback as the original layout.
                        shortLead = true
                        pairA = (base: aboveImage, size: vm_address_t(DeckPoolLayout.phantomSmall) << 20)
                        best = vm_address_t(requestedPoolSize)
                        LogStore.shared.log("[ideck-space] 176 + 272 MiB planned above the 480 MiB window")
                    }
                    for run in holes where !shortLead && run.base >= exeWinBase + exeWinSize && run.base < ceiling {''')
    source = read(name)
    start = source.index('                        LogStore.shared.log(String(format: "[pool-split] ml1036 pair above the window:')
    end = source.index('                        // The debugger allocates first-fit: plug every lower run', start)
    log = source[start:end]
    edit(log, '                        if !shortLead {\n' +
         ''.join('    '+line for line in log.splitlines(keepends=True)) + '                        }\n')
    edit('                                              exeWindow: (exeWinBase, exeWinSize))\n            }\n            taggedSecond = pairSecond',
         '''                                              exeWindow: (exeWinBase, exeWinSize), requireFull: shortLead)
            }
            taggedSecond = pairSecond''')
    edit('private static func takeSecondRegion(above aEnd: vm_address_t, want: Int, pageFit: Bool,\n                                         exeWindow: (base: vm_address_t, size: vm_address_t))',
         'private static func takeSecondRegion(above aEnd: vm_address_t, want: Int, pageFit: Bool,\n                                         exeWindow: (base: vm_address_t, size: vm_address_t), requireFull: Bool = false)')
    edit('        guard size >= 64 << 20, !gapHitsWindow else {',
         '        guard size >= 64 << 20, !gapHitsWindow, !requireFull || size == vm_address_t(want) else {')
    edit('        guard let rxPtr = rxPtrOpt else {',
         '''        // A leading fragment must never be published alone, even if a
        // competing allocation also defeated the original single-run retry.
        if shortLead, pairSecond == nil, poolSize < requestedPoolSize, let rx = rxPtrOpt {
            _ = releasePoolMapping(vm_address_t(bitPattern: rx), vm_size_t(poolSize))
            rxPtrOpt = nil
            poolFailure = "主代码池未能完整分配。请退出并重新打开 GLaDiOS。"
            return nil
        }
        guard let rxPtr = rxPtrOpt else {''')
    edit('        // madeira-bcd pool-low: C and the one-region pool in one RW reservation (C first)',
         '''        if shortLead, poolSize < requestedPoolSize {
            // Alias failure. Upstream has already returned B and any middle run.
            dropLowRegion("incomplete main pool")
            _ = releasePoolMapping(rxAddrV, vm_size_t(poolSize))
            rxPtrOpt = nil
            poolFailure = "主代码池映射未完成。请退出并重新打开 GLaDiOS。"
            return nil
        }

        // madeira-bcd pool-low: C and the one-region pool in one RW reservation (C first)''')
