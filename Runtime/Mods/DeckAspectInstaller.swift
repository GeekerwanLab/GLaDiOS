// SPDX-License-Identifier: GPL-3.0-only
// Appended to BCDAspectRatioInstaller.swift in the build tree. The host
// tests use exactly the same installer, including the normal uninstall path.
extension BCDAspectRatioInstaller {
    private static func fingerprint(_ file: Data) -> String {
        SHA256.hash(data: file).map { String(format: "%02x", $0) }.joined()
    }

    // A screen fix must not quietly turn on the developer console or
    // change the user's postprocessing. Start with the verified 0.8.5 INI.
    static func screenSettings(_ data: Data, mod: BCDAspectRatioModEntry) throws -> Data {
        guard mod.id == "wukongtweak" else { return data }
        guard mod.numericAppID == 2358720, mod.iniFile == "b1/Binaries/Win64/WukongTweak.ini",
              mod.source.sha256 == "ec66494e9e7a4edf72bea0dca1cdd10db0c9e2847329627617c34a3eca6bd74d",
              data.count < 8192,
              fingerprint(data) == "f8bcace7d3e31cc30ac912bc27e9b6e77c32b790b39d8911c662163b7ca726ae",
              let text = String(data: data, encoding: .utf8) else {
            throw BCDAspectRatioFailure(deckText("画幅修复配置与已验证的版本不匹配，未安装。", "The aspect ratio configuration doesn’t match the verified version. Nothing was installed."))
        }
        let changes = [
            "[Developer Console]": "Enabled = false",
            "[Adjust Sharpening]": "Strength = 3.66667",
            "[Chromatic Aberration]": "Enabled = true"
        ]
        var section = ""
        let lines = text.components(separatedBy: "\r\n").map { line -> String in
            if line.hasPrefix("[") { section = line }
            guard !line.hasPrefix(";"), line.contains("="), let setting = changes[section] else { return line }
            return setting
        }
        let configured = Data(lines.joined(separator: "\r\n").utf8)
        guard fingerprint(configured) == "7195cc997f1e34930605230d87600366f996ab016ab148c1a1848807ea456978" else {
            throw BCDAspectRatioFailure(deckText("无法验证画幅修复的默认设置，未安装。", "Couldn’t verify the default aspect ratio settings. Nothing was installed."))
        }
        return configured
    }

    /// Only the existing, verified catalog installer may use a local archive.
    /// Copy to app-private staging before the usual digest and ZIP checks.
    static func stageArchive(_ source: URL, at destination: URL) throws {
        guard source.isFileURL, source.pathExtension.lowercased() == "zip" else {
            throw BCDAspectRatioFailure(deckText("请选择目录中指定版本的 ZIP 文件。", "Select the ZIP version specified in the catalog."))
        }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let count = values.fileSize, count > 0, UInt64(count) <= maxArchiveBytes else {
            throw BCDAspectRatioFailure(deckText("文件为空、不是普通文件或超过大小限制。", "The file is empty, isn’t a regular file or exceeds the size limit."))
        }
        try FileManager.default.copyItem(at: source, to: destination)
    }

    /// Container paths can change after signing or installing the next build.
    /// Keep the existing key for external storage. Only migrate an exact old key.
    static func manifestFolder(root: URL, documents: URL, support: URL) -> URL {
        func directory(_ name: String) -> URL {
            support.appendingPathComponent(fingerprint(Data(name.utf8)), isDirectory: true)
        }
        let path = root.resolvingSymlinksInPath().standardizedFileURL.path
        let docs = documents.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let old = directory(path)
        guard path.hasPrefix(docs) else { return old }
        let stable = directory("Documents/" + path.dropFirst(docs.count))
        let fm = FileManager.default
        if !fm.fileExists(atPath: stable.path), fm.fileExists(atPath: old.path) {
            do { try fm.moveItem(at: old, to: stable) }
            catch { return old }
        }
        return stable
    }

    // A receipt opts in only at installation or explicit manual sync. Do not
    // infer consent from a legacy record or from an INI found in a game folder.
    private func managedINI(_ mod: BCDAspectRatioModEntry, _ record: BCDAspectRatioInstallRecord) -> String? {
        guard mod.supportsResolutionSync, !mod.isManual, !mod.isAuthorDownload,
              !mod.isOfflineOnly, !mod.isGraphicsProxy, mod.launcherReplacement == nil,
              mod.effectiveBackups.isEmpty, record.backups.isEmpty, record.launcherReplacement == nil,
              record.schemaVersion == 1, record.modID == mod.id,
              record.catalogCommit == BCDAspectRatioCatalog.pinnedCommit,
              let ini = mod.iniFile, record.iniFiles == [ini], record.installedFiles.contains(ini),
              record.appliedResolution != nil else { return nil }
        return ini
    }

    private func managedHash(_ mod: BCDAspectRatioModEntry, _ record: BCDAspectRatioInstallRecord) -> String? {
        guard let ini = managedINI(mod, record),
              let url = try? resolveInside(ini, requireFileIfExists: true), regularFileExists(url) else { return nil }
        return try? Self.sha256Hex(of: url, limit: UInt64(BCDAspectRatioINI.maxBytes))
    }

