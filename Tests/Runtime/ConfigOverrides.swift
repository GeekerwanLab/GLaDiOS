// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

// Keep the host test isolated from application logging.
struct LogStore {
    static let shared = LogStore()
    func log(_: String) {}
}

@main enum ConfigOverrides {
    @MainActor static func main() throws {
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
        let docs = home.appendingPathComponent("Documents", isDirectory: true)
        guard let file = MadeiraConfig.url, file.path == docs.appendingPathComponent("bcd.cfg").path,
              !FileManager.default.fileExists(atPath: docs.path) else {
            print("Refusing to test without a fresh temporary Documents directory")
            exit(1)
        }
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: false)
        var failures = 0
        func check(_ ok: Bool, _ message: String) {
            if !ok {
                print("FAIL \(message)")
                failures += 1
            }
        }

        let key = BCDSchedHints.key
        let comment = Data([0x23, 0x20, 0xff])
        for prefix in [Data(), Data([0xef, 0xbb, 0xbf])] {
            let encoding = prefix.isEmpty ? "plain" : "BOM"
            try (prefix + Data("\(key) = ".utf8)).write(to: file)
            check(MadeiraConfig.get(key) == "", "read empty value (\(encoding))")
            check(MadeiraConfig.set(key, nil), "remove only key")
            check(try Data(contentsOf: file) == prefix, "clear only key (\(encoding))")

            let original = prefix + Data("\(key) = watch\r\n".utf8) + comment + Data("\r\npool = 768\r\n\(key) = 1".utf8)
            let kept = prefix + comment + Data("\npool = 768\n".utf8)
            for value: String? in [nil, "", "log"] {
                let test = "\(encoding) \(String(describing: value))"
                try original.write(to: file)
                check(MadeiraConfig.get(key) == "1", "last assignment must win")
                check(MadeiraConfig.set(key, value), "write \(key)")
                check(MadeiraConfig.get(key) == value, "read back \(test)")
                let expected = kept + Data((value.map { "\(key) = \($0)\n" } ?? "").utf8)
                check(try Data(contentsOf: file) == expected, "preserve comment and remove duplicates (\(test))")
            }
        }

        try Data("pool = 768\n\(key) = log\n".utf8).write(to: file)
        let page = BCDMemoryLive()
        check(page.schedHints == "watch" && page.value(.pool) == "768", "initial settings")
        check(MadeiraConfig.set(key, "yes") && MadeiraConfig.set("pool", "512"), "edit overrides")
        page.refresh()
        check(page.schedHints == "1" && page.value(.pool) == "512", "refresh after editing")
        check(MadeiraConfig.set(key, nil), "restore default")
        page.refresh()
        check(page.schedHints.isEmpty, "refresh after removal")

        page.setSchedHints("watch")
        check(page.schedHints == "watch" && MadeiraConfig.get(key) == "watch", "write from the memory page")
        // A directory at the config path forces a write failure even when running as root.
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        page.setSchedHints("1")
        check(page.schedHints == "watch", "failed write must keep the displayed value")
        if failures != 0 { exit(1) }
        print("PASS settings overrides and refresh")
    }
}
