// SPDX-License-Identifier: GPL-3.0-only
// fx_session.sh supplies the production Steam selector, path mapping, profile
// parser, session builder and PE checks. All file access stays in a temp drive.
import Foundation

struct LibraryEntry: Equatable {
    static let hostDrive = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    var relativePath = "Program Files (x86)/Steam/steamapps/common/PBZ"
    var bits: Int
    var steamAppID: Int? = 4115450
    var steamStart, steamProgram, steamProgramArguments, launchMode: String?
    var arguments = "-windowed"
    var resolution = "1158x756"
    var graphicsAPI, config: String?
    var metalFXUpscale: Double?
    var desktop, reportNVIDIA: Bool?
}

struct GameProfile {
    let windowsPath: String
    var url: URL? { LibraryEntry.hostDrive.appendingPathComponent("test.cfg") }
}

enum MadeiraConfig {
    static func all() -> [String: String] { ["metalfx-upscale": "fit"] }
}

struct LogStore {
    static let shared = Self()
    func log(_ text: String) {}
}

@MainActor enum BCDLocalFXLive {
    typealias FX = BCDLocalFX
    static let pixels = FX.Size(2316, 1512)
    static let capability = (temporal: true, spatial: true)
}

@main @MainActor enum FXSessionTests {
    typealias Live = BCDLocalFXLive

    static func checkUpscaling() {
        typealias FX = BCDLocalFX
        func menu(_ mode: String, scale: String = "", global: String? = nil, invalid: Bool = false) -> [BCDGameSetting] {
            var values = [FX.key: mode]
            if invalid { values[FX.input] = "bad" }
            let stages = DeckUpscaling.stages(values, component: .unrealDual, resolution: "1158x756",
                screen: Live.pixels, canXeSS: true, capability: Live.capability, wukong: false)
            var choices = GameProfile.metalFXChoices.map { BCDGameChoice(value: $0.0, label: $0.1) }
            if !choices.contains(where: { $0.value == scale }) {
                choices.append(BCDGameChoice(value: scale, label: scale))
            }
            var settings = [BCDGameSetting(id: BCDUpscale.key, title: "", kind: .choice(choices), value: scale)]
            DeckUpscaling.install(stages, in: &settings, inherited: global)
            precondition(settings.map(\.id).count == Set(settings.map(\.id)).count)
            return settings
        }

        let inherited = menu("off", global: "fit")
        let single = inherited.last!
        precondition(single.value.isEmpty && single.locked == nil)
        precondition(single.choices.map(\.value) == ["", "1", "fit", "1.5", "2"])
        precondition(BCDUpscale.factor("1") == nil && BCDUpscale.route(value: "1", presentFX: true,
            desktop: nil, screenLong: 2316, screenShort: 1512) == .presenter("off"))
        let disabled = menu("off", scale: "1", global: "fit")
        precondition(disabled.last?.choices == single.choices)
        precondition(DeckUpscaling.summary(inherited) != DeckUpscaling.summary(disabled))
        precondition(menu("off", scale: "1.35").last?.choices.last?.value == "1.35")

        let saved = menu("balanced", scale: "1.5")
        let paused = saved.last!
        precondition(paused.locked?.contains("1.5×") == true && paused.value == "1.5")
        var row = BCDGameRow(id: paused.id, title: paused.title, chevron: true)
        DeckUpscaling.describe(&row, setting: paused)
        precondition(row.still && !row.chevron && row.tone == .normal)
        let restored = menu("off", scale: paused.value)
        precondition(restored.last?.locked == nil && DeckUpscaling.summary(restored).contains("1.5×"))
        precondition(!DeckUpscaling.summary(saved).contains("1.5×"))
        precondition(DeckUpscaling.summary(menu("temporal")) == DeckFXDraft([FX.key: "temporal"]).friendly)
        precondition(saved.first { $0.id == FX.source }?.choices.map(\.value) == ["ngx", "xess", "native"])
        precondition(!menu("auto").contains { $0.id == FX.source })
        precondition(menu("custom", invalid: true).contains { $0.id == "bcd-fx-error" })
        precondition(menu("custom").contains { $0.id == FX.spatial })
        for input in ["xess", "unknown"] {
            let rows = DeckUpscaling.stages([FX.key: "balanced", FX.source: input], component: nil, resolution: "1158x756",
                screen: Live.pixels, canXeSS: false, capability: Live.capability, wukong: false)
            let source = rows.first { $0.id == FX.source }!
            precondition(source.value == input && source.choices.map(\.value) == ["ngx", "native"])
            precondition(rows.contains { $0.id == "bcd-fx-error" })
            precondition(!rows.contains { $0.id == "bcd-fx-game-scale" || $0.id == "bcd-fx-summary" })
            var invalidRow = BCDGameRow(id: source.id, title: source.title)
            DeckUpscaling.describe(&invalidRow, setting: source)
            let label = input == "xess" ? deckText("XeSS（不可用）", "XeSS (Unavailable)") : deckText("请重新选择", "Choose Again")
            precondition(invalidRow.value == label)
        }
        precondition(menu("custom", invalid: true).last?.locked == menu("balanced").last?.locked)
        precondition(menu("custom", scale: "1.5", invalid: true).last?.locked?.contains("1.5×") == true)
        let standby = DeckUpscaling.stages([FX.key: "auto", FX.source: "xess"], component: .standby,
            resolution: "1158x756", screen: Live.pixels, canXeSS: true, capability: Live.capability, wukong: false)
        let guide = standby.first { $0.id == "bcd-fx-game-scale" }?.note
        precondition(guide?.contains(deckText("尚未检测到", "No upscaler detected")) == true)
        print("Upscaling presets, global and per-game scales, saved choices and validation passed")
    }

