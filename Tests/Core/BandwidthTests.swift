import XCTest
@testable import DeckCore

final class BandwidthTests: XCTestCase {
    func testLastChunkIsNotDisplayedAsComplete() {
        XCTAssertEqual(DeckBandwidth.displayedFraction(done: 2_678_283_680, total: 2_678_600_624), 0.999)
        XCTAssertEqual(DeckBandwidth.displayedFraction(done: .max - 1, total: .max), 0.999)
        XCTAssertEqual(DeckBandwidth.displayedFraction(done: 0, total: 0), 0)
        XCTAssertEqual(DeckBandwidth.displayedFraction(done: 2, total: 4), 0.5)
        XCTAssertEqual(DeckBandwidth.displayedFraction(done: 5, total: 4), 1)
    }

    func testRecoveryIsBoundedAndOnlyHandlesTransientNetworkErrors() {
        var retry = DeckSteamRecovery()
        let lost = URLError(.networkConnectionLost)
        XCTAssertNil(retry.delay(for: lost, received: 0))
        for code in [URLError.cancelled, .userAuthenticationRequired, .serverCertificateUntrusted, .cannotWriteToFile] {
            XCTAssertNil(retry.delay(for: URLError(code), received: 128))
        }
        XCTAssertNil(retry.delay(for: CocoaError(.fileWriteOutOfSpace), received: 128))
        XCTAssertEqual(retry.delay(for: lost, received: 128), 2)
        XCTAssertEqual(retry.delay(for: lost, received: 256), 5)
        XCTAssertEqual(retry.delay(for: lost, received: 32), 12)
        XCTAssertNil(retry.delay(for: lost, received: 256))
        for i in 1...21 {
            XCTAssertEqual(retry.delay(for: lost, received: UInt64(i) << 27), 2)
        }
        XCTAssertNil(retry.delay(for: lost, received: .max))
    }

    func testRecoveryWhenSteamClearsProgressBeforeLookingUpNewServers() {
        for first in [URLError(.networkConnectionLost) as Error, DeckSteamRecovery.RefreshServers()] {
            var retry = DeckSteamRecovery()
            let offline = URLError(.notConnectedToInternet)
            XCTAssertNil(retry.delay(for: first, received: 0))
            XCTAssertEqual(retry.delay(for: first, received: 5 << 30), 2)
            XCTAssertNil(retry.delay(for: URLError(.cancelled), received: 0))
            XCTAssertNil(retry.delay(for: URLError(.userAuthenticationRequired), received: 0))
            if first is DeckSteamRecovery.RefreshServers {
                XCTAssertEqual(retry.delay(for: offline, received: 0), 2)
            }
            XCTAssertEqual(retry.delay(for: offline, received: 0), 5)
            XCTAssertEqual(retry.delay(for: offline, received: 0), 12)
            XCTAssertNil(retry.delay(for: offline, received: 0))
            XCTAssertEqual(retry.delay(for: offline, received: 6 << 30), 2)
        }
    }

    func testReacquireServersOnlyAfterSustainedFailuresAndDegradation() {
        var pace = DeckSteamPace()
        func degraded() {
            for _ in 0..<12 { pace.failed(transient: true) }
            pace.sample(bytes: 32 << 20, completed: 35, seconds: 30)
        }
        degraded()
        degraded()
        XCTAssertFalse(pace.needsRefresh) // Slow to begin with.
        pace.sample(bytes: 720 << 20, completed: 840, seconds: 30)
        degraded()
        XCTAssertFalse(pace.needsRefresh)
        pace.sample(bytes: 32 << 20, completed: 35, seconds: 30)
        degraded()
        XCTAssertFalse(pace.needsRefresh) // A clean window broke the streak.
        pace.failed(transient: false)
        degraded()
        XCTAssertFalse(pace.needsRefresh)
        degraded()
        XCTAssertFalse(pace.needsRefresh)
        degraded()
        XCTAssertTrue(pace.needsRefresh)
        pace.failed(transient: false)
        XCTAssertFalse(pace.needsRefresh)
        pace.sample(bytes: 20 << 20, completed: 32, seconds: 200)
        degraded()
        XCTAssertFalse(pace.needsRefresh) // System suspension is not a slow transfer.
    }

    func testSingleBackupAfterDirectoryTimeoutRecoversWithoutPriorPeak() {
        var pace = DeckSteamPace()
        pace.backupOnly = true
        func window(failures: Int = 3, count: Int = 2, bytes: Int = 1_807_392) {
            for _ in 0..<failures { pace.failed(transient: true) }
            pace.sample(bytes: bytes, completed: count, seconds: 35.9)
        }
        window()
        XCTAssertFalse(pace.needsRefresh)
        window(failures: 4, count: 3, bytes: 2_557_184)
        XCTAssertTrue(pace.needsRefresh)
        window(failures: 0)
        XCTAssertFalse(pace.needsRefresh)
        window(count: 5)
        window(failures: 2)
        window(bytes: 24 << 20)
        window()
        XCTAssertFalse(pace.needsRefresh)
        pace.failed(transient: false)
        window()
        XCTAssertFalse(pace.needsRefresh)
    }

    func testServerRefreshHasItsOwnBudgetAndPreservesLastChunkRetries() {
        var retry = DeckSteamRecovery()
        let request = DeckSteamRecovery.RefreshServers()
        XCTAssertNil(retry.delay(for: request, received: 0))
        for _ in 0..<3 {
            XCTAssertTrue(retry.canRefresh)
            XCTAssertEqual(retry.delay(for: request, received: 1 << 30), 2)
        }
        XCTAssertFalse(retry.canRefresh)
        XCTAssertNil(retry.delay(for: request, received: 2 << 30))
        XCTAssertEqual(retry.delay(for: URLError(.timedOut), received: 2 << 30), 2)
    }

    func testForegroundSamplesDoNotAccumulate() {
        var plot = DeckBandwidth()
        for i in 0...1000 { plot.push(Double(i), at:i/2) }
        XCTAssertEqual(plot.history.count,60)
        XCTAssertEqual(plot.peak,1000)
        plot.push(.nan,at:501)
        plot.push(500,at:2)
        XCTAssertEqual(plot.live,1000)
        plot.push(10,at:503)
        XCTAssertEqual(plot.history.suffix(3),[0,0,10])
        plot.push(22,at:608)
        XCTAssertEqual(plot.history,[22])
        XCTAssertEqual(plot.peak,1000)
        XCTAssertEqual(DeckBandwidth.format(1048576),"1.0 MiB/s")
    }
}
