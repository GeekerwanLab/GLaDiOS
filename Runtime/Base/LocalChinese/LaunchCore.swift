// SPDX-License-Identifier: GPL-3.0-only
// Local changes, 2026-12-17. Only the formats in BCD 0.1.1023 are supported.
import Foundation

enum LaunchCore {
    struct Marker: Decodable {
        let startedAt: Double
        let logInode: UInt64
        let background: Bool
        func current(logNumber: UInt64, boot: Double, now: Double) -> Bool {
            !background && logInode != 0 && logInode == logNumber &&
                startedAt >= boot - 1 && startedAt <= now && now - startedAt < 1800
        }
    }

    struct Plan: Decodable {
        struct Run: Decodable {
            let name: String
            let hive: String
            let key: String
        }
        let sessionApp: Int
        let session: [Run]
        let runNext: [String: Bool]
        let skipWhy: [String: String]?
        let requests: [String: String]?
        let offeredAgain: [String]?
        var id: String { String(sessionApp) }
        var active: Bool {
            sessionApp > 0 && !session.isEmpty && requests?[id] == nil &&
            skipWhy?[id] == "install-start" && runNext[id] == false
        }
        var onlyDX: Bool {
            guard active, session.count == 1, let run = session.first else { return false }
            return run.name.lowercased() == "dxsetup" && run.hive == "machine" &&
                run.key.lowercased() == #"software\valve\steam\apps\commonredist\directx\jun2010"#
        }
    }
    enum Notice: Equatable {
        case waitingForBatch, waitingForServices, offerDX, retryAlreadyOff
    }

    // This code does not infer installer success, or stop any process, based on a timeout.
    // nil result means *confirmed absent*. Inaccessible / malformed files fail closed.
    static func check(plan: Plan, script: String, result: String?, log: String, seconds: Int) -> Notice? {
        guard seconds >= 20, plan.active else { return nil }
        let lines = script.lowercased().split(whereSeparator: { $0.isNewline }).map(String.init)
        let target = #""c:\bcd-dock-installers.result""#
        guard lines.first == "@echo off",
              lines.contains("echo begin \(plan.session.count) >" + target),
              lines.last == "echo end >>" + target else { return nil }
        let prefix = "[dock-installers] app=\(plan.id) "
        let logLines = log.lowercased().split(whereSeparator: { $0.isNewline })
        guard let lastSummary = logLines.lastIndex(where: { $0.contains("[dock-installers] app=") && $0.contains("installs-only=") }),
              logLines[lastSummary].contains(prefix), logLines[lastSummary].split(whereSeparator: { $0.isWhitespace }).contains("installs-only=1"),
              logLines[lastSummary].contains(" pending=\(plan.session.count) ") else { return nil }
        let current = logLines.suffix(from: lastSummary)
        guard !current.contains(where: { $0.contains("[dock-installers] running ") || $0.contains(" status=pending") ||
            $0.contains("[dock-installers] start ") || $0.contains("[dock-installers] end ") ||
            $0.contains("[dock-report] session-authenticated") || $0.contains("[dock-installers] exit ") }) else { return nil }
        if let result {
            let records = result.split(whereSeparator: { $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }
            guard seconds >= 90, records == ["begin \(plan.session.count)"] else { return nil }
            return .waitingForServices
        }
        let fallback: Notice? = seconds >= 90 ? .waitingForBatch : nil
        // Only consider the block of programs belonging to this summary.
        let prior = logLines[..<lastSummary].lastIndex { $0.contains("[dock-installers] app=") && $0.contains("installs-only=") }
        let scope = logLines[(prior.map { $0 + 1 } ?? 0)..<lastSummary]
        let calls = lines.filter { $0.hasPrefix("call ") }
        let pending = scope.filter { $0.contains("[dock-installers] app=") && $0.contains(" status=pending") }
        let spawns = current.indices.filter { current[$0].contains("[phase] spawn:") }
        guard plan.onlyDX, current[lastSummary].contains(" programs=1 "),
              lines.count == 9 || lines.count == 10,
              lines[lines.count - 5] == "echo [dock-installers] running 1/1 dxsetup",
              lines[lines.count - 2] == "echo exit 1 %errorlevel% >>" + target,
              lines.filter({ $0.hasPrefix("echo start ") }) == ["echo start 1 dxsetup >>" + target],
              calls.count == 1, let call = calls.first, call.hasPrefix("call \"c:\\"),
              call == lines[lines.count - 3], call.filter({ $0 == "\"" }).count == 2,
              let file = call.dropFirst(6).split(separator: "\"", maxSplits: 1).first,
              file.hasSuffix(#"\dxsetup.exe"#),
              pending.count == 1,
              pending.contains(where: { ($0 + " ").contains(prefix + "program=dxsetup file=dxsetup.exe status=pending ") }),
              let cmd = spawns.last,
              spawns.filter({ current[$0].contains(#"\cmd.exe""#) }).count == 1,
              let phase = current[cmd].range(of: "[phase] spawn:"),
              current[cmd][phase.upperBound...].replacingOccurrences(of: "\\\\", with: "\\").hasPrefix(#"l"c:\windows\system32\cmd.exe""#),
              !spawns.contains(where: { current[$0].contains("dxsetup.exe") }),
              let exit = current.suffix(from: cmd).first(where: { $0.contains("exit_process: raw_status=") }),
              (exit + " ").contains("exit_process: raw_status=0x1 unix_code=1 ") else { return fallback }
        return plan.offeredAgain?.contains(plan.id) == true ? .retryAlreadyOff : .offerDX
    }

    // Equivalent to setRunsNext(appID, false) for a lone June 2010 DXSETUP.
    // Re-read after consent and keep unknown fields, other apps and pending registry work intact.
    static func picked(_ original: Data, app: Int) -> Data? {
        guard let plan = try? JSONDecoder().decode(Plan.self, from: original),
              plan.sessionApp == app, plan.onlyDX, plan.offeredAgain?.contains(plan.id) != true,
              var json = (try? JSONSerialization.jsonObject(with: original)) as? [String: Any],
              var why = plan.skipWhy else { return nil }
        // runNext[id] is already false. Mark this as a user choice, so settleChoice respects it.
        why[plan.id] = "picked"
        json["skipWhy"] = why
        return try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }
}
