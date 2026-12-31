// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Darwin
import XCTest
@testable import DeckCore

final class LoopbackProofTests: XCTestCase {
    func testEphemeralListenerReceivesOwnConnection() {
        for _ in 0..<3 {
            XCTAssertTrue(DeckLoopbackProof.verifyLocalhost())
        }
    }

    func testProductionEntryRejectsInvalidOrNonTunnelAddresses() {
        for address in ["", "0.0.0.0", "127.0.0.1", "::1", DeckLoopback.peer, "127.0.0.1\0test"] {
            XCTAssertFalse(DeckLoopbackProof.verify(localAddress: address, timeout: 0.1))
            XCTAssertFalse(DeckLoopbackProof.serviceAvailable(localAddress: address, timeout: 0.1))
        }
        for timeout in [0, -1, Double.infinity, Double.nan] {
            XCTAssertFalse(DeckLoopbackProof.verify(localAddress: "127.0.0.1", timeout: timeout))
            XCTAssertFalse(DeckLoopbackProof.serviceAvailable(localAddress: "127.0.0.1", timeout: timeout))
        }
    }

    private func withPair(_ body: (Int32, Int32) -> Void) {
        var pair = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
            return XCTFail("Could not open local socket pair")
        }
        defer { close(pair[0]); close(pair[1]) }
        body(pair[0], pair[1])
    }

    func testConnectedButUnrelatedStreamsFailAndChallengeChanges() {
        withPair { client, peer in
            withPair { incoming, unrelated in
                var last = [UInt8](repeating: 0, count: 16)
                for _ in 0..<2 {
                    // Replay the previous bytes on a second connection.
                    XCTAssertEqual(send(unrelated, last, 16, 0), 16)
                    XCTAssertFalse(DeckLoopbackProof.challenge(client: client, incoming: incoming,
                                                               deadline: ProcessInfo.processInfo.systemUptime + 0.2))
                    var current = [UInt8](repeating: 0, count: 16)
                    XCTAssertEqual(recv(peer, &current, 16, MSG_DONTWAIT), 16)
                    XCTAssertNotEqual(current, last)
                    last = current
                }
            }
        }
    }

    func testEchoOnOutboundStreamCannotSatisfyProof() {
        withPair { client, peer in
            withPair { incoming, _ in
                let echo = DispatchGroup()
                DispatchQueue.global().async(group: echo) {
                    var bytes = [UInt8](repeating: 0, count: 16)
                    var waiter = pollfd(fd: peer, events: Int16(POLLIN), revents: 0)
                    if poll(&waiter, 1, 250) > 0, recv(peer, &bytes, 16, MSG_DONTWAIT) == 16 {
                        _ = send(peer, bytes, 16, 0)
                    }
                }
                let start = ProcessInfo.processInfo.systemUptime
                XCTAssertFalse(DeckLoopbackProof.challenge(client: client, incoming: incoming,
                                                           deadline: start + 0.05))
                XCTAssertEqual(echo.wait(timeout: .now() + 0.5), .success)
                var reply = [UInt8](repeating: 0, count: 16)
                XCTAssertEqual(recv(client, &reply, 16, MSG_DONTWAIT), 16)
                XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 1)
            }
        }
    }
}
