import Foundation

/// Timing of one connect and of the checks while connected. The app and the
/// tunnel extension use the same values.
enum ConnectionPolicy {
    /// A connect, profile switch or reconnect settles within this time.
    static let connectBudget: TimeInterval = 25
    static let checkInterval: TimeInterval = 60
    /// A failed check is repeated once after this delay before anything changes.
    static let recheckDelay: TimeInterval = 10
    /// Longest wait for one HTTPS check through the VPN.
    static let probeTimeout: TimeInterval = 8
    /// Do not begin an attempt that cannot start and check within the budget.
    /// Time the system needs to report the extension's own stop back to the app.
    static let systemMargin: TimeInterval = 2
    static let minAttempt: TimeInterval = 4
    static let pauses: [TimeInterval] = [0, 1, 3]
    /// Failures that another attempt with the same profile cannot fix.
    static let permanent: Set<String> = ["invalid_profile", "engine_config", "permission_denied"]
    /// Start option with the time left in the app's budget, in milliseconds.
    static let budgetOption = "budgetMs"

    /// Pause before attempt `index` (from 0), or nil when the connect must end now.
    static func pause(before index: Int, elapsed: TimeInterval, lastIssue: String?) -> TimeInterval? {
        guard index < pauses.count else { return nil }
        if index > 0, let lastIssue, permanent.contains(lastIssue) { return nil }
        let pause = pauses[index]
        return index == 0 || elapsed + pause + minAttempt <= connectBudget ? pause : nil
    }

    static func remaining(_ elapsed: TimeInterval) -> TimeInterval { max(0, connectBudget - elapsed) }

    /// The tunnel's start deadline from the app's start option, within 5...25 s.
    static func startDeadline(_ options: [String: NSObject]?) -> TimeInterval {
        guard let value = (options?[budgetOption] as? NSNumber)?.doubleValue, value.isFinite else { return connectBudget }
        return min(connectBudget, max(1, value / 1000))
    }
}

/// Failure codes the tunnel extension reports to the app. The same strings
/// appear in the diagnostic report.
enum TunnelFailureCode {
    static let domain = "io.github.agentram.xraykeeper.tunnel"
    static let all = ["invalid_profile", "network_missing", "endpoint_dns", "server_unreachable", "connect_timeout",
                      "engine_start", "engine_config", "engine_busy", "tun_failed", "stopped"]

    static func error(_ code: String) -> NSError {
        NSError(domain: domain, code: (all.firstIndex(of: code) ?? all.count) + 1,
                userInfo: [NSLocalizedDescriptionKey: code])
    }

    /// The code of an error from the extension, also when the system wraps it.
    static func code(_ error: Error?) -> String? {
        guard let error = error as NSError? else { return nil }
        if error.domain == domain {
            return all.indices.contains(error.code - 1) ? all[error.code - 1] : nil
        }
        return code(error.userInfo[NSUnderlyingErrorKey] as? Error)
    }
}
