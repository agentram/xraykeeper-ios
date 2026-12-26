import XCTest
@testable import XrayKeeperTunnel

/// The packet tunnel's system calls on virtual time. Scheduled work runs in
/// order when a test advances the clock; probes and settings answer when a test says so.
final class FakeTunnelHost: TunnelHost {
    typealias Interface = String

    private var queue: [(at: TimeInterval, id: Int, work: () -> Void)] = []
    private var nextID = 0
    private(set) var now: TimeInterval = 0
    var reasserting = false
    var path: TunnelPath<String>? = nil
    var profile: String? = "vless://00000000-0000-4000-8000-000000000000@vpn.example.test:443?security=tls#Test"
    /// Endpoint of the next probe that the test lets succeed.
    private(set) var probes: [(host: String, interface: String, report: (EndpointEvent) -> Void)] = []
    private(set) var settings: [String] = []
    var settingsApply = true
    var engineResults: [EngineStart] = []
    private(set) var engineStarts: [String] = []
    private(set) var engineStops = 0
    private(set) var cancelled: [String] = []
    private(set) var released = 0

    func schedule(after seconds: TimeInterval, _ work: @escaping () -> Void) {
        queue.append((now + seconds, nextID, work))
        nextID += 1
    }

    /// Runs everything due up to `target`, then sets the clock to it.
    func advance(to target: TimeInterval) {
        while let next = queue.filter({ $0.at <= target }).min(by: { ($0.at, $0.id) < ($1.at, $1.id) }) {
            queue.removeAll { $0.id == next.id }
            now = max(now, next.at)
            next.work()
        }
        now = max(now, target)
    }

    func currentPath() -> TunnelPath<String>? { path }
    func activeProfile() -> String? { profile }

    func probeEndpoint(host: String, port: UInt16, on interface: String, report: @escaping (EndpointEvent) -> Void) {
        probes.append((host, interface, report))
    }

    private(set) var probeCancels = 0
    func cancelEndpointProbe() { probeCancels += 1 }

    func applySettings(endpoint: String, done: @escaping (Bool) -> Void) {
        settings.append(endpoint)
        done(settingsApply)
    }

    func startEngine(link: String, endpoint: String, uplink index: UInt32) -> EngineStart {
        engineStarts.append(endpoint)
        return engineResults.isEmpty ? .started(durationMs: 5) : engineResults.removeFirst()
    }

    func stopEngine() { engineStops += 1 }
    func cancelTunnel(_ code: String) { cancelled.append(code) }
    func releaseResources() { released += 1 }
    func persist() {}

    /// The last probe reports `event`.
    func answer(_ event: EndpointEvent) { probes.last?.report(event) }
}

final class TunnelSupervisorTests: XCTestCase {
    private var host: FakeTunnelHost!
    private var supervisor: TunnelSupervisor<FakeTunnelHost>!
    private var finished: [String?] = []
    private var replies: [[String: Any]] = []

    private let wifi = TunnelPath<String>(uplink: .init(interface: "en0", index: 1, kind: "wifi", facts: [:]), status: "satisfied")
    private let cellular = TunnelPath<String>(uplink: .init(interface: "pdp_ip0", index: 2, kind: "cellular", facts: [:]),
                                              status: "satisfied")
    private let offline = TunnelPath<String>(uplink: nil, status: "unsatisfied")

    override func setUp() {
        host = FakeTunnelHost()
        supervisor = TunnelSupervisor(host: host)
        finished = []
        replies = []
    }

    private func begin(budget: TimeInterval = 25) {
        XCTAssertTrue(supervisor.begin(budget: budget) { [unowned self] in self.finished.append($0) })
    }

    private func network(_ path: TunnelPath<String>) {
        host.path = path
        supervisor.pathChanged(path)
    }

    /// A first start that worked on Wi-Fi with the endpoint 192.0.2.1.
    private func connected() {
        begin()
        network(wifi)
        host.answer(.ready(endpoint: "192.0.2.1", family: "IPv4"))
        XCTAssertEqual(finished, [nil])
        finished = []
    }

    private func restart(within seconds: TimeInterval) {
        supervisor.restartRequested(within: seconds) { [unowned self] in self.replies.append($0) }
    }

    private var stages: [String] { supervisor.timeline.events.compactMap { $0["stage"] as? String } }

