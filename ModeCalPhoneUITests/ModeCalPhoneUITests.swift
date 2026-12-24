import XCTest

/// Headless simulator-only coverage for the existing per-mode calendar pickers.
@MainActor
final class ModeCalPhoneUITests: XCTestCase {
    private func app(demo: Bool, modes: Bool = false) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "com.mikeyacobian.modecal")
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if demo { app.launchArguments += ["--demo-data"] }
        if modes { app.launchArguments += ["--modes"] }
        app.launchArguments += ["--debug-focus-clear"]
        app.launch()
        return app
    }
    func testExistingModesPickerEditsMembershipAndHasNoDemoToggle() {
        continueAfterFailure = false
        let app = app(demo: true)
        XCTAssertTrue(app.buttons["modes-link"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["No Focus"].exists)
        XCTAssertFalse(app.staticTexts["current-filter"].exists)
        XCTAssertFalse(app.switches["modes-demo-toggle"].exists)
        XCTAssertFalse(app.navigationBars.staticTexts["ModeCal"].exists)
        app.buttons["modes-link"].tap()
        XCTAssertTrue(app.buttons["modes-work"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["modes-family"].exists)
        XCTAssertTrue(app.buttons["modes-everything"].exists)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "r24c-modes-iphone"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["modes-work"].tap()
        let calendar = app.buttons["mode-work-calendar-modecal.demo.calendar.work"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 10))
        let original = calendar.value as? String
        calendar.tap()
        XCTAssertNotEqual(calendar.value as? String, original)
        calendar.tap()
        XCTAssertEqual(calendar.value as? String, original)
        XCTAssertFalse(app.switches["Demo data"].exists)
        app.terminate()
    }
    func testNormalLaunchAfterDemoUsesRealCalendarPath() {
        continueAfterFailure = false
        let demo = app(demo: true, modes: true)
        XCTAssertTrue(demo.buttons["modes-work"].waitForExistence(timeout: 15))
        demo.buttons["modes-work"].tap()
        XCTAssertTrue(demo.buttons["mode-work-calendar-modecal.demo.calendar.work"].waitForExistence(timeout: 10))
        demo.terminate()
        let real = app(demo: false, modes: true)
        XCTAssertTrue(real.buttons["modes-work"].waitForExistence(timeout: 15))
        real.buttons["modes-work"].tap()
        XCTAssertTrue(real.navigationBars.buttons.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(real.buttons["mode-work-calendar-modecal.demo.calendar.work"].exists)
        XCTAssertFalse(real.switches["Demo data"].exists)
        real.terminate()
    }
    func testSystemFocusConfigurationAvailability() throws {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        for _ in 0..<4 {
            if settings.buttons["Focus"].exists || settings.cells["Focus"].exists { break }
            settings.swipeUp()
        }
        let focus = settings.buttons["Focus"].exists ? settings.buttons["Focus"] : settings.cells["Focus"]
        guard focus.exists else {
            print("R24C: Simulator Settings does not expose Focus configuration.")
            settings.terminate()
            throw XCTSkip("Simulator Settings does not expose Focus configuration")
        }
        focus.tap()
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "r24c-system-focus-availability"; shot.lifetime = .keepAlways; add(shot)
        print("R24C: Simulator Settings exposes a Focus entry; inspect attachment for filter availability.")
        settings.terminate()
    }
}
