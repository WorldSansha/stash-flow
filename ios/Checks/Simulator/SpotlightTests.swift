import XCTest

final class SpotlightTests: XCTestCase {
    func testFixedControlsAndPlayingPreview() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--spotlight"]
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launch()

        let below = app.staticTexts["below-spotlight"]
        XCTAssertTrue(below.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertGreaterThan(app.frame.height, 700)
        XCTAssertTrue(below.isHittable, "Next section should be visible before scrolling")
        let names = ["播放", "更换", "上一项推荐", "下一项推荐"] + (1...8).map { "显示推荐 \($0)" }
        func controls() -> [CGPoint] {
            names.map { name in
                let button = app.buttons[name]
                XCTAssertTrue(button.isHittable, name)
                let frame = button.frame
                return CGPoint(x: frame.midX, y: frame.midY)
            }
        }
        func waitForPreview(_ count: Int) {
            let playing = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label == %@", "Below Spotlight \(count)"), object: below
            )
            XCTAssertEqual(XCTWaiter.wait(for: [playing], timeout: 12), .completed, app.debugDescription)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "Spotlight preview \(count)"
            shot.lifetime = .keepAlways
            add(shot)
        }

        waitForPreview(1)
        let first = controls()
        app.buttons["下一项推荐"].tap()
        waitForPreview(2)
        XCTAssertTrue(app.buttons["显示推荐 2"].isSelected)
        let second = controls()
        for i in names.indices {
            XCTAssertEqual(first[i].x, second[i].x, accuracy: 1, names[i])
            XCTAssertEqual(first[i].y, second[i].y, accuracy: 1, names[i])
        }
        let initialY = below.frame.midY
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.4)))
        XCTAssertLessThan(below.frame.midY, initialY - 60)
    }
}
