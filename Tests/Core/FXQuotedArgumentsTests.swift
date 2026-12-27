// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class FXQuotedArgumentsTests: XCTestCase {
    typealias Policy = DeckAutomaticFX

    func testQuotedDisableValuesAffectOnlyTheSelectedBackend() {
        for args in ["-XeSSEnable=0", #"-XeSSEnable="0""#, #"/XeSSEnable="False""#] {
            XCTAssertFalse(Policy.permits(api:"D3D12",arguments:args,settings:[:],xess:true),args)
            XCTAssertTrue(Policy.permits(api:"D3D12",arguments:args,settings:[:]),args)
        }
        for args in ["-DLSSEnable=false", #"-DLSSEnable="false""#, #"--NGXEnable="0""#] {
            XCTAssertFalse(Policy.permits(api:"D3D12",arguments:args,settings:[:]),args)
            XCTAssertFalse(Policy.requestNGX(.unreal,arguments:args,api:"D3D12"),args)
            XCTAssertTrue(Policy.permits(api:"D3D12",arguments:args,settings:[:],xess:true),args)
        }
    }

    func testSwitchesInsideQuotedValuesAreNotLaunchOptions() {
        for args in [#"-name="Demo -DX11""#, #"-name="Demo -NoDLSS""#, #"-name="Demo -ngxenable=1""#] {
            XCTAssertTrue(Policy.permits(api:"D3D12",arguments:args,settings:[:]),args)
            XCTAssertTrue(Policy.permits(api:"D3D12",arguments:args,settings:[:],xess:true),args)
            XCTAssertTrue(Policy.requestNGX(.unreal,arguments:args,api:"D3D12"),args)
        }
        XCTAssertFalse(Policy.permits(api:nil,arguments:#"-name="Demo -DX12""#,settings:[:],xess:true))
    }

    func testStandaloneSwitchesStillApply() {
        for args in [#"-name="Demo -DX11" -DX11"#, "-name=O'Brien -DX11", #""-DX11""#, "'-DX11'", "/dX11", "--DX11"] {
            XCTAssertFalse(Policy.permits(api:"D3D12",arguments:args,settings:[:]),args)
            XCTAssertFalse(Policy.permits(api:"D3D12",arguments:args,settings:[:],xess:true),args)
        }
        for args in ["-ngxenable=1", #"-NGXEnable="1""#] {
            XCTAssertTrue(Policy.permits(api:"D3D12",arguments:args,settings:[:]),args)
            XCTAssertFalse(Policy.requestNGX(.unreal,arguments:args,api:"D3D12"),args)
        }
    }
}
