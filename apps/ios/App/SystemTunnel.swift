import Foundation
import Network
import NetworkExtension

/// Drives the XrayKeeper Tunnel VPN configuration and its packet tunnel extension.
@MainActor
final class SystemTunnel: TunnelControl {
    /// The packet tunnel extension inside this app: the app's bundle ID plus `.PacketTunnel`.
    static let provider = (Bundle.main.bundleIdentifier ?? "io.github.agentram.xraykeeper.tunnel") + ".PacketTunnel"

    private(set) var manager: NETunnelProviderManager?
    private let path = NWPathMonitor()
    private let network = NetworkGate()
    private let probe: (TimeInterval) async -> Bool

    init(probe: @escaping (TimeInterval) async -> Bool = SystemTunnel.probeInternet) {
        self.probe = probe
        path.pathUpdateHandler = { [weak self] update in
            Task { @MainActor in self?.pathChanged(update.status == .satisfied) }
        }
        path.start(queue: DispatchQueue(label: "io.github.agentram.xraykeeper.tunnel.path"))
    }

    deinit { path.cancel() }

    func load() async throws {
        manager = try await NETunnelProviderManager.loadAllFromPreferences().first {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.provider
        }
    }

    var status: NEVPNStatus { manager?.connection.status ?? .invalid }

    var isRunning: Bool { [.connecting, .connected, .reasserting].contains(status) }

    var hasNetwork: Bool { network.satisfied }

    private func pathChanged(_ satisfied: Bool) { network.update(satisfied) }

    func waitForNetwork() async throws { try await network.wait() }

    func prepare() async throws {
        let tunnel = manager ?? NETunnelProviderManager()
        let configuration = NETunnelProviderProtocol()
        configuration.providerBundleIdentifier = Self.provider
        configuration.serverAddress = "XrayKeeper Tunnel"
        tunnel.protocolConfiguration = configuration
        tunnel.localizedDescription = "XrayKeeper Tunnel"
        tunnel.isEnabled = true
        do {
            try await tunnel.saveToPreferences()
            try await tunnel.loadFromPreferences()
        } catch {
            let denied = (error as NSError).domain == NEVPNErrorDomain
                && (error as NSError).code == NEVPNError.configurationReadWriteFailed.rawValue
            throw ConnectFailure(code: denied ? "permission_denied" : "service_failed")
        }
        manager = tunnel
    }

    func start(within budget: TimeInterval) async throws {
        guard let manager else { throw ConnectFailure(code: "service_failed") }
        let connection = manager.connection
        let started = Date.now
        let deadline = started.addingTimeInterval(budget)
        if connection.status == .disconnecting {
            // A stop still in progress would swallow the start.
            _ = await settle(connection, within: min(5, budget), until: [.disconnected, .invalid])
            try Task.checkCancellation()
            guard connection.status != .disconnecting else { throw ConnectFailure(code: "connect_timeout") }
        }
        if connection.status == .disconnected || connection.status == .invalid {
            // The extension gets slightly less time so its own reason arrives within the budget.
            let providerBudget = max(1, deadline.timeIntervalSinceNow - ConnectionPolicy.systemMargin)
            do {
                try connection.startVPNTunnel(options: [
                    ConnectionPolicy.budgetOption: NSNumber(value: Int(providerBudget * 1000))
                ])
            } catch {
                throw ConnectFailure(code: "service_failed")
            }
        }
        switch await settle(connection, within: max(0, deadline.timeIntervalSinceNow)) {
        case .connected, .reasserting:
            return
        case .connecting:
            try Task.checkCancellation()
            connection.stopVPNTunnel()
            throw ConnectFailure(code: "connect_timeout")
        default:
            try Task.checkCancellation()
            throw ConnectFailure(code: await lastFailure(connection, since: started) ?? "server_unreachable")
        }
    }

    func restart(within budget: TimeInterval) async throws {
        guard let session = manager?.connection as? NETunnelProviderSession else {
            throw ConnectFailure(code: "service_failed")
        }
        let deadline = Date.now.addingTimeInterval(budget)
        if session.status == .connecting {
            let settled = await settle(session, within: budget)
            try Task.checkCancellation()
            guard settled == .connected || settled == .reasserting else {
                return try await start(within: max(1, deadline.timeIntervalSinceNow))
            }
        }
        let left = deadline.timeIntervalSinceNow
        guard left >= 1 else { throw ConnectFailure(code: "connect_timeout") }
        let providerBudget = max(1, left - ConnectionPolicy.systemMargin)
        let reply = try await send(TunnelDiagnostics.restartMessage(within: providerBudget), to: session, within: left)
        if reply?["restarted"] as? Bool == true { return }
        throw ConnectFailure(code: (reply?["failure"] as? String) ?? "connect_timeout")
    }

    func probe(within seconds: TimeInterval) async -> Bool {
        await probe(seconds)
    }

    func probeFailure() async -> String {
        guard let session = manager?.connection as? NETunnelProviderSession, session.status == .connected,
              let reply = try? await send(Data(TunnelDiagnostics.Command.snapshot.rawValue.utf8), to: session, within: 3),
              let engine = reply["engine"] as? [String: Any] else { return "probe_failed" }
        return Self.probeFailure(engine: engine)
    }

