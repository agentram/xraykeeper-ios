import CryptoKit
import Foundation
import Security

struct Setup: Codable {
    let code: String
    let receipt: String
    var deliveryOrigin: URL?

    static func parse(_ value: String) throws -> Setup {
        guard value.utf8.count <= 512, value.hasPrefix("OT1:"),
              let separator = value.firstIndex(of: "#"),
              let url = subscriptionURL(String(value[value.index(value.startIndex, offsetBy: 4)..<separator])),
              let submitted = URLComponents(url: url, resolvingAgainstBaseURL: false),
              submitted.path.isEmpty || submitted.path == "/", submitted.query == nil else { throw Issue.code }
        let code = String(value[value.index(after: separator)...])
        let base64 = code.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard code.count == 43, let decoded = Data(base64Encoded: base64 + "="),
              urlToken(decoded) == code else { throw Issue.code }
        var random = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else { throw Issue.storage }
        return Setup(code: code, receipt: urlToken(Data(random)), deliveryOrigin: url)
    }

    var deviceURL: URL? {
        guard let deliveryOrigin else { return nil }
        let id = SHA256.hash(data: Data(code.utf8)).map { String(format: "%02x", $0) }.joined()
        return deliveryOrigin.appendingPathComponent("device").appendingPathComponent(id).appendingPathComponent(receipt)
    }

    static func subscriptionURL(_ value: String) -> URL? {
        guard value.utf8.count <= 8192, let parts = URLComponents(string: value),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              (1...65535).contains(parts.port ?? 443) else { return nil }
        return parts.url
    }

    private static func urlToken(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

enum Issue: Error, Equatable {
    case code, used, qr, camera, network, profiles, storage, connect, simulator, accessEnded, quotaReached
    case subscriptionDisabled

    static func checkResponse(_ status: Int, expected: Int) throws {
        switch status {
        case expected: break
        case 404, 410: throw Issue.used
        default: throw Issue.network
        }
    }
}
