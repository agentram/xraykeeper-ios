import Foundation

struct SubscriptionDownload {
    let text: String?
    let id: String?
    let revision: String?
    var access: AccessStatus?
}

/**
 What the provider reports about this access: when it ends and how much
 traffic is used of the limit. `state` is set when the provider withdrew the
 profiles because the access ended or the limit was reached.
 */
struct AccessStatus: Codable, Equatable {
    static let expired = "expired"
    static let quota = "quota"

    var state: String?
    var expiresAt: Date?
    var usedBytes: Int64?
    var totalBytes: Int64?

    init(state: String? = nil, expiresAt: Date? = nil, usedBytes: Int64? = nil, totalBytes: Int64? = nil) {
        self.state = state
        self.expiresAt = expiresAt
        self.usedBytes = usedBytes
        self.totalBytes = totalBytes
    }

    /// A damaged stored value becomes an empty status instead of failing the whole workspace.
    init(from decoder: Decoder) throws {
        let values = try? decoder.container(keyedBy: CodingKeys.self)
        state = (try? values?.decodeIfPresent(String.self, forKey: .state)).flatMap { $0 }
            .flatMap { [Self.expired, Self.quota].contains($0) ? $0 : nil }
        expiresAt = (try? values?.decodeIfPresent(Date.self, forKey: .expiresAt)).flatMap { $0 }
        usedBytes = (try? values?.decodeIfPresent(Int64.self, forKey: .usedBytes)).flatMap { $0 }
        totalBytes = (try? values?.decodeIfPresent(Int64.self, forKey: .totalBytes)).flatMap { $0 }
    }

    /// The provider withdrew the profiles: only this replaces a connection reason.
    var withdrawn: Bool { state != nil }
    func ended(at now: Date) -> Bool { state == Self.expired || (expiresAt.map { $0 <= now } ?? false) }
    var quotaReached: Bool {
        guard state != Self.quota else { return true }
        guard let usedBytes, let totalBytes else { return false }
        return usedBytes >= totalBytes
    }
    func endsSoon(at now: Date) -> Bool {
        guard let expiresAt, expiresAt > now else { return false }
        return expiresAt.timeIntervalSince(now) <= 7 * 86_400
    }
    var nearQuota: Bool {
        guard let usedBytes, let totalBytes else { return false }
        return usedBytes >= totalBytes - totalBytes / 5
    }
    var isEmpty: Bool { state == nil && expiresAt == nil && usedBytes == nil && totalBytes == nil }

    /**
     Reads `Subscription-Userinfo: upload=…; download=…; total=…; expire=…` and
     the reason of an empty list. Zero or missing total and expire mean no limit;
     unknown parts are ignored, and so is an oversized header, which could be cut.
     */
    static func parse(userinfo: String?, reason: String?) -> AccessStatus? {
        let known = reason.flatMap { [expired, quota].contains($0) ? $0 : nil }
        var parts: [String: Int64] = [:]
        if let userinfo, userinfo.utf8.count <= 512 {
            for part in userinfo.split(separator: ";") {
                let pair = part.split(separator: "=", maxSplits: 1)
                guard pair.count == 2,
                      let number = Int64(pair[1].trimmingCharacters(in: .whitespaces)), number >= 0 else { continue }
                parts[pair[0].trimmingCharacters(in: .whitespaces).lowercased()] = number
            }
        }
        let used = [parts["upload"], parts["download"]].compactMap { $0 }
            .reduce(Int64(0)) { sum, value in sum > Int64.max - value ? Int64.max : sum + value }
        let total = parts["total"].flatMap { $0 > 0 ? $0 : nil }
        let expire = parts["expire"].flatMap { (1...253_402_300_799).contains($0) ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
        let hasUsage = parts["upload"] != nil || parts["download"] != nil
        let status = AccessStatus(state: known, expiresAt: expire,
                                  usedBytes: total != nil && hasUsage ? used : nil, totalBytes: total)
        return status.isEmpty ? nil : status
    }
}

/// The one line about access that Home shows, if any.
enum AccessNotice: Equatable {
    case ended(Date?, confirmed: Bool)
    case quotaReached(confirmed: Bool)
    case endsSoon(Date)
    case nearQuota(used: Int64, total: Int64)

    init?(_ access: AccessStatus?, now: Date) {
        guard let access else { return nil }
        // A reason from the server comes first; dates and usage on the phone only warn.
        if access.state == AccessStatus.quota {
            self = .quotaReached(confirmed: true)
        } else if access.state == AccessStatus.expired {
            self = .ended(access.expiresAt.flatMap { $0 <= now ? $0 : nil }, confirmed: true)
        } else if access.ended(at: now) {
            self = .ended(access.expiresAt.flatMap { $0 <= now ? $0 : nil }, confirmed: access.state == AccessStatus.expired)
        } else if access.quotaReached {
            self = .quotaReached(confirmed: access.state == AccessStatus.quota)
        } else if access.endsSoon(at: now), let at = access.expiresAt {
            self = .endsSoon(at)
        } else if access.nearQuota, let used = access.usedBytes, let total = access.totalBytes {
            self = .nearQuota(used: used, total: total)
        } else {
            return nil
        }
    }

    /// Only a withdrawal the provider reported blocks connecting; a passed date alone warns.
    var blocking: Bool {
        switch self {
        case let .ended(_, confirmed), let .quotaReached(confirmed): return confirmed
        default: return false
        }
    }

    var serious: Bool {
        switch self {
        case .ended, .quotaReached: return true
        default: return false
        }
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class SubscriptionClient {

    private let http: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 15
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    func activateSubscription(_ setup: Setup) async throws {
        guard let origin = setup.deliveryOrigin else { throw Issue.code }
        var request = URLRequest(url: origin.appendingPathComponent("activate"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["code": setup.code, "session": setup.receipt])
        _ = try await receive(request) { response in
            try Issue.checkResponse(response.statusCode, expected: 204)
        }
    }

    func subscription(_ url: URL) async throws -> SubscriptionDownload {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("text/plain", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (body, response) = try await receive(request) { response in
            let state = response.value(forHTTPHeaderField: "OVPN-Subscription-State")
            if response.statusCode == 410 && state == "disabled" { throw Issue.subscriptionDisabled }
            if response.statusCode == 204 && state == "empty" { return }
            guard response.statusCode == 200 else { throw Issue.network }
        }
        let text = String(data: body, encoding: .utf8)
        if response.statusCode == 200 && text == nil { throw Issue.profiles }
        // An empty list may say why it is empty; the state itself stays "empty" for released clients.
        let reason = response.statusCode == 204 ? response.value(forHTTPHeaderField: "OVPN-Subscription-Reason") : nil
        return SubscriptionDownload(text: response.statusCode == 204 ? nil : text,
            id: Self.safeHeader(response.value(forHTTPHeaderField: "OVPN-Subscription-ID"), length: 32),
            revision: Self.safeHeader(response.value(forHTTPHeaderField: "OVPN-Subscription-Revision"), length: 16),
            access: AccessStatus.parse(userinfo: response.value(forHTTPHeaderField: "Subscription-Userinfo"), reason: reason))
    }

    private static func safeHeader(_ value: String?, length: Int) -> String? {
        guard let value, value.utf8.count == length,
              value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return value
    }

    private func receive(_ request: URLRequest, validate: (HTTPURLResponse) throws -> Void) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await http.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw Issue.network }
        try validate(response)
        var data = Data()
        for try await byte in bytes {
            guard data.count < (1 << 20) else { throw Issue.profiles }
            data.append(byte)
        }
        return (data, response)
    }
}
