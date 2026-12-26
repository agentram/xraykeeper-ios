import Foundation

/// Messages between the app and the packet tunnel for the diagnostic report.
/// Replies and the stored copy hold only redacted engine evidence.
enum TunnelDiagnostics {
    /// Shared storage key for the provider's last evidence, kept after the tunnel stops.
    static let storageKey = "tunnel-diagnostics"

    enum Command: String {
        case snapshot
        case startSites = "sites-start"
        case finishSites = "sites-finish"
    }

    /// Restarts the engine of the running tunnel with the saved active profile.
    /// The reply holds `restarted: true` or the failure code.
    static let restartPrefix = "restart:"

    static func restartMessage(within seconds: TimeInterval) -> Data {
        Data("\(restartPrefix)\(Int(max(0, seconds) * 1000))".utf8)
    }

    /// The deadline in a restart message, or nil for any other message.
    static func restartDeadline(_ message: Data) -> TimeInterval? {
        guard let text = String(data: message, encoding: .utf8), text.hasPrefix(restartPrefix),
              let ms = Int(text.dropFirst(restartPrefix.count)) else { return nil }
        return min(ConnectionPolicy.connectBudget, max(1, Double(ms) / 1000))
    }

    static func timestamp(_ date: Date = .now) -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format.string(from: date)
    }

    /// Parses a JSON object produced by the bridge; anything else becomes nil.
    static func object(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8), !data.isEmpty else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
