import Foundation
import XCTest
@testable import XrayKeeperTunnel

final class DiagnosticReportTests: XCTestCase {
    private let uuid = "389fa2c5-8d43-47fc-a223-1bd35ed2f02b"
    private let publicKey = "Q2hhbmdlTWVQbGVhc2VUaGlzSXNBVGVzdEtleTEyMzQ"
    private let shortId = "ab0123456789abcd"
    private let subscription = "https://delivery.fixture.test/sub/0f1e2d3c4b5a69788796a5b4c3d2e1f0?token=fixture-private-marker"
    private let commit = "28015b54ce4049a37bbce34396978480e2b7caa6"
    private let supportId = "0123456789abcdef0123456789abcdef"

    private var link: String {
        "vless://\(uuid)@vpn.fixture.test:443?type=tcp&security=reality&encryption=none&flow=xtls-rprx-vision"
            + "&sni=cover.fixture.test&fp=chrome&pbk=\(publicKey)&sid=\(shortId)#vpn.fixture.test%20Reality"
    }

    private var secrets: [String] {
        [uuid, publicKey, shortId, "vpn.fixture.test", "cover.fixture.test", subscription, "delivery.fixture.test",
         "0f1e2d3c4b5a69788796a5b4c3d2e1f0", "fixture-private-marker", "vless://"]
    }

    private func snapshot() -> Snapshot {
        var snapshot = Snapshot()
        snapshot.profiles = [MobileProfile(id: "reality", name: "vpn.fixture.test Reality", link: link),
                             MobileProfile(id: "plain", name: "Fallback", link: link.replacingOccurrences(of: "reality", with: "none"))]
        snapshot.selected = "reality"
        snapshot.subscriptionURL = URL(string: subscription)
        snapshot.subscriptionID = supportId
        snapshot.subscriptionRevision = "0123456789abcdef"
        snapshot.subscriptionUpdatedAt = Date(timeIntervalSince1970: 1_700_000_000)
        snapshot.subscriptionRejected = RejectedProfiles([
            RejectedProfile(name: "Legacy gRPC", transport: "unsupported", issue: "unsupported_profile")])
        return snapshot
    }

    private func parts(_ snapshot: Snapshot, logLines: Int = 3) -> ReportParts {
        let describe: (String) -> String = { _ in
            #"{"network":"tcp","security":"reality","vlessEncryption":false,"encryption":"none","port":443}"#
        }
        let log: [[String: Any]] = (0..<logLines).map {
            ["atUtc": "2026-12-08T10:00:00Z", "level": "warning",
             "text": "attempt \($0) " + String(repeating: " filler", count: 40)]
        }
        return ReportParts(
            createdAt: Date(timeIntervalSince1970: 1_700_000_600),
            collection: ["end": CollectionEnd.timer.rawValue, "recordedMs": 60_000],
            app: ["appVersion": "0.3.0", "build": "debug", "buildNumber": "4", "coreCommit": commit, "engineVersion": "26.3.27"],
            device: ["model": "iPhone17,1", "systemVersion": "26.0", "locale": "en_US", "lowPowerMode": false, "vpnConfigured": true],
            network: ["interface": "wifi", "status": "satisfied", "ipv4": true, "ipv6": false],
            profiles: DiagnosticReport.profiles(
                manual: [], subscription: snapshot.profiles, selected: snapshot.selected,
                rejected: [(snapshot.subscriptionRejected!.rows[0], "subscription 1"),
                           (RejectedProfile(name: "Manual vpn.fixture.test", transport: "unsupported", issue: "invalid_profile"), "manual")],
                describe: describe),
            subscriptions: DiagnosticReport.subscriptions(snapshot, attemptedAt: nil, lastResult: nil,
                                                          now: Date(timeIntervalSince1970: 1_700_000_600)),
            tunnel: ["phase": "connected", "lastCheckPassed": true, "reconnects": 1, "errors": [:] as [String: Int],
                     "events": ["2026-12-08T10:00:00Z connecting", "2026-12-08T10:00:01Z connected"]],
            checks: [["target": "www.gstatic.com", "path": "Vpn", "outcome": "Passed", "totalMs": 120,
                      "tcp": ["family": "IPv4"], "http": ["status": 204], "tls": ["version": "TLSv1.3"]]],
            sites: ["hosts": [["host": "blocked.example.net", "port": 443, "failed": 2, "outcomes": ["timeout": 2]]],
                    "connections": [["host": "blocked.example.net", "port": 443, "outcome": "timeout", "detail": subscription]]],
            provider: ["timeline": [["stage": "endpoint_ok", "family": "IPv4", "durationMs": 40],
                                    ["stage": "engine_started", "durationMs": 12]]],
            engine: ["sessions": [["bytesDown": 2_500_000, "bytesUp": 4096, "connections": 9, "failedConnections": 2,
                                   "firstResponseMs": 180]],
                     "log": log, "timeline": [] as [Any]])
    }

