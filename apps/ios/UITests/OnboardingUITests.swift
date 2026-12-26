import XCTest

final class OnboardingUITests: XCTestCase {
    func testSubscriptionHelpAndLanguageSwitcher() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Add your access"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["scan-qr"].exists)
        XCTAssertTrue(app.buttons["enter-code"].exists)
        XCTAssertFalse(app.buttons["Sign in with Google"].exists)
        XCTAssertFalse(app.buttons["Sign in by email"].exists)
        capture("ios-first-access", app)
        app.buttons["where-code"].tap()
        XCTAssertTrue(app.alerts.firstMatch.staticTexts["Use the subscription code, link or QR from your VPN provider."]
            .waitForExistence(timeout: 5))
        app.alerts.buttons["Done"].tap()

        app.buttons["settings"].tap()
        for (name, title, confirmation) in [
            ("Русский", "Настройки", "Готово"),
            ("简体中文", "设置", "完成"),
            ("English", "Settings", "Done"),
        ] {
            app.buttons[name].tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons[confirmation].exists)
        }
        app.buttons["简体中文"].tap()
        app.buttons["完成"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["添加你的访问"].waitForExistence(timeout: 15))
        capture("ios-chinese", app)
        app.buttons["settings"].tap()
        app.buttons["English"].tap()
        app.buttons["Done"].tap()
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
