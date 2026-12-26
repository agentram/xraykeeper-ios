import CoreTelephony
import Foundation
import MobileCore
import Network
import NetworkExtension
import UIKit

enum CollectionEnd: String {
    case notConnected = "NotConnected", timer = "Timer", manual = "Manual"
    case routeChanged = "RouteChanged", unavailable = "Unavailable"
}

/// Removes access data from a finished report. The report is built from safe
/// fields; this pass is a second line of defense for anything that slipped in.
struct ReportRedactor {
    private let known: [String]

    init(_ secrets: [String]) {
        var seen = Set<String>()
        known = secrets.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 4 && !Self.plainWords.contains($0.lowercased()) && seen.insert($0.lowercased()).inserted }
            .sorted { $0.count > $1.count }
    }

    /// `keep` lists validated public identifiers, such as the Core commit, that look like tokens.
    func text(_ value: String, keep: Set<String> = []) -> String { shapes(stored(value), keep) }

    /// Cleans the text values of a JSON report and leaves its structure, numbers and
    /// booleans alone. Text that is not valid JSON is cleaned as a whole.
    func json(_ value: String, keep: Set<String> = []) -> String {
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(value.utf8), options: .fragmentsAllowed) else {
            return text(value, keep: keep)
        }
        let cleaned = node(parsed, field: nil, keep)
        guard JSONSerialization.isValidJSONObject([cleaned]),
              let data = try? JSONSerialization.data(withJSONObject: cleaned,
                  options: [.fragmentsAllowed, .withoutEscapingSlashes, .sortedKeys]) else { return text(value, keep: keep) }
        return String(decoding: data, as: UTF8.self)
    }

    private func node(_ value: Any, field: String?, _ keep: Set<String>) -> Any {
        if let dictionary = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (key, item) in dictionary.sorted(by: { $0.key < $1.key }) {
                // Field names are constants of the app. The keys of a counter are data, like any value.
                let constant = !Self.counters.contains(field ?? "") && Self.isFieldName(key)
                let name = constant ? key : decoded(key, keep)
                var unique = name
                var copy = 2
                while out[unique] != nil {
                    unique = "\(name) \(copy)"
                    copy += 1
                }
                out[unique] = node(item, field: key, keep)
            }
            return out
        }
        if let list = value as? [Any] { return list.map { node($0, field: field, keep) } }
        if let string = value as? String { return decoded(string, keep) }
        return value
    }

    /// A value can hold JSON text of its own, so access data is also searched behind its escapes.
    private func decoded(_ value: String, _ keep: Set<String>) -> String {
        var out = stored(value)
        while true {
            let plain = Self.replace(Self.escape, in: out, Self.unescape)
            if plain == out { return shapes(out, keep) }
            out = stored(plain)
        }
    }

    private func stored(_ value: String) -> String {
        known.reduce(value) { $0.replacingOccurrences(of: $1, with: "<redacted>", options: .caseInsensitive) }
    }

    private func shapes(_ value: String, _ keep: Set<String>) -> String {
        var out = Self.replace(Self.url, in: value) { _ in "<url>" }
        out = Self.replace(Self.uuid, in: out) { _ in "<uuid>" }
        out = Self.replace(Self.invite, in: out) { _ in "<redacted>" }
        return Self.replace(Self.token, in: out) { keep.contains($0) || !Self.looksLikeToken($0) ? $0 : "<redacted>" }
    }

    private static let url = pattern(#"[A-Za-z][A-Za-z0-9+.-]*://[^\s"'<>\\]+"#)
    private static let uuid = pattern(#"(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#)
    private static let invite = pattern(#"(?i)\bOT1:[^\s"'<>\\]+"#)
    private static let token = pattern(#"[A-Za-z0-9+/_=-]{20,}"#)
    private static let escape = pattern(#"(?:\\u[0-9A-Fa-f]{4})+|\\["\\/bfnrt]"#)
    private static let counters: Set<String> = ["errors", "outcomes", "connectionErrors", "carrierDials"]
    private static let plainWords: Set<String> = ["none", "true", "false", "null"]
    private static let safeLinkKeys: Set<String> = ["type", "security", "flow", "fp", "mode", "headerType", "alpn",
                                                     "support-x25519mlkem768"]

    private static func pattern(_ value: String) -> NSRegularExpression {
        // The patterns are constants; a failure is a programming error caught by the unit tests.
        try! NSRegularExpression(pattern: value)
    }

    private static func isFieldName(_ value: String) -> Bool {
        value.count <= 32 && value.range(of: #"\A[A-Za-z]+[0-9]?[A-Za-z]*\z"#, options: .regularExpression) != nil
    }

    private static func unescape(_ value: String) -> String {
        if value.hasPrefix(#"\u"#) {
            let units = value.components(separatedBy: #"\u"#).dropFirst().compactMap { UInt16($0, radix: 16) }
            return String(decoding: units, as: UTF16.self)
        }
        let character = String(value.dropFirst())
        return "bfnrt".contains(character) ? " " : character
    }

    private static func looksLikeToken(_ value: String) -> Bool {
        value.count >= 32 || (value.contains(where: \.isNumber) && value.contains(where: \.isUppercase)
            && value.contains(where: \.isLowercase))
    }

    private static func replace(_ expression: NSRegularExpression, in text: String,
                                _ transform: (String) -> String) -> String {
        let source = text as NSString
        let result = NSMutableString(string: source)
        for match in expression.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            result.replaceCharacters(in: match.range, with: transform(source.substring(with: match.range)))
        }
        return result as String
    }

    /// Host, user ID and every non-descriptive parameter value of a profile link.
    static func linkSecrets(_ link: String) -> [String] {
        let bare = String(link.prefix { $0 != "#" })
        guard let parts = URLComponents(string: bare) else { return [link, bare] }
        var values = [link, bare]
        if let host = parts.host { values += [host, host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))] }
        if let user = parts.percentEncodedUser { values.append(user) }
        if let user = parts.user { values.append(user) }
        values += (parts.percentEncodedQueryItems ?? []).filter { !safeLinkKeys.contains($0.name) }.compactMap(\.value)
        for item in parts.queryItems ?? [] where !safeLinkKeys.contains(item.name) {
            let value = item.value ?? ""
            values.append(value)
            // Encryption values end with key material after the method name.
            if item.name == "encryption", let last = value.split(separator: ".").last { values.append(String(last)) }
        }
        return values
    }

    /// Collects every access value stored on this phone that must never be reported.
    static func forSnapshot(_ snapshot: Snapshot, extra: [String] = []) -> ReportRedactor {
        var secrets = extra
        for profile in (snapshot.manualProfiles ?? []) + snapshot.profiles { secrets += linkSecrets(profile.link) }
        var urls = [snapshot.subscriptionURL]
        if let pending = snapshot.pending {
            secrets += [pending.code, pending.receipt]
            urls += [pending.deliveryOrigin, pending.deviceURL]
        }
        for url in urls.compactMap({ $0 }) {
            secrets.append(url.absoluteString)
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { continue }
            if let host = parts.host { secrets.append(host) }
            secrets += parts.percentEncodedPath.split(separator: "/").map(String.init).filter { $0.count >= 8 }
            secrets += ((parts.queryItems ?? []) + (parts.percentEncodedQueryItems ?? [])).compactMap(\.value)
        }
        return ReportRedactor(secrets)
    }
}

/// Sections gathered on the phone. Each section holds only safe fields.
struct ReportParts {
    var createdAt: Date
    var collection: [String: Any]
    var app: [String: Any]
    var device: [String: Any]
    var network: [String: Any]
    var profiles: [String: Any]
    var subscriptions: [[String: Any]]
    var tunnel: [String: Any]
    var checks: [[String: Any]]
    var sites: [String: Any]?
    var provider: [String: Any]?
    var engine: [String: Any]?
}

enum DiagnosticReport {
    static let schema = 2
    static let maxBytes = 512 * 1024
    static let fileName = "xraykeeper-tunnel-diagnostic-report.json"

    /// One JSON file: a short summary first, then every section. Every section is redacted.
    static func make(_ parts: ReportParts, redactor: ReportRedactor) -> String {
        var parts = parts
        var keep = Set<String>()
        if let commit = parts.app["coreCommit"] as? String, commit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil {
            keep.insert(commit)
        }
        for source in parts.subscriptions {
            if let id = source["supportId"] as? String, id.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil {
                keep.insert(id)
            }
        }
        var text = render(parts) { redactor.json($0, keep: keep) }
        // Engine log lines and site connections are the largest parts; drop their oldest rows first.
        for (section, key) in [("engine", "log"), ("sites", "connections"), ("engine", "timeline")] {
            while text.utf8.count > maxBytes, var container = section == "engine" ? parts.engine : parts.sites,
                  var rows = container[key] as? [Any], !rows.isEmpty {
                rows.removeFirst(max(1, rows.count / 4))
                container[key] = rows
                container["trimmedForSize"] = true
                if section == "engine" { parts.engine = container } else { parts.sites = container }
                text = render(parts) { redactor.json($0, keep: keep) }
            }
        }
        return text
    }

    private static func render(_ p: ReportParts, redact: (String) -> String) -> String {
        let fields: [(String, Any)] = [
            ("summary", summary(p)), ("schemaVersion", schema),
            ("createdAtUtc", TunnelDiagnostics.timestamp(p.createdAt)), ("collection", p.collection),
            ("app", p.app), ("device", p.device), ("network", p.network), ("profiles", p.profiles),
            ("subscriptions", p.subscriptions), ("tunnel", p.tunnel), ("checks", p.checks),
            ("sites", p.sites as Any), ("provider", p.provider as Any), ("engine", p.engine as Any)
        ]
        return "{" + fields.map { "\(json($0.0)):\(redact(json($0.1)))" }.joined(separator: ",") + "}"
    }

    /// Unwraps optionals and dates so JSONSerialization accepts every value.
    static func clean(_ value: Any) -> Any {
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            return mirror.children.first.map { clean($0.value) } ?? NSNull()
        }
        if let dictionary = value as? [String: Any] { return dictionary.mapValues(clean) }
        if let list = value as? [Any] { return list.map(clean) }
        if let date = value as? Date { return TunnelDiagnostics.timestamp(date) }
        if let number = value as? Double, !number.isFinite { return NSNull() }
        return value
    }

    static func json(_ value: Any) -> String {
        let value = clean(value)
        guard JSONSerialization.isValidJSONObject([value]),
              let data = try? JSONSerialization.data(withJSONObject: value,
                  options: [.fragmentsAllowed, .withoutEscapingSlashes, .sortedKeys]) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func string(_ dictionary: [String: Any]?, _ key: String) -> String? {
        guard let value = dictionary?[key] else { return nil }
        let cleaned = clean(value)
        if cleaned is NSNull { return nil }
        if let number = cleaned as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue ? "true" : "false"
        }
        return "\(cleaned)"
    }

    private static func bytes(_ value: Int) -> String {
        if value >= 1_048_576 { return String(format: "%.1f MB", Double(value) / 1_048_576) }
        if value >= 1024 { return "\(value / 1024) KB" }
        return "\(value) B"
    }

    /// A few plain lines for whoever opens the file first.
    static func summary(_ p: ReportParts) -> [String] {
        var lines = ["XrayKeeper Tunnel diagnostic report · \(TunnelDiagnostics.timestamp(p.createdAt)) · schema \(schema)"]
        lines.append("App \(string(p.app, "appVersion") ?? "unknown") (\(string(p.app, "build") ?? "unknown"), "
            + "build \(string(p.app, "buildNumber") ?? "unknown")) · Core \(string(p.app, "coreCommit").map { String($0.prefix(7)) } ?? "unknown")"
            + " · Xray \(string(p.app, "engineVersion") ?? "unknown")")
        lines.append("Device \(string(p.device, "model") ?? "unknown") · iOS \(string(p.device, "systemVersion") ?? "unknown")"
            + " · \(string(p.device, "locale") ?? "unknown") · low power \(string(p.device, "lowPowerMode") ?? "unknown")"
            + " · VPN configured \(string(p.device, "vpnConfigured") ?? "unknown")")
        lines.append("Network \(string(p.network, "interface") ?? "unknown") (\(string(p.network, "status") ?? "unknown"))"
            + " · IPv4 \(string(p.network, "ipv4") ?? "unknown") · IPv6 \(string(p.network, "ipv6") ?? "unknown")"
            + (string(p.network, "radio").map { " · radio \($0)" } ?? ""))
        let items = p.profiles["items"] as? [[String: Any]] ?? []
        let count = items.count
        if let profile = items.first(where: { $0["selected"] as? Bool == true }) {
            let shape = profile["shape"] as? [String: Any]
            lines.append("Profile \(string(profile, "index") ?? "?") of \(count) · "
                + "\(string(shape, "network") ?? "?")/\(string(shape, "security") ?? "?") · "
                + "VLESS Encryption \(string(shape, "vlessEncryption") ?? "false") · port \(string(shape, "port") ?? "?")")
        } else {
            lines.append("Profile none selected · \(count) imported")
        }
        if let rejected = p.profiles["rejected"] as? [[String: Any]], !rejected.isEmpty {
            lines.append("Rejected profiles: " + rejected.prefix(5).map {
                "\(string($0, "transport") ?? "") \(string($0, "issue") ?? "")"
            }.joined(separator: ", "))
        }
        lines.append("VPN \(string(p.tunnel, "phase") ?? "unknown") · last check \(string(p.tunnel, "lastCheckPassed") ?? "none")"
            + " · reconnects \(string(p.tunnel, "reconnects") ?? "0")" + (string(p.tunnel, "issue").map { " · issue \($0)" } ?? ""))
        for check in p.checks {
            let http = check["http"] as? [String: Any]
            let tcp = check["tcp"] as? [String: Any]
            lines.append("Check \(string(check, "target") ?? "?") via \(string(check, "path") ?? "?"): "
                + "\(string(check, "outcome") ?? "?")" + (string(http, "status").map { " HTTP \($0)" } ?? "")
                + " · \(string(check, "totalMs") ?? "?") ms · \(string(tcp, "family") ?? "no connection")")
        }
        if let hosts = p.sites?["hosts"] as? [[String: Any]] {
            let failing = hosts.filter { ($0["failed"] as? Int ?? 0) > 0 }
                .sorted { ($0["failed"] as? Int ?? 0) > ($1["failed"] as? Int ?? 0) }
            lines.append("Sites opened during recording: \(hosts.count) · failing \(failing.count)" + failing.prefix(8).map { host in
                let outcomes = host["outcomes"] as? [String: Int] ?? [:]
                let worst = outcomes.filter { $0.key != "ok" }.max { $0.value < $1.value }?.key ?? "failed"
                return " · \(string(host, "host") ?? "?"):\(string(host, "port") ?? "?") \(worst) x\(string(host, "failed") ?? "?")"
            }.joined())
        }
        if let sessions = p.engine?["sessions"] as? [[String: Any]], let last = sessions.last {
            lines.append("Engine runs \(sessions.count) · last: \(bytes(last["bytesDown"] as? Int ?? 0)) down, "
                + "\(bytes(last["bytesUp"] as? Int ?? 0)) up · \(string(last, "connections") ?? "0") connections, "
                + "\(string(last, "failedConnections") ?? "0") failed · first response \(string(last, "firstResponseMs") ?? "none") ms")
        }
        if let timeline = p.provider?["timeline"] as? [[String: Any]], !timeline.isEmpty {
            lines.append("Tunnel start: " + timeline.suffix(6).map { event in
                [string(event, "stage"), string(event, "family"), string(event, "reason"), string(event, "code"),
                 string(event, "durationMs").map { "\($0) ms" }].compactMap { $0 }.joined(separator: " ")
            }.joined(separator: " → "))
        }
        if let source = p.subscriptions.first {
            lines.append("Subscription updated \(string(source, "updatedAtUtc") ?? "never") · last result \(string(source, "lastResult") ?? "unknown")")
        }
        return lines.map { String($0.prefix(400)) }
    }

    /// Profiles in display order with the bridge's redacted transport description.
    static func profiles(manual: [MobileProfile], subscription: [MobileProfile], selected: String?,
                         rejected: [(RejectedProfile, String)], describe: (String) -> String) -> [String: Any] {
        var items: [[String: Any]] = []
        var seen = Set<String>()
        for (profile, source) in manual.map({ ($0, "manual") }) + subscription.map({ ($0, "subscription 1") })
        where seen.insert(profile.id).inserted {
            let shape = describe(profile.link)
            // Labels are left out: provider labels often carry the user name and server name.
            items.append(["index": items.count + 1, "source": source,
                          "selected": profile.id == selected, "shape": TunnelDiagnostics.object(shape) ?? NSNull()])
        }
        let rows: [[String: Any]] = rejected.prefix(50).enumerated().map { index, item in
            let (row, source) = item
            return ["index": index + 1, "transport": String(row.transport.prefix(16)),
             "issue": String(row.issue.prefix(32)), "source": source]
        }
        let index = items.first { $0["selected"] as? Bool == true }?["index"]
        return ["selected": index ?? NSNull(), "count": items.count, "items": items, "rejected": rows]
    }

    static func subscriptions(_ snapshot: Snapshot, attemptedAt: Date?, lastResult: String?, now: Date) -> [[String: Any]] {
        guard snapshot.subscriptionURL != nil else { return [] }
        let updated = snapshot.subscriptionUpdatedAt
        let id = snapshot.subscriptionID.flatMap { $0.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil ? $0 : nil }
        let revision = snapshot.subscriptionRevision.flatMap {
            $0.range(of: "^[a-f0-9]{16}$", options: .regularExpression) != nil ? $0 : nil
        }
        return [[
            "index": 1, "profiles": snapshot.profiles.count, "rejected": snapshot.subscriptionRejected?.rows.count ?? 0,
            "disabled": snapshot.subscriptionDisabled == true,
            "updatedAtUtc": updated.map { TunnelDiagnostics.timestamp($0) } ?? NSNull(),
            "lastAttemptUtc": (attemptedAt ?? updated).map { TunnelDiagnostics.timestamp($0) } ?? NSNull(),
            "lastResult": lastResult ?? (updated == nil ? "never" : "ok"),
            "ageMinutes": updated.map { max(0, Int(now.timeIntervalSince($0) / 60)) } ?? NSNull(),
            "supportId": id ?? NSNull(), "revision": revision ?? NSNull()
        ]]
    }
}

/// Device, app and network facts. Addresses are reduced to families.
enum DeviceFacts {
    static func app() -> [String: Any] {
        let info = Bundle.main.infoDictionary ?? [:]
        let commit = (info["XrayKeeperCoreCommit"] as? String).flatMap {
            $0.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil ? $0 : nil
        }
        #if DEBUG
        let build = "debug"
        #else
        let build = "release"
        #endif
        #if targetEnvironment(simulator)
        let source = "simulator"
        #else
        let source = Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" ? "testflight_or_development" : "app_store_or_ad_hoc"
        #endif
        return [
            "appVersion": String((info["CFBundleShortVersionString"] as? String ?? "").prefix(24)),
            "buildNumber": String((info["CFBundleVersion"] as? String ?? "").prefix(16)),
            "build": build, "installSource": source, "coreCommit": commit ?? NSNull(),
            "engineVersion": String(AndroidbridgeCoreVersion().prefix(32))
        ]
    }

    @MainActor
    static func device(manager: NETunnelProviderManager?, language: String) -> [String: Any] {
        var model: String
        #if targetEnvironment(simulator)
        model = "Simulator " + (ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "unknown")
        #else
        var system = utsname()
        uname(&system)
        model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        #endif
        let configuration = manager?.protocolConfiguration as? NETunnelProviderProtocol
        return [
            "model": String(model.prefix(60)),
            "systemName": UIDevice.current.systemName,
            "systemVersion": String(UIDevice.current.systemVersion.prefix(16)),
            "locale": Locale.current.identifier,
            "preferredLanguage": Locale.preferredLanguages.first ?? NSNull(),
            "appLanguage": language,
            "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "vpnConfigured": manager != nil,
            "vpnEnabled": manager?.isEnabled ?? NSNull(),
            "onDemand": manager?.isOnDemandEnabled ?? NSNull(),
            "includeAllNetworks": configuration?.includeAllNetworks ?? NSNull(),
            "vpnStatus": manager.map { status($0.connection.status) } ?? "not_configured"
        ]
    }

    static func status(_ status: NEVPNStatus) -> String {
        switch status {
        case .invalid: return "invalid"
        case .disconnected: return "disconnected"
        case .connecting: return "connecting"
        case .connected: return "connected"
        case .reasserting: return "reasserting"
        case .disconnecting: return "disconnecting"
        @unknown default: return "unknown"
        }
    }

    static func network() async -> [String: Any] {
        let path: Network.NWPath? = await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let queue = DispatchQueue(label: "org.xraykeeper.report-path")
            // Both handlers run on the serial queue; the flag keeps the continuation single-use.
            final class Once: @unchecked Sendable { var done = false }
            let once = Once()
            let finish: @Sendable (Network.NWPath?) -> Void = { path in
                guard !once.done else { return }
                once.done = true
                monitor.cancel()
                continuation.resume(returning: path)
            }
            monitor.pathUpdateHandler = { finish($0) }
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2) { finish(nil) }
        }
        let radio = CTTelephonyNetworkInfo().serviceCurrentRadioAccessTechnology?.values
            .map { $0.replacingOccurrences(of: "CTRadioAccessTechnology", with: "") }.sorted().first
        guard let path else { return ["status": "unknown", "radio": radio ?? NSNull()] }
        let interfaces = path.availableInterfaces
        let primary = interfaces.first { path.usesInterfaceType($0.type) && $0.type != .other }
            ?? interfaces.first { $0.type != .other }
        return [
            "status": "\(path.status)",
            "interface": primary.map { kind($0.type) } ?? "none",
            "interfaces": interfaces.map { kind($0.type) },
            "vpnInterfaceActive": interfaces.contains { $0.type == .other && ($0.name.hasPrefix("utun") || $0.name.hasPrefix("ipsec")) },
            "ipv4": path.supportsIPv4, "ipv6": path.supportsIPv6, "dns": path.supportsDNS,
            "expensive": path.isExpensive, "constrained": path.isConstrained,
            "radio": radio ?? NSNull(),
            "carrier": "unavailable_on_ios",
            "systemDnsServers": "unavailable_on_ios",
            "ipMode": "ipv4_and_ipv6"
        ]
    }

    private static func kind(_ type: NWInterface.InterfaceType) -> String {
        switch type {
        case .wifi: return "wifi"
        case .cellular: return "cellular"
        case .wiredEthernet: return "ethernet"
        case .loopback: return "loopback"
        default: return "other"
        }
    }
}

