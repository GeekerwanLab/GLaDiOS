// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class FXRefillTests: XCTestCase {
    typealias FX = BCDLocalFX

    func testRefillingCalculatedRenderSizePreservesBothPasses() throws {
        for (screen, resolution, t, s, middle) in [
            (FX.Size(2732,2048), "1920x1080", "1.5", "1", FX.Size(2732,1536)),
            (FX.Size(2388,1668), "1280x720", "1.4", "2", FX.Size(1194,672)),
            (FX.Size(2316,1512), "968x632", "1.5", "1.6", FX.Size(1448,946)),
            (FX.Size(2316,1512), "968x632", "1.5", "", FX.Size(1448,946)),
            (FX.Size(2316,1512), "968x632", "", "1.6", FX.Size(1448,946)),
            (FX.Size(2316,1512), "968x632", "", "", FX.Size(1448,946))
        ] {
            var values = [FX.key:"custom", FX.temporal:t, FX.spatial:s]
            let plan = try XCTUnwrap(FX.plan(values,resolution:resolution,screen:screen).get())
            XCTAssertEqual(plan.middle, middle)
            values[FX.input] = plan.render.dimensions
            XCTAssertEqual(FX.plan(values,resolution:resolution,screen:screen), .success(plan), "\(screen) \(t) \(s)")
        }
    }

    func testManualDimensionsKeepRoundingAndValidation() throws {
        func plan(_ input: String, temporal: String = "1.5", spatial: String = "1.6") -> Result<FX.Plan?,FX.Issue> {
            let values = [FX.key:"custom", FX.input:input, FX.temporal:temporal, FX.spatial:spatial]
            return FX.plan(values,resolution:"968x632",screen:FX.Size(2316,1512))
        }
        let manual = try XCTUnwrap(plan("960x626",spatial:"1.61").get())
        XCTAssertEqual(manual.render, FX.Size(960,626))
        XCTAssertEqual(manual.middle, FX.Size(1440,940))
        XCTAssertEqual(plan("968x630"), .failure(.fit))
        XCTAssertEqual(plan("966x628"), .failure(.fit))
        XCTAssertEqual(plan("966x630",temporal:"0.99"), .failure(.scale))
        XCTAssertEqual(plan("966x630",spatial:"2.01"), .failure(.scale))
    }

    func testRefillStillRequiresValidAspectRatio() throws {
        let screen = FX.Size(1280,720)
        var values = [FX.key:"custom", FX.temporal:"1.99", FX.spatial:"2"]
        let plan = try XCTUnwrap(FX.plan(values,resolution:"",screen:screen).get())
        XCTAssertEqual(plan.render, FX.Size(322,180))
        values[FX.input] = plan.render.dimensions
        XCTAssertEqual(FX.plan(values,resolution:"",screen:screen), .failure(.ratio))
    }

    func testInvalidInferredSizeDoesNotOverrideValidManualSize() throws {
        let screen = FX.Size(1022,576)
        var values = [FX.key:"custom", FX.temporal:"1.5", FX.spatial:"1.6"]
        XCTAssertEqual(FX.plan(values,resolution:"",screen:screen), .failure(.limits))
        values[FX.input] = "426x240"
        let plan = try XCTUnwrap(FX.plan(values,resolution:"",screen:screen).get())
        XCTAssertEqual(plan.middle, FX.Size(640,360))
    }
}
