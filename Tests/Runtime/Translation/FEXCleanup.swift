// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.

/// The Objective-C++ fixture uses the exact application cleanup implementation.
@_cdecl("gl_test_restore_fex_environment")
public func restoreFEXEnvironment() {
    DeckFEXOptions.restoreEnvironment()
}