    private struct INIEdit {
        let path: String
        let original, updated: Data
    }

    // Preflight every copy, including any alternate game directory, before
    // writing even the first one. Zero changes is valid only for a full match.
    private func edits(_ mod: BCDAspectRatioModEntry, _ rec: BCDAspectRatioInstallRecord,
                       _ width: Int, _ height: Int) throws -> [INIEdit] {
        let allowed = Set(([mod] + (mod.mirrorDestinations ?? []).compactMap { mod.mirrored(to: $0) }).compactMap(\.iniFile))
        let files = Set(rec.iniFiles)
        guard mod.supportsResolutionSync, rec.modID == mod.id, rec.schemaVersion == 1,
              !files.isEmpty, files.count == rec.iniFiles.count, files.isSubset(of: allowed),
              files.isSubset(of: rec.installedFiles) else {
            throw BCDAspectRatioFailure(deckText("安装记录与画幅配置不匹配，未同步分辨率。", "The installation record and aspect ratio configuration don’t match. Resolution sync skipped."))
        }
        return try rec.iniFiles.map { path in
            let url = try resolveInside(path, requireFileIfExists: true)
            guard regularFileExists(url), let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= BCDAspectRatioINI.maxBytes else {
                throw BCDAspectRatioFailure(deckText("画幅配置缺失或过大，未同步分辨率。", "The aspect ratio configuration is missing or too large. Resolution sync skipped."))
            }
            let data = try Data(contentsOf: url)
            let next = try BCDAspectRatioINI.rewrite(data, width: width, height: height, rules: mod.effectiveIniRules)
            guard next.matched else {
                throw BCDAspectRatioFailure(deckText("分辨率字段缺失、重复或格式不符，已保留原配置。", "A resolution field is missing, duplicated or invalid. Original settings kept."))
            }
            return INIEdit(path: path, original: data, updated: next.data)
        }
    }

    // Only the mod details page needs this check. A receipt from an older
    // build may claim success even when its INI was never recognized.
    func checkedStatus(_ mod: BCDAspectRatioModEntry) -> (presence: BCDAspectRatioPresence, follows: Bool) {
        let status = presence(for: mod)
        guard mod.supportsResolutionSync, case .installed(let applied?) = status else { return (status, false) }
        guard let rec = record(for: mod.id), let size = BCDAspectRatioINI.parseResolution(applied),
              let plan = try? edits(mod, rec, size.width, size.height),
              plan.allSatisfy({ $0.original == $0.updated }) else { return (.installed(appliedResolution: nil), false) }
        guard let hash = rec.iDeckManagedHash, managedINI(mod, rec) != nil else { return (status, false) }
        guard Self.fingerprint(plan[0].original) == hash else { return (.installed(appliedResolution: nil), false) }
        return (status, true)
    }

    private func syncINI(_ mod: BCDAspectRatioModEntry, _ record: BCDAspectRatioInstallRecord,
                         width: Int, height: Int, expected: String? = nil) throws -> BCDAspectRatioInstallRecord {
        let plan = try edits(mod, record, width, height)
        if let expected, Self.fingerprint(plan[0].original) != expected { return record }
        var written = [INIEdit]()
        do {
            for edit in plan {
                let url = try resolveInside(edit.path, requireFileIfExists: true)
                guard try Self.sha256Hex(of: url, limit: UInt64(BCDAspectRatioINI.maxBytes)) == Self.fingerprint(edit.original) else {
                    throw BCDAspectRatioFailure(deckText("画幅配置已被修改，已停止同步。", "The aspect ratio configuration changed. Sync stopped."))
                }
                if edit.original != edit.updated {
                    try edit.updated.write(to: url, options: .atomic)
                    written.append(edit)
                }
            }
            var updated = record
            updated.appliedResolution = "\(width)x\(height)"
            updated.iDeckManagedHash = managedINI(mod, updated) == nil ? nil : Self.fingerprint(plan[0].updated)
            try writeManifest(updated)
            return updated
        } catch {
            for edit in written.reversed() {
                guard let url = try? resolveInside(edit.path, requireFileIfExists: true),
                      (try? Self.sha256Hex(of: url, limit: UInt64(BCDAspectRatioINI.maxBytes))) == Self.fingerprint(edit.updated)
                else { continue }
                try? edit.original.write(to: url, options: .atomic)
            }
            throw error
        }
    }

    /// Called once before Wine receives this launch's effective monitor size.
    /// No network, installation, INI scans or timers during play.
    @discardableResult
    func followMonitor(_ mod: BCDAspectRatioModEntry, width: Int, height: Int) throws -> Bool {
        guard (320...4096).contains(width), (240...4096).contains(height),
              let rec = record(for: mod.id), let expected = rec.iDeckManagedHash,
              rec.appliedResolution != "\(width)x\(height)",
              case .installed = presence(for: mod),
              managedHash(mod, rec) == expected else { return false }
        return try syncINI(mod, rec, width: width, height: height, expected: expected) != rec
    }
}
