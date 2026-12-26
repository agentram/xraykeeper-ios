import Darwin
import Foundation
import MobileCore
import Network
import NetworkExtension

/// The bridge calls this for sockets to the single allowed Xray endpoint.
private final class Uplink: NSObject, AndroidbridgeSocketProtectorProtocol {
    private let index: UInt32
    init(index: UInt32) { self.index = index }

    func protect(_ fd: Int32) -> Bool {
        var address = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        guard withUnsafeMutablePointer(to: &address, {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }) == 0 else { return false }
        var value = index
        switch Int32(address.ss_family) {
        case AF_INET:
            return setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &value, socklen_t(MemoryLayout<UInt32>.size)) == 0
        case AF_INET6:
            return setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &value, socklen_t(MemoryLayout<UInt32>.size)) == 0
        default:
            return false
        }
    }
}

/**
 The packet tunnel extension. `TunnelSupervisor` holds the start, restart and
 failure rules; this class gives it the network, the settings and the engine.
 */
final class PacketTunnelProvider: NEPacketTunnelProvider, TunnelHost {
    private let queue = DispatchQueue(label: "org.xraykeeper.packet-tunnel")
    private lazy var supervisor = TunnelSupervisor(host: self)
    private var monitor: NWPathMonitor?
    private var bridge: PacketBridge?
    private var endpointProbe: NWConnection?

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        queue.async { [self] in
            let started = self.monitor == nil && self.supervisor.begin(budget: ConnectionPolicy.startDeadline(options)) {
                completionHandler($0.map(TunnelFailureCode.error))
            }
            guard started else {
                completionHandler(TunnelFailureCode.error("engine_busy"))
                return
            }
            let monitor = NWPathMonitor()
            self.monitor = monitor
            monitor.pathUpdateHandler = { [weak self, weak monitor] path in
                guard let self, let monitor, self.monitor === monitor else { return }
                self.supervisor.pathChanged(Self.reading(path))
            }
            monitor.start(queue: self.queue)
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        queue.async {
            self.supervisor.stop(reason: reason.rawValue)
            completionHandler()
        }
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        queue.async { [self] in
            if let seconds = TunnelDiagnostics.restartDeadline(messageData) {
                self.supervisor.restartRequested(within: seconds) { [weak self] object in
                    var message = self?.diagnostics() ?? [:]
                    object.forEach { message[$0.key] = $0.value }
                    completionHandler?(try? JSONSerialization.data(withJSONObject: message))
                }
                return
            }
            var reply = self.diagnostics()
            switch String(data: messageData, encoding: .utf8).flatMap(TunnelDiagnostics.Command.init(rawValue:)) {
            case .startSites?:
                reply["started"] = AndroidbridgeStartSiteTrace()
            case .finishSites?:
                reply["sites"] = TunnelDiagnostics.object(AndroidbridgeFinishSiteTrace()) ?? NSNull()
                reply["engine"] = TunnelDiagnostics.object(AndroidbridgeEngineDiagnostics()) ?? NSNull()
            case .snapshot?, nil:
                break
            }
            completionHandler?(try? JSONSerialization.data(withJSONObject: reply))
        }
    }

    // MARK: - TunnelHost

    func schedule(after seconds: TimeInterval, _ work: @escaping () -> Void) {
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func currentPath() -> TunnelPath<NWInterface>? {
        monitor.map { Self.reading($0.currentPath) }
    }

    func activeProfile() -> String? {
        (try? AccessStorage.read("active-profile")).flatMap { String(data: $0, encoding: .utf8) }
    }

    func probeEndpoint(host: String, port: UInt16, on interface: NWInterface,
                       report: @escaping (EndpointEvent) -> Void) {
        // Network.framework resolves on the selected physical interface and
        // selects a reachable address. The probe sends no profile data.
        guard let port = Network.NWEndpoint.Port(rawValue: port) else { return report(.failed(reason: "other")) }
        let parameters = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        parameters.requiredInterface = interface
        let probe = NWConnection(host: Network.NWEndpoint.Host(host), port: port, using: parameters)
        endpointProbe = probe
        probe.stateUpdateHandler = { [weak self, weak probe] state in
            guard let self, let probe, self.endpointProbe === probe else { return }
            switch state {
            case .ready:
                guard case let .hostPort(address, _)? = probe.currentPath?.remoteEndpoint else { return report(.noAddress) }
                switch address {
                case .ipv4: report(.ready(endpoint: "\(address)", family: "IPv4"))
                case .ipv6: report(.ready(endpoint: "\(address)", family: "IPv6"))
                default: report(.noAddress)
                }
            case let .failed(error): report(.failed(reason: Self.errorCode(error)))
            case let .waiting(error): report(.waiting(reason: Self.errorCode(error)))
            default: break
            }
        }
        probe.start(queue: queue)
    }

    func cancelEndpointProbe() {
        endpointProbe?.stateUpdateHandler = nil
        endpointProbe?.cancel()
        endpointProbe = nil
    }

    func applySettings(endpoint: String, done: @escaping (Bool) -> Void) {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: endpoint)
        settings.mtu = 1280
        let ipv4 = NEIPv4Settings(addresses: ["198.18.0.1"], subnetMasks: ["255.255.255.252"])
        ipv4.includedRoutes = [NEIPv4Route.default()]
        settings.ipv4Settings = ipv4
        let ipv6 = NEIPv6Settings(addresses: ["fd6d:9b2a:4f00::1"], networkPrefixLengths: [126])
        ipv6.includedRoutes = [NEIPv6Route.default()]
        settings.ipv6Settings = ipv6
        settings.dnsSettings = NEDNSSettings(servers: ["1.1.1.1"])
        setTunnelNetworkSettings(settings) { [weak self] error in
            self?.queue.async { done(error == nil) }
        }
    }

