import Foundation
import MobileCore
import NetworkExtension
import SwiftUI
import UIKit

private struct Inspection: Decodable {
    struct Row: Decodable {
        let id: String?
        let name: String
        let link: String?
        let issue: String?
        let transport: String?
    }
    let profiles: [Row]?
}

private struct Inspected {
    let profiles: [MobileProfile]
    let rejected: [RejectedProfile]
}

@MainActor
final class TunnelModel: ObservableObject {
    enum Phase: String, CaseIterable {
        case disconnected, waiting, connecting, checking, switching, reconnecting, connected, unconfirmed, disconnecting
    }

    enum CollectStep: Equatable {
        case idle, checking, recording(Int), building, ready
    }

    static let collectSeconds = 60

    @Published private(set) var busy = false
    /// A code or link is being added; a network error then is not about saved profiles.
    private var activating = false
    @Published private(set) var profiles: [MobileProfile] = []
    @Published private(set) var selected: MobileProfile?
    @Published private(set) var phase: Phase = .disconnected
    @Published var issue: String?
    @Published var code = "" {
        didSet { if code != oldValue { recognizedCode = false } }
    }
    @Published private(set) var canResume = false
    @Published private(set) var recognizedCode = false
    @Published private(set) var lastCheck: Bool?
    @Published private(set) var checkedAt: Date?
    @Published private(set) var subscriptionUpdatedAt: Date?
    /// Why the last connect or switch failed (VPN off) or why sites do not open (VPN on).
    @Published private(set) var failure: String?
    @Published private(set) var failedProfile: String?
    /// The phone's network changed and the tunnel restarts on the new one.
    @Published private(set) var networkChanged = false
    /// During a connect: the tunnel is up and the app checks sites through it.
    @Published private(set) var checkingInternet = false
    private var loaded = false
    private var subscriptionAttemptedAt: Date?

    private let delivery = SubscriptionClient()
    var canUpdateProfiles: Bool { snapshot.subscriptionURL != nil }
    @Published private(set) var needsNewAccess = false
    private var snapshot = Snapshot()
    private let tunnel: SystemTunnel?
    private let loop: ConnectionLoop
    /// Debug-only UI fixture name: a fake tunnel and in-memory access, nothing stored.
    private let fixture: String?
    @Published private(set) var access: AccessStatus?
    private var stopping = false
    private var startedAt = Date.distantPast
    private var background: UIBackgroundTaskIdentifier = .invalid
    private var evidence: [String] = []
    @Published private(set) var collectStep: CollectStep = .idle
    @Published private(set) var reportFile: URL?
    @Published private(set) var reportRecordedWhileOff = false
    private var collector: Task<Void, Never>?
    private var finishRequested = false
    private var manualRejected: [RejectedProfile] = []
    private var failedImportRejected: [RejectedProfile] = []
    private var subscriptionResult: String?
    private var reconnects = 0
    private var lastIssue: String?
    private var issueCounts: [String: Int] = [:]

    init() {
        #if DEBUG
        let fixture = UIFixture.name
        #else
        let fixture: String? = nil
        #endif
        self.fixture = fixture
        let tunnel = fixture == nil && Self.supportsTunnel ? SystemTunnel() : nil
        self.tunnel = tunnel
        var control: TunnelControl = tunnel ?? UnavailableTunnel()
        #if DEBUG
        if let fixture { control = FixtureTunnel(fixture) }
        #endif
        loop = ConnectionLoop(control: control, clock: SystemClock())
        loop.onChange = { [weak self] in self?.loopChanged($0) }
    }

    /// True where the VPN can run: a device build, or the UI fixture.
    private var canTunnel: Bool { tunnel != nil || fixture != nil }

    private func write(_ key: String, _ value: Data?) throws {
        guard fixture == nil else { return }
        try AccessStorage.write(key, value)
    }

