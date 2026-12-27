// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class FXAPIAliasTests: XCTestCase {
    typealias Policy = DeckAutomaticFX

    func testOlderDirect3DNamesBlockAutomaticFX() {
        for api in ["Direct3D 9","Direct3D 10","Direct3D 11","direct3d11","D3D11","DirectX 11"] {
            XCTAssertFalse(Policy.permits(api:api,arguments:"",settings:[:]),api)
            XCTAssertFalse(Policy.permits(api:api,arguments:"",settings:[:],xess:true,knownDX12:true),api)
            XCTAssertFalse(Policy.requestNGX(.unreal,arguments:"",api:api),api)
        }
    }

    func testDirect3D12StillAllowsAutomaticFXAndRespectsOverrides() {
        for api in ["Direct3D 12","Direct3D 11 / Direct3D 12"] {
            XCTAssertTrue(Policy.permits(api:api,arguments:"",settings:[:]),api)
            XCTAssertTrue(Policy.permits(api:api,arguments:"",settings:[:],xess:true),api)
            XCTAssertTrue(Policy.requestNGX(.unreal,arguments:"",api:api),api)
            XCTAssertFalse(Policy.permits(api:api,arguments:"",settings:["gpu-card":"amd"]),api)
            XCTAssertFalse(Policy.permits(api:api,arguments:"-NoXeSS",settings:[:],xess:true),api)
            XCTAssertFalse(Policy.requestNGX(.unreal,arguments:"-NGXEnable=1",api:api),api)
        }
    }

    func testMissingOrUnknownAPIStillNeedsDX12EvidenceOnlyForXeSS() {
        for api: String? in [nil,"","Unknown"] {
            XCTAssertTrue(Policy.permits(api:api,arguments:"",settings:[:]))
            XCTAssertTrue(Policy.requestNGX(.unreal,arguments:"",api:api))
            XCTAssertFalse(Policy.permits(api:api,arguments:"",settings:[:],xess:true))
            XCTAssertTrue(Policy.permits(api:api,arguments:"",settings:[:],xess:true,knownDX12:true))
        }
    }
}
