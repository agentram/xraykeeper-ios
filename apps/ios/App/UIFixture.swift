#if DEBUG
import Foundation

/// Debug-only fixed states for UI tests and screenshots, chosen with the
/// launch argument `-ui-fixture <name>`. Synthetic profiles on example.test;
/// nothing is read from or written to the Keychain. Release builds leave this out.
enum UIFixture {
    static var name: String? { UserDefaults.standard.string(forKey: "ui-fixture") }

    static let names = ["off", "connecting", "connected", "switching", "sites-blocked", "failed", "waiting",
                        "network-changed", "access-near", "access-ended", "country", "onboarding"]

    static func profiles() -> [MobileProfile] {
        let id = "389fa2c5-8d43-47fc-a223-1bd35ed2f02b"
        return [
            MobileProfile(id: "fixture-primary", name: "Primary",
                          link: "vless://\(id)@primary.example.test:443?security=tls&type=tcp&encryption=none&flow=xtls-rprx-vision#Primary"),
            MobileProfile(id: "fixture-backup", name: "Backup",
                          link: "vless://\(id)@backup.example.test:443?security=reality&type=tcp&encryption=none&flow=xtls-rprx-vision#Backup"),
            MobileProfile(id: "fixture-fallback", name: "Fallback",
                          link: "vless://\(id)@fallback.example.test:8080?security=none&type=xhttp&encryption=none#Fallback")
        ]
    }

    /// The names a server with a known country publishes.
    static func countryProfiles() -> [MobileProfile] {
        zip(profiles(), ["🇩🇪 example-node · TLS", "🇩🇪 example-node · REALITY", "🇩🇪 example-node · Plain XHTTP"])
            .map { MobileProfile(id: $0.id, name: $1, link: $0.link) }
    }

    static func snapshot(_ name: String, now: Date) -> Snapshot {
        guard name != "onboarding" else { return Snapshot(legacyProfilesHandled: true) }
        var snapshot = Snapshot(legacyProfilesHandled: true)
        snapshot.profiles = name == "country" ? countryProfiles() : profiles()
        snapshot.selected = snapshot.profiles.first?.id
        snapshot.subscriptionURL = URL(string: "https://delivery.example.test/sub/fixture")
        snapshot.subscriptionUpdatedAt = now.addingTimeInterval(-2 * 3600)
        switch name {
        case "access-near":
            snapshot.access = AccessStatus(expiresAt: now.addingTimeInterval(5 * 86_400),
                                           usedBytes: 85_000_000_000, totalBytes: 100_000_000_000)
        case "access-ended":
            snapshot.access = AccessStatus(state: AccessStatus.expired, expiresAt: now.addingTimeInterval(-86_400))
        default:
            snapshot.access = AccessStatus(expiresAt: now.addingTimeInterval(60 * 86_400),
                                           usedBytes: 12_000_000_000, totalBytes: 100_000_000_000)
        }
        return snapshot
    }
}

/// A tunnel that starts and checks after short, fixed delays.
@MainActor
final class FixtureTunnel: TunnelControl {
    private let name: String
    var isRunning: Bool
    var hasNetwork: Bool { true }

    init(_ name: String) {
        self.name = name
        isRunning = ["connected", "country", "switching", "access-near", "sites-blocked", "network-changed"].contains(name)
    }

    func waitForNetwork() async throws {}
    func prepare() async throws {}

    func start(within: TimeInterval) async throws {
        // "connecting" holds the start so the screen can be captured.
        try await Task.sleep(nanoseconds: name == "connecting" ? 3_600_000_000_000 : 1_000_000_000)
        isRunning = true
    }

    func restart(within: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: name == "switching" ? 3_600_000_000_000 : 800_000_000)
    }

    func probe(within: TimeInterval) async -> Bool {
        try? await Task.sleep(nanoseconds: 300_000_000)
        return true
    }

    func probeFailure() async -> String { "probe_failed" }

    func stop() async { isRunning = false }
}
#endif
