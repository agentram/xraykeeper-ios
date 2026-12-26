import XCTest
@testable import XrayKeeperTunnel

final class CountryFlagTests: XCTestCase {
    func testSplitsTheLeadingFlag() {
        let parsed = FlaggedName("🇩🇪 example-node · REALITY")
        XCTAssertEqual(parsed.name, "example-node · REALITY")
        XCTAssertEqual(parsed.flag, "🇩🇪")
        XCTAssertEqual(parsed.country, "DE")
        XCTAssertEqual(parsed.spoken(Locale(identifier: "en")), "Germany, example-node · REALITY")
        XCTAssertEqual(parsed.spoken(Locale(identifier: "ru")), "Германия, example-node · REALITY")
        XCTAssertEqual(FlaggedName("🇳🇱VPN").country, "NL")
    }

    func testKeepsOtherNamesAsTheyAre() {
        for name in ["", "example-node", "🚀 fast", "VPN 🇩🇪", "🇩 half", "🇩🇪"] {
            let parsed = FlaggedName(name)
            XCTAssertEqual(parsed.name, name)
            XCTAssertNil(parsed.flag)
            XCTAssertEqual(parsed.spoken(Locale(identifier: "en")), name)
        }
    }
}
