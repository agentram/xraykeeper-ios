import Foundation
import XCTest

final class SubscriptionUITests: XCTestCase {
    @MainActor
    func testHTTPSSubscriptionRefreshesAndRemovesRevokedProfiles() async throws {
        let input = try XCTUnwrapOrSkip(ProcessInfo.processInfo.environment["XRAYKEEPER_FIXTURE_SUBSCRIPTION"])
        let source = try XCTUnwrap(URL(string: input))
        try await changeFixture(source, to: "initial")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-language", "en"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Add your access"].waitForExistence(timeout: 15))
        app.buttons["enter-code"].tap()
        let field = app.descendants(matching: .any)["code-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(input)
        app.buttons["continue"].tap()
        let chips = app.descendants(matching: .any)["profile-chips"]
        guard chips.waitForExistence(timeout: 20) else {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "subscription-failure"
            attachment.lifetime = .keepAlways
            add(attachment)
            XCTFail(message(app) ?? "No subscription profiles appeared")
            return
        }
        XCTAssertTrue(app.buttons["Primary"].waitForExistence(timeout: 8))
        app.buttons["Backup"].tap()
        XCTAssertTrue(selected(app, "Backup"))
        app.terminate()
        app.launch()
        XCTAssertTrue(chips.waitForExistence(timeout: 12))
        XCTAssertTrue(selected(app, "Backup"))

        try await changeFixture(source, to: "unavailable")
        refresh(app)
        XCTAssertEqual(message(app, waiting: 10), "Could not update profiles. Saved profiles still work.")
        closeSettings(app)
        XCTAssertTrue(selected(app, "Backup"))

        try await changeFixture(source, to: "updated")
        refresh(app)
        closeSettings(app)
        // The removed selection gives way to the first profile of the list.
        XCTAssertTrue(selected(app, "Primary"))
        XCTAssertTrue(app.buttons["Extra"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Backup"].exists)
        app.buttons["Extra"].tap()
        XCTAssertTrue(selected(app, "Extra"))

        app.buttons["settings"].tap()
        app.buttons["help"].tap()
        app.buttons["collect-report"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["send-report"].waitForExistence(timeout: 45))
        XCTAssertTrue(app.staticTexts["The VPN was off, so visited sites were not recorded."].exists)
        app.buttons["What is in the report?"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "The report stays on this phone"))
            .firstMatch.waitForExistence(timeout: 5))
        app.buttons["Problem report"].tap()
        let share = app.descendants(matching: .any)["share-text-report"]
        if !share.waitForExistence(timeout: 3) { app.swipeUp() }
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "https://")).firstMatch.exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        closeSettings(app)

        try await changeFixture(source, to: "revoked")
        refresh(app)
        XCTAssertEqual(message(app, waiting: 10), "This subscription was disabled. Ask your VPN provider for access.")
        closeSettings(app)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["Add your access"].waitForExistence(timeout: 12))
        XCTAssertFalse(chips.exists)
    }

    /// The message line of whichever screen shows one.
    private func message(_ app: XCUIApplication, waiting seconds: TimeInterval = 0) -> String? {
        let ids = ["settings-message", "home-message", "onboarding-message"]
        let deadline = Date.now.addingTimeInterval(seconds)
        repeat {
            for id in ids {
                let element = app.descendants(matching: .any)[id]
                if element.exists, !element.label.isEmpty { return element.label }
            }
            if seconds > 0 { Thread.sleep(forTimeInterval: 0.5) }
        } while Date.now < deadline
        return nil
    }

    private func selected(_ app: XCUIApplication, _ name: String) -> Bool {
        let chip = app.buttons[name]
        let picked = NSPredicate(format: "isSelected == true")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: picked, object: chip)], timeout: 10) == .completed
    }

    private func refresh(_ app: XCUIApplication) {
        app.buttons["settings"].tap()
        app.buttons["update-profiles"].tap()
    }

    private func closeSettings(_ app: XCUIApplication) {
        let done = app.navigationBars.buttons["Done"]
        if done.waitForExistence(timeout: 5) { done.tap() }
    }

    private func changeFixture(_ source: URL, to state: String) async throws {
        var parts = try XCTUnwrap(URLComponents(url: source, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.host, "127.0.0.1")
        parts.path = "/state/\(state)"
        var request = URLRequest(url: try XCTUnwrap(parts.url))
        request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    }
}

private func XCTUnwrapOrSkip(_ input: String?) throws -> String {
    try XCTSkipUnless(input != nil, "Use a local HTTPS subscription fixture.")
    return try XCTUnwrap(input)
}
