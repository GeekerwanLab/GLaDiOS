// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class MacGLTests: XCTestCase {
    func testOptInPerGameIsolationAndPersistence() throws {
        let name = "test.mac.gl." + UUID().uuidString
        let settings = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        for game: UInt32 in [1671210, 1690940, 391540, 424242] {
            XCTAssertFalse(DeckMacGL.enabled(for: game, defaults: settings))
            DeckMacGL.setEnabled(true, for: game, defaults: settings)
            XCTAssertTrue(DeckMacGL.enabled(for: game, defaults: try XCTUnwrap(UserDefaults(suiteName: name))))
            XCTAssertFalse(DeckMacGL.enabled(for: game + 1, defaults: settings))
            DeckMacGL.setEnabled(false, for: game, defaults: settings)
            XCTAssertFalse(DeckMacGL.enabled(for: game, defaults: settings))
        }
        DeckMacGL.setEnabled(true, for: 0, defaults: settings)
        XCTAssertFalse(DeckMacGL.enabled(for: 0, defaults: settings))
        XCTAssertTrue(settings.persistentDomain(forName: name)?.isEmpty ?? true)
    }

    func testShouldSuggestForOpenGLAndCGLInterfacesOnly() {
        for symbol in ["glGetDoublev", "glBegin", "glBindFramebufferARB", "gluOrtho2D",
                       "CGLCreateContext", "CGLChoosePixelFormat", "NSOpenGLContext",
                       "-[NSOpenGLView prepareOpenGL]", "+[NSOpenGLPixelFormat alloc]"] {
            XCTAssertTrue(DeckMacGL.shouldSuggest(for: symbol), symbol)
        }
        for symbol in ["NSWindow", "MTLDevice", "SecKeychainOpen", "AudioUnitInitialize",
                       "CFRunLoopRun", "AXUIElementCreateSystemWide",
                       "CGLayerCreateWithContext", "CGLayerRelease", "CGLibraryLoadFunction",
                       "glob", "glob_b", "globfree", ""] {
            XCTAssertFalse(DeckMacGL.shouldSuggest(for: symbol), symbol)
        }
    }
}
