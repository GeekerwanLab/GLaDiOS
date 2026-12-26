// SPDX-License-Identifier: GPL-3.0-only
// Copyright 2026 GeekerwanLab
import Foundation

/// Fixed local loopback endpoint parameters for GLaDiOS JIT transport planning.
public enum DeckLoopback {
    public static let host = "10.7.1.1"
    public static let peer = "10.7.0.1"
    public static let mask = "255.255.255.255"
    public static let lifetime: TimeInterval = 120
}