    /// The access line for the selected subscription profile; manual profiles have none.
    var accessNotice: AccessNotice? {
        if let selected, snapshot.manualProfiles?.contains(where: { $0.id == selected.id }) == true { return nil }
        return AccessNotice(access, now: .now)
    }

    private var manager: NETunnelProviderManager? { tunnel?.manager }

    func load() async {
        guard !loaded else { return }
        loaded = true
        #if DEBUG
        if let fixture { return loadFixture(fixture) }
        #endif
        await perform {
            snapshot = try SubscriptionWorkspace.load(read: AccessStorage.read,
                save: { try AccessStorage.write($0, $1) },
                removeLegacy: { try AccessStorage.write($0, nil) })
            if snapshot.subscriptionDisabled == true { show(.subscriptionDisabled) }
            presentSnapshot()
            guard let tunnel else { return }
            try await tunnel.load()
            let active = try AccessStorage.read("active-profile")
            let activeLink = active.flatMap { String(data: $0, encoding: .utf8) }.map { String($0.prefix { $0 != "#" }) }
            if active != nil && activeLink != selected?.connectionLink {
                try invalidateActiveProfile()
            } else {
                statusChanged()
            }
        }
    }

    func acceptQR(_ value: String) {
        let validCode = (try? Setup.parse(value)) != nil
        guard validCode || Setup.subscriptionURL(value) != nil || value.hasPrefix("vless://") else {
            show(.code)
            return
        }
        issue = nil
        code = value
        recognizedCode = true
    }

    func qrFailed(camera: Bool = false) { show(camera ? .camera : .qr) }

    func activate() async {
        activating = true
        defer { activating = false }
        await perform { try await activateSubscription() }
    }

    func refresh() async {
        await perform {
            guard let url = snapshot.subscriptionURL else { return }
            try await updateSubscription(url)
        }
    }

    func removeAccess() async {
        await perform {
            try invalidateActiveProfile()
            try store(Snapshot(legacyProfilesHandled: true))
            manualRejected = []
            failedImportRejected = []
            // Best effort: the saved tunnel evidence goes with the access it describes.
            if canTunnel { try? write(TunnelDiagnostics.storageKey, nil) }
            resetCollection()
            code = ""
            try write(SubscriptionWorkspace.legacyProfilesKey, nil)
        }
    }

    func refreshSubscriptionIfDue() async {
        guard snapshot.subscriptionDisabled != true, let url = snapshot.subscriptionURL else { return }
        if let last = subscriptionAttemptedAt ?? snapshot.subscriptionUpdatedAt,
           Date.now.timeIntervalSince(last) < 15 * 60 { return }
        await perform(silent: true) { try await updateSubscription(url) }
    }

    private func activateSubscription() async throws {
        let input = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = Setup.subscriptionURL(input) {
            try await updateSubscription(url)
        } else if input.hasPrefix("vless://") {
            var next = snapshot
            let inspected = try inspect(input)
            let incoming = inspected.profiles
            manualRejected = Array((inspected.rejected + manualRejected).prefix(50))
            var manual = next.manualProfiles ?? []
            for profile in incoming where !profiles.contains(where: { $0.id == profile.id }) {
                manual.append(profile)
            }
            next.manualProfiles = manual
            next.selected = next.selected ?? incoming.first?.id
            try store(next)
        } else {
            let pending = snapshot.pending
            let parsed = input.isEmpty ? nil : try Setup.parse(input)
            guard let setup = parsed.flatMap({ $0.code == pending?.code ? pending : $0 }) ?? pending,
                  let url = setup.deviceURL else { throw Issue.code }
            var next = snapshot
            next.pending = setup
            try store(next)
            do { try await delivery.activateSubscription(setup) }
            catch Issue.used {
                next.pending = nil
                try store(next)
                throw Issue.used
            }
            try await updateSubscription(url)
        }
        code = ""
        recognizedCode = false
    }

