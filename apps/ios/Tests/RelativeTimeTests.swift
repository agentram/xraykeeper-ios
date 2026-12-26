import XCTest
@testable import XrayKeeperTunnel

final class RelativeTimeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let english = Locale(identifier: "en_US")

    func testTheUpdatedLineShowsOneUnit() {
        let text = RelativeTime.text(now.addingTimeInterval(-65), now: now, locale: english)
        XCTAssertEqual(text, "1 min. ago")
        let hours = RelativeTime.text(now.addingTimeInterval(-7_205), now: now, locale: english)
        XCTAssertEqual(hours, "2 hr. ago")
    }

    func testARecentUpdateIsJustNow() {
        XCTAssertEqual(RelativeTime.text(now.addingTimeInterval(-10), now: now, locale: english), "just now")
    }
}