    func testReportKeepsTroubleshootingDataWithoutAccessSecrets() throws {
        let snapshot = snapshot()
        let text = DiagnosticReport.make(parts(snapshot), redactor: .forSnapshot(snapshot))
        for secret in secrets { XCTAssertNil(text.range(of: secret, options: .caseInsensitive), "report keeps \(secret)") }
        XCTAssertTrue(text.hasPrefix(#"{"summary":"#))
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(report["schemaVersion"] as? Int, DiagnosticReport.schema)
        let summary = (report["summary"] as? [String] ?? []).joined(separator: "\n")
        for line in ["Profile 1 of 2", "tcp/reality", "blocked.example.net:443 timeout x2",
                     "Check www.gstatic.com via Vpn: Passed HTTP 204", "2.4 MB down", "Rejected profiles",
                     "endpoint_ok IPv4 40 ms", "Core 28015b5", "VLESS Encryption false", "low power false"] {
            XCTAssertTrue(summary.contains(line), "summary misses \(line): \(summary)")
        }
        let app = try XCTUnwrap(report["app"] as? [String: Any])
        XCTAssertEqual(app["coreCommit"] as? String, commit)
        let source = try XCTUnwrap((report["subscriptions"] as? [[String: Any]])?.first)
        XCTAssertEqual(source["supportId"] as? String, supportId)
        XCTAssertEqual(source["lastResult"] as? String, "ok")
        XCTAssertEqual(source["ageMinutes"] as? Int, 10)
        XCTAssertEqual(source["rejected"] as? Int, 1)
        let profiles = try XCTUnwrap(report["profiles"] as? [String: Any])
        XCTAssertEqual(profiles["selected"] as? Int, 1)
        let first = try XCTUnwrap((profiles["items"] as? [[String: Any]])?.first)
        XCTAssertNil(first["label"])
        XCTAssertNil(text.range(of: "Legacy gRPC"))
        let rejected = try XCTUnwrap(profiles["rejected"] as? [[String: Any]])
        XCTAssertEqual(rejected.compactMap { $0["issue"] as? String }, ["unsupported_profile", "invalid_profile"])
    }

    func testOversizedReportDropsOldestEngineLogLinesFirst() throws {
        let snapshot = snapshot()
        let text = DiagnosticReport.make(parts(snapshot, logLines: 4000), redactor: .forSnapshot(snapshot))
        XCTAssertLessThanOrEqual(text.utf8.count, DiagnosticReport.maxBytes)
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let engine = try XCTUnwrap(report["engine"] as? [String: Any])
        XCTAssertEqual(engine["trimmedForSize"] as? Bool, true)
        XCTAssertTrue(text.contains("attempt 3999 "))
        XCTAssertFalse(text.contains("attempt 0 "))
        XCTAssertNotNil(report["sites"] as? [String: Any])
    }

    func testRedactorRemovesStoredAccessDataAndGenericSecrets() {
        let redactor = ReportRedactor.forSnapshot(snapshot())
        let text = redactor.text("Connect \(link) via \(subscription) token=\(publicKey) code OT1:https://x.test/#abc")
        for secret in secrets { XCTAssertNil(text.range(of: secret, options: .caseInsensitive), "kept \(secret): \(text)") }
        XCTAssertFalse(text.contains("x.test") || text.contains("#abc"))
        XCTAssertEqual(ReportRedactor([]).text(#"{"a":"https://x.test/p?q=1","b":"\#(uuid)"}"#), #"{"a":"<url>","b":"<uuid>"}"#)
        XCTAssertEqual(ReportRedactor(["none", "ab"]).text("plain words and none stay"), "plain words and none stay")
        XCTAssertEqual(ReportRedactor([]).text(commit, keep: [commit]), commit)
        let named = ReportRedactor(ReportRedactor.linkSecrets(
            "vless://\(uuid)@vpn.fixture.test:443?type=tcp&security=tls&sni=cover.fixture.online"))
        XCTAssertEqual(named.text("online shop.fixture.online"), "online shop.fixture.online")
        let flagged = ReportRedactor(ReportRedactor.linkSecrets(
            "vless://\(uuid)@vpn.fixture.test:443?security=reality&support-x25519mlkem768=true"))
        XCTAssertEqual(flagged.text(#"{"vpn":true}"#), #"{"vpn":true}"#)
        XCTAssertEqual(ReportRedactor([]).text(commit), "<redacted>")
    }

    func testHarmlessLinkValuesKeepTheReportReadable() throws {
        var snapshot = snapshot()
        snapshot.subscriptionURL = URL(string: "https://delivery.fixture.test/sub/0f1e2d3c4b5a6978"
            + "?raw=true&cache=false&limit=2500000&view=port&token=fixture-private-marker")
        let text = DiagnosticReport.make(parts(snapshot), redactor: .forSnapshot(snapshot))
        XCTAssertTrue(text.hasPrefix(#"{"summary":"#))
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let network = try XCTUnwrap(report["network"] as? [String: Any])
        XCTAssertEqual(network["ipv4"] as? Bool, true)
        XCTAssertEqual(network["ipv6"] as? Bool, false)
        let sessions = try XCTUnwrap((report["engine"] as? [String: Any])?["sessions"] as? [[String: Any]])
        XCTAssertEqual(sessions.first?["bytesDown"] as? Int, 2_500_000)
        let hosts = try XCTUnwrap((report["sites"] as? [String: Any])?["hosts"] as? [[String: Any]])
        XCTAssertEqual(hosts.first?["port"] as? Int, 443)
        let summary = (report["summary"] as? [String] ?? []).joined(separator: "\n")
        XCTAssertTrue(summary.contains("IPv4 true · IPv6 false"), summary)
        for secret in secrets + ["0f1e2d3c4b5a6978"] {
            XCTAssertNil(text.range(of: secret, options: .caseInsensitive), "report keeps \(secret)")
        }
    }

    func testRedactorCleansNestedAndEscapedValues() throws {
        var snapshot = snapshot()
        snapshot.subscriptionURL = URL(string: subscription + "&key=pa%2Fss%22word")
        let redactor = ReportRedactor.forSnapshot(snapshot)
        let deep = DiagnosticReport.json(["id": uuid])
        let input: [String: Any] = [
            "parts": ["https://", ["host": "delivery.fixture.test", "path": ["sub", "0f1e2d3c4b5a69788796a5b4c3d2e1f0"]] as [String: Any],
                      "token=fixture-private-marker"] as [Any],
            "embedded": DiagnosticReport.json(["url": subscription, "deep": deep]),
            "slashes": subscription.replacingOccurrences(of: "/", with: #"\/"#),
            "unicode": "vpn.fixture.test".utf16.map { String(format: #"\u%04x"#, Int($0)) }.joined(),
            "half": #"\ud800 left"#,
            "quoted": #"key pa/ss"word"#,
            "line": #"failed\n"# + uuid,
            "errors": ["vpn.fixture.test": 1, "cover.fixture.test": 2, "probe_failed": 3],
            shortId: ["kept": true]
        ]
        // The parser also resolves escapes in the report itself.
        let text = redactor.json(DiagnosticReport.json(input).replacingOccurrences(of: "fixture-private", with: #"\u0066ixture-private"#))
        for secret in secrets.filter({ $0 != "vless://" }) + ["pa/ss", #"\u0076"#, #"\/"#] {
            XCTAssertNil(text.range(of: secret, options: .caseInsensitive), "kept \(secret): \(text)")
        }
        let out = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(out["errors"] as? [String: Int], ["<redacted>": 2, "<redacted> 2": 1, "probe_failed": 3])
        XCTAssertEqual(out["unicode"] as? String, "<redacted>")
        let parts = try XCTUnwrap(out["parts"] as? [Any])
        XCTAssertEqual(((parts[1] as? [String: Any])?["path"] as? [String])?.first, "sub")
        XCTAssertEqual((out["<redacted>"] as? [String: Any])?["kept"] as? Bool, true)
    }

    func testUnreadableReportIsCleanedAsText() {
        let out = ReportRedactor(["2500000", "vpn.fixture.test"])
            .json(#"{"bytes":2500000,"host":"vpn.fixture.test","id":"\#(uuid)","url":"https://x.test/p" "#)
        XCTAssertEqual(out, #"{"bytes":<redacted>,"host":"<redacted>","id":"<uuid>","url":"<url>" "#)
    }

    func testRejectedProfilesSurviveStorageAndOldSnapshotsDecode() throws {
        let stored = try JSONEncoder().encode(snapshot())
        let decoded = try JSONDecoder().decode(Snapshot.self, from: stored)
        XCTAssertEqual(decoded.subscriptionRejected?.rows.first?.issue, "unsupported_profile")
        let damaged = try JSONDecoder().decode(Snapshot.self, from: Data(
            #"{"profiles":[],"subscriptionRejected":[{"name":"A","transport":"tcp","issue":"x"},{"name":1}]}"#.utf8))
        XCTAssertEqual(damaged.subscriptionRejected?.rows.count, 1)
        let legacy = try JSONDecoder().decode(Snapshot.self, from: Data(#"{"profiles":[],"selected":null}"#.utf8))
        XCTAssertNil(legacy.subscriptionRejected)
    }

    func testCleanReplacesOptionalsAndDates() {
        let missing: String? = nil
        let value = DiagnosticReport.json(["a": missing as Any, "b": Date(timeIntervalSince1970: 0), "c": [1, Optional(2) as Any]])
        XCTAssertEqual(value, #"{"a":null,"b":"1970-01-01T00:00:00.000Z","c":[1,2]}"#)
    }

    func testTargetCheckReportsFailureWithoutAddress() async {
        // Port 9 on loopback is closed on the simulator host, so the check fails fast.
        let result = await TargetChecks.check(URL(string: "https://127.0.0.1:9/generate_204")!, expected: 204, path: "Direct")
        XCTAssertEqual(result["target"] as? String, "127.0.0.1")
        XCTAssertNotEqual(result["outcome"] as? String, "Passed")
        XCTAssertNotNil(result["dns"] as? [String: Any])
    }
}
