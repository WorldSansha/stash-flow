import XCTest

final class GridTests: XCTestCase {
    func testImageReuseAndPerformerPagination() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--image-grid"]
        app.launch()
        let result = app.staticTexts["grid.result"]
        let check = app.buttons["Check requests"]
        XCTAssertTrue(check.waitForExistence(timeout: 20), app.debugDescription)
        print(result.label)
        let last = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "Actor 52")
        ).firstMatch
        let grid = app.scrollViews.firstMatch
        XCTAssertTrue(grid.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<22 {
            if last.exists && last.isHittable { break }
            grid.swipeUp()
        }
        XCTAssertTrue(last.waitForExistence(timeout: 5) && last.isHittable, app.debugDescription)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(last.waitForExistence(timeout: 6) && last.isHittable)
        check.tap()
        let passed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Grid passed'"), object: result)
        XCTAssertEqual(XCTWaiter.wait(for: [passed], timeout: 6), .completed, result.label)
    }
}
