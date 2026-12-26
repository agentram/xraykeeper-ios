import Foundation
import Network

/// Redacted start timeline of the provider. It holds stages, families and
/// durations only: no addresses, names or profile values.
final class ProviderTimeline {
    private(set) var events: [[String: Any]] = []
    private(set) var dropped = 0
    private var started = Date()
    var uplink: String?
    var endpointFamily: String?
    var restarts = 0
    /// The last failure, read by the app when the system does not pass the reason on.
    var failure: [String: Any]?

    func reset() {
        events.removeAll()
        dropped = 0
        started = Date()
        uplink = nil
        endpointFamily = nil
        restarts = 0
        failure = nil
    }

    func note(_ stage: String, _ detail: [String: Any] = [:]) {
        guard events.count < 80 else { dropped += 1; return }
        var event = detail
        event["stage"] = stage
        event["atUtc"] = TunnelDiagnostics.timestamp()
        event["sinceStartMs"] = Int(Date().timeIntervalSince(started) * 1000)
        events.append(event)
    }

    func json() -> [String: Any] {
        [
            "timeline": events, "droppedEvents": dropped,
            "uplink": uplink ?? NSNull(), "endpointFamily": endpointFamily ?? NSNull(),
            "restarts": restarts, "failure": failure ?? NSNull(),
            "mtu": 1280, "dnsServers": ["1.1.1.1 (Cloudflare)"],
            "ipv4DefaultRoute": true, "ipv6DefaultRoute": true,
            "savedAtUtc": TunnelDiagnostics.timestamp()
        ]
    }
}

/// The phone's network as the tunnel extension sees it.
struct TunnelPath<Interface> {
    /// The physical network that carries traffic, or nil when there is none.
    struct Uplink {
        let interface: Interface
        let index: UInt32
        /// `wifi`, `cellular`, `ethernet` or `other`.
        let kind: String
        /// Families and costs for the timeline: no names or addresses.
        let facts: [String: Any]
    }

    let uplink: Uplink?
    let status: String
}

/// What the endpoint check reports.
enum EndpointEvent: Equatable {
    case ready(endpoint: String, family: String)
    /// Connected, but without an IPv4 or IPv6 address.
    case noAddress
    case waiting(reason: String)
    case failed(reason: String)
}

enum EngineStart: Equatable {
    case started(durationMs: Int)
    case bridgeFailed
    case failed(code: String, durationMs: Int)
}

/// The system calls the supervisor makes. `PacketTunnelProvider` implements
/// them with Network Extension and the engine; tests use a fake on virtual time.
/// Every call and callback runs on the tunnel's one queue.
protocol TunnelHost: AnyObject {
    associatedtype Interface
    var reasserting: Bool { get set }
    func schedule(after seconds: TimeInterval, _ work: @escaping () -> Void)
    /// The current path, or nil once the tunnel stopped watching the network.
    func currentPath() -> TunnelPath<Interface>?
    /// The saved active profile link.
    func activeProfile() -> String?
    /// Connects to the endpoint on `interface` and reports until cancelled. Sends no profile data.
    func probeEndpoint(host: String, port: UInt16, on interface: Interface, report: @escaping (EndpointEvent) -> Void)
    func cancelEndpointProbe()
    /// Applies the tunnel's network settings for `endpoint`; `done(false)` when the system refused them.
    func applySettings(endpoint: String, done: @escaping (Bool) -> Void)
    func startEngine(link: String, endpoint: String, uplink index: UInt32) -> EngineStart
    func stopEngine()
    /// Turns the VPN off from the tunnel itself.
    func cancelTunnel(_ code: String)
    /// Stops watching the network and closes the packet bridge.
    func releaseResources()
    /// Saves the diagnostics, so the app can read them after the extension exits.
    func persist()
}

/**
 Starts the engine on the phone's current network and keeps it running. A
 change of network restarts the engine on the new one instead of stopping the
 VPN; the app can ask for a restart with another profile. Every start or
 restart ends at a deadline with one failure code (`TunnelFailureCode`).

 Rules:
 - A start ends at the app's deadline; a restart the app waits on keeps its
   deadline across network changes, a restart the tunnel starts itself gets a
   full budget.
 - A network loss counts only after `lossDelay`.
 - A restart to the same server keeps the network settings in place.
 - A failure that a retry cannot fix turns the VPN off; any other failure of a
   VPN that already worked keeps it on and retries after the check interval.
 */
final class TunnelSupervisor<Host: TunnelHost> {
    typealias Interface = Host.Interface
    /// Short drops while the radio switches are common: act only on a loss that lasts this long.
    static var lossDelay: TimeInterval { 1 }

