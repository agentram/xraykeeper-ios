import Foundation

struct MobileProfile: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let link: String
    var connectionLink: String { String(link.prefix { $0 != "#" }) }
}

struct Snapshot: Codable {
    var manualProfiles: [MobileProfile]?
    var needsNewAccess: Bool?
    var pending: Setup?
    var profiles: [MobileProfile] = []
    var selected: String?
    var subscriptionURL: URL?
    var subscriptionID: String?
    var subscriptionRevision: String?
    var subscriptionUpdatedAt: Date?
    var subscriptionDisabled: Bool?
    var legacyProfilesHandled: Bool?
    /// Rows the last subscription refresh could not use, kept for the diagnostic report.
    var subscriptionRejected: RejectedProfiles?
    /// End date, traffic and withdrawal reported with the last subscription refresh.
    var access: AccessStatus?
}

struct RejectedProfile: Codable, Equatable {
    let name: String
    let transport: String
    let issue: String
}

/// Report-only rows: a malformed entry is skipped instead of failing the whole snapshot.
struct RejectedProfiles: Codable, Equatable {
    var rows: [RejectedProfile]

    init(_ rows: [RejectedProfile]) { self.rows = rows }

    private struct Lenient: Decodable {
        let row: RejectedProfile?
        init(from decoder: Decoder) throws { row = try? RejectedProfile(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        rows = ((try? container.decode([Lenient].self)) ?? []).compactMap(\.row)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rows)
    }
}

enum SubscriptionWorkspace {
    static let key = "subscription-workspace-v1"
    static let legacyKey = "account-workspace-v1"
    static let legacyProfilesKey = "profiles"

    private struct LegacyWorkspace: Decodable {
        let snapshot: CachedProfiles
    }

    private struct CachedProfiles: Decodable {
        let profiles: [MobileProfile]
        let selected: String?
        let subscriptionDisabled: Bool?

        func workspace() -> Snapshot {
            guard subscriptionDisabled != true else { return Snapshot(needsNewAccess: true) }
            var ids = Set<String>()
            var links = Set<String>()
            let unique = profiles.filter { profile in
                guard !profile.id.isEmpty, profile.link.hasPrefix("vless://"),
                      !ids.contains(profile.id), links.insert(profile.connectionLink).inserted else { return false }
                ids.insert(profile.id)
                return true
            }
            let previous = profiles.first { $0.id == selected }
            let selection = unique.first { $0.id == previous?.id || $0.connectionLink == previous?.connectionLink }
            return Snapshot(needsNewAccess: true, profiles: unique, selected: selection?.id)
        }
    }

    static func load(read: (String) throws -> Data?, save: (String, Data) throws -> Void,
                     removeLegacy: (String) throws -> Void) throws -> Snapshot {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        if let direct = try read(key) {
            var current = try decoder.decode(Snapshot.self, from: direct)
            if current.legacyProfilesHandled != true, let split = try read(legacyProfilesKey) {
                // Earlier builds could create an empty migration placeholder. An
                // established subscription or explicit removal takes precedence.
                if current.needsNewAccess == true, current.subscriptionURL == nil,
                   current.profiles.isEmpty, current.manualProfiles?.isEmpty != false,
                   let cached = try? decoder.decode(CachedProfiles.self, from: split) {
                    let restored = cached.workspace()
                    current.profiles = restored.profiles
                    current.selected = restored.selected
                }
                current.legacyProfilesHandled = true
                try save(key, encoder.encode(current))
            }
            retryCleanup(removeLegacy)
            return current
        }

        var migrated: Snapshot
        if let data = try read(legacyKey) {
            migrated = try decoder.decode(LegacyWorkspace.self, from: data).snapshot.workspace()
        } else if let split = try read(legacyProfilesKey) {
            migrated = (try? decoder.decode(CachedProfiles.self, from: split))?.workspace()
                ?? Snapshot(needsNewAccess: true)
        } else if try read("account") != nil {
            migrated = Snapshot(needsNewAccess: true)
        } else {
            return Snapshot()
        }
        migrated.legacyProfilesHandled = true
        try save(key, encoder.encode(migrated))
        retryCleanup(removeLegacy)
        return migrated
    }

    private static func retryCleanup(_ remove: (String) throws -> Void) {
        for key in [legacyProfilesKey, legacyKey, "account"] {
            // A failed deletion is retried on the next load of the saved workspace.
            try? remove(key)
        }
    }
}