    private func updateSubscription(_ url: URL) async throws {
        subscriptionAttemptedAt = .now
        do {
            try await downloadSubscription(url)
            subscriptionResult = "ok"
        } catch {
            subscriptionResult = (error as? Issue).map { "\($0)" } ?? (error is CancellationError ? "cancelled" : "network")
            throw error
        }
    }

    private func downloadSubscription(_ url: URL) async throws {
        let downloaded: SubscriptionDownload
        do { downloaded = try await delivery.subscription(url) }
        catch Issue.subscriptionDisabled {
            if url == snapshot.subscriptionURL {
                var next = snapshot
                if snapshot.manualProfiles?.contains(where: { $0.id == snapshot.selected }) != true && snapshot.selected != nil {
                    try invalidateActiveProfile()
                    next.selected = nil
                }
                next.profiles = []
                next.subscriptionRejected = nil
                next.subscriptionUpdatedAt = .now
                next.subscriptionDisabled = true
                try store(next)
            }
            throw Issue.subscriptionDisabled
        }
        if downloaded.text == nil, let access = downloaded.access, access.withdrawn,
           url == snapshot.subscriptionURL, !snapshot.profiles.isEmpty {
            // Access ended or the traffic ran out: keep the profiles for when the provider restores it.
            var next = snapshot
            next.access = access
            next.subscriptionUpdatedAt = .now
            next.subscriptionDisabled = false
            try store(next)
            let running = loop.active ? snapshot.profiles.contains(where: { $0.id == loop.runningProfile })
                : tunnel?.isRunning == true
            if running { stop() }
            return
        }
        let profiles: [MobileProfile]
        var rejected: [RejectedProfile] = []
        if let text = downloaded.text {
            let inspected = try inspect(text)
            profiles = inspected.profiles
            rejected = inspected.rejected
        } else { profiles = [] }
        var next = snapshot
        let previous = selected
        let manualSelection = next.manualProfiles?.first { $0.id == previous?.id }
        // A refresh keeps the selection; a removed or changed profile gives way to
        // the one with the same name, else to the first of the list.
        let replacement = profiles.first { $0.id == previous?.id && $0.connectionLink == previous?.connectionLink }
            ?? profiles.first { $0.name == previous?.name } ?? profiles.first
        next.selected = manualSelection?.id ?? replacement?.id
        let changed = previous != nil && manualSelection == nil && replacement?.connectionLink != previous?.connectionLink
        next.needsNewAccess = nil
        next.profiles = profiles
        next.subscriptionRejected = rejected.isEmpty ? nil : RejectedProfiles(rejected)
        next.pending = nil
        next.subscriptionURL = url
        next.subscriptionID = downloaded.id
        next.subscriptionRevision = downloaded.revision
        next.subscriptionUpdatedAt = .now
        next.subscriptionDisabled = false
        next.access = downloaded.access
        try store(next)
        if profiles.isEmpty, let access = downloaded.access, access.withdrawn {
            throw access.state == AccessStatus.quota ? Issue.quotaReached : Issue.accessEnded
        }
        if changed {
            // A running VPN continues with the replacement while the person is looking;
            // a refresh in the background, with no replacement left, or to a profile that does
            // not encrypt traffic, stops it as before.
            if let replacement, !replacement.unencrypted, loop.active,
               UIApplication.shared.applicationState == .active {
                try switchRunning(to: replacement)
            } else {
                try invalidateActiveProfile()
            }
        }
    }

    /// Selects a profile. A running VPN switches to it without turning off.
    func select(_ profile: MobileProfile) async -> Bool {
        await perform {
            guard profile.id != selected?.id else { return }
            var next = snapshot
            next.selected = profile.id
            try store(next)
            if loop.active { try switchRunning(to: profile) }
            else {
                loop.dismissFailure()
                if canTunnel { try write("active-profile", nil) }
            }
        }
    }

