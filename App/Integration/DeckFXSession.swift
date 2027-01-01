// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Plain display values from the GPU completion receipts. No guesses based on
/// adapter name, a frame counter or the option selected in the game's menu.
struct DeckFXHistory {
    var status: String
    var temporal: String?
    var temporalWidths: (input:Int,target:Int)?
    var spatial: String?
    var detail: String
}

@MainActor struct DeckFXSession: Identifiable {
    nonisolated let id=UUID()
    typealias FX = BCDLocalFX
    let title: String
    let resolution: String
    let screen: FX.Size
    let wukong: Bool
    let temporal: Bool
    let spatial: Bool
    let overrides: Bool
    let automaticRoute: DeckAutomaticFX.Component?
    let canXeSS: Bool
    let saved: DeckFXDraft
    let last: DeckFXHistory?
    let commit: (DeckFXDraft) throws -> Void

    func problem(_ draft: DeckFXDraft) -> String? {
        if let issue = DeckUpscaling.inputIssue(draft, canXeSS: canXeSS) { return issue }
        switch draft.plan(resolution:resolution,screen:screen) {
        case .failure(let error): return error.message
        case .success(nil): return nil
        case .success(let plan?):
            if draft.bridged && !temporal { return deckText("此设备不支持 MetalFX 时域重建，可使用游戏自身的时域算法。",
                    "This device doesn’t support MetalFX temporal upscaling. Use the game’s own temporal upscaler.") }
            if !spatial && plan.middle != plan.output { return deckText("此设备不支持 MetalFX 空域放大，请将空域倍率设为 1。", "This device doesn’t support MetalFX spatial upscaling. Set the spatial scale to 1.") }
            return nil
        }
    }

    static func open(_ model: BCDGamePageModel) throws -> DeckFXSession {
        guard let game=model.game, !game.isWindowsDesktop, !game.thirtyTwoBit else { throw DeckFXWriteError.unsupported }
        #if IDECK_PREVIEW
        // Closing Game Options releases the model's settings. Read the same
        // preview backend when opening the shortcut on the details page.
        guard let details = model.backend?.details(for: game, settings: true),
              let preset = details.setting(FX.key)?.setting else { throw DeckFXWriteError.unsupported }
        let values = details.groups.flatMap(\.settings).reduce(into: [String: String]()) { result, setting in
            if FX.settings.contains(setting.id) { result[setting.id] = setting.value }
        }
        let detected = preset.choices.contains { $0.value == "auto" }
        let canXeSS = details.setting(FX.source)?.setting.choices.contains { $0.value == "xess" } ?? true
        let pixels = UIScreen.main.nativeBounds.size
        let mode = DeckDisplayPolicy.recommended(pixels)
        let panel = DeckDisplayPolicy.landscape(pixels) ?? mode
        return .init(title:game.title,resolution:mode.value,screen:.init(panel.w,panel.h),
                     wukong:game.deckSteamID==2358720,temporal:true,spatial:true,overrides:false,
                     automaticRoute:detected ? .unrealDual : nil,canXeSS:canXeSS,saved:.init(values),last:nil) { [weak model] draft in
            guard let model, let backend = model.backend, model.game?.id == game.id else { throw DeckFXWriteError.changed }
            for (key, value) in draft.changes { backend.set(key, to: value, for: game) }
            model.reload()
        }
        #else
        guard !model.details.deckMacInstall, let backend=model.backend as? BCDGamePageLive,
              let entry=backend.entry(for:game), entry.desktop != true, entry.bits==64 else { throw DeckFXWriteError.unsupported }
        let file=GameProfile(windowsPath:entry.windowsPath)
        guard let url=file.url else { throw DeckFXWriteError.unavailable }
        let raw=try DeckFXFile.load(url)
        let values=DeckFXFile.values(raw)
        let component=BCDLocalFXLive.automaticComponent(entry,values:GameProfile.parse(raw),option:nil)
        let effective=DeckAutomaticFX.effective(values,component:component)
        let key=url.deletingPathExtension().lastPathComponent
        let last=BCDLocalFXReceipt.read(key).map { receipt in
            DeckFXHistory(status:receipt.status,temporal:receipt.temporal?.value,
                          temporalWidths:receipt.temporal.map { ($0.w,$0.destW) },spatial:receipt.spatial?.value,detail:receipt.note)
        }
        let caps=BCDLocalFXLive.capability, screen=BCDLocalFXLive.pixels
        let args=entry.arguments.lowercased()
        return .init(title:game.title,resolution:entry.resolution,screen:screen,wukong:entry.steamAppID==2358720,
                     temporal:caps.temporal,spatial:caps.spatial,overrides:args.contains("-resx") || args.contains("-resy"),
                     automaticRoute:component,canXeSS:BCDLocalFXLive.permitsXeSS(entry),
                     saved:DeckFXDraft(effective),last:last) { [weak model, weak backend] draft in
            guard let model, let backend, let current=model.game, current.id == game.id,
                  let fresh=backend.entry(for:current), fresh.windowsPath == entry.windowsPath,
                  fresh.desktop != true, fresh.bits==64, fresh.resolution == entry.resolution,
                  !draft.enabled || !draft.xess || BCDLocalFXLive.permitsXeSS(fresh),
                  BCDLocalFXLive.pixels == screen else { throw DeckFXWriteError.changed }
            try DeckFXFile.write(url,expected:values,draft:draft,resolution:entry.resolution,screen:screen)
            if !LibraryModel.shared.entries.contains(where:{ $0.id == fresh.id }) { LibraryModel.shared.save(fresh) }
            model.reload()
        }
        #endif
    }
}

