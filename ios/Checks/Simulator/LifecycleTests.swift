import XCTest

final class LifecycleTests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testLocalPlayerInterruptionAndGestures() {
        app.launch()
        XCTAssertTrue(app.buttons["Local player"].waitForExistence(timeout: 15))
        app.buttons["Local player"].tap()
        XCTAssertTrue(app.staticTexts["Running"].waitForExistence(timeout: 15))
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.32))
        right.doubleTap()
        XCTAssertTrue(app.staticTexts["Seeked"].waitForExistence(timeout: 4))
        center.doubleTap()
        XCTAssertTrue(app.staticTexts["Waiting for tap"].waitForExistence(timeout: 4))
        center.doubleTap()
        XCTAssertTrue(app.staticTexts["Running"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.staticTexts["Waiting for tap"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Foreground"].waitForExistence(timeout: 5), app.staticTexts["probe-state"].label)
        XCTAssertTrue(app.staticTexts["Seeked"].exists)
        center.doubleTap()
        XCTAssertTrue(app.staticTexts["Running"].waitForExistence(timeout: 8), app.staticTexts["probe-state"].label)
        XCTAssertTrue(app.staticTexts["Seeked"].waitForExistence(timeout: 4))
    }

    func testBackgroundTransferAndReopen() {
        app.launch()
        XCTAssertTrue(app.buttons["Download"].waitForExistence(timeout: 15))
        app.buttons["Download"].tap()
        XCTAssertTrue(app.staticTexts["Downloading"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        sleep(12)
        app.activate()
        XCTAssertTrue(app.staticTexts["Verified download"].waitForExistence(timeout: 40))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["Verified download"].waitForExistence(timeout: 10))
    }

    func testPrivacyCoverBeforeAuthentication() {
        app.launchArguments = ["--privacy"]
        app.launch()
        XCTAssertTrue(app.staticTexts["StashFlow"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["Local player"].exists)
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        XCTAssertTrue(app.staticTexts["StashFlow"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Local player"].exists)
    }
}
