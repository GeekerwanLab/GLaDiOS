// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Run the actual release XCTest bundle in a fresh language-specific process.
// Do not change the user's preferred languages or application defaults.
import Foundation
import XCTest

let path = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath().path
let expected = CommandLine.arguments[2]
guard Locale.preferredLanguages.first?.hasPrefix(expected) == true else {
    fatalError("Language override was ignored")
}
guard let bundle = Bundle(path: path), bundle.load() else { fatalError("Missing test bundle") }
let suite = XCTestSuite.default
suite.run()
print("\(expected) · \(suite.testCaseCount) tests, \(suite.testRun?.failureCount ?? -1) failures")
exit(suite.testRun?.hasSucceeded == true && suite.testCaseCount > 0 ? 0 : 1)
