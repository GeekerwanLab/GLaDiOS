// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import DeckCore

final class MemoryAccessTests: XCTestCase {
    typealias Access = DeckMemoryAccess

    func testOnlyRunningEntitlementGrantsAccess() {
        for hint: Bool? in [true, false, nil] {
            let running = Access(granted: true, profileAllows: hint, limitBytes: nil, physicalBytes: 8 << 30)
            XCTAssertEqual(running.status, .granted)
            XCTAssertNil(running.limitMiB)
            let missing = Access(granted: false, profileAllows: hint, limitBytes: 6 << 30, physicalBytes: 8 << 30)
            XCTAssertEqual(missing.status, hint == true ? .missingSignature :
                            (hint == false ? .missingProfileGrant : .unknownProfile))
            XCTAssertEqual(missing.limitMiB, 6144)
        }
    }

    func testMalformedProfileOrOtherRightsCannotClaimGrant() {
        XCTAssertNil(Access.profileGrant(nil))
        XCTAssertNil(Access.profileGrant(["IDeckSigningRequest": "personal-memory-v1"]))
        XCTAssertNil(Access.profileGrant(["Entitlements": "unknown"]))
        for value: Any in ["true", 1, NSNull()] {
            XCTAssertNil(Access.profileGrant(["Entitlements": [Access.entitlement: value]]))
        }
        for key in ["get-task-allow", "com.apple.developer.kernel.extended-virtual-addressing",
                    "com.apple.developer.kernel.increased-debugging-memory-limit"] {
            XCTAssertEqual(Access.profileGrant(["Entitlements": [key: true]]), false)
        }
        for value in [true, false] {
            XCTAssertEqual(Access.profileGrant(["Entitlements": [Access.entitlement: value]]), value)
        }
    }

    func testInvalidEstimateIsNotDisplayedOrReported() {
        for bytes: Int64 in [-1, 0, 100, (8 << 30) + 1, .max] {
            XCTAssertNil(Access(granted: true, profileAllows: true, limitBytes: bytes, physicalBytes: 8 << 30).limitMiB)
        }
    }

    func testGuideDismissalIsPerReleaseAndResetAfterSuccessfulSigning() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        func pending(_ id: String, granted: Bool = false) -> String? {
            Access.pendingBuild(granted: granted, info: ["IDeckBuild": id, "CFBundleVersion": "1023"], defaults: defaults)
        }
        XCTAssertEqual(pending(""), "1023")
        XCTAssertEqual(pending("mem01"), "mem01")
        XCTAssertEqual(pending("mem01"), "mem01", "Scheduling before onboarding closes must not count as shown")
        defaults.set("mem01", forKey: Access.shownKey)
        XCTAssertNil(pending("mem01"))
        XCTAssertEqual(pending("mem02"), "mem02")
        XCTAssertNil(pending("mem01", granted: true))
        XCTAssertEqual(pending("mem01"), "mem01")
    }
}