/// Fixed public endpoints. Their names, not URLs, appear in the report.
enum TargetChecks {
    static let targets: [(String, Int)] = [
        ("https://www.gstatic.com/generate_204", 204),
        ("https://cp.cloudflare.com/generate_204", 204),
        ("https://www.apple.com/library/test/success.html", 200)
    ]

    private final class Recorder: NSObject, URLSessionTaskDelegate {
        private let lock = NSLock()
        private var collected: URLSessionTaskMetrics?
        var metrics: URLSessionTaskMetrics? { lock.lock(); defer { lock.unlock() }; return collected }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            lock.lock()
            collected = metrics
            lock.unlock()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func run(path: String, targets: [(String, Int)] = targets) async -> [[String: Any]] {
        await withTaskGroup(of: (Int, [String: Any]).self) { group in
            for (index, target) in targets.enumerated() {
                group.addTask { (index, await check(URL(string: target.0)!, expected: target.1, path: path)) }
            }
            var results = [[String: Any]](repeating: [:], count: targets.count)
            for await (index, result) in group { results[index] = result }
            return results
        }
    }

    static func check(_ url: URL, expected: Int, path: String,
                      configuration: URLSessionConfiguration = .ephemeral) async -> [String: Any] {
        let recorder = Recorder()
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 8
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration, delegate: recorder, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let started = Date()
        var outcome: String
        var status: Int?
        do {
            let (_, response) = try await session.data(for: request)
            status = (response as? HTTPURLResponse)?.statusCode
            outcome = status == expected ? "Passed" : "Http"
        } catch {
            outcome = failure(error)
        }
        let total = milliseconds(Date().timeIntervalSince(started))
        let transaction = recorder.metrics?.transactionMetrics.last { $0.resourceFetchType == .networkLoad }
            ?? recorder.metrics?.transactionMetrics.last
        func span(_ start: Date?, _ end: Date?) -> Any {
            guard let start, let end else { return NSNull() }
            return milliseconds(end.timeIntervalSince(start))
        }
        let family = transaction?.remoteAddress.map { $0.contains(":") ? "IPv6" : "IPv4" }
        let secure = url.scheme == "https"
        return [
            "target": url.host ?? "unknown", "scheme": url.scheme ?? "unknown", "path": path,
            "outcome": outcome, "totalMs": total,
            "dns": ["durationMs": span(transaction?.domainLookupStartDate, transaction?.domainLookupEndDate)],
            "tcp": ["durationMs": span(transaction?.connectStartDate, transaction?.secureConnectionStartDate ?? transaction?.connectEndDate),
                    "family": family ?? NSNull(), "reused": transaction?.isReusedConnection ?? false],
            "tls": secure ? ["durationMs": span(transaction?.secureConnectionStartDate, transaction?.secureConnectionEndDate),
                             "version": tlsVersion(transaction?.negotiatedTLSProtocolVersion) ?? NSNull()] as [String: Any] : NSNull(),
            "http": ["status": status.flatMap { (100...599).contains($0) ? $0 : nil } ?? NSNull(),
                     "waitMs": span(transaction?.requestEndDate, transaction?.responseStartDate),
                     "protocol": transaction?.networkProtocolName.map { String($0.prefix(12)) } ?? NSNull()]
        ]
    }

    static func failure(_ error: Error) -> String {
        guard let error = error as? URLError else { return "Failed" }
        switch error.code {
        case .timedOut: return "Timeout"
        case .cannotFindHost, .dnsLookupFailed: return "Dns"
        case .cannotConnectToHost: return "Refused"
        case .networkConnectionLost: return "Reset"
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return "Offline"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected,
             .clientCertificateRequired: return "Tls"
        case .cancelled: return "Timeout"
        default: return "Failed"
        }
    }

    private static func tlsVersion(_ version: tls_protocol_version_t?) -> String? {
        switch version {
        case .TLSv13?: return "TLSv1.3"
        case .TLSv12?: return "TLSv1.2"
        case .none: return nil
        default: return "older"
        }
    }

    private static func milliseconds(_ interval: TimeInterval) -> Int {
        min(60_000, max(0, Int(interval * 1000)))
    }
}