#if !IDECK_PREVIEW
extension BCDLocalFXLive {
    static func automatic(_ entry: LibraryEntry, values: [String:String], option: SteamLaunchOption? = nil) -> Bool {
        automaticComponent(entry,values:values,option:option) != nil
    }

    // Probe the actual Steam option when known. A metadata-only 64-bit
    // entry cannot make a selected 32-bit or missing executable eligible.
    private static func target(_ entry: LibraryEntry, option: SteamLaunchOption?)
        -> (root:URL, executable:URL?, dx12:Bool)? {
        guard entry.desktop != true, !entry.runsInDesktop, option?.osarch != "32",
              entry.bits == 64 || entry.bits == 0,
              let root = LibraryEntry.hostURL(ofWindowsPath:entry.windowsPath) else { return nil }
        var executable: URL?
        if let option {
            guard !SteamDirectStart.otherKinds.contains(option.type.lowercased()),
                  let path = SteamDirectStart.relativePath(option.executable), path.lowercased().hasSuffix(".exe") else {
                return nil
            }
            guard let spelled = SteamDirectStart.onDisk(path,in:root,directory:false) else { return nil }
            executable = root.appendingPathComponent(spelled)
        } else if entry.startsSteamGameDirectly || entry.steamAppID == nil {
            guard let file = LibraryEntry.hostURL(ofWindowsPath:entry.launchWindowsPath) else { return nil }
            executable = file
        }
        let pbz = entry.steamAppID == DeckPoolLayout.phantomID || (entry.steamAppID == nil &&
            entry.launchWindowsPath.lowercased().hasSuffix("\\platform\\steam\\pbz.exe"))
        var dx12 = pbz
        if let executable {
            guard let image = BCDGraphicsScan.inspect(executable), image.machine == 0x8664 else { return nil }
            dx12 = dx12 || image.imports.contains("d3d12.dll")
        } else if entry.bits != 64 { return nil }
        return (root,executable,dx12)
    }

    static func permitsXeSS(_ entry: LibraryEntry, option: SteamLaunchOption? = nil) -> Bool {
        guard let game = target(entry,option:option) else { return false }
        return DeckAutomaticFX.permits(api:entry.graphicsAPI,arguments:entry.programArguments+" "+(option?.arguments ?? ""),
                                       settings:[:],xess:true,knownDX12:game.dx12)
    }

    static func automaticComponent(_ entry: LibraryEntry, values: [String:String],
                                   option: SteamLaunchOption?) -> DeckAutomaticFX.Component? {
        guard entry.metalFXUpscale == nil, capability.temporal,
              case .success(let plan?) = FX.plan([FX.key:"auto"], resolution:entry.resolution, screen:pixels),
              capability.spatial || plan.middle == plan.output else { return nil }
        let local = GameProfile.parse(entry.config ?? "").merging(values) { _,new in new }
        var settings = DeckAutomaticFX.compatibleSettings(global:MadeiraConfig.all(),local:local)
        if values[FX.key] == nil, settings[FX.key] == "off" { return nil }
        guard let game = target(entry,option:option) else { return nil }
        let args = entry.programArguments+" "+(option?.arguments ?? "")
        let ngx = entry.reportNVIDIA != false &&
            DeckAutomaticFX.permits(api:entry.graphicsAPI,arguments:args,settings:settings)
        // PBZ's per-game RTX 3060 selection still rules out automatic NGX.
        // XeSS can keep that adapter. Only relax this one conflict for the
        // probe, and require the installed x64 SR library (no standby).
        let pinnedNVIDIA = entry.steamAppID == DeckPoolLayout.phantomID && local["gpu-card"] == "nvidia"
        if pinnedNVIDIA { settings.removeValue(forKey:"gpu-card") }
        let xess = DeckAutomaticFX.permits(api:entry.graphicsAPI,arguments:args,settings:settings,
                                           xess:true,knownDX12:game.dx12)
        guard ngx || xess else { return nil }
        // A saved automatic source is a previous observation. Re-evaluate it
        // after a game update or after choosing another Steam launch option.
        let detected = DeckAutomaticFX.component(in:game.root,executable:game.executable,
                                                source:ngx ? nil : "xess",allowXeSS:xess)
        // Some games resolve libxess.dll by name or unpack it after startup.
        // Keep it available for the first call, even without a static DLL hit.
        guard xess, !pinnedNVIDIA else { return detected }
        switch detected {
        case .unreal: return .unrealDual
        case .library: return .libraryDual
        case nil: return .standby
        default: return detected
        }
    }
}
#endif