    // MARK: - Deadline

    func testAStartEndsAtTheAppsDeadline() {
        begin(budget: 12)
        network(wifi)
        host.advance(to: 11.9)
        XCTAssertTrue(finished.isEmpty)
        host.advance(to: 12)
        XCTAssertEqual(finished, ["connect_timeout"])
        XCTAssertEqual(host.released, 1)
    }

    func testTheDeadlineNamesTheReason() {
        begin(budget: 10)
        host.advance(to: 10)
        XCTAssertEqual(finished, ["network_missing"])

        setUp()
        begin(budget: 10)
        network(wifi)
        host.answer(.waiting(reason: "dns_-65554"))
        host.advance(to: 10)
        XCTAssertEqual(finished, ["endpoint_dns"])
    }

    func testARestartTheAppWaitsOnKeepsItsDeadlineAcrossANetworkChange() {
        connected()
        host.advance(to: 100)
        restart(within: 10)
        host.advance(to: 104)
        // The phone moves to mobile data during the restart: the app's deadline stays at 110.
        network(cellular)
        host.advance(to: 109.9)
        XCTAssertTrue(replies.isEmpty)
        host.advance(to: 110)
        XCTAssertEqual(replies.count, 1)
        XCTAssertEqual(replies.first?["failure"] as? String, "connect_timeout")
        XCTAssertTrue(host.cancelled.isEmpty)
    }

    func testARestartTheTunnelStartsItselfGetsAFullBudget() {
        connected()
        host.advance(to: 100)
        network(cellular)
        XCTAssertTrue(host.reasserting)
        XCTAssertEqual(supervisor.timeline.restarts, 1)
        host.advance(to: 124.9)
        XCTAssertNil(supervisor.timeline.failure)
        host.advance(to: 125)
        XCTAssertEqual(supervisor.timeline.failure?["code"] as? String, "connect_timeout")
        // The VPN stays on and tries again after the check interval.
        XCTAssertTrue(host.cancelled.isEmpty)
        XCTAssertFalse(host.reasserting)
        let probes = host.probes.count
        host.advance(to: 185)
        XCTAssertEqual(host.probes.count, probes + 1)
        XCTAssertTrue(host.reasserting)
    }

    func testARestartThatWorksAnswersTheApp() {
        connected()
        restart(within: 10)
        host.answer(.ready(endpoint: "192.0.2.1", family: "IPv4"))
        XCTAssertEqual(replies.first?["restarted"] as? Bool, true)
        XCTAssertFalse(host.reasserting)
        host.advance(to: 60)
        XCTAssertNil(supervisor.timeline.failure)
    }

    func testARestartRequestedDuringTheFirstStartIsAnsweredWhenItEnds() {
        begin()
        network(wifi)
        restart(within: 10)
        XCTAssertTrue(replies.isEmpty)
        XCTAssertEqual(host.probes.count, 1)
        host.answer(.ready(endpoint: "192.0.2.1", family: "IPv4"))
        XCTAssertEqual(finished, [nil])
        XCTAssertEqual(replies.first?["restarted"] as? Bool, true)
    }

    func testARestartWithoutANetworkEndsAtItsDeadline() {
        connected()
        host.advance(to: 50)
        network(offline)
        host.advance(to: 51)
        restart(within: 10)
        host.advance(to: 60.9)
        XCTAssertTrue(replies.isEmpty)
        host.advance(to: 61)
        XCTAssertEqual(replies.first?["failure"] as? String, "network_missing")
        // The VPN stays on and waits for a network.
        XCTAssertTrue(host.cancelled.isEmpty)
        XCTAssertEqual(host.released, 0)
    }

    func testAStopAnswersAWaitingRestart() {
        connected()
        restart(within: 10)
        supervisor.stop(reason: 1)
        XCTAssertEqual(replies.first?["failure"] as? String, "stopped")
        XCTAssertEqual(host.released, 1)
    }

    func testTheDeadlineCancelsTheEndpointCheck() {
        begin(budget: 10)
        network(wifi)
        let cancels = host.probeCancels
        host.advance(to: 10)
        XCTAssertGreaterThan(host.probeCancels, cancels)
    }

    // MARK: - Network loss