    /// The server never accepted a connection when no carrier dial of the last engine session succeeded.
    nonisolated static func probeFailure(engine: [String: Any]) -> String {
        guard let sessions = engine["sessions"] as? [[String: Any]],
              let dials = sessions.last?["carrierDials"] as? [String: Any] else { return "probe_failed" }
        if (dials["connected"] as? Int ?? 0) > 0 { return "probe_failed" }
        if (dials["socket_protection"] as? Int ?? 0) > 0 { return "socket_protection" }
        return "server_unreachable"
    }

    func stop() async {
        guard let connection = manager?.connection,
              connection.status != .disconnected, connection.status != .invalid else { return }
        connection.stopVPNTunnel()
        _ = await settle(connection, within: 5, until: [.disconnected, .invalid])
    }

    /// The reason the extension gave for its last stop.
    func lastFailure(_ connection: NEVPNConnection? = nil, since: Date) async -> String? {
        guard let connection = connection ?? manager?.connection else { return nil }
        let error: Error? = await withCheckedContinuation { done in
            connection.fetchLastDisconnectError { done.resume(returning: $0) }
        }
        if let code = TunnelFailureCode.code(error) { return code }
        if let stored = Self.storedFailure(since: since) { return stored }
        guard let error = error as NSError?, error.domain == NEVPNConnectionErrorDomain else { return nil }
        switch NEVPNConnectionError(rawValue: error.code) {
        case .noNetworkAvailable?: return "network_missing"
        case .serverAddressResolutionFailed?: return "endpoint_dns"
        case .serverNotResponding?, .serverDead?, .serverDisconnected?: return "server_unreachable"
        case .pluginDisabled?, .configurationNotFound?: return "vpn_revoked"
        default: return nil
        }
    }

    /// The failure the extension saved with its diagnostics, if it is newer than `since`.
    private static func storedFailure(since: Date) -> String? {
        guard let data = try? AccessStorage.read(TunnelDiagnostics.storageKey),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let provider = object["provider"] as? [String: Any],
              let failure = provider["failure"] as? [String: Any],
              let code = failure["code"] as? String, TunnelFailureCode.all.contains(code),
              let at = (failure["atUtc"] as? String).flatMap(Self.parseTimestamp),
              at >= since.addingTimeInterval(-1) else { return nil }
        return code
    }

    private static func parseTimestamp(_ text: String) -> Date? {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format.date(from: text)
    }

    /// Waits until the status leaves the transitional states or the time is up.
    private func settle(_ connection: NEVPNConnection, within seconds: TimeInterval,
                        until done: Set<NEVPNStatus> = [.connected, .disconnected, .invalid]) async -> NEVPNStatus {
        let deadline = Date.now.addingTimeInterval(seconds)
        while !done.contains(connection.status), Date.now < deadline, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return connection.status
    }

    func send(_ message: Data, to session: NETunnelProviderSession,
              within seconds: TimeInterval) async throws -> [String: Any]? {
        // The extension may never answer: the reply, the timer and a cancel race for one resume.
        let once = OnceReply()
        let reply: Data? = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                once.arm(continuation)
                DispatchQueue.global().asyncAfter(deadline: .now() + max(0, seconds)) {
                    once.finish(.failure(ConnectFailure(code: "connect_timeout")))
                }
                do {
                    try session.sendProviderMessage(message) { once.finish(.success($0)) }
                } catch {
                    once.finish(.failure(ConnectFailure(code: "service_failed")))
                }
            }
        } onCancel: {
            once.finish(.failure(CancellationError()))
        }
        return reply.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }

    /// HTTPS checks through the VPN to two independent targets; one success is enough.
    nonisolated static func probeInternet(within seconds: TimeInterval) async -> Bool {
        let targets = ["https://www.gstatic.com/generate_204", "https://cp.cloudflare.com/generate_204"]
            .compactMap(URL.init(string:))
        return await withTaskGroup(of: Bool.self) { group in
            for target in targets { group.addTask { await check(target, within: seconds) } }
            for await passed in group where passed {
                group.cancelAll()
                return true
            }
            return false
        }
    }

    nonisolated private static func check(_ endpoint: URL, within seconds: TimeInterval) async -> Bool {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = seconds
        config.timeoutIntervalForResource = seconds
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "HEAD"
        let response = try? await session.data(for: request).1 as? HTTPURLResponse
        return response?.statusCode == 204 && response?.url == endpoint
    }
}

/// Holds connects until the phone has a network. A cancelled wait ends at once,
/// so a cancelled connect or profile switch does not wake later and race a newer one.
@MainActor
final class NetworkGate {
    private(set) var satisfied = true
    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var nextID = 0

    func update(_ satisfied: Bool) {
        self.satisfied = satisfied
        guard satisfied else { return }
        let waiting = waiters.values
        waiters = [:]
        waiting.forEach { $0.resume() }
    }

    func wait() async throws {
        while !satisfied {
            let id = nextID
            nextID += 1
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled { continuation.resume() } else { waiters[id] = continuation }
                }
            } onCancel: {
                Task { @MainActor in self.release(id) }
            }
            try Task.checkCancellation()
        }
    }

    private func release(_ id: Int) {
        waiters.removeValue(forKey: id)?.resume()
    }
}

/// Resumes a provider-message continuation exactly once.
final class OnceReply: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data?, Error>?
    private var early: Result<Data?, Error>?

    func arm(_ continuation: CheckedContinuation<Data?, Error>) {
        lock.lock()
        if let early {
            lock.unlock()
            continuation.resume(with: early)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func finish(_ result: Result<Data?, Error>) {
        lock.lock()
        guard early == nil else { lock.unlock(); return }
        early = result
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(with: result)
    }
}