    /// The profile to offer after a failure, or nil when another profile would not help.
    var nextProfile: MobileProfile? {
        guard let failure, FailureReason(code: failure).suggestsAnotherProfile else { return nil }
        return ProfileOrder.next(after: failedProfile ?? selected?.id, in: profiles)
    }

    /// "Try <next>": selects the profile and connects, or switches a VPN that is on.
    func tryProfile(_ profile: MobileProfile) async {
        guard await select(profile) else { return }
        if !loop.active { await connect() }
    }

    /// Runs the current profile again: "Try again" after a failure, "Reconnect" while sites do not open.
    func retry() async {
        if loop.active, let selected {
            guard await perform({ try checkAccess(for: selected) }) else { return }
            startedAt = .now
            loop.start(profile: selected.id)
        } else {
            await connect()
        }
    }

    /// Access the server reported as withdrawn blocks connecting to the subscription's profiles,
    /// with the reason shown instead of a silent no.
    private func checkAccess(for profile: MobileProfile) throws {
        guard let notice = accessNotice, notice.blocking,
              snapshot.profiles.contains(where: { $0.id == profile.id }) else { return }
        if case .quotaReached = notice { throw Issue.quotaReached }
        throw Issue.accessEnded
    }

    private func switchRunning(to profile: MobileProfile) throws {
        try checkAccess(for: profile)
        try write("active-profile", Data(profile.link.utf8))
        record("switch")
        startedAt = .now
        loop.start(profile: profile.id)
    }

