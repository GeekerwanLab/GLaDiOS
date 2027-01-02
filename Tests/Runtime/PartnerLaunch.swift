// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main struct PartnerLaunch {
    static func checkEAPaths(under prefix: URL) throws {
        let fm = FileManager.default
        let drive = prefix.appendingPathComponent("drive_c")
        let root = drive.appendingPathComponent("steamapps/common/Racing")
        let vdf = root.appendingPathComponent("installScript.vdf")
        let reg = prefix.appendingPathComponent("system.reg")
        let backup = reg.appendingPathExtension("bcd-bak")
        let original = "WINE REGISTRY Version 2\n\n[Software\\\\Other] 1\n\"setting\"=\"keep\"\n"
        let racing = #"EA Games\Need for Speed(TM) Most Wanted"#
        let crysis = #"Crytek\Crysis 3"#
        let token = "%INSTALLDIR%"
        func block(_ width: Int, _ name: String, _ path: String) -> String {
            let key = "HKEY_LOCAL_MACHINE_WOW64_\(width)\\Software\\" + name
            let encoded = SteamInstallRegistry.quoted(key)
            let folder = SteamInstallRegistry.quoted(path)
            return """
            "\(encoded)" { "string" { "Install Dir" "\(folder)" "Other" "ignored" } }
            """
        }
        func script(_ body: String) throws {
            try Data("\"InstallScript\" { \"Registry\" { \(body) } }".utf8).write(to: vdf)
        }
        func run(_ app: Int = 1262560, installed: Bool = true, dir: String = "Racing",
                 limit: Int = .max) throws -> Int {
            let game = DockGame(id: app, name: "Test", installDir: dir, library: "steamapps",
                                installed: installed, customExecutables: false)
            return try DeckEAInstallPath.register(game, drive: drive, prefix: prefix, registryLimit: limit)
        }
        precondition(DeckEAInstallPath.permitted(active: nil, global: nil, inherited: nil))
        precondition(!DeckEAInstallPath.permitted(active: "0", global: "1", inherited: "1"))
        precondition(!DeckEAInstallPath.permitted(active: nil, global: "0", inherited: "1"))
        precondition(!DeckEAInstallPath.permitted(active: nil, global: nil, inherited: "0"))
        try fm.createDirectory(at: root.appendingPathComponent("Bin32"), withIntermediateDirectories: true)
        try Data(original.utf8).write(to: reg)
        let correct = block(32, racing, token)
        try script(correct)
        var count = try run()
        precondition(count == 0)  // no game file yet
        try Data([1]).write(to: root.appendingPathComponent("NFS13.exe"))
        try Data([1]).write(to: root.appendingPathComponent("Bin32/Crysis3.exe"))
        for n in [try run(42), try run(1262560, installed: false), try run(1282690), try run(dir: "../Racing")] {
            precondition(n == 0)
        }
        for bad in [block(64, racing, token), block(32, racing, "C:\\elsewhere"),
                    block(32, racing + "\\more", token), block(32, racing, token + "\\..")] {
            try script(bad)
            count = try run()
            precondition(count == 0)
        }
        precondition(!fm.fileExists(atPath: backup.path))
        try script(correct + "\n" + block(64, racing, token) + "\n" + block(32, crysis, token))
        count = try run()
        let result = try String(contentsOf: reg, encoding: .utf8)
        let before = try String(contentsOf: backup, encoding: .utf8)
        precondition(count == 1 && before == original && result.hasPrefix(original))
        precondition(result.contains(#"[Software\\Wow6432Node\\EA Games\\Need for Speed(TM) Most Wanted]"#))
        precondition(result.contains(#""Install Dir"="C:\\steamapps\\common\\Racing""#))
        precondition(!result.contains(#"[Software\\EA Games"#) && !result.contains("ignored") && !result.contains("Crytek"))
        count = try run()
        precondition(count == 0)
        let custom = result.replacingOccurrences(of: "Racing", with: "Existing")
        try Data(custom.utf8).write(to: reg)
        count = try run()
        let preserved = try String(contentsOf: reg, encoding: .utf8)
        precondition(count == 0 && preserved == custom)
        try script(block(64, crysis, token + "\\"))
        count = try run(1282690)
        let single = try String(contentsOf: reg, encoding: .utf8)
        precondition(count == 1 && single.contains(#"[Software\\Crytek\\Crysis 3]"#))
        precondition(!single.contains(#"Wow6432Node\\Crytek"#))
        try script(block(64, crysis, token + "\\") + "\n" + block(32, crysis, token + "\\"))
        count = try run(1282690)
        let both = try String(contentsOf: reg, encoding: .utf8)
        precondition(count == 1 && both.contains(#"Wow6432Node\\Crytek\\Crysis 3"#))
        precondition(both.contains(#""Install Dir"="C:\\steamapps\\common\\Racing\\""#))
        count = try run(1282690)
        precondition(count == 0)

        // Existing sections avoid timestamp-dependent sizes. One byte over must skip both views.
        let first = #"[Software\\Crytek\\Crysis 3] 1"# + "\n"
        let second = #"[Software\\Wow6432Node\\Crytek\\Crysis 3] 1"# + "\n"
        let line = #""Install Dir"="C:\\steamapps\\common\\Racing\\""# + "\n"
        let header = original.replacingOccurrences(of: "keep", with: "保留")
        let input = Data((header + first + second).utf8)
        let expected = Data((header + first + line + second + line).utf8)
        try input.write(to: reg)
        try fm.removeItem(at: backup)
        count = try run(1282690, limit: expected.count - 1)
        let unchanged = try Data(contentsOf: reg)
        precondition(count == 0 && unchanged == input && !fm.fileExists(atPath: backup.path))
        count = try run(1282690, limit: expected.count)
        let updated = try Data(contentsOf: reg)
        let saved = try Data(contentsOf: backup)
        precondition(count == 2 && updated == expected && saved == input)

        // Steam installs both registry views and one EA locale file for the remaster.
        let hot = 1328660
        let product = "Need For Speed Hot Pursuit Remastered"
        let key = #"EA Games\"# + product
        let file = "Origin.OFR.50.0004030.dat"
        let loc = root.appendingPathComponent("__Installer/LOC")
        let source = loc.appendingPathComponent(file)
        let dest = drive.appendingPathComponent("ProgramData/Origin/LocalContent/" + product + "/" + file)
        let payload = Data("fixture".utf8)
        let src = #"%INSTALLDIR%\__Installer\LOC\"# + file
        let dst = #"%PROGRAMDATA%\Origin\LocalContent\"# + product + "\\" + file
        func installHPR(_ input: String, _ output: String, both: Bool = true) throws -> Int {
            let registry = block(32, key, token) + (both ? "\n" + block(64, key, token) : "")
            let text = """
            "InstallScript" {
                "Registry" { \(registry) }
                "Copy Files" { "LocFiles" {
                    "SrcFile1" "\(SteamInstallRegistry.quoted(input))"
                    "DstFile1" "\(SteamInstallRegistry.quoted(output))"
                } }
            }
            """
            try Data(text.utf8).write(to: vdf)
            return try run(hot)
        }
        try fm.createDirectory(at: loc, withIntermediateDirectories: true)
        try payload.write(to: source)
        count = try installHPR(src, dst)
        precondition(count == 0 && !fm.fileExists(atPath: dest.path))
        try Data([1]).write(to: root.appendingPathComponent("NFS11Remastered.exe"))
        count = try installHPR(src, dst, both: false)
        precondition(count == 1 && !fm.fileExists(atPath: dest.path))
        count = try installHPR(src, dst + ".other")
        let hprReg = try String(contentsOf: reg, encoding: .utf8)
        precondition(count == 1 && !fm.fileExists(atPath: dest.deletingLastPathComponent().path))
        precondition(hprReg.contains(#"[Software\\EA Games\\Need For Speed Hot Pursuit Remastered]"#))
        precondition(hprReg.contains(#"[Software\\Wow6432Node\\EA Games\\Need For Speed Hot Pursuit Remastered]"#))
        count = try installHPR(src + ".other", dst)
        precondition(count == 0 && !fm.fileExists(atPath: dest.path))
        let redirected = drive.appendingPathComponent("ProgramData")
        try fm.createSymbolicLink(at: redirected, withDestinationURL: prefix)
        count = try installHPR(src, dst)
        precondition(count == 0 && !fm.fileExists(atPath: dest.path))
        try fm.removeItem(at: redirected)
        try fm.removeItem(at: source)
        try fm.createSymbolicLink(at: source, withDestinationURL: backup)
        count = try installHPR(src, dst)
        precondition(count == 0 && !fm.fileExists(atPath: dest.path))
        try fm.removeItem(at: source)
        try payload.write(to: source)
        count = try installHPR(src, dst)
        let copied = try Data(contentsOf: dest)
        precondition(count == 0 && copied == payload)
        try Data("updated".utf8).write(to: source)
        count = try run(hot)
        let retained = try Data(contentsOf: dest)
        let retainedRegistry = try String(contentsOf: reg, encoding: .utf8)
        precondition(count == 0 && retained == payload && retainedRegistry == hprReg)

        try script(block(64, crysis, token + "\\"))
        try fm.removeItem(at: reg)
        try fm.createSymbolicLink(at: reg, withDestinationURL: backup)
        count = try run(1282690)
        precondition(count == 0)
    }

    static func checkEAWindow(under prefix: URL) throws {
        let fm = FileManager.default
        let folder = prefix.appendingPathComponent("drive_c/ProgramData/EA Desktop/Logs")
        let log = folder.appendingPathComponent("EADesktop.log")
        let channel = "[qrc:///webchannel/qwebchannel.js:1] [ERROR]: Could not connect with WebChannel\r\n"
        let page = "[qrc:/html/login_success.html:1] Uncaught TypeError: Cannot read properties of undefined (reading 'loginSuccess')\r\n"
        let pair = channel + page
        func append(_ text: String) throws {
            let file = try FileHandle(forWritingTo: log)
            defer { try? file.close() }
            try file.seekToEnd()
            try file.write(contentsOf: Data(text.utf8))
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        precondition(DeckEALoginWindow(prefix: prefix) == nil)
        try Data(pair.utf8).write(to: log)
        guard let window = DeckEALoginWindow(prefix: prefix) else { preconditionFailure() }
        precondition(!window.missedCallback())
        for fragment in [page, channel, "new activity\r\n" + page,
                         channel + page.replacingOccurrences(of: "loginSuccess", with: "anotherMethod"),
                         channel + page.replacingOccurrences(of: "login_success", with: "another_page"),
                         channel.replacingOccurrences(of: "Could not connect", with: "Connected") + page] {
            try append(fragment)
            precondition(!window.missedCallback())
        }
        try append(String(repeating: "x", count: 4096) + "\r\n" + String(pair.dropLast(1)))
        precondition(!window.missedCallback())
        try append("\r\n")
        precondition(window.missedCallback())
        try append("Service telemetry offline\r\n")
        precondition(window.missedCallback())
        try append("Activity resumed\r\n")
        precondition(!window.missedCallback())
        try append(pair)
        precondition(window.missedCallback())
        let second = folder.appendingPathComponent("link")
        try fm.linkItem(at: log, to: second)
        precondition(!window.missedCallback() && DeckEALoginWindow(prefix: prefix) == nil)
        try fm.removeItem(at: second)
        try fm.moveItem(at: log, to: second)
        try fm.createSymbolicLink(at: log, withDestinationURL: second)
        precondition(!window.missedCallback() && DeckEALoginWindow(prefix: prefix) == nil)
        try fm.removeItem(at: log)
        try fm.copyItem(at: second, to: log)
        precondition(!window.missedCallback())
        let other = folder.deletingLastPathComponent().appendingPathComponent("rotated")
        try fm.moveItem(at: folder, to: other)
        try fm.createSymbolicLink(at: folder, withDestinationURL: other)
        precondition(DeckEALoginWindow(prefix: prefix) == nil)
    }

    static func checkUpgrade(under root: URL, keep: Bool) throws {
        let fm = FileManager.default
        let docs = root.appendingPathComponent("Documents")
        let support = root.appendingPathComponent("Support")
        let prefix = docs.appendingPathComponent("wine")
        let drive = prefix.appendingPathComponent("drive_c")
        try fm.createDirectory(at: drive, withIntermediateDirectories: true)
        let batch = drive.appendingPathComponent("bcd-dock-installers.cmd")
        let result = drive.appendingPathComponent("bcd-dock-installers.result")
        let reg = prefix.appendingPathComponent("system.reg")
        let payload = Data("echo test\r\n".utf8)
        let hive = Data("WINE REGISTRY Version 2\n".utf8)
        try payload.write(to: batch)
        func prepare() throws -> BCDWineUpgrade.Report {
            if keep {
                return try BCDWineUpgrade.prepareForLaunch(documents: docs, applicationSupport: support,
                                                           keepInstallScript: true)
            }
            return try BCDWineUpgrade.prepareForLaunch(documents: docs, applicationSupport: support)
        }
        let fresh = try prepare()
        precondition(fresh.freshPrefix && fm.fileExists(atPath: batch.path))
        try hive.write(to: reg)
        try Data("end\n".utf8).write(to: result)
        let migrated = try prepare()
        precondition(!migrated.alreadyCurrent && migrated.cleanedTransients == (keep ? 1 : 2))
        precondition(!fm.fileExists(atPath: result.path))
        precondition(fm.fileExists(atPath: batch.path) == keep)
        if keep {
            let live = try Data(contentsOf: batch)
            precondition(live == payload)
        }
        let backup = prefix.appendingPathComponent(BCDWineUpgrade.backupRootName)
            .appendingPathComponent(migrated.backupName!).appendingPathComponent("system.reg")
        let saved = try Data(contentsOf: backup), current = try Data(contentsOf: reg)
        precondition(saved == hive && current == hive)
        let repeated = try prepare()
        precondition(repeated.alreadyCurrent && repeated.cleanedTransients == 0)
    }

    @MainActor static func checkRestart() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let due = now.addingTimeInterval(Double(DockInstallers.restartOfferDelay))
        DockInstallers.installsOnly = true
        precondition(!DockInstallers.restartDue(now: due))
        DockInstallers.finishedAt = now
        precondition(!DockInstallers.restartDue(now: due.addingTimeInterval(-0.01)))
        let lastSecond = DockInstallers.closingCountdown(now: due.addingTimeInterval(-0.01))
        precondition(lastSecond.filter(\.isNumber) == "1")
        precondition(DockInstallers.restartDue(now: due))
        let restart = DockInstallers.closingCountdown(now: due)
        precondition(restart.contains("GLaDiOS") && !restart.contains(where: \.isNumber))
        DockInstallers.installsOnly = false
        precondition(!DockInstallers.restartDue(now: due.addingTimeInterval(100)))
        DockInstallers.finishedAt = nil
    }

    @MainActor static func checkEAUpdate(_ programs: [SteamInstallProcess], drive: URL) throws {
        let fm = FileManager.default
        let root = drive.appendingPathComponent("Program Files/Electronic Arts/EA Desktop")
        let former = root.appendingPathComponent("13.827.2.6342/EA Desktop")
        let current = root.appendingPathComponent("13.847.2.7100-123456/EA Desktop")
        let download = root.appendingPathComponent("update.bin")
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        func t(_ offset: Double) -> Date { time.addingTimeInterval(offset) }
        func client(_ url: URL) throws {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            for file in ["EASteamLauncher.exe", "EADesktop.exe", "EABackgroundService.exe", "libcef.dll"] {
                try Data([1]).write(to: url.appendingPathComponent(file))
            }
        }
        func overwrite(_ url: URL, at offset: Double) throws {
            let handle = try FileHandle(forWritingTo: url)
            try handle.write(contentsOf: Data([2]))
            try handle.close()
            try fm.setAttributes([.modificationDate: t(offset)], ofItemAtPath: url.path)
        }
        func status(_ offset: Double, code: Int = 0) -> String? {
            let row = DockInstallScripts.results("begin 1\nstart 1 setup\nexit 1 \(code)\nend\n")
            return DockInstallers.pendingUpdate(row, drive: drive, now: t(offset))
        }
        func confirm(_ offset: Double, running: Bool = true) -> Bool {
            DockInstallers.canCloseForRestart(drive: drive, running: running, now: t(offset))
        }
        DockInstallers.sessionPrograms = programs
        DockInstallers.installsOnly = true
        defer {
            DockInstallers.installsOnly = false
            DockInstallers.sessionPrograms = []
            DockInstallers.runsEAAppInstaller = false
            DockInstallers.resetInstallProgress()
        }
        precondition(status(0) == nil && DockInstallers.restartDue(now: t(45)))
        precondition(confirm(45))
        DockInstallers.resetInstallProgress()
        DockInstallers.runsEAAppInstaller = true
        precondition(status(0, code: 1603) == nil && DockInstallers.restartDue(now: t(45)))
        precondition(confirm(45))
        DockInstallers.resetInstallProgress()
        precondition(status(0) != nil && DockInstallers.waitingForEA)
        try client(former)
        precondition(status(1) != nil)
        try Data(count: 2_100_000).write(to: download)
        precondition(status(45)?.contains("2 MB") == true && !DockInstallers.restartDue(now: t(45)))
        try Data(count: 3_500_000).write(to: download)
        precondition(status(99)?.contains("3 MB") == true)
        try client(current)
        try fm.removeItem(at: download)
        let preparing = status(142)
        precondition(preparing != nil && !DockInstallers.restartDue(now: t(142)))
        let stalled = status(322)
        precondition(stalled != nil && stalled != preparing && !DockInstallers.restartDue(now: t(322)))
        try fm.removeItem(at: former.deletingLastPathComponent())
        precondition(status(325) != nil && status(332) != nil)
        precondition(status(333) == nil && !DockInstallers.waitingForEA)
        precondition(!DockInstallers.restartDue(now: t(369)) && DockInstallers.restartDue(now: t(370)))
        // Late update, empty file, external symlink, then a working flat installation.
        let service = current.appendingPathComponent("EABackgroundService.exe")
        try Data().write(to: service)
        precondition(status(371) != nil && !DockInstallers.restartDue(now: t(390)))
        try fm.removeItem(at: service)
        try fm.createSymbolicLink(at: service, withDestinationURL: current.appendingPathComponent("libcef.dll"))
        precondition(status(398) != nil && !DockInstallers.restartDue(now: t(590)))
        try fm.removeItem(at: current.deletingLastPathComponent())
        let flat = root.appendingPathComponent("EA Desktop")
        try client(flat)
        precondition(status(600) != nil && status(608) == nil && DockInstallers.restartDue(now: t(645)))
        DockInstallers.resetInstallProgress()
        precondition(!DockInstallers.waitingForEA && !DockInstallers.restartDue(now: t(700)))

        // Same length, either a new modification time or a new file with the old time.
        let desktop = flat.appendingPathComponent("EADesktop.exe")
        for replace in [false, true] {
            DockInstallers.resetInstallProgress()
            try fm.setAttributes([.modificationDate: time], ofItemAtPath: desktop.path)
            precondition(status(0) != nil && status(8) == nil && status(43) == nil)
            if replace {
                try Data([3]).write(to: desktop, options: .atomic)
                try fm.setAttributes([.modificationDate: time], ofItemAtPath: desktop.path)
            } else {
                try overwrite(desktop, at: 44)
            }
            precondition(status(43.5) == nil) // Reuse the last probe for one second.
            precondition(status(44) != nil && DockInstallers.waitingForEA)
            precondition(status(45) != nil && !DockInstallers.restartDue(now: t(45)))
            precondition(status(51) != nil && status(52) == nil && DockInstallers.finishedAt == t(44))
            precondition(!DockInstallers.restartDue(now: t(88)) && DockInstallers.restartDue(now: t(89)))
        }

        // A confirmation inside the HUD's one-second cache window must observe a new write.
        for replace in [false, true] {
            DockInstallers.resetInstallProgress()
            try fm.setAttributes([.modificationDate: time], ofItemAtPath: desktop.path)
            precondition(status(0) != nil && status(8) == nil && status(45) == nil && status(46) == nil)
            precondition(DockInstallers.restartDue(now: t(46)) && confirm(46))
            DockInstallers.allSucceeded = true
            if replace {
                try Data([4]).write(to: desktop, options: .atomic)
                try fm.setAttributes([.modificationDate: time], ofItemAtPath: desktop.path)
            } else {
                try overwrite(desktop, at: 46.0625)
            }
            precondition(status(46.125) == nil)
            precondition(confirm(46.125, running: false) && DockInstallers.finishedAt != nil)
            precondition(!confirm(46.25))
            precondition(DockInstallers.waitingForEA && DockInstallers.finishedAt == nil && !DockInstallers.allSucceeded)
            precondition(status(46.25) != nil && status(54.25) == nil)
            precondition(!confirm(91) && confirm(91.25))
        }

        // A preallocated download can advance even when a larger package stays put.
        DockInstallers.resetInstallProgress()
        try Data(count: 1 << 20).write(to: download)
        try fm.setAttributes([.modificationDate: time], ofItemAtPath: download.path)
        try Data(count: 2_100_000).write(to: root.appendingPathComponent("other.bin"))
        let downloading = status(0)
        precondition(downloading?.contains("2 MB") == true)
        try overwrite(download, at: 179)
        precondition(status(179) == downloading && status(180) == downloading)
        precondition(status(358) == downloading && status(359) == stalled)
        precondition(!DockInstallers.restartDue(now: t(359)))
    }

    static func checkRecords(at prefix: URL) throws {
        let key = #"Software\Valve\Steam\Apps\42"#
        let runs: [SteamInstallRun] = [
            .init(name: "Web", hive: .machine, key: key, value: 2),
            .init(name: "Web", hive: .machine, key: key, value: 9),
            .init(name: "Web", hive: .user, key: key, value: 3),
            .init(name: "Web", hive: .user, key: key + "]Extra", value: 1),
            .init(name: #"名称"引号"#, hive: .machine, key: "软件", value: 1),
            .init(name: "Missing", hive: .machine, key: key, value: 1)
        ]
        let processes = runs.map { SteamInstallProcess(run: $0, executable: "test.exe", arguments: "") }
        let headers = SteamInstallScripts.keys(runs[0]).map { "[" + SteamInstallScripts.escape($0) + "]" }
        let machine = [
            headers[0].uppercased() + " 123", #""web"=dword:00000001"#,
            "[unrelated]", #""Missing"=dword:ffffffff"#,
            headers[0], #""Web"=dword:000000ff"#,
            headers[1], #""Web"=DWORD:00000002"#,
            "[软件]", #""名称\"引号"=dword:00000003"#
        ]
        let user = [headers[0], #""web"=dword:00000003"#, headers[0] + "Extra]", #""web"=dword:1"#]
        for eol in ["\n", "\r\n"] {
            let system = machine.joined(separator: eol)
            let current = user.joined(separator: eol)
            try Data(system.utf8).write(to: prefix.appendingPathComponent("system.reg"))
            try Data(current.utf8).write(to: prefix.appendingPathComponent("user.reg"))
            let snap = DeckInstallRecords(processes + processes, prefix: prefix)
            for run in runs {
                let original = run.hive == .machine ? system : current
                precondition(snap.value(run) == DockInstallScripts.recorded(run, in: original))
                precondition(snap.marked(run) == DockInstallScripts.marked(run, in: original))
            }
            try Data().write(to: prefix.appendingPathComponent("system.reg"))
            let next = DeckInstallRecords(processes, prefix: prefix)
            precondition(next.value(runs[0]) == nil)
            if eol == "\n" {
                precondition(snap.value(runs[0]) == 2 && !snap.marked(runs[1]))
                precondition(snap.marked(runs[2]) && snap.marked(runs[4]) && !snap.marked(runs[5]))
            }
        }
    }

    static func checkPursuitEnd() {
        let root = #"C:\Program Files\Electronic Arts\EA Desktop\"#
        let game = DockProcess(path: #"C:\Games\NFS11Remastered.exe"#, helper: false, running: false,
                               status: 0xc0000135, endedAgo: 25)
        let client = DockProcess(path: root + #"13.847.2.6362-123\EA Desktop\EASteamLauncher.exe"#,
                                 helper: false, running: false, endedAgo: 12)
        let service = DockProcess(path: root + #"EA Desktop\EABackgroundService.exe"#,
                                  helper: false, running: true)
        let base = DockProcessTable(processes: [game, client, service])
        func result(_ table: DockProcessTable, enabled: Bool = true, rendered: Bool = false,
                    closing: Bool = false, finished: Bool = true) -> DockProcessTable {
            DeckPartnerPlan.hotPursuitEnd(table, enabled: enabled, rendered: rendered, closing: closing) { finished }
        }
        var expected = base
        expected.processes[1].helper = true
        expected.processes[2].helper = true
        precondition(result(base) == expected && result(base, rendered: true, closing: true) == expected)
        precondition(result(base, rendered: true) == base && result(base, enabled: false) == base)
        precondition(result(base, finished: false) == base)
        // Quitting from the game's menu leaves both services up even
        // after EA has synchronised and both launchers have gone.
        var afterPlay = base
        afterPlay.processes[0].status = 0xc0000005
        afterPlay.processes.append(.init(path: root + #"EA Desktop\EADesktop.exe"#,
                                         helper: false, running: false, endedAgo: 9))
        afterPlay.processes.append(.init(path: root + #"EA Desktop\EALocalHostSvc.exe"#,
                                         helper: false, running: true))
        var ended = afterPlay
        for index in 1...4 { ended.processes[index].helper = true }
        precondition(result(afterPlay, rendered: true) == ended)
        precondition(result(afterPlay, rendered: true, finished: false) == afterPlay)
        for change: (inout DockProcessTable) -> Void in [
            { $0.processes[0].running = true }, { $0.processes[0].endedAgo = 12 },
            { $0.processes[3].running = true }, { $0.processes[3].endedAgo = 1 },
            { $0.processes[3].endedAgo = 27 }, { $0.processes[1].status = 1 },
            { $0.processes[3].crashReported = true }, { $0.processes[3].path = #"C:\Other\EADesktop.exe"# },
            { $0.untracked = 1 }, { $0.complete = false },
            { $0.processes[1].endedAgo = .infinity }
        ] {
            var active = afterPlay
            change(&active)
            precondition(result(active, rendered: true) == active)
        }
        for change: (inout DockProcessTable) -> Void in [
            { $0.untracked = 1 }, { $0.complete = false }, { $0.processes[0].running = true },
            { $0.processes[0].endedAgo = 0.3 }, { $0.processes[1].running = true },
            { $0.processes[0].path = "OtherGame.exe" }, { $0.processes[2].path = #"C:\Other\EABackgroundService.exe"# },
            { $0.processes[2].path = root + #"Other\EA Desktop\EABackgroundService.exe"# },
            { $0.processes.append(DockProcess(path: "EADesktop.exe", helper: true, running: true)) },
            { $0.processes.removeLast() }
        ] {
            var other = base
            change(&other)
            precondition(result(other) == other)
        }
        var extra = base
        extra.processes[1].crashReported = true
        extra.processes.append(.init(path: #"C:\Tools\Editor.exe"#, helper: false, running: true))
        let filtered = result(extra)
        precondition(!filtered.processes[1].helper && !filtered.processes[3].helper)
        precondition(filtered.processes[0] == game && filtered.processes[3].running)
    }

    static func main() throws {
        checkPursuitEnd()
        let requests = DeckLibraryRequest()
        for id in [4115450, 4150720] {
            requests.stage(app: id, ea: false)
            precondition(requests.take(app: id, existing: "mfplay,msmpeg2vdec") == "mfplay,msmpeg2vdec,tbs,msauddecmft")
            precondition(requests.take(app: id, existing: nil) == nil)
            requests.stage(app: id, ea: false)
            precondition(requests.take(app: 2358720, existing: nil) == nil)
            precondition(requests.take(app: id, existing: nil) == nil)
            requests.stage(app: id, ea: false)
            precondition(requests.take(app: id, existing: "off") == nil)
            requests.stage(app: id, ea: false)
            precondition(requests.take(app: id, existing: "sfc,sfc_os,tbs") == "sfc,sfc_os,tbs,msmpeg2vdec,msauddecmft")
            // Simulate the game overwriting the launcher's early DLL list.
            DeckLibraryRequest.current.stage(app: id, ea: false)
            setenv("MADEIRA_STEAM_HOST_APPID", String(id), 1)
            setenv("MADEIRA_OPTIN_DLLS", "msmpeg2vdec,mfplay", 1)
            precondition(ideckFinalizeGameLibraries() == 1)
            precondition(String(cString: getenv("MADEIRA_OPTIN_DLLS")) == "msmpeg2vdec,mfplay,tbs,msauddecmft")
            precondition(ideckFinalizeGameLibraries() == 0)
            unsetenv("MADEIRA_OPTIN_DLLS")
            unsetenv("MADEIRA_STEAM_HOST_APPID")
        }
        requests.stage(app: 42, ea: true)
        precondition(requests.take(app: 42, existing: "MSI.dll;dbgcore") == "MSI.dll;dbgcore,rstrtmgr")
        requests.stage(app: 42, ea: true)
        requests.stage(app: nil, ea: true)
        precondition(requests.take(app: 42, existing: nil) == nil)
        let pbz = "tbs,msmpeg2vdec,msauddecmft"
        precondition(DeckPartnerPlan.optionalLibraries(app: 4115450) == pbz)
        precondition(DeckPartnerPlan.optionalLibraries(app: 4150720) == pbz)
        precondition(DeckPartnerPlan.optionalLibraries(app: 1282690, ea: true) == "rstrtmgr,msi,mspatcha,odbccp32,sxs,dxva2")
        for id in [1262560, 1282690, 1328660] {
            requests.stage(app: id, ea: true)
            precondition(requests.take(app: id, existing: "DXVA2.DLL;MSI;dbgcore") ==
                         "DXVA2.DLL;MSI;dbgcore,rstrtmgr,mspatcha,odbccp32,sxs")
            precondition(requests.take(app: id, existing: nil) == nil)
        }
        precondition(DeckPartnerPlan.optionalLibraries(app: 1282690) == nil)
        precondition(DeckPartnerPlan.optionalLibraries(app: 0, ea: true) == nil)
        for (list, expected) in [("msi", "msi,rstrtmgr"), ("Msi.DLL;evr", "Msi.DLL;evr,rstrtmgr"),
                                 ("RstrtMgr.dll", "RstrtMgr.dll,msi"), ("dxva2", "dxva2,rstrtmgr,msi")] {
            let merged = DeckPartnerPlan.optionalLibraries(app: 42, ea: true, existing: list)
            precondition(merged == expected)
            precondition(DeckPartnerPlan.optionalLibraries(app: 42, ea: true, existing: merged) == nil)
        }
        for fixed in ["RstrtMgr.DLL msi", "0", "off", "", "bad/name"] {
            precondition(DeckPartnerPlan.optionalLibraries(app: 42, ea: true, existing: fixed) == nil)
        }
        for existing in ["dbgcore", "dbgcore; mfplay.dll", "d3dcompiler_47,evr", "DXVA2 mfplay"] {
            let merged = DeckPartnerPlan.optionalLibraries(app: 4115450, existing: existing)
            precondition(merged == existing + "," + pbz)
            precondition(DeckPartnerPlan.optionalLibraries(app: 4115450, existing: merged) == nil)
            precondition(DeckPartnerPlan.optionalLibraries(app: 2358720, existing: existing) == nil)
        }
        for existing in ["dbgcore;TBS.DLL", "tbs,evr", "EVR Tbs"] {
            precondition(DeckPartnerPlan.optionalLibraries(app: 4115450, existing: existing)
                         == existing + ",msmpeg2vdec,msauddecmft")
        }
        for fixed in [pbz, "MSAUDDECMFT.dll;Tbs.DLL MSMPEG2VDEC.dll", "", "  ", "no", "OFF", "none",
                      "False", "0", " ;, ", "override=other", "/invalid"] {
            precondition(DeckPartnerPlan.optionalLibraries(app: 4115450, existing: fixed) == nil)
        }
        for id in [0, 447040, 1282690, 1262560, 2358720] {
            precondition(DeckPartnerPlan.optionalLibraries(app: id) == nil)
        }
        func matches(_ entry: SteamLaunchOption) -> Bool {
            DeckPartnerPlan.usesEA([entry], app: 42)
        }
        let ea = "steam2ea://launchgame/42?platform=steam"
        precondition(matches(.init(executable: ea, index: 0)))
        precondition(matches(.init(executable: "LINK2EA://launchgame/42", index: 9, oslist: "windows")))
        precondition(!matches(.init(executable: ea, requiredDLC: "12")))
        precondition(!matches(.init(executable: ea, oslist: "macos")))
        precondition(!matches(.init(executable: ea, betaKey: "test")))
        precondition(!matches(.init(executable: ea, type: "editor")))
        precondition(!matches(.init(executable: "steam2ea://launchgame/420")))
        precondition(!matches(.init(executable: "https://example.org/?next=" + ea)))
        precondition(!matches(.init(executable: "bin\\Game.exe", index: 1)))
        precondition(!DeckPartnerPlan.usesEA(nil, app: 42))
        let mixed = [SteamLaunchOption(executable: "Game.exe", index: 0),
                     SteamLaunchOption(executable: ea, index: 9)]
        precondition(DeckPartnerPlan.usesEA(mixed, app: 42))
        precondition(!DeckPartnerPlan.usesEA(mixed, app: 42, selected: 0))
        precondition(!DeckPartnerPlan.usesEA(mixed, app: 42, selected: 1))
        precondition(DeckPartnerPlan.usesEA(mixed, app: 42, selected: 9))
        precondition(DeckPartnerPlan.usesEA([.init(executable: ea)], app: 42, selected: 0))
        precondition(!DeckPartnerPlan.usesEA([.init(executable: ea)] + mixed, app: 42, selected: 0))

        let dll = "env.MADEIRA_OPTIN_DLLS"
        func session(_ text: String, global: String? = nil) -> String? {
            DeckPartnerPlan.sessionSettings(app: 42, ea: true, active: text,
                global: global.map { [dll: $0] } ?? [:], inherited: "evr")
        }
        let profile = "# own\nfoo = bar\n\(dll) = dxva2\n\(dll) = dbgcore;msi"
        let merged = session(profile, global: "mfplay")!
        precondition(merged.hasPrefix(profile + "\n"))
        precondition(MadeiraConfig.parse(merged)[dll] == "dbgcore;msi,rstrtmgr")
        precondition(session(merged) == nil)
        precondition(MadeiraConfig.parse(session("", global: "dbgcore")!)[dll] == "dbgcore,rstrtmgr,msi")
        precondition(MadeiraConfig.parse(session("")!)[dll] == "evr,rstrtmgr,msi")
        precondition(session("\(dll) = off") == nil && session("", global: "0") == nil)
        precondition(session("\(dll) = ", global: "dxva2") == nil)

        let layout = ["env.MADEIRA_SC_PA_POOLS = 2", "env.MADEIRA_EA_CEF = 1",
                      "env.MADEIRA_ALIAS_RELEASE = 1"]
        func settings(_ id: Int = 1282690, ea: Bool = true, active: String = "",
                      global: [String: String] = [:], tuned: Set<String> = [], batch: Bool = false,
                      renderer: String? = nil, environment: Set<String> = []) -> [String: String] {
            let copy = DeckPartnerPlan.sessionSettings(app: id, ea: ea, active: active, global: global,
                                                       inherited: nil, launcher: layout, tuned: tuned, installing: batch,
                                                       eaRenderer: renderer, hasEnvironment: environment.contains)
            if let copy {
                precondition(copy.hasPrefix(active))
                precondition(DeckPartnerPlan.sessionSettings(app: id, ea: ea, active: copy,
                    global: global, inherited: nil, launcher: layout, tuned: tuned, installing: batch,
                    eaRenderer: renderer, hasEnvironment: environment.contains) == nil)
            }
            return MadeiraConfig.parse(copy ?? active)
        }
        let live = settings(active: "pool-split = 0\n\(dll) = DXVA2.DLL")
        precondition(live["env.MADEIRA_EA_CEF"] == "1" && live["env.MADEIRA_SC_PA_POOLS"] == "2")
        precondition(live["pool-split"] == "0" && live["env.MADEIRA_X64_IMAGE_NOCOPY"] == "1")
        precondition(live["pool-low"] == nil && live["pool-page-fit"] == nil)
        precondition(settings(active: "pool = 512")["pool-low"] == nil)
        precondition(settings(active: "pool-low = 0")["pool-low"] == "0")
        precondition(settings(global: ["pool-page-fit": "0"])["pool-low"] == nil)
        precondition(settings(global: ["exe-window-mb": "256"])["pool-page-fit"] == nil)
        precondition(live[dll] == "DXVA2.DLL,rstrtmgr,msi,mspatcha,odbccp32,sxs")
        precondition(settings(global: ["env.MADEIRA_EA_CEF": "0"]).count == 1)
        precondition(settings(active: "oversize-reserve = 1")["env.MADEIRA_SC_PA_POOLS"] == nil)
        let reserve = "oversize-reserve", minimum = "oversize-reserve-min-mb"
        let generated: Set<String> = [reserve, minimum]
        let browser = "env.MADEIRA_EA_CEF", pools = "env.MADEIRA_EA_BROWSER_POOLS"
        let reaper = "env.MADEIRA_THREAD_REAP_CHECKED"
        let separate = settings(renderer: "separate")
        let expected = settings().merging([browser: "0", pools: "1", reaper: "1"]) { _, new in new }
        precondition(separate == expected && settings()[pools] == nil)
        let wanted = 1262560
        let options = [SteamLaunchOption(executable: "steam2ea://launchgame/1262560?platform=steam", index: 0)]
        precondition(DeckPartnerPlan.usesEA(options, app: wanted, selected: 0))
        precondition(!DeckPartnerPlan.usesEA(options, app: 1282690, selected: 0))
        precondition(!DeckPartnerPlan.usesEA(options, app: wanted, selected: 1))
        let arena = "env.MADEIRA_FEX_ARENA_REAP"
        let stack = "env.MADEIRA_FEX_CALLRET_RESERVE_KB"
        let window = "env.MADEIRA_NFS13_WINDOW"
        let race = [arena: "1", stack: "64", window: "1"]
        let hpr = 1328660
        let remaster = SteamLaunchOption(executable: "steam2ea://launchgame/1328660?platform=steam&theme=NFSHP", index: 2)
        precondition(DeckPartnerPlan.usesEA([remaster], app: hpr, selected: 2))
        precondition(!DeckPartnerPlan.usesEA([remaster], app: hpr, selected: 0))
        precondition(!DeckPartnerPlan.usesEA(options, app: hpr))
        let foreground = "env.MADEIRA_POOL_CODE_FOREGROUND"
        let block = "env.MADEIRA_SPAWN_BLOCK"
        let overrides = "env.WINEDLLOVERRIDES"
        let wow = "env.MADEIRA_WOW_MIN_FREE_GB"
        let skip = "env.MADEIRA_FEX_SECTION_SKIP"
        let pursuit = [
            arena: "1", stack: "64", foreground: "1", block: #"\EA Desktop\VC\vc_redist-"#,
            overrides: "igo64=", wow: "2", skip: "1", "vulkan": "moltenvk",
            "env.MADEIRA_POOL_LOW_IMAGES": "1", "env.MADEIRA_POOL_RECYCLE_IMAGES": "1",
            "pool-low-margin": "32", "pool-above-window": "1", "pool-split-retry": "1"
        ]
        precondition(settings(hpr) == settings().merging(pursuit) { _, _ in fatalError() })
        precondition(settings(hpr)[window] == nil && settings(hpr, renderer: "separate") == separate)
        precondition(settings(hpr, ea: false).isEmpty)
        precondition(settings(hpr, batch: true) == [dll: "rstrtmgr,msi,mspatcha,odbccp32,sxs,dxva2"])
        for key in [overrides, wow, skip] {
            let name = String(key.dropFirst("env.".count))
            precondition(settings(hpr, environment: [name])[key] == nil)
            precondition(settings(hpr, active: "pool = 768")[key] == pursuit[key])
            precondition(settings(wanted)[key] == nil && settings()[key] == nil)
        }
        let userOverrides = "version=n,b;igo64=n"
        let own = settings(hpr, active: overrides + " = " + userOverrides)
        precondition(own[overrides] == userOverrides && own[skip] == "1")
        precondition(settings(hpr, global: [overrides: userOverrides])[overrides] == nil)
        precondition(settings(hpr, active: wow + " = 8")[wow] == "8")
        precondition(settings(hpr, active: "vulkan = off")["vulkan"] == "off")
        precondition(settings(hpr, active: "vulkan = kosmickrisp")["vulkan"] == "kosmickrisp")
        precondition(settings(hpr, environment: ["MADEIRA_VULKAN_LIBRARY"])["vulkan"] == nil)
        precondition(settings(hpr, active: "env.MADEIRA_VULKAN_LIBRARY = custom")["vulkan"] == nil)
        for key in pursuit.keys {
            precondition(settings(hpr, active: "\(key) = 0")[key] == "0")
            precondition(settings(hpr, global: [key: "0"])[key] == nil)
            precondition(settings(hpr, active: "\(browser) = 0")[key] == nil)
        }
        for key in ["pool", "pool-split", "pool-low", "exe-window-mb", "env.MADEIRA_NO_EXE_WINDOW"] {
            precondition(settings(hpr, active: "\(key) = 0")["pool-above-window"] == nil)
        }
        for key in ["env.MADEIRA_POOL_CARVE_MERGE", "env.MADEIRA_POOL_CODE_KEEP_BIG"] {
            precondition(settings(hpr, global: [key: "1"])[foreground] == nil)
        }
        precondition(settings(hpr, active: "pool-split-retry = 0")["pool-above-window"] == "1")
        precondition(settings(hpr, active: "env.MADEIRA_FEX_CALLRET_ELIDE = 0")[stack] == nil)
        precondition(settings(hpr, active: "env.MADEIRA_FEX_ARENA = 0")[arena] == nil)
        precondition(settings(hpr, active: "\(block) = Custom.exe")[block] == "Custom.exe")
        precondition(settings(wanted) == settings().merging(race) { _, _ in fatalError() })
        precondition(settings(wanted, renderer: "separate") == separate)
        for key in race.keys {
            precondition(settings(wanted, active: "\(key) = 0")[key] == "0")
            precondition(settings(wanted, global: [key: "0"])[key] == nil)
            precondition(settings(wanted, active: "\(browser) = 0")[key] == nil)
            precondition(settings(wanted, batch: true)[key] == nil)
            precondition(settings(1282690)[key] == nil)
        }
        precondition(settings(wanted, global: ["env.MADEIRA_FEX_ARENA": "0"])[arena] == nil)
        precondition(settings(wanted, active: "env.MADEIRA_FEX_CALLRET_ELIDE = 0")[stack] == nil)
        precondition(settings(wanted, ea: false, renderer: "separate").isEmpty)
        precondition(settings(wanted, batch: true, renderer: "separate") == [dll: "rstrtmgr,msi,mspatcha,odbccp32,sxs,dxva2"])
        precondition(settings(wanted, active: "\(dll) = sxs;DXVA2.dll")[dll] == "sxs;DXVA2.dll,rstrtmgr,msi,mspatcha,odbccp32")
        precondition(settings(wanted, active: "\(browser) = 0", renderer: "separate")[pools] == nil)
        precondition(settings(1262580, renderer: "separate") == [dll: "rstrtmgr,msi"])
        precondition(settings(renderer: "separate ") == settings())
        precondition(settings(42, renderer: "separate") == settings(42))
        precondition(settings(447040, ea: false, renderer: "separate") == settings(447040, ea: false))
        precondition(settings(ea: false, renderer: "separate").isEmpty)
        precondition(settings(batch: true, renderer: "separate") == settings(batch: true))
        for key in [browser, pools, reaper, browser + "_FLAGS", browser + "_CMDLINE",
                    "env.MADEIRA_CHILD_ARGS", "env.MADEIRA_CEF_POOL_IMAGES", reserve] {
            let own = key + " = 0"
            precondition(settings(active: own, renderer: "separate") == settings(active: own))
            precondition(settings(global: [key: "1"], renderer: "separate") == settings(global: [key: "1"]))
        }
        let retry = "# retained by auto-tune\n\(reserve) = 1\n\(minimum) = 65000\npool-split = 1\n"
        let resolved = settings(active: retry, tuned: generated)
        let resolvedSeparate = settings(active: retry, tuned: generated, renderer: "separate")
        precondition(resolvedSeparate == resolved.merging([browser: "0", pools: "1", reaper: "1"]) { _, new in new })
        precondition(settings(active: retry, renderer: "separate")[pools] == nil)
        precondition(resolved[reserve] == "0" && resolved["env.MADEIRA_SC_PA_POOLS"] == "2")
        precondition(resolved["env.MADEIRA_EA_CEF"] == "1" && resolved["pool-split"] == "1")
        precondition(resolved["pool-low"] == "1" && resolved["pool-page-fit"] == "1")
        // The retry writes the margin alone. On a 182 MiB run the 128 MiB
        // default leaves 54 MiB, below C's 64 MiB minimum. Preserve the
        // automatic 112 MiB retry without opting in a manual pool layout.
        let margin = "pool-low-margin"
        let lowRetry = "\(margin) = 112\n"
        // A cold launch after the 8 GB memory retry and the pool retry
        // replays all the retained lines together. Keep the swap policy
        // owned by auto-tune and add the window fix only to the game copy.
        let retained = """
        env.MADEIRA_X64_IMAGE_NOCOPY = 1
        pool-low-margin = 112
        swap-mb = 3072
        swap-mode = 2
        swap-min-mb = 1
        pool-split = 1
        """
        let kept = MadeiraConfig.parse(retained)
        let resumed = settings(wanted, active: retained, tuned: Set(kept.keys))
        precondition(resumed == settings(wanted).merging(kept) { _, saved in saved })
        precondition(resumed["pool-low"] == "1" && resumed["pool-page-fit"] == "1")
        precondition(race.allSatisfy { resumed[$0.key] == $0.value })
        let manualSwap = settings(wanted, active: lowRetry + "swap-mb = 0", tuned: [margin])
        precondition(manualSwap["swap-mb"] == "0" && manualSwap["swap-mode"] == nil)
        precondition(manualSwap["swap-min-mb"] == nil && manualSwap[window] == "1")
        precondition(settings(wanted, ea: false, active: retained, tuned: Set(kept.keys)) == kept)
        for id in [wanted, 1282690] {
            let low = settings(id, active: lowRetry, tuned: [margin])
            precondition(low[margin] == "112" && low["pool-low"] == "1" && low["pool-page-fit"] == "1")
            let both = settings(id, active: retry + lowRetry, tuned: generated.union([margin]))
            precondition(both[reserve] == "0" && both["pool-low"] == "1" && both[margin] == "112")
            for manual in [
                settings(id, active: lowRetry), settings(id, global: [margin: "112"], tuned: [margin]),
                settings(id, active: lowRetry, global: [margin: "96"], tuned: [margin]),
                settings(id, active: "\(margin) = 96", tuned: [margin]),
                settings(id, active: lowRetry + "pool-split = 0", tuned: [margin]),
                settings(id, active: lowRetry + "pool = 512", tuned: [margin]),
                settings(id, active: lowRetry, global: ["exe-window-mb": "256"], tuned: [margin]),
                settings(id, active: lowRetry, tuned: [margin], batch: true),
                settings(id, ea: false, active: lowRetry, tuned: [margin])
            ] {
                precondition(manual["pool-low"] == nil && manual["pool-page-fit"] == nil)
            }
            let off = settings(id, active: lowRetry + "pool-low = 0", tuned: [margin])
            precondition(off["pool-low"] == "0" && off["pool-page-fit"] == nil)
        }
        precondition(settings(42, active: lowRetry, tuned: [margin])["pool-low"] == nil)
        for unchanged in [
            settings(active: retry), settings(active: retry, tuned: [minimum]),
            settings(active: retry, tuned: [reserve]), settings(active: retry, tuned: generated, batch: true),
            settings(42, active: retry, tuned: generated), settings(ea: false, active: retry, tuned: generated),
            settings(active: retry, global: [reserve: "1"], tuned: generated),
            settings(active: retry, global: ["env.MADEIRA_EA_CEF": "0"], tuned: generated),
            settings(active: retry + "oversize-reserve-mb = 1024", tuned: generated),
            settings(active: retry + minimum + " = 32768", tuned: generated)
        ] {
            precondition(unchanged[reserve] == "1" && unchanged["env.MADEIRA_SC_PA_POOLS"] == nil)
        }
        precondition(settings(batch: true).count == 1)
        precondition(settings(42) == [dll: "rstrtmgr,msi"])
        let hot = "env.MADEIRA_SMC_HOT_PAGE"
        precondition(settings(447040, ea: false) == [hot: "64"])
        precondition(settings(447040, ea: false, active: hot + " = 0") == [hot: "0"])
        precondition(settings(447040, ea: false, global: [hot: "120"]).isEmpty)
        precondition(settings(447040, ea: false, global: ["env.FEX_SMCCHECKS": "full"]).isEmpty)
        precondition(settings(447040, ea: false, batch: true).isEmpty)
        precondition(settings(582160, ea: false).isEmpty)
        precondition(settings(ea: false).isEmpty)

        let fm = FileManager.default
        let prefix = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: prefix) }
        try checkUpgrade(under: prefix.appendingPathComponent("prepared"), keep: true)
        try checkUpgrade(under: prefix.appendingPathComponent("local"), keep: false)
        try checkEAWindow(under: prefix.appendingPathComponent("ea-window"))
        try checkEAPaths(under: prefix.appendingPathComponent("ea-paths"))
        checkRestart()
        let drive = prefix.appendingPathComponent("drive_c")
        let home = drive.appendingPathComponent("steamapps/common/Test")
        let exe = home.appendingPathComponent("Setup/EAappInstaller.exe")
        let script = home.appendingPathComponent("installScript.vdf")
        let game = DockGame(id: 42, name: "Test", installDir: "Test", library: "steamapps",
                            installed: true, customExecutables: false)
        try fm.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        func needsWeb(skip: Set<String> = []) -> Bool {
            DeckPartnerPlan.needsWeb(game, drive: drive, prefix: prefix, skip: skip)
        }
        precondition(!needsWeb())
        let test = #"""
        "InstallScript" {
          "Run Process" {
            "EADesktopSetup" { "process 1" "%INSTALLDIR%\\Setup\\EAappInstaller.exe" }
          }
        }
        """#
        try Data(test.utf8).write(to: script)
        precondition(!needsWeb(), "a missing installer is not a missing web component")
        try Data([1]).write(to: exe)
        precondition(needsWeb())
        precondition(!needsWeb(skip: ["eadesktopsetup"]))
        let found = DockInstallers.found(game, drive: drive).processes
        precondition(found.count == 1)
        try checkEAUpdate(found, drive: drive)
        precondition(DockInstallScripts.launcherSessionEnv(found)["MADEIRA_DOCK_GAME_SCM"] == "1")
        precondition(!fm.fileExists(atPath: prefix.appendingPathComponent(DockInstallLedger.fileName).path))
        var ledger = DockInstallLedger()
        ledger.runNext["42"] = false
        try ledger.save(prefix: prefix)
        precondition(!needsWeb())
        ledger.setRequest(42, .record)
        ledger.runNext["42"] = true
        try ledger.save(prefix: prefix)
        precondition(!needsWeb())
        ledger.setRequest(42, nil)
        try ledger.save(prefix: prefix)
        let reg = SteamInstallScripts.mark([found[0].run], in: "WINE REGISTRY Version 2\n", now: 100)
        try Data(reg.text.utf8).write(to: prefix.appendingPathComponent("system.reg"))
        precondition(!needsWeb())
        ledger.setRequest(42, .reset)
        try ledger.save(prefix: prefix)
        precondition(needsWeb())
        precondition(DockInstallLedger.load(prefix: prefix) == ledger, "checking must not consume reset")

        let ubi = test.replacingOccurrences(of: "EAappInstaller", with: "UbisoftConnectInstaller")
        try Data(ubi.utf8).write(to: script)
        precondition(!needsWeb())
        let jobs = DockInstallers.found(game, drive: drive).processes
        let env = DockInstallScripts.launcherSessionEnv(jobs)
        precondition(env["MADEIRA_APC_BUSY_QUEUE"] == "1" && env["MADEIRA_DOCK_GAME_SCM"] == nil)
        precondition(DockInstallScripts.installsPresentLauncher(jobs[0].executable) { $0.hasSuffix("\\upc.exe") })
        try checkRecords(at: prefix)
        print("PASS Steam partner launch, web component, install choices and shared launcher")
    }
}
