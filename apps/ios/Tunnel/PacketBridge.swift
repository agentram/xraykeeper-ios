import Darwin
import Foundation
import NetworkExtension

/// Moves public Network Extension packets into the engine's Darwin packet socket.
///
/// Each engine run gets its own socket pair: stopping the engine closes its end,
/// so a socket is never reused.
final class PacketBridge {
    enum Failure: Error { case socket }

    private let flow: NEPacketTunnelFlow
    private let queue: DispatchQueue
    private var socket: Int32 = -1
    private var reader: DispatchSourceRead?
    private var readingFlow = false
    private var closed = false

    init(flow: NEPacketTunnelFlow, queue: DispatchQueue) {
        self.flow = flow
        self.queue = queue
    }

    /// Opens a fresh socket pair for the next engine run and returns the engine's end.
    /// The engine duplicates that descriptor; the bridge closes its copy right away.
    func openRun() throws -> Int32 {
        guard !closed else { throw Failure.socket }
        closeRun()
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &pair) == 0 else { throw Failure.socket }
        guard fcntl(pair[0], F_SETFL, O_NONBLOCK) == 0 else {
            Darwin.close(pair[0])
            Darwin.close(pair[1])
            throw Failure.socket
        }
        socket = pair[0]
        let reader = DispatchSource.makeReadSource(fileDescriptor: pair[0], queue: queue)
        reader.setEventHandler { [weak self] in self?.writeToVPN() }
        let descriptor = pair[0]
        reader.setCancelHandler { Darwin.close(descriptor) }
        self.reader = reader
        reader.activate()
        return pair[1]
    }

    /// Starts reading the tunnel flow once; later engine runs reuse the same reader.
    func start() {
        guard !readingFlow, !closed else { return }
        readingFlow = true
        readFromVPN()
    }

    private func readFromVPN() {
        flow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            self.queue.async {
                guard !self.closed else { return }
                if self.socket >= 0 {
                    for (packet, proto) in zip(packets, protocols) {
                        let family = proto.int32Value
                        guard family == AF_INET || family == AF_INET6, packet.count <= 1280 else { continue }
                        var frame = Data([0, 0, 0, UInt8(family)])
                        frame.append(packet)
                        frame.withUnsafeBytes { _ = Darwin.send(self.socket, $0.baseAddress, $0.count, 0) }
                    }
                }
                self.readFromVPN()
            }
        }
    }

    private func writeToVPN() {
        guard socket >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 1284)
        var packets: [Data] = []
        var families: [NSNumber] = []
        for _ in 0..<32 {
            let amount = buffer.withUnsafeMutableBytes { Darwin.recv(socket, $0.baseAddress, $0.count, 0) }
            guard amount > 4 else { break }
            let family = Int32(buffer[3])
            guard family == AF_INET || family == AF_INET6 else { continue }
            packets.append(Data(buffer[4..<amount]))
            families.append(NSNumber(value: family))
        }
        if !packets.isEmpty { _ = flow.writePackets(packets, withProtocols: families) }
    }

    private func closeRun() {
        reader?.cancel()
        reader = nil
        socket = -1
    }

    func stop() {
        guard !closed else { return }
        closed = true
        closeRun()
    }
}