    func startEngine(link: String, endpoint: String, uplink index: UInt32) -> EngineStart {
        // One packet bridge serves the tunnel; each engine run gets a fresh socket pair.
        if bridge == nil { bridge = PacketBridge(flow: packetFlow, queue: queue) }
        guard let bridge, let engineSocket = try? bridge.openRun() else { return .bridgeFailed }
        let started = Date()
        let issue = AndroidbridgeStart(link, endpoint, engineSocket, Uplink(index: index))
        Darwin.close(engineSocket)
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        guard issue.isEmpty else { return .failed(code: String(issue.prefix(32)), durationMs: ms) }
        bridge.start()
        return .started(durationMs: ms)
    }

    func stopEngine() { AndroidbridgeStop() }

    func cancelTunnel(_ code: String) { cancelTunnelWithError(TunnelFailureCode.error(code)) }

    func releaseResources() {
        monitor?.cancel()
        monitor = nil
        bridge?.stop()
        bridge = nil
    }

    /// The extension exits after a failed start, so the app reads the last copy from storage.
    func persist() {
        guard let data = try? JSONSerialization.data(withJSONObject: diagnostics()) else { return }
        try? AccessStorage.write(TunnelDiagnostics.storageKey, data)
    }

    // MARK: - Facts

    private func diagnostics() -> [String: Any] {
        var reply: [String: Any] = ["provider": supervisor.timeline.json()]
        reply["engine"] = TunnelDiagnostics.object(AndroidbridgeEngineDiagnostics()) ?? NSNull()
        return reply
    }

    /// The physical interface carrying traffic, or none when there is no usable network.
    private static func reading(_ path: Network.NWPath) -> TunnelPath<NWInterface> {
        guard path.status == .satisfied, let physical = path.availableInterfaces.first(where: {
            [.wifi, .cellular, .wiredEthernet].contains($0.type) && path.usesInterfaceType($0.type)
        }) else { return TunnelPath(uplink: nil, status: "\(path.status)") }
        let index = if_nametoindex(physical.name)
        guard index != 0 else { return TunnelPath(uplink: nil, status: "\(path.status)") }
        return TunnelPath(uplink: .init(interface: physical, index: index, kind: interfaceKind(physical.type), facts: [
            "ipv4": path.supportsIPv4, "ipv6": path.supportsIPv6,
            "expensive": path.isExpensive, "constrained": path.isConstrained
        ]), status: "\(path.status)")
    }

    private static func interfaceKind(_ type: NWInterface.InterfaceType) -> String {
        switch type {
        case .wifi: return "wifi"
        case .cellular: return "cellular"
        case .wiredEthernet: return "ethernet"
        default: return "other"
        }
    }

    private static func errorCode(_ error: NWError) -> String {
        switch error {
        case let .posix(code):
            switch code {
            case .ECONNREFUSED: return "refused"
            case .ETIMEDOUT: return "timeout"
            case .ENETUNREACH, .EHOSTUNREACH: return "unreachable"
            case .ECONNRESET: return "reset"
            default: return "posix_\(code.rawValue)"
            }
        case let .dns(code): return "dns_\(code)"
        case .tls: return "tls"
        default: return "other"
        }
    }
}
