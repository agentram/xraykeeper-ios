import XCTest
@testable import XrayKeeperTunnel

final class AccessStatusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testUserinfoGivesTheEndDateAndTraffic() throws {
        let status = try XCTUnwrap(AccessStatus.parse(
            userinfo: "upload=1000; download=2000; total=10000; expire=1800864000", reason: nil))
        XCTAssertEqual(status.usedBytes, 3000)
        XCTAssertEqual(status.totalBytes, 10000)
        XCTAssertEqual(status.expiresAt, Date(timeIntervalSince1970: 1_800_864_000))
        XCTAssertFalse(status.withdrawn)
    }

    func testZeroAndMissingLimitsMeanNoLimit() {
        XCTAssertNil(AccessStatus.parse(userinfo: "upload=5; download=5; total=0; expire=0", reason: nil))
        XCTAssertNil(AccessStatus.parse(userinfo: nil, reason: nil))
        XCTAssertNil(AccessStatus.parse(userinfo: "garbage; total=abc; expire=-1", reason: nil))
    }

    func testAnOversizedHeaderIsIgnored() {
        let padding = String(repeating: "x", count: 600)
        XCTAssertNil(AccessStatus.parse(userinfo: "total=100; download=99; note=\(padding)", reason: nil))
    }

    func testTrafficSumsCannotOverflow() throws {
        let status = try XCTUnwrap(AccessStatus.parse(
            userinfo: "upload=\(Int64.max); download=\(Int64.max); total=100", reason: nil))
        XCTAssertEqual(status.usedBytes, Int64.max)
        XCTAssertTrue(status.quotaReached)
    }

    func testOnlyKnownReasonsAreKept() {
        XCTAssertEqual(AccessStatus.parse(userinfo: nil, reason: "expired")?.state, AccessStatus.expired)
        XCTAssertEqual(AccessStatus.parse(userinfo: nil, reason: "quota")?.state, AccessStatus.quota)
        XCTAssertNil(AccessStatus.parse(userinfo: nil, reason: "<script>"))
    }

    func testAPassedDateAloneOnlyWarns() throws {
        let passed = AccessStatus(expiresAt: now.addingTimeInterval(-60))
        let notice = try XCTUnwrap(AccessNotice(passed, now: now))
        XCTAssertEqual(notice, .ended(now.addingTimeInterval(-60), confirmed: false))
        XCTAssertFalse(notice.blocking)
        XCTAssertTrue(notice.serious)
    }

    func testAReportedWithdrawalBlocks() throws {
        let ended = try XCTUnwrap(AccessNotice(AccessStatus(state: AccessStatus.expired), now: now))
        XCTAssertTrue(ended.blocking)
        let quota = try XCTUnwrap(AccessNotice(AccessStatus(state: AccessStatus.quota), now: now))
        XCTAssertEqual(quota, .quotaReached(confirmed: true))
        XCTAssertTrue(quota.blocking)
    }

    func testWarningsBeforeTheEndAndTheLimit() {
        let soon = AccessStatus(expiresAt: now.addingTimeInterval(3 * 86_400))
        XCTAssertEqual(AccessNotice(soon, now: now), .endsSoon(now.addingTimeInterval(3 * 86_400)))
        let later = AccessStatus(expiresAt: now.addingTimeInterval(30 * 86_400))
        XCTAssertNil(AccessNotice(later, now: now))
        let near = AccessStatus(usedBytes: 85, totalBytes: 100)
        XCTAssertEqual(AccessNotice(near, now: now), .nearQuota(used: 85, total: 100))
        XCTAssertNil(AccessNotice(AccessStatus(usedBytes: 50, totalBytes: 100), now: now))
    }

    func testAServerReasonComesBeforeADateThatPassedOnThePhone() throws {
        let quota = AccessStatus(state: AccessStatus.quota, expiresAt: now.addingTimeInterval(-86_400))
        let notice = try XCTUnwrap(AccessNotice(quota, now: now))
        XCTAssertEqual(notice, .quotaReached(confirmed: true))
        XCTAssertTrue(notice.blocking)
    }

    /// A workspace saved by 0.3.5 has no `access`; a damaged one must not lose the profiles.
    func testStoredWorkspacesWithoutOrWithBadAccessStillLoad() throws {
        let old = """
        {"profiles":[{"id":"p1","name":"Primary","link":"vless://id@primary.example.test:443#Primary"}],
         "selected":"p1","subscriptionURL":"https://delivery.example.test/sub/x",
         "subscriptionUpdatedAt":700000000,"legacyProfilesHandled":true}
        """
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(old.utf8))
        XCTAssertNil(snapshot.access)
        XCTAssertEqual(snapshot.selected, "p1")
        XCTAssertEqual(snapshot.profiles.count, 1)

        for bad in ["\"oops\"", "42", "{\"state\":\"unknown\",\"usedBytes\":\"x\"}"] {
            let damaged = old.replacingOccurrences(of: "\"legacyProfilesHandled\":true",
                                                   with: "\"legacyProfilesHandled\":true,\"access\":\(bad)")
            let loaded = try JSONDecoder().decode(Snapshot.self, from: Data(damaged.utf8))
            XCTAssertEqual(loaded.profiles.count, 1, bad)
            XCTAssertNil(AccessNotice(loaded.access, now: now).flatMap { $0.blocking ? $0 : nil }, bad)
        }
    }

    func testTrafficAmountsFollowTheAppLanguage() {
        XCTAssertEqual(AccessNotice.bytes(12_000_000_000, Locale(identifier: "en")), "12 GB")
        XCTAssertEqual(AccessNotice.bytes(12_000_000_000, Locale(identifier: "ru")).replacingOccurrences(of: "\u{a0}", with: " "), "12 ГБ")
    }
}