    // Header fixtures only. No game files are loaded or executed.
    static func image(_ file: URL, dll: Bool = false, x64: Bool = true) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data(count: 4096)
        data[0..<2] = Data([0x4d, 0x5a])
        data[60] = 128
        data[128..<134] = Data([0x50, 0x45, 0, 0] + (x64 ? [0x64, 0x86] : [0x4c, 0x01]))
        data[151] = dll ? 0x20 : 0
        data[152] = 11
        data[153] = x64 ? 2 : 1
        try data.write(to: file)
    }

    static func main() throws {
        checkUpscaling()
        let first = LibraryEntry(bits: 0)
        let game = LibraryEntry.hostURL(ofWindowsPath: first.windowsPath)!
        let launcher = game.appendingPathComponent("steam/PBZ.exe")
        let exe = game.appendingPathComponent("platform/steam/PBZ.exe")
        let dll = game.appendingPathComponent("Engine/Plugins/Runtime/Nvidia/DLSS/Binaries/ThirdParty/Win64/nvngx_dlss.dll")
        let file = GameProfile(windowsPath: first.windowsPath).url!
        try image(launcher)
        try image(exe)
        let options = SteamLaunchOption.parse([
            "2": ["executable": "platform/steam/PBZ.exe", "arguments": "-DX11", "type": "option1"],
            "7": ["executable": "platform\\steam\\PBZ.exe", "type": "default"]
        ])
        func select(_ choice: Int? = nil) -> SteamLaunchOption {
            let key = SteamDirectStart.dockLaunch(chosen: choice, options: options, installFolder: game).index
            return options.first { $0.index == key }!
        }
        let selected = select()
        precondition(selected.index == 7)
        // No on-disk provider yet. Confirmed DX12 can request XeSS by name.
        let waiting = Live.session(first, option: selected)
        precondition(GameProfile.parse(waiting.config ?? "")["bcd-fx-backend"] == "xess")
        precondition(waiting.reportNVIDIA == nil && waiting.arguments == first.arguments)
        try image(dll, dll: true)
        precondition(Live.session(first) == first) // no executable to verify yet
        try image(exe, x64: false)
        precondition(Live.session(first, option: selected) == first)
        try image(exe)

        func verify(_ entry: LibraryEntry, _ option: SteamLaunchOption?, _ mode: String = "dual",
                    _ component: DeckAutomaticFX.Component = .unrealDual) throws {
            let source = try DeckFXFile.load(file)
            let values = GameProfile.parse(source)
            precondition(Live.automaticComponent(entry, values: values, option: option) == component)
            let session = Live.session(entry, option: option)
            let settings = GameProfile.parse(session.config ?? "")
            precondition(settings["bcd-fx-plan"] == "772,504,1158,756,2316,1512")
            precondition(settings["bcd-fx-backend"] == mode && session.resolution == "1158x756")
            let launch = DeckPoolLayout.settings(session.config, steamID:entry.steamAppID, active:file,
                                                 global:nil, dockGame:entry.steamAppID)
            let expectsPSV = entry.steamAppID == 4115450 && (mode == "xess" || mode == "dual")
            precondition(GameProfile.parse(launch ?? "")["xess-psv"] == (expectsPSV ? "1" : nil))
            precondition(session.reportNVIDIA == (["dual","ngx"].contains(mode) ? true : entry.reportNVIDIA))
            precondition(session.arguments == entry.arguments + (["dual","ngx"].contains(mode) && [.unreal, .unrealDual].contains(component) ? " -ngxenable" : ""))
            let after = try DeckFXFile.load(file)
            precondition(after == source)
        }
        try verify(first, selected)
        precondition(!FileManager.default.fileExists(atPath: file.path))
        var pbz = LibraryEntry(bits: 64)
        pbz.graphicsAPI = "D3D12"
        // The real Dock option targets the launcher. Also cover the inner
        // executable when added as a direct, non-Steam library entry.
        let steam = SteamLaunchOption(executable: "steam/PBZ.exe", index: 0, type: "default",
                                      oslist: "windows", osarch: "64")
        try verify(first, steam)
        try verify(pbz, steam)
        var spelled = steam
        spelled.executable = "STEAM/pbz.EXE"
        try verify(first, spelled)
        var override = pbz
        override.reportNVIDIA = false
        try verify(override, steam, "xess", .standby)
        override.reportNVIDIA = true
        try verify(override, steam)
        override.arguments = "-ngxdisable"
        try verify(override, steam, "xess", .standby)
        var direct = pbz
        direct.steamAppID = nil
        direct.relativePath += "/platform/steam/PBZ.exe"
        try verify(direct, nil)
        try verify(pbz, selected)
        try verify(pbz, nil)
        precondition(Live.session(pbz, option: select(2)) == pbz)
        var requested = selected
        requested.arguments = "-NGXEnable"
        precondition(Live.session(pbz, option: requested).arguments == pbz.arguments)
        try "bcd-fx-mode = speed\n".write(to: file, atomically: true, encoding: .utf8)
        try verify(pbz, selected)
        try verify(pbz, steam)
        // The PBZ default size also happens to equal the speed preset. Make
        // sure the user-selected preset wins for a different saved resolution.
        var customSize = pbz
        customSize.resolution = "1544x1008"
        try verify(customSize, selected)
        try "bcd-fx-mode = speed\nbcd-fx-source = native\n".write(to: file, atomically: true, encoding: .utf8)
        try verify(pbz, selected, "native", .unrealDual)
        try "bcd-fx-mode = off\n".write(to: file, atomically: true, encoding: .utf8)
        precondition(Live.session(pbz, option: selected) == pbz)
        try "bcd-fx-mode = auto\n".write(to: file, atomically: true, encoding: .utf8)
        pbz.graphicsAPI = "DirectX 11"
        precondition(Live.session(pbz, option: selected) == pbz)

        let xess = game.appendingPathComponent("ProjectPBZ/Plugins/Xess/Binaries/ThirdParty/Win64/libxess.dll")
        try image(xess, dll:true)
        precondition(Live.session(pbz, option:selected) == pbz) // DX11 still takes precedence
        pbz.graphicsAPI = "D3D12"
        try FileManager.default.removeItem(at:file)
        try verify(first, selected)
        try verify(first, steam)
        try verify(pbz, nil)
        try verify(direct, nil)
        precondition(!FileManager.default.fileExists(atPath:file.path))
        var other = pbz
        other.steamAppID = 123
        try verify(other, selected) // Same files, normal DLSS priority
        // The Steam PBZ profile can pin the NVIDIA adapter without asking
        // for NGX. XeSS must leave that identity and the user's file alone.
        let card = "gpu-card = nvidia\n"
        try card.write(to:file,atomically:true,encoding:.utf8)
        try verify(pbz, steam, "xess", .xess)
        try verify(first, selected, "xess", .xess)
        precondition(Live.session(other, option:selected) == other)
        precondition(Live.session(direct) == direct)
        precondition(Live.session(pbz, option:select(2)) == pbz)
        var noXeSS = selected
        noXeSS.arguments = "-NoXeSS"
        precondition(Live.session(pbz, option:noXeSS) == pbz)
        try FileManager.default.removeItem(at:xess)
        precondition(Live.session(pbz, option:selected) == pbz)
        try image(xess, dll:true, x64:false)
        precondition(Live.session(pbz, option:selected) == pbz)
        try image(xess, dll:true)
        for extra in ["gpu-card = amd", "gpu-card = nvidia-gtx1060", "env.MADEIRA_GPU_VENDOR = 0x1002",
                      "metalfx-upscale = 1.3", "bcd-fx-backend = native", "bcd-fx-mode = off"] {
            try (card + extra + "\n").write(to:file,atomically:true,encoding:.utf8)
            precondition(Live.session(pbz, option:selected) == pbz, extra)
        }
        try (card + "bcd-fx-mode = auto\nbcd-fx-source = ngx\n").write(to:file,atomically:true,encoding:.utf8)
        try verify(pbz, selected, "xess", .xess)
        try (card + "bcd-fx-mode = speed\nbcd-fx-source = native\n").write(to:file,atomically:true,encoding:.utf8)
        try verify(pbz, selected, "native", .xess)
        try (card + "bcd-fx-mode = speed\nbcd-fx-source = ngx\n").write(to:file,atomically:true,encoding:.utf8)
        try verify(pbz, selected, "ngx", .xess)
        try "bcd-fx-mode = speed\n".write(to:file,atomically:true,encoding:.utf8)
        try verify(customSize, selected)
        try verify(first, selected)
        try verify(other, selected)
        try "bcd-fx-mode = speed\nbcd-fx-source = ngx\n".write(to:file,atomically:true,encoding:.utf8)
        try verify(pbz, selected, "ngx")
        try "bcd-fx-mode = speed\nbcd-fx-source = native\n".write(to:file,atomically:true,encoding:.utf8)
        try verify(pbz, selected, "native", .unrealDual)
        try "bcd-fx-mode = speed\nbcd-fx-source = xess\n".write(to:file,atomically:true,encoding:.utf8)
        try verify(other, selected, "xess")
        precondition(Live.session(other, option:select(2)) == other)
        other.graphicsAPI = nil
        precondition(Live.session(other, option:selected) == other)
        other.arguments = "-DX12"
        try verify(other, selected, "xess")
        other.arguments += " -NoXeSS"
        precondition(Live.session(other, option:selected) == other)
        try image(exe, x64:false)
        precondition(Live.session(pbz, option:selected) == pbz)
        try image(exe)
        try "bcd-fx-mode = off\nbcd-fx-source = xess\n".write(to:file,atomically:true,encoding:.utf8)
        precondition(Live.session(pbz, option:selected) == pbz)
        try "bcd-fx-mode = auto\nbcd-fx-source = xess\n".write(to:file,atomically:true,encoding:.utf8)
        try verify(pbz, selected)
        // Auto saves no pin. Even previously persisted source values must
        // follow the currently installed components without rewriting files.
        try FileManager.default.removeItem(at:xess)
        try verify(pbz, selected)
        try image(xess, dll:true)
        try "bcd-fx-mode = auto\nbcd-fx-source = ngx\n".write(to:file,atomically:true,encoding:.utf8)
        try verify(pbz, selected)
        var noIntel = pbz
        noIntel.arguments = "-NoXeSS"
        try verify(noIntel, selected, "ngx", .unreal)
        var noNGX = pbz
        noNGX.arguments = "-NoDLSS"
        try verify(noNGX, selected, "xess", .xess)
        noNGX.arguments += " -NoXeSS"
        precondition(Live.session(noNGX,option:selected) == noNGX)
        var disabled = pbz
        disabled.reportNVIDIA = false
        try verify(disabled, selected, "xess", .xess)
        try FileManager.default.removeItem(at:dll)
        try verify(pbz, selected, "xess", .xess)
        var unknown = pbz
        unknown.steamAppID = 456
        unknown.graphicsAPI = nil
        precondition(Live.session(unknown,option:selected) == unknown)
        try image(game.appendingPathComponent("Bin/X64/NVNGX_DLSS.dll"),dll:true)
        try verify(unknown, selected, "ngx", .library)
        unknown.graphicsAPI = "D3D12"
        try verify(unknown, selected, "dual", .libraryDual)
        let old = try DeckFXFile.load(file)
        var draft = DeckFXDraft([BCDLocalFX.key:"speed",BCDLocalFX.source:"xess"])
        draft.mode = "auto"
        let fresh = try DeckFXFile.merged(old,expected:DeckFXFile.values(old),draft:draft,
                                         resolution:pbz.resolution,screen:Live.pixels)
        precondition(DeckFXFile.values(fresh) == [BCDLocalFX.key:"auto"])
        print("Steam and direct first launch, DLSS priority, same-session XeSS, dynamic loading, manual overrides, DX11 and opt-out passed")
    }
}
