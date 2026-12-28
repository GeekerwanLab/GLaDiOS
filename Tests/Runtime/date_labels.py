# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""macOS: python3 -B Tests/Runtime/date_labels.py <restored-source-root>."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
kit = (root / "App/Views/DeckKit.swift").read_text()
store = (Path(sys.argv[1]) / "app/Madeira/BCDStore.swift").read_text()
source = store[:store.index("import Foundation")] + "import Foundation\nenum BCDFormat {\n"
source += store[store.index("    // dates-begin"):store.index("    // dates-end")]
source += "}\nenum DeckInk {}\n" + kit[kit.index("extension DeckInk {"):kit.index("extension BCDGame {")]
source += r'''
func check(_ actual: String, _ expected: String) {
    if actual != expected {
        print("\(TimeZone.current) expected \(expected), got \(actual)")
        exit(1)
    }
}

let day = 86400.0
let start = Date(timeIntervalSince1970: 1709164800)
// Library and undo journals use the default Codable date representation.
// Even a finite JSON number can be outside the calendar's supported range.
let decoded = try JSONDecoder().decode([Date].self, from: Data("[-1e14,1e14]".utf8))

// Leap day, New Year, Pacific spring gap and fall overlap, including the
// last fraction of a second that BCD's millisecond timestamps would round up.
let boundaries = [1709164800.0, 1709251200, 1735689600, 1710064800, 1730624400]
let instants = boundaries.flatMap { [$0 - 0.0004, $0] } + (0..<24).map { 1709165220 + 3600 * Double($0) }
    + [0, 1709165227, 1709165259.9996, 1725325447]
let gregorian = Calendar(identifier: .gregorian)

func checkSince(english: Bool) {
    let region = Locale(identifier: english ? "en_US" : "zh_CN")
    let fullDate = Date.FormatStyle(locale: region, calendar: gregorian).year().month().day()
    for (delta, zh, en) in [(-1.0, "刚刚", "Just now"), (59, "刚刚", "Just now"),
                            (60, "1 分钟前", "1 min ago"), (3600, "1 小时前", "1 hr ago"),
                            (day, "1 天前", "1 d ago"), (30 * day - 0.01, "29 天前", "29 d ago")] {
        check(DeckInk.since(start, now: start.addingTimeInterval(delta)), english ? en : zh)
    }
    for seconds in instants {
        let date = Date(timeIntervalSince1970: seconds)
        check(DeckInk.since(date, now: date.addingTimeInterval(30 * day)), date.formatted(fullDate))
    }
}

// Only the host oracle uses date formatters. Backup and completion labels
// have different padding for single-digit hours in the 24-hour clock.
func checkDates(_ labels: DeckDateLabels, against locale: Locale) {
    let record = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, calendar: gregorian)
    let panel = Date.FormatStyle(date: .numeric, time: .shortened, locale: locale, calendar: gregorian)
    let report = Date.FormatStyle(date: .numeric, time: .standard, locale: locale, calendar: gregorian)
    let clock = DateFormatter()
    clock.locale = locale
    clock.timeStyle = .short
    for seconds in instants {
        let date = Date(timeIntervalSince1970: seconds)
        check(labels.record(date), date.formatted(record))
        check(labels.tune(date, seconds: false), date.formatted(panel))
        check(labels.tune(date, seconds: true), date.formatted(report))
        // The reference formatter rounds fractional milliseconds, unlike SwiftUI's time label.
        let whole = Date(timeIntervalSince1970: seconds.rounded(.down))
        check(labels.finished(date, in: .current), clock.string(from: whole))
    }
    let invalidSeconds = [Double.nan, .infinity, -.infinity, 1e14, -1e14, 1e13, -1e13]
    for invalid in decoded + invalidSeconds.map(Date.init(timeIntervalSince1970:)) {
        check(DeckInk.since(invalid, now: start), "—")
        check(DeckInk.since(start, now: invalid), "—")
        check(labels.record(invalid), "—")
        check(labels.record(invalid, includeTime: false), "—")
        check(labels.finished(invalid, in: .current), "—")
        check(labels.tune(invalid, seconds: false), "—")
        check(labels.tune(invalid, seconds: true), "—")
    }
    // An offset must neither rescue an invalid timestamp nor expose civil's midnight fallback.
    let east = TimeZone(secondsFromGMT: 3600)!
    check(labels.finished(Date(timeIntervalSince1970: -1e13), in: east), "—")
    check(labels.finished(Date(timeIntervalSince1970: 1e13 - 1), in: east), "—")
    clock.timeZone = .gmt
    check(labels.finished(start, in: .gmt), clock.string(from: start))
}

let ids = ["zh_CN", "zh-Hans-US", "zh-CN-u-hc-h12", "zh-Hans-US-u-hc-h23",
           "zh_MY", "zh-MY-u-hc-h23", "zh-Hans-MY", "zh-Hans-MY-u-hc-h23", "zh_MO", "zh-Hans-MO",
           "zh-Hans-ID", "en_ID", "en-ID-u-hc-h12",
           "en_US", "en-US-u-hc-h23", "en_GB", "en-GB-u-hc-h12", "en_AU", "en_CA", "zh-Hans-GB"]

#if DATE_LANGUAGE_TEST
func checkInterface(_ english: Bool) {
    check(DeckLanguage.current.rawValue, english ? "en" : "zh-Hans")
    checkSince(english: english)
    let region = Locale(identifier: english ? "en_US" : "zh_CN")
    checkDates(.interface(), against: region)
    checkDates(.interface(fallback: Locale(identifier: "fr_FR")), against: region)
    // The bilingual BCD fullDate helper also reads the app's current language.
    for id in ids where id.hasPrefix(english ? "en" : "zh") {
        let locale = Locale(identifier: id)
        checkDates(DeckDateLabels(locale: locale), against: locale)
    }
}

let english = CommandLine.arguments[1] == "en"
checkInterface(english)
if CommandLine.arguments[2] == "change" {
    MainActor.assumeIsolated { DeckLanguage.select(english ? .chinese : .english) }
    checkInterface(!english)
    _ = UserDefaults.standard.synchronize()
}
#else
checkSince(english: false)
for id in ids {
    let locale = Locale(identifier: id)
    checkDates(.interface(fallback: locale), against: locale)
}
#endif
print("Date labels passed in \(TimeZone.current.identifier)", CommandLine.arguments.dropFirst().prefix(2).joined(separator: " "))
'''

with tempfile.TemporaryDirectory() as tmp:
    main = Path(tmp) / "main.swift"
    main.write_text(source)
    binary = Path(tmp) / "dates"
    language = root / "Core/DeckLanguage.swift"
    extra = ["-D", "DATE_LANGUAGE_TEST", language] if language.is_file() else []
    subprocess.run(["xcrun", "swiftc", "-O", "-j", "1", "-num-threads", "1", main,
                    root / "Core/DeckTuneDates.swift", *extra, "-o", binary], check=True)
    for zone in ("UTC", "Asia/Shanghai", "America/Los_Angeles", "Australia/Lord_Howe"):
        if not extra:
            subprocess.run([binary], env=dict(os.environ, TZ=zone), check=True)
            continue
        for system, selected in (("zh-Hans", "en"), ("en", "zh-Hans")):
            with tempfile.TemporaryDirectory(dir=tmp) as home:
                env = dict(os.environ, TZ=zone, HOME=home, CFFIXED_USER_HOME=home)
                for expected, action in ((system, "change"), (selected, "reopen")):
                    subprocess.run([binary, expected, action, "-AppleLanguages", f"({system})"],
                                   env=env, check=True)