    private static var supportsTunnel: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        true
        #endif
    }

    private func invalidateActiveProfile() throws {
        if canTunnel { try write("active-profile", nil) }
        if loop.active || tunnel?.isRunning == true { stop() } else { loop.dismissFailure() }
    }

    func connect() async {
        await perform {
            guard let selected, !loop.active, !stopping else { return }
            guard canTunnel else { throw Issue.simulator }
            try checkAccess(for: selected)
            try write("active-profile", Data(selected.link.utf8))
            startedAt = .now
            loop.start(profile: selected.id)
        }
    }

    /// Turns the VPN off, also during a connect.
    func stop() {
        guard !stopping else { return }
        stopping = true
        failure = nil
        transition(.disconnecting)
        Task {
            await loop.stop()
            stopping = false
            presentLoop()
        }
    }

    /// Re-reads the system VPN status, for example when the app returns to the screen.
    func statusChanged() {
        guard let tunnel, manager != nil else { return }
        statusChanged(tunnel.status)
        loop.resumeChecks()
    }

    func statusChanged(_ status: NEVPNStatus) {
        guard !stopping else { return }
        switch status {
        case .connecting, .connected, .reasserting:
            // The VPN may run without the loop: started from Settings or before the app opened.
            if !loop.active && !loop.attempting { startedAt = .now }
            loop.systemStatus(status, profile: selected?.id)
        case .invalid, .disconnected:
            guard loop.active, !loop.attempting, let tunnel else { return }
            let since = startedAt
            Task {
                let code = await tunnel.lastFailure(since: since)
                guard self.loop.active, !self.loop.attempting, !self.stopping,
                      tunnel.status == .disconnected || tunnel.status == .invalid else { return }
                self.loop.tunnelStopped(code: code)
            }
        default:
            break
        }
    }

    private func loopChanged(_ state: LoopState) {
        switch state {
        case .reaching, .checking, .waitingForNetwork:
            if background == .invalid {
                // Lets a connect finish its budget when the user leaves the app right away.
                background = UIApplication.shared.beginBackgroundTask(withName: "connect") { [weak self] in
                    self?.endBackground()
                }
            }
        default:
            endBackground()
        }
        switch state {
        case .networkChanged: reconnects += 1
        case let .problem(code), let .failed(code, _):
            record(code)
            issueCounts[code, default: 0] += 1
            lastIssue = code
        default: break
        }
        presentLoop()
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    /// Turns the loop's state into what Home shows. Every message belongs to one state.
    private func presentLoop() {
        networkChanged = false
        switch loop.state {
        case .off:
            failure = nil
            transition(stopping ? .disconnecting : .disconnected)
        case .waitingForNetwork:
            failure = nil
            transition(.waiting)
        case let .reaching(mode):
            failure = nil
            lastCheck = nil
            checkingInternet = false
            transition(mode == .connect ? .connecting : mode == .switchProfile ? .switching : .reconnecting)
        case let .checking(mode):
            failure = nil
            lastCheck = nil
            checkingInternet = true
            transition(mode == .connect ? .connecting : mode == .switchProfile ? .switching : .checking)
        case .networkChanged:
            failure = nil
            networkChanged = true
            transition(.reconnecting)
        case let .connected(at):
            failure = nil
            lastCheck = true
            checkedAt = at
            transition(.connected)
        case let .problem(code):
            failure = code
            failedProfile = loop.runningProfile
            lastCheck = false
            transition(.unconfirmed)
        case let .failed(code, _):
            failure = code
            failedProfile = selected?.id
            transition(.disconnected)
        }
    }

    var report: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        var subscriptionEvidence: [String] = []
        if let id = snapshot.subscriptionID { subscriptionEvidence.append("Support ID: \(id)") }
        if let revision = snapshot.subscriptionRevision { subscriptionEvidence.append("Profile revision: \(revision)") }
        if let checked = snapshot.subscriptionUpdatedAt { subscriptionEvidence.append("Profiles updated: \(checked.ISO8601Format())") }
        return (["XrayKeeper Tunnel", "App: \(version)", "Engine: \(AndroidbridgeCoreVersion())",
                 "iOS: \(UIDevice.current.systemVersion)"] + subscriptionEvidence + evidence).joined(separator: "\n")
    }

    private var tunnelSession: NETunnelProviderSession? {
        guard let session = manager?.connection as? NETunnelProviderSession, session.status == .connected else { return nil }
        return session
    }

    /// One flow: check the connection, record sites while the user opens them, then build the file.
    func collectReport(language: String) {
        guard collector == nil else { return }
        finishRequested = false
        reportFile = nil
        collectStep = .checking
        collector = Task { [weak self] in
            guard let self else { return }
            await self.runCollection(language: language)
            self.collector = nil
        }
    }

    func finishCollecting() { finishRequested = true }

    func resetCollection() {
        guard collector == nil else { return }
        collectStep = .idle
        reportFile = nil
    }

    private func runCollection(language: String) async {
        let connected = tunnelSession != nil && [.connected, .unconfirmed, .checking].contains(phase)
        let checks = await TargetChecks.run(path: connected ? "Vpn" : "Direct")
        var end = CollectionEnd.notConnected
        var recorded: Int?
        var reply: [String: Any]?
        if connected, (try? await sendToTunnel(.startSites)) != nil {
            let started = Date.now
            end = .timer
            for left in stride(from: Self.collectSeconds, to: 0, by: -1) {
                collectStep = .recording(left)
                if finishRequested { end = .manual; break }
                if tunnelSession == nil { end = .routeChanged; break }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            recorded = Int(Date.now.timeIntervalSince(started) * 1000)
            reply = try? await sendToTunnel(.finishSites)
            if reply == nil, end != .routeChanged { end = .unavailable }
        } else if connected {
            end = .unavailable
        }
        collectStep = .building
        if reply == nil, tunnelSession != nil { reply = try? await sendToTunnel(.snapshot) }
        let stored = (try? AccessStorage.read(TunnelDiagnostics.storageKey)).flatMap {
            $0.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        }
        let network = await DeviceFacts.network()
        let parts = ReportParts(
            createdAt: .now,
            collection: ["end": end.rawValue, "recordedMs": recorded ?? NSNull(),
                         "providerSource": reply != nil ? "live" : (stored != nil ? "last_saved" : "unavailable")],
            app: DeviceFacts.app(),
            device: DeviceFacts.device(manager: manager, language: language),
            network: network,
            profiles: DiagnosticReport.profiles(
                manual: snapshot.manualProfiles ?? [], subscription: snapshot.profiles, selected: snapshot.selected,
                rejected: (snapshot.subscriptionRejected?.rows ?? []).map { ($0, "subscription 1") }
                    + manualRejected.map { ($0, "manual") } + failedImportRejected.map { ($0, "last failed import") },
                describe: AndroidbridgeDescribeLink),
            subscriptions: DiagnosticReport.subscriptions(snapshot, attemptedAt: subscriptionAttemptedAt,
                                                          lastResult: subscriptionResult, now: .now),
            tunnel: tunnelFacts(),
            checks: checks,
            sites: reply?["sites"] as? [String: Any],
            provider: (reply ?? stored)?["provider"] as? [String: Any],
            engine: (reply ?? stored)?["engine"] as? [String: Any])
        let text = DiagnosticReport.make(parts, redactor: .forSnapshot(snapshot))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(DiagnosticReport.fileName)
        do {
            try Data(text.utf8).write(to: file, options: [.atomic, .completeFileProtection])
            reportFile = file
        } catch {
            reportFile = nil
        }
        reportRecordedWhileOff = !connected
        collectStep = reportFile == nil ? .idle : .ready
        if reportFile == nil { show(.storage) }
    }

    private func tunnelFacts() -> [String: Any] {
        [
            "phase": phase.rawValue,
            "issue": issue != nil || failure != nil ? lastIssue as Any : NSNull(),
            "failure": failure ?? NSNull(),
            "lastCheckPassed": lastCheck ?? NSNull(),
            "lastCheckAtUtc": checkedAt.map { TunnelDiagnostics.timestamp($0) } ?? NSNull(),
            "reconnects": reconnects,
            "errors": issueCounts,
            "events": evidence
        ]
    }

    private func sendToTunnel(_ command: TunnelDiagnostics.Command) async throws -> [String: Any] {
        guard let session = tunnelSession else { throw Issue.connect }
        let data: Data? = try await withCheckedThrowingContinuation { continuation in
            do {
                try session.sendProviderMessage(Data(command.rawValue.utf8)) { continuation.resume(returning: $0) }
            } catch {
                continuation.resume(throwing: error)
            }
        }
        guard let data, let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Issue.connect
        }
        return reply
    }

    private func inspect(_ list: String) throws -> Inspected {
        let output = AndroidbridgeInspect(list)
        let parsed = try JSONDecoder().decode(Inspection.self, from: Data(output.utf8))
        let rows = parsed.profiles ?? []
        let rejected = rows.filter { $0.issue != nil }.prefix(50).map {
            RejectedProfile(name: $0.name, transport: $0.transport ?? "unknown", issue: $0.issue ?? "unknown")
        }
        let profiles = rows.compactMap { row -> MobileProfile? in
            guard row.issue == nil, let id = row.id, let link = row.link else { return nil }
            return MobileProfile(id: id, name: row.name, link: link)
        }
        guard !profiles.isEmpty else {
            failedImportRejected = Array(rejected)
            throw Issue.profiles
        }
        failedImportRejected = []
        var seen = Set<String>()
        return Inspected(profiles: profiles.filter { seen.insert($0.id).inserted }, rejected: Array(rejected))
    }

    #if DEBUG
    /// Shows a fixed state for UI tests and screenshots; nothing is read or stored.
    private func loadFixture(_ name: String) {
        snapshot = UIFixture.snapshot(name, now: .now)
        presentSnapshot()
        guard let first = profiles.first else { return }
        switch name {
        case "connected", "country", "switching", "access-near": loop.attach(profile: first.id)
        case "connecting": loop.start(profile: first.id)
        case "sites-blocked": loop.present(.problem(code: "probe_failed"), running: first.id)
        case "failed": loop.present(.failed(code: "server_unreachable", mode: .connect), running: nil)
        case "waiting": loop.present(.waitingForNetwork(.connect), running: first.id)
        case "network-changed": loop.present(.networkChanged, running: first.id)
        default: break
        }
        if name == "switching", profiles.count > 1 {
            let next = profiles[1]
            Task {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                _ = await select(next)
            }
        }
    }
    #endif

    private func presentSnapshot() {
        var seen = Set<String>()
        profiles = ((snapshot.manualProfiles ?? []) + snapshot.profiles).filter { seen.insert($0.id).inserted }
        needsNewAccess = snapshot.needsNewAccess == true
        selected = profiles.first(where: { $0.id == snapshot.selected })
        canResume = snapshot.pending != nil
        subscriptionUpdatedAt = snapshot.subscriptionUpdatedAt
        access = snapshot.access
    }

    private func store(_ next: Snapshot) throws {
        try write(SubscriptionWorkspace.key, JSONEncoder().encode(next))
        snapshot = next
        presentSnapshot()
    }

    private func transition(_ next: Phase) {
        guard next != phase else { return }
        phase = next
        record(next.rawValue)
    }

    private func record(_ event: String) {
        evidence.append("\(Date.now.ISO8601Format()) \(event)")
        if evidence.count > 12 { evidence.removeFirst() }
    }

    private func show(_ problem: Issue) {
        switch problem {
        case .code: issue = "Check the access code and try again."
        case .used: issue = "This access code is unavailable. Ask for a new one."
        case .subscriptionDisabled: issue = "This subscription was disabled. Ask your VPN provider for access."
        case .network:
            issue = profiles.isEmpty || accessNotice?.blocking == true || activating
                ? "Could not reach the access server. Check the internet and try again."
                : "Could not update profiles. Saved profiles still work."
        case .accessEnded: issue = "Your access has ended. Ask the person who gave you access to extend it."
        case .quotaReached: issue = "Traffic limit reached. Ask the person who gave you access."
        case .qr: issue = "No readable QR code. Choose another image or paste the code."
        case .camera: issue = "The camera is unavailable. Choose an image or paste the code."
        case .profiles: issue = "No compatible profiles were found."
        case .storage: issue = "Could not open or save access on this phone."
        case .connect: issue = "Could not connect. Try another profile."
        case .simulator: issue = "To connect the VPN, use a signed build on an iPhone."
        }
        record(String(describing: problem))
        issueCounts[String(describing: problem), default: 0] += 1
        lastIssue = String(describing: problem)
    }

    @discardableResult
    private func perform(silent: Bool = false, _ action: () async throws -> Void) async -> Bool {
        guard !busy else { return false }
        busy = true
        if !silent { issue = nil }
        defer { busy = false }
        do { try await action(); return true }
        catch is CancellationError { return false }
        catch is AccessStorage.Failure { show(.storage) }
        catch is DecodingError { show(.storage) }
        catch let failure as Issue {
            if !silent || failure == .subscriptionDisabled { show(failure) }
            else { record("subscription_\(failure)") }
        }
        catch { if silent { record("subscription_network") } else { show(.network) } }
        return false
    }
}

/// Stands in for the VPN where the Network Extension cannot run (the simulator).
@MainActor
private final class UnavailableTunnel: TunnelControl {
    var isRunning: Bool { false }
    var hasNetwork: Bool { true }
    func waitForNetwork() async throws {}
    func prepare() async throws { throw ConnectFailure(code: "service_failed") }
    func start(within: TimeInterval) async throws { throw ConnectFailure(code: "service_failed") }
    func restart(within: TimeInterval) async throws { throw ConnectFailure(code: "service_failed") }
    func probe(within: TimeInterval) async -> Bool { false }
    func probeFailure() async -> String { "probe_failed" }
    func stop() async {}
}