    func testALossShorterThanOneSecondIsIgnored() {
        connected()
        host.advance(to: 50)
        network(offline)
        host.advance(to: 50.6)
        network(wifi)
        host.advance(to: 60)
        XCTAssertEqual(host.engineStops, 0)
        XCTAssertFalse(host.reasserting)
        XCTAssertEqual(supervisor.uplink, 1)
        XCTAssertEqual(host.probes.count, 1)
        XCTAssertFalse(stages.contains("route_changed"))
    }

    func testALossThatLastsStopsTheEngineAndKeepsTheVPNOn() {
        connected()
        host.advance(to: 50)
        network(offline)
        host.advance(to: 50.9)
        XCTAssertEqual(host.engineStops, 0)
        host.advance(to: 51)
        XCTAssertEqual(host.engineStops, 1)
        XCTAssertEqual(supervisor.uplink, 0)
        XCTAssertTrue(host.reasserting)
        XCTAssertTrue(host.cancelled.isEmpty)
        // The network returns: the engine restarts on it.
        network(wifi)
        host.answer(.ready(endpoint: "192.0.2.1", family: "IPv4"))
        XCTAssertEqual(host.engineStarts.count, 2)
        XCTAssertFalse(host.reasserting)
    }

    // MARK: - Settings

    func testARestartToTheSameServerKeepsTheSettings() {
        connected()
        XCTAssertEqual(host.settings, ["192.0.2.1"])
        restart(within: 10)
        host.answer(.ready(endpoint: "192.0.2.1", family: "IPv4"))
        XCTAssertEqual(host.settings, ["192.0.2.1"])
        XCTAssertEqual(host.engineStarts, ["192.0.2.1", "192.0.2.1"])
        XCTAssertTrue(stages.contains("settings_kept"))
    }

    func testARestartToAnotherServerAppliesNewSettings() {
        connected()
        restart(within: 10)
        host.answer(.ready(endpoint: "198.51.100.7", family: "IPv4"))
        XCTAssertEqual(host.settings, ["192.0.2.1", "198.51.100.7"])
        XCTAssertEqual(replies.first?["restarted"] as? Bool, true)
    }

    // MARK: - Failures

    func testAPermanentFailureTurnsTheVPNOff() {
        connected()
        host.engineResults = [.failed(code: "engine_config", durationMs: 3)]
        restart(within: 10)
        host.answer(.ready(endpoint: "192.0.2.1", family: "IPv4"))
        XCTAssertEqual(host.cancelled, ["engine_config"])
        XCTAssertEqual(replies.first?["failure"] as? String, "engine_config")
        XCTAssertEqual(host.released, 1)
    }

    func testAMissingProfileTurnsTheVPNOff() {
        connected()
        host.profile = nil
        restart(within: 10)
        XCTAssertEqual(host.cancelled, ["invalid_profile"])
    }

    func testAFailureARetryCanFixKeepsTheVPNOn() {
        connected()
        restart(within: 10)
        host.answer(.failed(reason: "refused"))
        XCTAssertEqual(replies.first?["failure"] as? String, "server_unreachable")
        XCTAssertTrue(host.cancelled.isEmpty)
        XCTAssertEqual(host.released, 0)
        let probes = host.probes.count
        host.advance(to: 60)
        XCTAssertEqual(host.probes.count, probes + 1)
    }

    func testAFailedFirstStartEndsTheStart() {
        begin()
        network(wifi)
        host.engineResults = [.failed(code: "engine_config", durationMs: 3)]
        host.answer(.ready(endpoint: "192.0.2.1", family: "IPv4"))
        XCTAssertEqual(finished, ["engine_config"])
        // The system ends the VPN after a failed start; the tunnel does not cancel it twice.
        XCTAssertTrue(host.cancelled.isEmpty)
        XCTAssertEqual(host.released, 1)
        XCTAssertTrue(supervisor.begin(budget: 25) { _ in })
    }

    func testASecondStartWhileRunningIsRefused() {
        connected()
        XCTAssertFalse(supervisor.begin(budget: 25) { _ in })
    }

    func testAStopEndsAStartInProgress() {
        begin()
        network(wifi)
        supervisor.stop(reason: 1)
        XCTAssertEqual(finished, ["stopped"])
        host.advance(to: 30)
        XCTAssertEqual(finished, ["stopped"])
    }
}