    let timeline = ProviderTimeline()
    private unowned let host: Host
    /// The system's start handler until the first start ends; called with nil or a failure code.
    private var completion: ((String?) -> Void)?
    /// Replies to restart requests from the app, answered when the restart ends.
    private var replies: [([String: Any]) -> Void] = []
    private var active = false
    /// Identifies the current start or restart; an older one stops reporting.
    private var generation = UUID()
    private var deadline = UUID()
    /// The app is waiting on this restart with its own deadline; a network change must not extend it.
    /// A restart the extension started itself gets a full budget on every network change.
    private var appDeadline = false
    /// The endpoint of the network settings in place, so a restart to the same server keeps them.
    private var appliedEndpoint: String?
    /// A pending check that a lost network is still lost.
    private var lossCheck: UUID?
    private(set) var uplink: UInt32 = 0
    private var uplinkInterface: Interface?
    private(set) var engineRunning = false
    private(set) var restarting = false
    private var lastWaiting: String?

    init(host: Host) { self.host = host }

    /// The system starts the VPN. Returns false when a start or a running VPN already holds the tunnel.
    func begin(budget: TimeInterval, completion: @escaping (String?) -> Void) -> Bool {
        guard self.completion == nil, !active else { return false }
        active = true
        self.completion = completion
        timeline.reset()
        timeline.note("start", ["budgetMs": Int(budget * 1000)])
        armDeadline(budget)
        return true
    }

    // MARK: - Network

    func pathChanged(_ path: TunnelPath<Interface>) {
        guard active else { return }
        guard let physical = path.uplink else {
            guard uplink != 0, lossCheck == nil else { return }
            let token = UUID()
            lossCheck = token
            host.schedule(after: Self.lossDelay) { [weak self] in
                guard let self, self.lossCheck == token else { return }
                self.lossCheck = nil
                guard let current = self.host.currentPath() else { return }
                self.networkLost(current)
            }
            return
        }
        lossCheck = nil
        guard physical.index != uplink else { return }
        if uplink != 0 { timeline.note("route_changed", ["status": path.status]) }
        uplink = physical.index
        uplinkInterface = physical.interface
        timeline.uplink = physical.kind
        timeline.note("uplink", physical.facts.merging(["interface": physical.kind]) { $1 })
        if completion == nil {
            // The network changed or came back while the VPN was on: restart on it within one budget,
            // unless a restart the app is waiting on already has its deadline.
            if !restarting { timeline.restarts += 1 }
            restarting = true
            host.reasserting = true
            if !appDeadline { armDeadline(ConnectionPolicy.connectBudget) }
        }
        bringUp(interface: physical.interface, index: physical.index)
    }

    private func networkLost(_ path: TunnelPath<Interface>) {
        guard uplink != 0, path.uplink == nil else { return }
        // No network: stop the engine and wait. The VPN stays on, so traffic does not leak.
        timeline.note("route_changed", ["status": path.status])
        uplink = 0
        uplinkInterface = nil
        generation = UUID()
        stopEngine()
        if completion == nil {
            restarting = true
            host.reasserting = true
        }
    }

    // MARK: - Start and restart

    /// Ends the current start or restart at the deadline unless it finished.
    private func armDeadline(_ seconds: TimeInterval) {
        let token = UUID()
        deadline = token
        host.schedule(after: seconds) { [weak self] in
            guard let self, self.deadline == token, self.completion != nil || self.restarting else { return }
            self.appDeadline = false
            let code = self.uplink == 0 ? "network_missing"
                : (self.lastWaiting?.hasPrefix("dns") == true ? "endpoint_dns" : "connect_timeout")
            self.timeline.note("start_timeout", ["afterMs": Int(seconds * 1000)])
            self.generation = UUID()
            self.host.cancelEndpointProbe()
            self.down(code, keepWaiting: self.uplink == 0)
        }
    }

    private func bringUp(interface: Interface, index: UInt32) {
        stopEngine()
        let run = UUID()
        generation = run
        lastWaiting = nil
        guard let link = host.activeProfile(),
              let url = URLComponents(string: link), let name = url.host,
              let port = url.port.flatMap(UInt16.init(exactly:)), port > 0 else {
            timeline.note("profile_unavailable")
            down("invalid_profile")
            return
        }
        let probeStarted = Date()
        timeline.note("endpoint_probe", ["hostKind": Self.hostKind(name)])
        host.probeEndpoint(host: name, port: port, on: interface) { [weak self] event in
            guard let self, self.generation == run else { return }
            let ms = Int(Date().timeIntervalSince(probeStarted) * 1000)
            switch event {
            case let .ready(endpoint, family):
                self.timeline.endpointFamily = family
                self.timeline.note("endpoint_ok", ["durationMs": ms, "family": family])
                self.host.cancelEndpointProbe()
                self.configure(run: run, index: index, link: link, endpoint: endpoint)
            case .noAddress:
                self.timeline.note("endpoint_failed", ["durationMs": ms, "reason": "no_address"])
                self.down("server_unreachable")
            case let .failed(reason):
                self.timeline.note("endpoint_failed", ["durationMs": ms, "reason": reason])
                self.down(reason.hasPrefix("dns") ? "endpoint_dns" : "server_unreachable")
            case let .waiting(reason):
                // Network.framework keeps trying; the deadline ends the attempt.
                self.lastWaiting = reason
                self.timeline.note("endpoint_waiting", ["reason": reason])
            }
        }
    }

