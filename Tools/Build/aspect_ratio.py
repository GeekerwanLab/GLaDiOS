# SPDX-License-Identifier: GPL-3.0-only
"""Keep the catalog's installer, game identity, idle, ZIP, digest and removal checks."""
from pathlib import Path

def integrate(read, files, replace, section):
    runtime = Path(__file__).resolve().parents[2] / 'Runtime/Mods'
    catalog = 'BCDAspectRatioMods'
    install = 'BCDMods/BCDAspectRatioInstaller'
    live = 'BCDMods/BCDAspectRatioModsLive'
    ui = 'BCDModsView'

    # Link from the resolution row only for an installed title with a real
    # catalog match. The backend does not open the vault or fetch anything.
    replace('BCDGamePage', '                BCDGameRowView(row: row(setting))',
            '''                BCDGameRowView(row: row(setting))
                if group.id == "display", setting.id == "resolution",
                   BCDAchievementRoute(game) != nil,
                   BCDAspectRatioSource.backend?.hasAspectFix(for: game) == true {
                    BCDGameRowView(row: BCDGameRow(
                        id: "aspect-fix", title: "画幅修复", symbol: "aspectratio",
                        detail: "若分辨率已匹配屏幕仍有黑边，可查看这款游戏的画幅模组。安装前请核对兼容性。",
                        chevron: true, run: openMods))
                }''')

    # Changed line count alone cannot distinguish an already-correct file
    # from unrecognized, partial or duplicate INI keys.
    replace(catalog, 'throws -> (data: Data, changed: Int) {',
            'throws -> (data: Data, changed: Int, matched: Bool) {')
    replace(catalog, '        var changed = 0\n        for (lineIndex, edit) in replacements {',
            '''        let expected = rules.reduce(0) { $0 + ($1.heightKey.isEmpty ? 1 : 2) }
        guard expected > 0, replacements.count == expected else { return (content, 0, false) }
        var changed = 0
        for (lineIndex, edit) in replacements {''')
    replace(catalog, '        return (out, changed)', '        return (out, changed, true)')

    # Use the same receipt as normal catalog downloads. Optional fields keep
    # previous installs readable without automatically enrolling old mod INIs.
    replace(install, '    let installedAt: Date\n', '    let installedAt: Date\n    var iDeckManagedHash: String? = nil\n')
    replace(install, '                    let raw = try Data(contentsOf: srcURL)',
            '                    let raw = try Self.screenSettings(Data(contentsOf: srcURL), mod: copyEntry)')
    replace(install, 'var anyIniApplied = false', 'var syncedINI = 0')
    replace(install, 'anyIniApplied = true', 'if rewritten.matched { syncedINI += 1 }')
    replace(install, 'anyIniApplied && resolution != nil',
            'syncedINI > 0 && syncedINI == iniRelPaths.count && resolution != nil')
    replace(install, 'let record = BCDAspectRatioInstallRecord(', 'var record = BCDAspectRatioInstallRecord(')
    replace(install, '        try writeManifest(record)\n        committed = true',
            '        record.iDeckManagedHash = managedHash(mod, record)\n        try writeManifest(record)\n        committed = true')
    section(install, '        guard var rec = record(for: mod.id) else {',
            '    // MARK: - Clean Removal', '''        guard let rec = record(for: mod.id) else {
            throw BCDAspectRatioFailure("尚未安装此画幅模组。")
        }
        return try syncINI(mod, rec, width: width, height: height)
    }

''')
    files[install] = read(install) + '\n' + (runtime / 'DeckAspectInstaller.swift').read_text()

    replace(catalog, '    let presence: BCDAspectRatioPresence',
            '''    let presence: BCDAspectRatioPresence
    var archiveName: String? = nil
    var followsMonitor: Bool = false''')
    # Preserve the existing single-argument API for callers and preview backends.
    replace(catalog, '    func install(for game: BCDGame) async throws -> BCDAspectRatioDisplayInfo\n',
            '''    func install(for game: BCDGame) async throws -> BCDAspectRatioDisplayInfo
    func hasAspectFix(for game: BCDGame) -> Bool
    func install(for game: BCDGame, archive: URL?) async throws -> BCDAspectRatioDisplayInfo
''')
    replace(catalog, '@MainActor enum BCDAspectRatioSource {',
            '''extension BCDAspectRatioBackend {
    func hasAspectFix(for game: BCDGame) -> Bool { false }
    func install(for game: BCDGame, archive: URL?) async throws -> BCDAspectRatioDisplayInfo {
        guard archive == nil else { throw BCDAspectRatioFailure("当前模式不支持导入画幅修复。") }
        return try await install(for: game)
    }
}

@MainActor enum BCDAspectRatioSource {''')

    section(live, '        let canonical = root.resolvingSymlinksInPath()', '    private static func catalog()',
            '''        BCDAspectRatioInstaller.manifestFolder(root: root, documents: LibraryModel.documents, support: support)
    }

''')
    replace(live, '            let parsed = try BCDAspectRatioCatalog.parse(data)',
            '''            guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
                == BCDAspectRatioCatalog.pinnedCatalogSHA256 else { return nil }
            let parsed = try BCDAspectRatioCatalog.parse(data)''')
    replace(live, '''              case .steam(let appID)? = BCDLiveID.parse(game.id),
              let installed = SteamGamesModel.shared.games.first''',
            '''              case .steam(let appID)? = BCDLiveID.parse(game.id) else { return nil }
        return Self.verifiedSteamInstall(appID)
    }

    private static func verifiedSteamInstall(_ appID: Int) -> (appID: Int, installed: DockGame, root: URL)? {
        guard let installed = SteamGamesModel.shared.games.first''')
    replace(live, '        if let parsed = BCDAspectRatioINI.parseResolution(entry.resolution) {',
            '''        let session = BCDLocalFXLive.session(entry.matchingPanel())
        if let parsed = BCDAspectRatioINI.parseResolution(session.resolution) {''')
    replace(live, '        return BCDAspectRatioDisplayInfo(',
            '''        let status = installer.checkedStatus(mod)
        return BCDAspectRatioDisplayInfo(''')
    replace(live, '            presence: installer.presence(for: mod)',
            '''            presence: status.presence,
            archiveName: archiveName(mod),
            followsMonitor: status.follows''')
    replace(live, '    func install(for game: BCDGame) async throws -> BCDAspectRatioDisplayInfo {',
            '''    func install(for game: BCDGame) async throws -> BCDAspectRatioDisplayInfo {
        try await install(for: game, archive: nil)
    }

    func install(for game: BCDGame, archive: URL?) async throws -> BCDAspectRatioDisplayInfo {''')
    replace(live, '        switch mod.source.kind {',
            '''        if archive != nil, archiveName(mod) == nil {
            throw BCDAspectRatioFailure("此画幅修复不支持 ZIP 导入。")
        }
        switch mod.source.kind {''')
    section(live, '            LogStore.shared.log("[aspect-ratio] downloading ', '            // Re-check idle',
            r'''            if let archive {
                try await Task.detached(priority: .userInitiated) {
                    try BCDAspectRatioInstaller.stageArchive(archive, at: localArchive)
                }.value
            } else {
                LogStore.shared.log("[aspect-ratio] downloading \(mod.id) from pinned commit \(BCDAspectRatioCatalog.pinnedCommit.prefix(8))")
                try await Self.downloadFile(from: url, to: localArchive, maxBytes: BCDAspectRatioInstaller.maxArchiveBytes)
            }
''')
    replace(live, 'request.setValue("BCD-Games",', 'request.setValue("GLaDiOS",')
    files[live] = read(live) + '\n' + (runtime / 'DeckAspectLive.swift').read_text()
    replace('ContentView', '\n        entry.configureLaunch()\n',
            '\n        BCDAspectRatioModsLive.followMonitor(entry)\n        entry.configureLaunch()\n')
    replace('ContentView', '        if let profile { BCDLaunch.applyLibrary(profile, sessionLog: false) }',
            '''        if let profile {
            BCDAspectRatioModsLive.followMonitor(profile)
            BCDLaunch.applyLibrary(profile, sessionLog: false)
        }''')

    # Keep file-picker state separate from the generic mod importer. Both
    # local and remote sources require the same explicit risk confirmation.
    replace(ui, '    @State private var aspectBusy = false',
            '''    @State private var aspectBusy = false
    @State private var aspectNotice: String?
    @State private var pickingArchive = false
    @State private var pendingArchive: URL?''')
    replace(ui, '        .fileImporter(isPresented: $picking,',
            '''        .background {
            Color.clear.fileImporter(isPresented: $pickingArchive, allowedContentTypes: [.zip]) { result in
                switch result {
                case .success(let file): requestAspect(file)
                case .failure(let error): aspectNotice = error.localizedDescription
                }
            }
        }
        .fileImporter(isPresented: $picking,''')
    replace(ui, 'aspectConfirm = false; installAspectRatio()', 'aspectConfirm = false; installAspectRatio(pendingArchive)')
    replace(ui, 'Button("Cancel", role: .cancel) { aspectConfirm = false }',
            'Button("Cancel", role: .cancel) { pendingArchive = nil; aspectConfirm = false }')
    replace(ui, '                aspectStatusText(ar)', '''                aspectStatusText(ar)
                if ar.modID == "wukongtweak" {
                    Text(ar.isInstalled
                         ? "请在实际场景中检查画幅。标题页和部分过场仍可能有黑边。"
                         : "仅修正画幅与视野。标题页和部分过场仍可能有黑边。使用游戏默认锐化、色差与暗角，不启用控制台。")
                        .font(.footnote).foregroundStyle(BCDStyle.textSoft)
                } else if ar.supportsResolutionSync, case .installed(nil) = ar.presence {
                    Text("无法确认当前分辨率，已保留配置。检查配置后可手动同步。")
                        .font(.footnote).foregroundStyle(.orange)
                } else if ar.followsMonitor {
                    Text("启动时跟随游戏分辨率。手动修改配置后会暂停自动同步。")
                        .font(.footnote).foregroundStyle(BCDStyle.textSoft)
                }
                if let aspectNotice {
                    Text(aspectNotice).font(.callout).foregroundStyle(BCDStyle.text)
                }''')
    replace(ui, '''                            action("Install & Apply", id: "aspect.install", symbol: "aspectratio") {
                                if ar.requiresRiskConfirmation { aspectConfirm = true }
                                else { installAspectRatio() }
                            }''',
            r'''                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 10) { sources(ar) }
                                VStack(alignment: .leading, spacing: 8) { sources(ar) }
                            }''')
    replace(ui, '    private func installAspectRatio() {',
            '''    @ViewBuilder private func sources(_ ar: BCDAspectRatioDisplayInfo) -> some View {
        action("下载并安装", id: "aspect.install", symbol: "arrow.down.circle") { requestAspect(nil) }
        if let name = ar.archiveName {
            let local = URL.documentsDirectory.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: local.path) {
                action("从本机安装", id: "aspect.local", symbol: "internaldrive") { requestAspect(local) }
            } else {
                action("导入原版 ZIP", id: "aspect.zip", symbol: "doc.zipper") { pickingArchive = true }
            }
        }
    }

    private func requestAspect(_ source: URL?) {
        guard let ar = aspectRatio, !ar.isInstalled, !aspectBusy else { return }
        pendingArchive = source
        if ar.requiresRiskConfirmation { aspectConfirm = true }
        else { installAspectRatio(source) }
    }

    private func installAspectRatio(_ source: URL?) {''')
    replace(ui, '        notice = nil\n        aspectBusy = true',
            '        aspectNotice = nil\n        pendingArchive = nil\n        aspectBusy = true')
    replace(ui, 'aspectRatio = try await aspectBackend.install(for: game)',
            'aspectRatio = try await aspectBackend.install(for: game, archive: source)')
    source = read(ui)
    start = source.index('    private func installAspectRatio(_ source:')
    end = source.index('\n}', start)
    files[ui] = source[:start] + source[start:end].replace('notice =', 'aspectNotice =') + source[end:]
    replace(ui, '                if !ar.dllOverrides.isEmpty {',
            r'''                if let name = ar.archiveName, !ar.isInstalled {
                    Text("也可导入 \(name)，文件须与目录校验值一致。")
                        .font(.footnote).foregroundStyle(BCDStyle.textSoft)
                }
                if !ar.dllOverrides.isEmpty {''')
