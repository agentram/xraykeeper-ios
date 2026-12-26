import Foundation
import XCTest
@testable import XrayKeeperTunnel

/// Virtual time: sleepers wake in order when a test advances the clock, so
/// timelines of minutes run in milliseconds.
@MainActor
final class VirtualClock: LoopClock {
    private struct Sleeper {
        let at: TimeInterval
        let id: Int
        let continuation: CheckedContinuation<Void, Error>
    }

    private(set) var elapsed: TimeInterval = 0
    private let origin = Date(timeIntervalSince1970: 1_000_000)
    private var sleepers: [Sleeper] = []
    private var nextID = 0

    var now: Date { origin.addingTimeInterval(elapsed) }

    func time(of date: Date) -> TimeInterval { date.timeIntervalSince(origin) }

    func sleep(_ seconds: TimeInterval) async throws {
        try Task.checkCancellation()
        let id = nextID
        nextID += 1
        let at = elapsed + max(0, seconds)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                sleepers.append(Sleeper(at: at, id: id, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    private func cancel(_ id: Int) {
        guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return }
        sleepers.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    /// Runs everything due up to `target`, then sets the clock to it.
    func advance(to target: TimeInterval) async {
        while true {
            await settle()
            guard let next = sleepers.min(by: { ($0.at, $0.id) < ($1.at, $1.id) }), next.at <= target else { break }
            sleepers.removeAll { $0.id == next.id }
            elapsed = max(elapsed, next.at)
            next.continuation.resume()
        }
        elapsed = max(elapsed, target)
        await settle()
    }

    func settle() async {
        for _ in 0..<60 { await Task.yield() }
    }
}

@MainActor
final class FakeTunnel: TunnelControl {
    let clock: VirtualClock
    var isRunning = false
    var hasNetwork = true
    var startDuration: TimeInterval = 2
    var restartDuration: TimeInterval = 1
    /// Queued outcomes; nil means success. Empty queues succeed.
    var startResults: [String?] = []
    var restartResults: [String?] = []
    var probeResults: [Bool] = []
    var probePasses = true
    var probeFailureCode = "probe_failed"
    var prepareFailure: String?
    private(set) var calls: [(name: String, at: TimeInterval)] = []
    private var networkWaiters: [CheckedContinuation<Void, Never>] = []

    init(clock: VirtualClock) { self.clock = clock }

    func times(_ name: String) -> [TimeInterval] { calls.filter { $0.name == name }.map(\.at) }

    func networkAppears() {
        hasNetwork = true
        let waiters = networkWaiters
        networkWaiters = []
        waiters.forEach { $0.resume() }
    }

    func waitForNetwork() async throws {
        while !hasNetwork {
            await withCheckedContinuation { networkWaiters.append($0) }
            try Task.checkCancellation()
        }
    }

    func prepare() async throws {
        calls.append(("prepare", clock.elapsed))
        if let prepareFailure { throw ConnectFailure(code: prepareFailure) }
    }

    func start(within budget: TimeInterval) async throws {
        calls.append(("start", clock.elapsed))
        let result = hasNetwork ? (startResults.isEmpty ? nil : startResults.removeFirst()) : "network_missing"
        if let code = result {
            // A server that does not answer holds the start until its deadline.
            try await clock.sleep(["server_unreachable", "connect_timeout"].contains(code) ? budget : 0.5)
            throw ConnectFailure(code: code)
        }
        try await clock.sleep(min(startDuration, budget))
        isRunning = true
    }

    func restart(within budget: TimeInterval) async throws {
        calls.append(("restart", clock.elapsed))
        let result = hasNetwork ? (restartResults.isEmpty ? nil : restartResults.removeFirst()) : "network_missing"
        if let code = result {
            try await clock.sleep(0.5)
            throw ConnectFailure(code: code)
        }
        try await clock.sleep(min(restartDuration, budget))
    }

    func probe(within seconds: TimeInterval) async -> Bool {
        calls.append(("probe", clock.elapsed))
        let passed = probeResults.isEmpty ? probePasses : probeResults.removeFirst()
        try? await clock.sleep(passed ? 0.5 : seconds)
        return passed
    }

    func probeFailure() async -> String { probeFailureCode }

    /// Runs when the VPN goes off, like the system status change the app receives.
    var onStop: (() -> Void)?

    func stop() async {
        calls.append(("stop", clock.elapsed))
        isRunning = false
        onStop?()
    }
}

@MainActor
final class ConnectionLoopTests: XCTestCase {
    private var clock: VirtualClock!
    private var tunnel: FakeTunnel!
    private var loop: ConnectionLoop!
    private var states: [(state: LoopState, at: TimeInterval)] = []

    override func setUp() async throws {
        clock = VirtualClock()
        tunnel = FakeTunnel(clock: clock)
        loop = ConnectionLoop(control: tunnel, clock: clock)
        states = []
        loop.onChange = { [unowned self] in self.states.append(($0, self.clock.elapsed)) }
    }

    override func tearDown() async throws {
        await loop.stop()
        await clock.settle()
    }

    private func connected(at time: TimeInterval) -> LoopState {
        .connected(checkedAt: Date(timeIntervalSince1970: 1_000_000 + time))
    }

    private func connectA() async {
        loop.start(profile: "A")
        await clock.advance(to: 2.5)
        XCTAssertEqual(loop.state, connected(at: 2.5))
        states = []
    }

    private var failures: [LoopState] {
        states.map(\.state).filter {
            if case .failed = $0 { return true }
            if case .problem = $0 { return true }
            return false
        }
    }

    // MARK: - One connect

    func testConnectPassesTheFirstCheck() async {
        loop.start(profile: "A")
        await clock.advance(to: 10)
        XCTAssertEqual(states.map(\.state), [.reaching(.connect), .checking(.connect), connected(at: 2.5)])
        XCTAssertEqual(tunnel.times("prepare"), [0])
        XCTAssertEqual(tunnel.times("start"), [0])
        XCTAssertEqual(loop.verifiedProfile, "A")
    }

    func testSitesThatDoNotOpenEndTheConnectWithinTheBudgetAndTurnTheVPNOff() async {
        tunnel.probePasses = false
        loop.start(profile: "A")
        await clock.advance(to: 60)
        // start 2 s + check 8 s, pause 1 s, restart 1 s + check 8 s = 20 s; a third try would end after 25 s.
        XCTAssertEqual(tunnel.times("start"), [0])
        XCTAssertEqual(tunnel.times("restart"), [11])
        XCTAssertEqual(tunnel.times("stop"), [20])
        XCTAssertEqual(states.map(\.state), [.reaching(.connect), .checking(.connect), .reaching(.connect),
                                             .checking(.connect), .failed(code: "probe_failed", mode: .connect)])
        XCTAssertLessThanOrEqual(states.last!.at, ConnectionPolicy.connectBudget)
        XCTAssertFalse(tunnel.isRunning)
        XCTAssertNil(loop.verifiedProfile)
    }

    func testTheLoopsOwnStopKeepsTheFailureReason() async {
        tunnel.probePasses = false
        // The app passes a stop to the loop only when the loop is not attempting a run itself.
        tunnel.onStop = { [unowned self] in
            if self.loop.active, !self.loop.attempting { self.loop.tunnelStopped(code: nil) }
        }
        loop.start(profile: "A")
        await clock.advance(to: 60)
        XCTAssertEqual(loop.state, .failed(code: "probe_failed", mode: .connect))
        XCTAssertEqual(tunnel.times("stop"), [20])
    }

    func testAServerThatDoesNotAnswerFailsOnceAtTheBudget() async {
        tunnel.startResults = ["server_unreachable"]
        loop.start(profile: "A")
        await clock.advance(to: 60)
        XCTAssertEqual(tunnel.times("start"), [0])
        XCTAssertEqual(states.last?.state, .failed(code: "server_unreachable", mode: .connect))
        XCTAssertEqual(states.last?.at, 25)
    }

    func testQuickFailuresRetryQuietlyWithPauses() async {
        tunnel.startResults = ["endpoint_dns", "endpoint_dns"]
        loop.start(profile: "A")
        await clock.advance(to: 30)
        XCTAssertEqual(tunnel.times("start"), [0, 1.5, 5])
        XCTAssertEqual(loop.state, connected(at: 7.5))
        XCTAssertTrue(failures.isEmpty)
    }

    func testAPermanentFailureIsNotRetried() async {
        tunnel.startResults = ["invalid_profile"]
        loop.start(profile: "A")
        await clock.advance(to: 30)
        XCTAssertEqual(tunnel.times("start"), [0])
        XCTAssertEqual(loop.state, .failed(code: "invalid_profile", mode: .connect))
        XCTAssertEqual(states.last?.at, 0.5)
    }

    func testADeclinedVPNPermissionDoesNotStartTheBudget() async {
        tunnel.prepareFailure = "permission_denied"
        loop.start(profile: "A")
        await clock.advance(to: 30)
        XCTAssertTrue(tunnel.times("start").isEmpty)
        XCTAssertEqual(loop.state, .failed(code: "permission_denied", mode: .connect))
    }

    func testTheBudgetStartsOnceThereIsANetwork() async {
        tunnel.hasNetwork = false
        loop.start(profile: "A")
        await clock.advance(to: 100)
        XCTAssertEqual(loop.state, .waitingForNetwork(.connect))
        XCTAssertTrue(tunnel.times("start").isEmpty)
        tunnel.networkAppears()
        await clock.advance(to: 200)
        XCTAssertEqual(tunnel.times("start"), [100])
        XCTAssertEqual(states.first { if case .connected = $0.state { return true }; return false }?.at, 102.5)
    }

    func testCancelStopsTheVPNAndIgnoresTheLateResult() async {
        tunnel.startDuration = 10
        loop.start(profile: "A")
        await clock.advance(to: 3)
        await loop.stop()
        await clock.advance(to: 60)
        XCTAssertEqual(loop.state, .off)
        XCTAssertEqual(states.map(\.state), [.reaching(.connect), .off])
        XCTAssertEqual(tunnel.times("stop"), [3])
        XCTAssertTrue(tunnel.times("probe").isEmpty)
    }

    // MARK: - Checks while connected

    func testChecksRunEverySixtySecondsAndAFailureIsRepeatedAfterTen() async {
        tunnel.probeResults = [true]
        await connectA()
        tunnel.probeResults = [false, true]
        await clock.advance(to: 200)
        // 62.5 fails after 8 s, the repeat at 80.5 passes, then every 60 s after it.
        XCTAssertEqual(tunnel.times("probe"), [2, 62.5, 80.5, 141, 201.5].filter { $0 <= 200 })
        XCTAssertTrue(tunnel.times("restart").isEmpty)
        XCTAssertTrue(failures.isEmpty)
        XCTAssertEqual(loop.state, connected(at: 141.5))
    }

    func testTwoFailedChecksLeadToOneReconnectBeforeAnyWarning() async {
        await connectA()
        tunnel.probeResults = [false, false, true]
        await clock.advance(to: 120)
        XCTAssertEqual(tunnel.times("restart"), [88.5])
        XCTAssertEqual(states.map(\.state), [.reaching(.reconnect), .checking(.reconnect), connected(at: 90)])
        XCTAssertTrue(tunnel.times("stop").isEmpty)
    }

    func testAFailedReconnectKeepsTheRouteShowsTheProblemAndRetriesQuietly() async {
        await connectA()
        tunnel.probePasses = false
        await clock.advance(to: 150)
        // Reconnect: restart 88.5, check until 97.5, pause, restart 98.5, check until 107.5.
        XCTAssertEqual(tunnel.times("restart"), [88.5, 98.5])
        XCTAssertEqual(states.last?.state, .problem(code: "probe_failed"))
        XCTAssertEqual(states.last?.at, 107.5)
        XCTAssertTrue(tunnel.times("stop").isEmpty)
        tunnel.probePasses = true
        let shown = states.count
        await clock.advance(to: 200)
        // The quiet retry at 167.5 shows nothing until it works.
        XCTAssertEqual(tunnel.times("restart").last, 167.5)
        XCTAssertEqual(states.dropFirst(shown).map(\.state), [connected(at: 169)])
    }

    func testAPermanentFailureDuringAReconnectTurnsTheVPNOff() async {
        await connectA()
        tunnel.probeResults = [false, false]
        tunnel.restartResults = ["invalid_profile"]
        await clock.advance(to: 120)
        XCTAssertEqual(loop.state, .failed(code: "invalid_profile", mode: .reconnect))
        XCTAssertEqual(tunnel.times("stop"), [89])
    }

    // MARK: - Profile switch

    func testASwitchKeepsTheVPNOnAndVerifiesTheNewProfile() async {
        await connectA()
        loop.start(profile: "B")
        await clock.advance(to: 10)
        XCTAssertEqual(states.map(\.state), [.reaching(.switchProfile), .checking(.switchProfile), connected(at: 4)])
        XCTAssertEqual(tunnel.times("restart"), [2.5])
        XCTAssertEqual(tunnel.times("start"), [0])
        XCTAssertEqual(loop.verifiedProfile, "B")
    }

    func testAFailedSwitchTurnsTheVPNOff() async {
        await connectA()
        tunnel.probePasses = false
        loop.start(profile: "B")
        await clock.advance(to: 60)
        XCTAssertEqual(loop.state, .failed(code: "probe_failed", mode: .switchProfile))
        XCTAssertEqual(tunnel.times("stop"), [21.5])
        XCTAssertFalse(tunnel.isRunning)
    }

    func testANetworkChangeDuringASwitchIsRetriedInsideTheBudget() async {
        await connectA()
        tunnel.restartResults = ["network_missing"]
        loop.start(profile: "B")
        // The change is the loop's own run: the tunnel's reassertion is not a separate event.
        loop.networkChanged()
        await clock.advance(to: 60)
        XCTAssertEqual(tunnel.times("restart"), [2.5, 4])
        XCTAssertEqual(loop.state, connected(at: 5.5))
        XCTAssertTrue(failures.isEmpty)
        XCTAssertEqual(loop.verifiedProfile, "B")
    }

    func testASwitchWithoutANetworkWaitsInsteadOfFailing() async {
        await connectA()
        tunnel.hasNetwork = false
        loop.start(profile: "B")
        await clock.advance(to: 100)
        XCTAssertEqual(loop.state, .waitingForNetwork(.switchProfile))
        XCTAssertTrue(failures.isEmpty)
        XCTAssertTrue(tunnel.times("stop").isEmpty)
        tunnel.networkAppears()
        await clock.advance(to: 120)
        XCTAssertEqual(loop.state, connected(at: 101.5))
    }

    func testASwitchThatLosesTheNetworkKeepsTheTunnelAsItsOwn() async {
        await connectA()
        tunnel.restartResults = ["network_missing"]
        loop.start(profile: "B")
        // The network goes away while the restart to B is running.
        await clock.advance(to: 2.6)
        tunnel.hasNetwork = false
        await clock.advance(to: 100)
        XCTAssertEqual(loop.state, .waitingForNetwork(.switchProfile))
        // The tunnel's own status changes meanwhile do not end the switch.
        loop.systemStatus(.reasserting, profile: "A")
        loop.tunnelStopped(code: nil)
        await clock.settle()
        XCTAssertEqual(loop.state, .waitingForNetwork(.switchProfile))
        tunnel.networkAppears()
        await clock.advance(to: 120)
        XCTAssertEqual(loop.state, connected(at: 101.5))
        XCTAssertEqual(loop.verifiedProfile, "B")
    }

    func testAConnectThatLosesTheNetworkIgnoresItsOwnStop() async {
        tunnel.startResults = ["network_missing"]
        loop.start(profile: "A")
        await clock.advance(to: 0.1)
        tunnel.hasNetwork = false
        await clock.advance(to: 100)
        XCTAssertEqual(loop.state, .waitingForNetwork(.connect))
        loop.tunnelStopped(code: nil)
        await clock.settle()
        XCTAssertEqual(loop.state, .waitingForNetwork(.connect))
        tunnel.networkAppears()
        await clock.advance(to: 120)
        guard case .connected = loop.state else { return XCTFail("\(loop.state)") }
        XCTAssertEqual(loop.verifiedProfile, "A")
    }

    // MARK: - Events from the tunnel

    func testATunnelBackDuringARunTheUserStartedLeavesTheRunGoing() async {
        await connectA()
        await clock.advance(to: 30)
        loop.networkChanged()
        loop.start(profile: "A")
        loop.systemStatus(.connected, profile: "A")
        await clock.advance(to: 60)
        XCTAssertEqual(tunnel.times("restart"), [30])
        guard case .connected = loop.state else { return XCTFail("\(loop.state)") }
    }

    func testATunnelBackRightAfterANetworkChangeIsChecked() async {
        await connectA()
        await clock.advance(to: 30)
        // Both statuses arrive before any task runs.
        loop.systemStatus(.reasserting, profile: "A")
        loop.systemStatus(.connected, profile: "A")
        await clock.advance(to: 40)
        XCTAssertEqual(states.map(\.state), [.networkChanged, .checking(.reconnect), connected(at: 30.5)])
    }

    func testANetworkChangeWhileConnectedIsCheckedAsSoonAsTheTunnelIsBack() async {
        await connectA()
        await clock.advance(to: 30)
        loop.networkChanged()
        await clock.advance(to: 33)
        XCTAssertEqual(loop.state, .networkChanged)
        loop.tunnelRestored()
        await clock.advance(to: 40)
        XCTAssertEqual(states.map(\.state), [.networkChanged, .checking(.reconnect), connected(at: 33.5)])
        XCTAssertEqual(tunnel.times("probe").last, 33)
    }

    func testAStopFromOutsideShowsTheReasonOnlyWhenThereIsOne() async {
        await connectA()
        loop.tunnelStopped(code: "vpn_revoked")
        XCTAssertEqual(loop.state, .failed(code: "vpn_revoked", mode: .reconnect))
        tunnel.isRunning = false
        loop.start(profile: "A")
        await clock.advance(to: 40)
        loop.tunnelStopped(code: nil)
        XCTAssertEqual(loop.state, .off)
    }

    func testAttachingToARunningVPNChecksAtOnce() async {
        tunnel.isRunning = true
        loop.attach(profile: "A")
        await clock.advance(to: 5)
        XCTAssertEqual(states.map(\.state), [.checking(.reconnect), connected(at: 0.5)])
        XCTAssertTrue(tunnel.times("start").isEmpty)
    }

    // MARK: - A VPN the app did not start

    func testOpeningTheAppWhileTheTunnelReassertsShowsTheReconnect() async {
        tunnel.isRunning = true
        loop.systemStatus(.reasserting, profile: "A")
        XCTAssertEqual(loop.state, .networkChanged)
        XCTAssertTrue(loop.active)
        await clock.advance(to: 5)
        // Nothing is checked before the tunnel is back.
        XCTAssertTrue(tunnel.times("probe").isEmpty)
        loop.systemStatus(.connected, profile: "A")
        await clock.advance(to: 10)
        XCTAssertEqual(states.map(\.state), [.networkChanged, .checking(.reconnect), connected(at: 5.5)])
        XCTAssertEqual(loop.verifiedProfile, "A")
        XCTAssertTrue(tunnel.times("start").isEmpty)
    }

    func testOpeningTheAppWhileTheSystemStartsTheTunnelShowsTheConnect() async {
        tunnel.isRunning = true
        loop.systemStatus(.connecting, profile: "A")
        XCTAssertEqual(loop.state, .reaching(.connect))
        XCTAssertTrue(loop.active)
        XCTAssertNil(loop.verifiedProfile)
        await clock.advance(to: 3)
        loop.systemStatus(.connected, profile: "A")
        await clock.advance(to: 10)
        XCTAssertEqual(states.map(\.state), [.reaching(.connect), .checking(.reconnect), connected(at: 3.5)])
        XCTAssertTrue(tunnel.times("start").isEmpty)
    }

    func testATakenOverStartThatFailsShowsTheReason() async {
        loop.systemStatus(.connecting, profile: "A")
        loop.tunnelStopped(code: "endpoint_dns")
        XCTAssertEqual(loop.state, .failed(code: "endpoint_dns", mode: .connect))
    }

    func testDisconnectStopsATakenOverTunnel() async {
        tunnel.isRunning = true
        loop.systemStatus(.reasserting, profile: "A")
        await loop.stop()
        XCTAssertEqual(loop.state, .off)
        XCTAssertEqual(tunnel.times("stop"), [0])
        XCTAssertFalse(loop.waitsForTunnel)
    }

    func testAVPNTurnedOnInSettingsAfterAFailedConnectIsTakenOver() async {
        tunnel.startResults = ["invalid_profile"]
        loop.start(profile: "A")
        await clock.advance(to: 5)
        XCTAssertEqual(loop.state, .failed(code: "invalid_profile", mode: .connect))
        XCTAssertFalse(loop.attempting)
        tunnel.isRunning = true
        loop.systemStatus(.connected, profile: "A")
        await clock.advance(to: 10)
        XCTAssertEqual(loop.state, connected(at: 5.5))
    }

    func testTheAppsOwnStartIsNotTakenOver() async {
        loop.start(profile: "A")
        loop.systemStatus(.connecting, profile: "A")
        loop.systemStatus(.reasserting, profile: "A")
        await clock.advance(to: 10)
        XCTAssertEqual(states.map(\.state), [.reaching(.connect), .checking(.connect), connected(at: 2.5)])
    }

    // MARK: - Rules

    func testPausesStayInsideTheBudget() {
        XCTAssertEqual(ConnectionPolicy.pause(before: 0, elapsed: 0, lastIssue: nil), 0)
        XCTAssertEqual(ConnectionPolicy.pause(before: 1, elapsed: 10, lastIssue: "probe_failed"), 1)
        XCTAssertEqual(ConnectionPolicy.pause(before: 2, elapsed: 18, lastIssue: "probe_failed"), 3)
        XCTAssertNil(ConnectionPolicy.pause(before: 2, elapsed: 18.5, lastIssue: "probe_failed"))
        XCTAssertNil(ConnectionPolicy.pause(before: 1, elapsed: 1, lastIssue: "invalid_profile"))
        XCTAssertNil(ConnectionPolicy.pause(before: 3, elapsed: 0, lastIssue: nil))
        XCTAssertEqual(ConnectionPolicy.startDeadline(nil), 25)
        XCTAssertEqual(ConnectionPolicy.startDeadline([ConnectionPolicy.budgetOption: NSNumber(value: 12_000)]), 12)
        XCTAssertEqual(ConnectionPolicy.startDeadline([ConnectionPolicy.budgetOption: NSNumber(value: 1)]), 1)
        XCTAssertEqual(ConnectionPolicy.startDeadline([ConnectionPolicy.budgetOption: NSNumber(value: 90_000)]), 25)
    }

    func testFailureCodesPassThroughTheSystemError() {
        let error = TunnelFailureCode.error("endpoint_dns")
        XCTAssertEqual(TunnelFailureCode.code(error), "endpoint_dns")
        let wrapped = NSError(domain: "NEVPNConnectionErrorDomain", code: 12, userInfo: [NSUnderlyingErrorKey: error])
        XCTAssertEqual(TunnelFailureCode.code(wrapped), "endpoint_dns")
        XCTAssertNil(TunnelFailureCode.code(NSError(domain: TunnelFailureCode.domain, code: 99)))
        XCTAssertNil(TunnelFailureCode.code(nil))
    }

    func testEveryCodeHasOnePlainReason() {
        XCTAssertEqual(FailureReason(code: "network_missing"), .noInternet)
        XCTAssertEqual(FailureReason(code: "endpoint_dns"), .serverNotFound)
        XCTAssertEqual(FailureReason(code: "connect_timeout"), .serverNotAnswering)
        XCTAssertEqual(FailureReason(code: "server_unreachable"), .serverNotAnswering)
        XCTAssertEqual(FailureReason(code: "probe_failed"), .sitesDoNotOpen)
        XCTAssertEqual(FailureReason(code: "vpn_revoked"), .otherVpn)
        XCTAssertEqual(FailureReason(code: "engine_config"), .profileUnusable)
        XCTAssertEqual(FailureReason(code: "tun_failed"), .other)
        XCTAssertFalse(FailureReason.noInternet.suggestsAnotherProfile)
        XCTAssertTrue(FailureReason.sitesDoNotOpen.suggestsAnotherProfile)
    }

    func testProbeFailuresAreClassifiedFromCarrierDials() {
        func engine(_ dials: [String: Int]) -> [String: Any] { ["sessions": [["carrierDials": ["connected": 9]], ["carrierDials": dials]]] }
        XCTAssertEqual(SystemTunnel.probeFailure(engine: engine(["connected": 2, "timeout": 1])), "probe_failed")
        XCTAssertEqual(SystemTunnel.probeFailure(engine: engine(["timeout": 3])), "server_unreachable")
        XCTAssertEqual(SystemTunnel.probeFailure(engine: engine(["socket_protection": 1])), "socket_protection")
        XCTAssertEqual(SystemTunnel.probeFailure(engine: [:]), "probe_failed")
    }

    func testTheNextProfileIsEncryptedFirst() {
        let tls = "vless://id@a.example.test:443?security=tls&type=tcp&encryption=none"
        let plain = "vless://id@b.example.test:443?security=none&type=xhttp&encryption=none"
        let profiles = [MobileProfile(id: "1", name: "Primary", link: tls + "#Primary"),
                        MobileProfile(id: "2", name: "Fallback", link: plain + "#Fallback"),
                        MobileProfile(id: "3", name: "Backup", link: tls + "&fp=chrome#Backup")]
        XCTAssertTrue(profiles[1].unencrypted)
        XCTAssertFalse(profiles[0].unencrypted)
        XCTAssertEqual(ProfileOrder.next(after: "1", in: profiles)?.id, "3")
        XCTAssertEqual(ProfileOrder.next(after: "3", in: profiles)?.id, "1")
        XCTAssertEqual(ProfileOrder.next(after: "1", in: Array(profiles.prefix(2)))?.id, "2")
        XCTAssertNil(ProfileOrder.next(after: "1", in: Array(profiles.prefix(1))))
    }
}
