import Foundation
import NetworkExtension

/// The system VPN as the connection loop sees it. `SystemTunnel` drives the
/// real Network Extension; tests and the simulator fixture use fakes.
@MainActor
protocol TunnelControl: AnyObject {
    /// True while the system VPN is up or restoring itself.
    var isRunning: Bool { get }
    /// True when the phone has Wi-Fi, mobile data or another network.
    var hasNetwork: Bool { get }
    func waitForNetwork() async throws
    /// Saves the VPN configuration. iOS may ask the user first, so this runs before the budget starts.
    func prepare() async throws
    /// Starts the VPN and returns once it is up; throws `ConnectFailure` with the tunnel's reason.
    func start(within: TimeInterval) async throws
    /// Restarts the engine of the running VPN with the saved active profile; the route stays.
    func restart(within: TimeInterval) async throws
    /// One HTTPS check through the VPN.
    func probe(within: TimeInterval) async -> Bool
    /// Why a check failed: `server_unreachable` when the server never accepted a connection, else `probe_failed`.
    func probeFailure() async -> String
    func stop() async
}

@MainActor
protocol LoopClock: AnyObject {
    var now: Date { get }
    func sleep(_ seconds: TimeInterval) async throws
}

struct ConnectFailure: Error, Equatable {
    let code: String
}

