import XCTest
@testable import XrayKeeperTunnel

@MainActor
final class NetworkGateTests: XCTestCase {
    func testACancelledWaitEndsAtOnceWithoutANetwork() async {
        let gate = NetworkGate()
        gate.update(false)
        let ended = expectation(description: "the cancelled wait ends")
        let wait = Task {
            do {
                try await gate.wait()
                XCTFail("the wait returned as if there were a network")
            } catch {
                XCTAssertTrue(error is CancellationError)
            }
            ended.fulfill()
        }
        for _ in 0..<10 { await Task.yield() }
        wait.cancel()
        await fulfillment(of: [ended], timeout: 1)
        XCTAssertFalse(gate.satisfied)
    }

    func testAWaitCancelledBeforeItStartsEndsAtOnce() async {
        let gate = NetworkGate()
        gate.update(false)
        let ended = expectation(description: "the wait ends")
        let wait = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do { try await gate.wait() } catch { XCTAssertTrue(error is CancellationError) }
            ended.fulfill()
        }
        await fulfillment(of: [ended], timeout: 1)
        _ = wait
    }

    func testANetworkReleasesEveryWaitAndACancelOnlyItsOwn() async {
        let gate = NetworkGate()
        gate.update(false)
        var finished: [String] = []
        let first = Task { try await gate.wait(); finished.append("first") }
        let second = Task { try await gate.wait(); finished.append("second") }
        for _ in 0..<10 { await Task.yield() }
        first.cancel()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertTrue(finished.isEmpty)
        gate.update(true)
        try? await second.value
        if case .success = await first.result { XCTFail("the cancelled wait went on") }
        XCTAssertEqual(finished, ["second"])
    }
}
