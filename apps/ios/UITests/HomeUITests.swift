import XCTest

/// Screens of every connection and access state from fixed fixtures,
/// in the dark and light themes and with large text.
final class HomeUITests: XCTestCase {
    private struct Look {
        let theme: String
        let largeText: Bool
        var label: String { theme + (largeText ? "-large" : "") }
    }

    private let looks = [Look(theme: "dark", largeText: false),
                         Look(theme: "light", largeText: false),
                         Look(theme: "dark", largeText: true)]

    override func setUp() {
        continueAfterFailure = true
    }

    private func launch(_ fixture: String, _ look: Look) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-fixture", fixture, "-theme", look.theme, "-language", "en",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if look.largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        }
        app.launch()
        return app
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Waits until the status line reads `text`.
    private func status(_ app: XCUIApplication, _ text: String, timeout: TimeInterval = 8) -> Bool {
        let element = app.descendants(matching: .any)["vpn-status"]
        let shows = NSPredicate(format: "label CONTAINS %@", text)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: shows, object: element)], timeout: timeout) == .completed
    }

    private func check(_ fixture: String, _ expect: (XCUIApplication) -> Void) {
        for look in looks {
            let app = launch(fixture, look)
            XCTAssertTrue(app.buttons["settings"].waitForExistence(timeout: 15), "\(fixture) \(look.label)")
            expect(app)
            capture(app, "\(fixture)-\(look.label)")
            app.terminate()
        }
    }

    func testOff() {
        check("off") { app in
            XCTAssertTrue(app.buttons["connect"].exists)
            XCTAssertTrue(status(app, "Not connected"))
        }
    }

    func testConnecting() {
        check("connecting") { app in
            XCTAssertTrue(status(app, "Connecting…"))
        }
    }

    func testConnected() {
        check("connected") { app in
            XCTAssertTrue(status(app, "VPN is on"))
            // The main button turns the VPN off; the separate link is only for sites that do not open.
            XCTAssertTrue(app.buttons["connect"].exists)
            XCTAssertFalse(app.buttons["turn-off"].exists)
            XCTAssertTrue(app.descendants(matching: .any)["route"].exists)
        }
    }

    func testCountry() {
        check("country") { app in
            XCTAssertTrue(status(app, "VPN is on"))
            let route = app.descendants(matching: .any)["route"]
            XCTAssertTrue(route.label.contains("Germany, example-node · TLS"), route.label)
        }
    }

    func testSwitching() {
        check("switching") { app in
            XCTAssertTrue(status(app, "Switching to Backup…"))
        }
    }

    func testSitesBlocked() {
        check("sites-blocked") { app in
            XCTAssertTrue(status(app, "Sites do not open"))
            XCTAssertTrue(app.buttons["try-next"].exists)
            XCTAssertTrue(app.buttons["turn-off"].exists)
        }
    }

    func testFailed() {
        check("failed") { app in
            XCTAssertTrue(status(app, "Could not connect"))
            XCTAssertTrue(app.buttons["try-next"].exists)
        }
    }

    func testWaitingForNetwork() {
        check("waiting") { app in
            XCTAssertTrue(status(app, "Waiting for internet…"))
        }
    }

    func testNetworkChanged() {
        check("network-changed") { app in
            XCTAssertTrue(status(app, "Reconnecting…"))
        }
    }

    func testAccessEndsSoon() {
        check("access-near") { app in
            XCTAssertTrue(app.descendants(matching: .any)["access-notice"].waitForExistence(timeout: 5))
        }
    }

    func testAccessEnded() {
        check("access-ended") { app in
            XCTAssertTrue(app.descendants(matching: .any)["access-notice"].waitForExistence(timeout: 5))
        }
    }

    func testOnboarding() {
        check("onboarding") { app in
            XCTAssertTrue(app.buttons["scan-qr"].exists)
            XCTAssertTrue(app.buttons["enter-code"].exists)
        }
    }

    func testSettings() {
        for look in looks {
            let app = launch("connected", look)
            XCTAssertTrue(app.buttons["settings"].waitForExistence(timeout: 15))
            app.buttons["settings"].tap()
            XCTAssertTrue(app.staticTexts["Appearance"].waitForExistence(timeout: 5))
            // The fixture's profiles were updated two hours ago: one unit, no minutes.
            let updated = app.staticTexts["profiles-updated"]
            XCTAssertTrue(updated.waitForExistence(timeout: 5))
            XCTAssertTrue(updated.label.contains("2 hr"), updated.label)
            XCTAssertFalse(updated.label.contains("min"), updated.label)
            capture(app, "settings-\(look.label)")
            app.terminate()
        }
    }
}