final class SystemClock: LoopClock {
    var now: Date { .now }
    func sleep(_ seconds: TimeInterval) async throws {
        guard seconds > 0 else { return try Task.checkCancellation() }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

enum LoopMode: String {
    case connect, switchProfile = "switch", reconnect
}

enum LoopState: Equatable {
    case off
    /// No network yet; the budget starts once there is one.
    case waitingForNetwork(LoopMode)
    /// Starting or restarting the tunnel.
    case reaching(LoopMode)
    /// The tunnel is up; checking that sites open through it.
    case checking(LoopMode)
    /// The phone's network changed and the tunnel restarts on the new one.
    case networkChanged
    case connected(checkedAt: Date)
    /// The VPN stays on, sites do not open through it, quiet retries continue.
    case problem(code: String)
    /// A connect or switch did not work and the VPN is off.
    case failed(code: String, mode: LoopMode)
}

/**
 Runs one connect, switch or reconnect within `ConnectionPolicy.connectBudget`
 and checks a working VPN every `checkInterval`. Until a check has passed a run
 is a connect; a profile other than the one that last worked is a switch; the
 same profile is a reconnect. A connect or switch that does not work turns the
 VPN off. A VPN that already worked keeps its route, shows the problem and
 retries quietly.
 */
@MainActor
final class ConnectionLoop {
    private(set) var state: LoopState = .off {
        didSet { if state != oldValue { onChange(state) } }
    }
    var onChange: (LoopState) -> Void = { _ in }
    /// The profile whose check last passed while the VPN stayed on.
    private(set) var verifiedProfile: String?
    private(set) var runningProfile: String?

    private let control: TunnelControl
    private let clock: LoopClock
    private var run: Task<Void, Never>?
    private var generation = 0
    private var attemptingRun: Int?
    /// The loop took over a VPN that the system was still starting; the check runs once it is up.
    private var adopted = false
    /// True while the current run starts, restarts or stops the tunnel itself.
    /// A run that ended, for example in a failure, no longer owns the tunnel.
    var attempting: Bool { attemptingRun == generation && run != nil }

    init(control: TunnelControl, clock: LoopClock) {
        self.control = control
        self.clock = clock
    }

    var active: Bool {
        switch state {
        case .off, .failed: return false
        default: return true
        }
    }

    /// Connects with `profile`, or switches a running VPN to it.
    func start(profile: String) {
        if !control.isRunning { verifiedProfile = nil }
        let mode: LoopMode = verifiedProfile == nil ? .connect : (verifiedProfile == profile ? .reconnect : .switchProfile)
        runningProfile = profile
        launch { [weak self] in try await self?.connect(mode) }
        // The run owns the tunnel from now on: its own restarts are not network changes.
        attemptingRun = generation
    }

    /// Takes over a VPN that is already on, for example after the app starts.
    func attach(profile: String?) {
        guard !active else { return }
        verifiedProfile = profile
        runningProfile = profile
        launch { [weak self] in
            guard let self else { return }
            self.set(.checking(.reconnect))
            try await self.monitor(firstCheckAfter: 0)
        }
    }

    /// The tunnel restarts on its own after the phone's network changed. A
    /// restart the loop asked for itself is not a network change.
    func networkChanged() {
        guard active, !attempting, state != .networkChanged else { return }
        cancelRun()
        // Set at once: the system may report the tunnel back before any task runs.
        state = .networkChanged
    }

    /// The system reported a status of the VPN: on a change, or when the app opens.
    /// A VPN the app did not start, or started before it was closed, is taken over
    /// in the state it is in, so Home shows it with Disconnect.
    func systemStatus(_ status: NEVPNStatus, profile: String?) {
        switch status {
        case .connected:
            // A run the user started meanwhile checks the tunnel itself.
            if waitsForTunnel { if !attempting { tunnelRestored() } }
            else if !active && !attempting { attach(profile: profile) }
        case .reasserting:
            if active { networkChanged() }
            else if !attempting { adopt(profile: profile, state: .networkChanged) }
        case .connecting:
            if !active && !attempting { adopt(profile: profile, state: .reaching(.connect)) }
        default:
            break
        }
    }

    /// True while the system brings the tunnel up and the loop waits to check it.
    var waitsForTunnel: Bool { state == .networkChanged || adopted }

    private func adopt(profile: String?, state next: LoopState) {
        cancelRun()
        // A tunnel that is reasserting worked before; one that is still connecting has not yet.
        // Either way the app did not start it, so like `attach` a failed check keeps it on and retries.
        verifiedProfile = next == .networkChanged ? profile : nil
        runningProfile = profile
        adopted = true
        state = next
    }

    /// The tunnel is up again after it restored itself; check it now.
    func tunnelRestored() {
        guard waitsForTunnel else { return }
        launch { [weak self] in
            guard let self else { return }
            self.set(.checking(.reconnect))
            try await self.monitor(firstCheckAfter: 0)
        }
    }

    /// The app returns to the screen: a check older than the interval runs now.
    func resumeChecks() {
        guard case let .connected(checkedAt) = state,
              clock.now.timeIntervalSince(checkedAt) >= ConnectionPolicy.checkInterval else { return }
        launch { [weak self] in try await self?.monitor(firstCheckAfter: 0) }
    }

    /// The VPN went off without a request from the app. A known reason is shown.
    func tunnelStopped(code: String?) {
        guard active, !attempting else { return }
        cancelRun()
        let mode: LoopMode = verifiedProfile == nil ? .connect : .reconnect
        verifiedProfile = nil
        runningProfile = nil
        state = code.map { .failed(code: $0, mode: mode) } ?? .off
    }

    /// Turns the VPN off.
    func stop() async {
        cancelRun()
        verifiedProfile = nil
        runningProfile = nil
        state = .off
        await control.stop()
    }

    /// Forgets a failure shown to the user.
    func dismissFailure() {
        if case .failed = state { state = .off }
    }

    #if DEBUG
    /// Shows a state without a run, for the UI fixture.
    func present(_ next: LoopState, running: String?) {
        cancelRun()
        runningProfile = running
        verifiedProfile = running
        state = next
    }
    #endif

    // MARK: - Runs

    private func cancelRun() {
        generation += 1
        adopted = false
        run?.cancel()
        run = nil
    }

    private func launch(_ body: @escaping () async throws -> Void) {
        cancelRun()
        let mine = generation
        run = Task { [weak self] in
            do { try await body() } catch {}
            if let self, self.generation == mine { self.run = nil }
        }
    }

    /// Changes the state only for the run that is still current.
    private func set(_ next: LoopState) {
        guard !Task.isCancelled else { return }
        state = next
    }

    private func connect(_ mode: LoopMode) async throws {
        do {
            if !control.isRunning { try await control.prepare() }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            runningProfile = nil
            set(.failed(code: (error as? ConnectFailure)?.code ?? "service_failed", mode: mode))
            return
        }
        var issue: String?
        repeat {
            if !control.hasNetwork {
                // The run still owns the tunnel while it waits, also after an attempt ended.
                attemptingRun = generation
                set(.waitingForNetwork(mode))
                try await control.waitForNetwork()
            }
            issue = try await attempts(mode, quiet: false)
        } while issue == "network_missing" && !control.hasNetwork
        guard let issue else {
            verifiedProfile = runningProfile
            set(.connected(checkedAt: clock.now))
            return try await monitor(firstCheckAfter: ConnectionPolicy.checkInterval)
        }
        if mode == .reconnect && !ConnectionPolicy.permanent.contains(issue) {
            try await keepTrying(issue)
            return try await monitor(firstCheckAfter: ConnectionPolicy.checkInterval)
        }
        try await turnOff(issue, mode)
    }

    /// Ends a run that cannot work: the VPN goes off so the regular internet works.
    private func turnOff(_ issue: String, _ mode: LoopMode) async throws {
        // The stop is the run's own: its status change is not a stop from outside.
        attemptingRun = generation
        await control.stop()
        try Task.checkCancellation()
        verifiedProfile = nil
        runningProfile = nil
        set(.failed(code: issue, mode: mode))
    }

    /// Tries until a check passes or the budget is spent. Returns nil on success, else the last reason.
    private func attempts(_ mode: LoopMode, quiet: Bool) async throws -> String? {
        let mine = generation
        attemptingRun = mine
        defer { if attemptingRun == mine { attemptingRun = nil } }
        let started = clock.now
        var issue = "connect_timeout"
        var index = 0
        func elapsed() -> TimeInterval { clock.now.timeIntervalSince(started) }
        while true {
            guard let pause = ConnectionPolicy.pause(before: index, elapsed: elapsed(), lastIssue: index == 0 ? nil : issue)
            else { return issue }
            try await clock.sleep(pause)
            index += 1
            if !quiet { set(.reaching(mode)) }
            do {
                let left = ConnectionPolicy.remaining(elapsed())
                if control.isRunning { try await control.restart(within: left) }
                else { try await control.start(within: left) }
                try Task.checkCancellation()
                if !quiet { set(.checking(mode)) }
                let probeLeft = min(ConnectionPolicy.probeTimeout, ConnectionPolicy.remaining(elapsed()))
                guard probeLeft >= 1 else { return "connect_timeout" }
                if await control.probe(within: probeLeft) {
                    try Task.checkCancellation()
                    return nil
                }
                try Task.checkCancellation()
                issue = await control.probeFailure()
            } catch let failure as ConnectFailure {
                issue = failure.code
            }
            try Task.checkCancellation()
            if elapsed() >= ConnectionPolicy.connectBudget { return issue }
        }
    }

    /// Checks a working VPN. Two failed checks in a row lead to one reconnect,
    /// then to a problem with quiet retries.
    private func monitor(firstCheckAfter first: TimeInterval) async throws {
        var wait = first
        while true {
            try await clock.sleep(wait)
            wait = ConnectionPolicy.checkInterval
            if try await check() { continue }
            try await clock.sleep(ConnectionPolicy.recheckDelay)
            if try await check() { continue }
            if let issue = try await attempts(.reconnect, quiet: false) {
                if ConnectionPolicy.permanent.contains(issue) { return try await turnOff(issue, .reconnect) }
                try await keepTrying(issue)
            } else {
                verifiedProfile = runningProfile
                set(.connected(checkedAt: clock.now))
            }
        }
    }

    private func check() async throws -> Bool {
        let passed = await control.probe(within: ConnectionPolicy.probeTimeout)
        try Task.checkCancellation()
        if passed {
            verifiedProfile = runningProfile
            set(.connected(checkedAt: clock.now))
        }
        return passed
    }

    /// Shows the problem and retries every interval until a run works.
    private func keepTrying(_ first: String) async throws {
        var issue = first
        while true {
            set(.problem(code: issue))
            try await clock.sleep(ConnectionPolicy.checkInterval)
            guard let next = try await attempts(.reconnect, quiet: true) else {
                verifiedProfile = runningProfile
                set(.connected(checkedAt: clock.now))
                return
            }
            if ConnectionPolicy.permanent.contains(next) { return try await turnOff(next, .reconnect) }
            issue = next
        }
    }
}

/// The one reason shown to the user for a detailed failure code.
enum FailureReason: Equatable {
    case noInternet, serverNotFound, serverNotAnswering, sitesDoNotOpen, blockedByPhone, otherVpn, profileUnusable, permission, other

    init(code: String?) {
        switch code {
        case "network_missing": self = .noInternet
        case "endpoint_dns": self = .serverNotFound
        case "server_unreachable", "connect_timeout", "engine_start", "engine_busy": self = .serverNotAnswering
        case "probe_failed": self = .sitesDoNotOpen
        case "socket_protection": self = .blockedByPhone
        case "vpn_revoked": self = .otherVpn
        case "invalid_profile", "engine_config", "profile_changed": self = .profileUnusable
        case "permission_denied": self = .permission
        default: self = .other
        }
    }

    /// Failures after which another profile may help.
    var suggestsAnotherProfile: Bool {
        [.serverNotFound, .serverNotAnswering, .sitesDoNotOpen, .profileUnusable].contains(self)
    }

    var message: String {
        switch self {
        case .noInternet: return "Waiting for internet. Turn on Wi-Fi or mobile data."
        case .serverNotFound: return "Could not find the server."
        case .serverNotAnswering: return "The server did not answer in 25 seconds."
        case .sitesDoNotOpen: return "The server answers, but sites do not open through it."
        case .blockedByPhone: return "Phone settings blocked the VPN on this network."
        case .otherVpn: return "Another VPN app took over, or the VPN was turned off in Settings."
        case .profileUnusable: return "This profile could not start. Ask for a new code or link."
        case .permission: return "Allow the VPN configuration when iOS asks, then try again."
        case .other: return "Could not start the connection. Try again."
        }
    }
}

extension MobileProfile {
    /// Plain XHTTP without VLESS encryption: it works, but traffic is not encrypted.
    var unencrypted: Bool {
        let query = connectionLink.split(separator: "?", maxSplits: 1).dropFirst().first ?? ""
        let items = query.split(separator: "&")
        return items.contains("type=xhttp") && items.contains("encryption=none") && !items.contains { $0.hasPrefix("security=tls") || $0.hasPrefix("security=reality") }
    }
}

enum ProfileOrder {
    /// The next profile to offer after `failed`, in list order. Encrypted
    /// profiles come first; an unencrypted one only when nothing else is left.
    static func next(after failed: String?, in profiles: [MobileProfile]) -> MobileProfile? {
        guard profiles.count > 1 else { return nil }
        let index = profiles.firstIndex { $0.id == failed } ?? -1
        let order = (1...profiles.count).map { profiles[(index + $0 + profiles.count) % profiles.count] }
            .filter { $0.id != failed }
        return order.first { !$0.unencrypted } ?? order.first
    }
}