    private func configure(run: UUID, index: UInt32, link: String, endpoint: String) {
        // New settings make the system rebuild routes and can report a path change of
        // their own; a restart to the same server keeps the settings in place.
        if appliedEndpoint == endpoint {
            timeline.note("settings_kept")
            startEngine(index: index, link: link, endpoint: endpoint)
            return
        }
        appliedEndpoint = nil
        host.applySettings(endpoint: endpoint) { [weak self] applied in
            guard let self, self.generation == run else { return }
            guard applied else {
                self.timeline.note("settings_failed")
                self.down("tun_failed")
                return
            }
            self.appliedEndpoint = endpoint
            self.timeline.note("settings_applied")
            self.startEngine(index: index, link: link, endpoint: endpoint)
        }
    }

    private func startEngine(index: UInt32, link: String, endpoint: String) {
        switch host.startEngine(link: link, endpoint: endpoint, uplink: index) {
        case .bridgeFailed:
            timeline.note("bridge_failed")
            down("tun_failed")
        case let .failed(code, ms):
            timeline.note("engine_failed", ["code": code, "durationMs": ms])
            down(TunnelFailureCode.all.contains(code) ? code : "engine_start")
        case let .started(ms):
            timeline.note("engine_started", ["durationMs": ms])
            engineRunning = true
            up()
        }
    }

    /// The current start or restart worked.
    private func up() {
        deadline = UUID()
        appDeadline = false
        timeline.failure = nil
        if let finish = completion {
            completion = nil
            finish(nil)
        } else {
            restarting = false
            host.reasserting = false
        }
        reply(["restarted": true])
        host.persist()
    }

    /// The current start or restart did not work. A first start ends the VPN;
    /// a VPN that already worked stays on and retries after the check interval.
    private func down(_ code: String, keepWaiting: Bool = false) {
        deadline = UUID()
        appDeadline = false
        timeline.failure = ["code": code, "atUtc": TunnelDiagnostics.timestamp()]
        if let finish = completion {
            completion = nil
            timeline.note("failed", ["reason": code, "duringStart": true])
            reply(["failure": code])
            cleanup()
            host.persist()
            finish(code)
            return
        }
        timeline.note("failed", ["reason": code, "duringStart": false])
        generation = UUID()
        host.cancelEndpointProbe()
        stopEngine()
        reply(["failure": code])
        host.persist()
        if ConnectionPolicy.permanent.contains(code) {
            // Retrying cannot fix this: turn the VPN off so the app shows the reason.
            cleanup()
            host.cancelTunnel(code)
            return
        }
        guard !keepWaiting else { return }
        restarting = false
        host.reasserting = false
        let run = generation
        host.schedule(after: ConnectionPolicy.checkInterval) { [weak self] in
            guard let self, self.generation == run, !self.restarting, !self.engineRunning,
                  self.active, let interface = self.uplinkInterface else { return }
            self.restart(interface: interface, deadline: ConnectionPolicy.connectBudget)
        }
    }

    private func restart(interface: Interface, deadline seconds: TimeInterval) {
        timeline.restarts += 1
        restarting = true
        host.reasserting = true
        armDeadline(seconds)
        bringUp(interface: interface, index: uplink)
    }

    /// The app asks for a restart with the saved active profile within `seconds`.
    /// `answer` gets `restarted: true` or the failure code when the restart ends.
    func restartRequested(within seconds: TimeInterval, answer: @escaping ([String: Any]) -> Void) {
        replies.append(answer)
        // A start in progress answers when it ends; otherwise restart with the saved profile.
        guard completion == nil else { return }
        timeline.note("restart_requested")
        // Set first: a restart that ends at once clears it again.
        appDeadline = true
        if let interface = uplinkInterface, uplink != 0 {
            restart(interface: interface, deadline: seconds)
        } else {
            restarting = true
            host.reasserting = true
            armDeadline(seconds)
        }
    }

    /// The system stops the VPN.
    func stop(reason: Int) {
        timeline.note("stop", ["reason": reason])
        if let finish = completion {
            completion = nil
            finish("stopped")
        }
        cleanup()
        host.persist()
    }

    private func reply(_ object: [String: Any]) {
        let waiting = replies
        replies = []
        waiting.forEach { $0(object) }
    }

    private func stopEngine() {
        host.cancelEndpointProbe()
        guard engineRunning else { return }
        host.stopEngine()
        engineRunning = false
    }

    private func cleanup() {
        active = false
        generation = UUID()
        deadline = UUID()
        appDeadline = false
        lossCheck = nil
        appliedEndpoint = nil
        uplink = 0
        uplinkInterface = nil
        restarting = false
        stopEngine()
        host.releaseResources()
        reply(["failure": "stopped"])
    }

    static func hostKind(_ host: String) -> String {
        if IPv4Address(host) != nil { return "ipv4" }
        if IPv6Address(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))) != nil { return "ipv6" }
        return "name"
    }
}
