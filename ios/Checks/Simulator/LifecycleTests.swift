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
        assertPausedSeeks()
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

    private func assertPausedSeeks() {
        let progress = app.descendants(matching: .any)["player.progress"]
        let elapsed = app.staticTexts["player.elapsed"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        // The fixture lasts about 60 seconds. Allow a second for frame and tap rounding.
        let targets: [(CGFloat, Int)] = [(0.70, 42), (0.30, 18), (0.60, 36)]
        for (fraction, target) in targets {
            progress.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5)).tap()
            let times = ((target - 1)...(target + 1)).map { String(format: "0:%02d", $0) }
            let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label IN %@", times as NSArray),
                                                    object: elapsed)
            wait(for: [reached], timeout: 4)
            XCTAssertTrue(app.staticTexts["Waiting for tap"].exists)
        }

        // Let delayed periodic updates arrive, then check the whole path, not just the final label.
        Thread.sleep(forTimeInterval: 0.6)
        let trace = app.staticTexts["probe-paused-seeks"].label
        let jumps = trace.split(separator: ",").compactMap { Int($0) }
        XCTAssertEqual(jumps.count, targets.count, "Expected one jump per tap, observed \(trace)")
        for (jump, target) in zip(jumps, targets) {
            XCTAssertLessThanOrEqual(abs(jump - target.1), 1, "Unexpected seek sequence \(trace)")
        }
        XCTAssertTrue(["0:35", "0:36", "0:37"].contains(elapsed.label))
    }

    func testPlayFromHomeCollapseAndExpand() {
        app.launch()
        let home = app.buttons["Play from home"]
        XCTAssertTrue(home.waitForExistence(timeout: 15))
        home.tap()

        let elapsed = app.staticTexts["player.elapsed"]
        let collapse = app.buttons["缩回视频详情"]
        let close = app.buttons["关闭播放"]
        let play = app.buttons["播放"]
        let expand = app.buttons["全屏播放"]
        let back = app.buttons["detail.return"]
        XCTAssertTrue(app.buttons["暂停"].waitForExistence(timeout: 10))
        // Wait for actual progress. The pause button is also visible during loading.
        let started = NSPredicate(format: "label MATCHES %@", "0:0[1-9]")
        wait(for: [XCTNSPredicateExpectation(predicate: started, object: elapsed)], timeout: 8)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.32)).doubleTap()
        let advanced = NSPredicate(format: "label MATCHES %@", "0:[1-5][0-9]")
        wait(for: [XCTNSPredicateExpectation(predicate: advanced, object: elapsed)], timeout: 4)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32)).doubleTap()
        XCTAssertTrue(play.waitForExistence(timeout: 4))
        XCTAssertTrue(collapse.waitForExistence(timeout: 5))
        XCTAssertTrue(close.exists)
        let pausedTime = elapsed.label
        XCTAssertTrue(advanced.evaluate(with: elapsed), "Position after pause \(pausedTime)")
        collapse.tap()

        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Fixture"].exists)
        XCTAssertTrue(play.isHittable && play.isEnabled)
        XCTAssertEqual(elapsed.label, pausedTime)
        XCTAssertEqual(app.staticTexts["player.title"].label, "Fixture")
        XCTAssertTrue(["0:59", "1:00"].contains(app.staticTexts["player.duration"].label))
        // Aim at the actual video, clear of both rows of controls and the slider.
        let top = app.buttons["关闭内嵌播放器"].frame
        let bottom = expand.frame
        let left = play.frame.midX
        let width = bottom.midX - left
        func point(_ fraction: CGFloat) -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: left + width * fraction - app.frame.minX,
                         dy: (top.midY + bottom.midY) / 2 - app.frame.minY)
            )
        }
        func waitForSeconds(_ expected: Int) {
            let times = ((expected - 1)...(expected + 1)).map { String(format: "0:%02d", $0) }
            wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label IN %@", times as NSArray),
                                                 object: elapsed)], timeout: 4)
            XCTAssertTrue(play.isHittable)
        }
        let initial = Int(pausedTime.suffix(2))!
        point(0.85).doubleTap()
        waitForSeconds(initial + 10)
        point(0.15).doubleTap()
        waitForSeconds(initial)
        point(0.3).press(forDuration: 0.05, thenDragTo: point(0.65))
        let afterDrag = Int(elapsed.label.suffix(2))!
        XCTAssertGreaterThan(afterDrag, initial + 8)
        point(0.65).press(forDuration: 0.05, thenDragTo: point(0.3))
        waitForSeconds(initial)
        point(0.5).doubleTap()
        XCTAssertTrue(app.buttons["暂停"].waitForExistence(timeout: 4))
        point(0.5).doubleTap()
        XCTAssertTrue(play.waitForExistence(timeout: 4))
        let inlineTime = elapsed.label
        expand.tap()

        XCTAssertTrue(collapse.waitForExistence(timeout: 5))
        XCTAssertTrue(close.exists)
        XCTAssertTrue(play.isHittable && play.isEnabled)
        XCTAssertFalse(app.buttons["暂停"].exists)
        XCTAssertEqual(elapsed.label, inlineTime)
        collapse.tap()

        XCTAssertTrue(back.waitForExistence(timeout: 5) && back.isHittable, app.debugDescription)
        XCTAssertEqual(back.label, "返回")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Phone after second collapse"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(expand.exists)
        XCTAssertEqual(elapsed.label, inlineTime)
        back.tap()
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Local player"].exists)
    }

    func testPlayButtonStaysAtCenter() {
        for slot in 0...2 {
            app.launchEnvironment["QUEUE_SLOT"] = String(slot)
            app.launch()
            XCTAssertTrue(app.buttons["Local player"].waitForExistence(timeout: 15))
            app.buttons["Local player"].tap()
            XCTAssertTrue(app.staticTexts["Running"].waitForExistence(timeout: 10))
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32)).doubleTap()
            XCTAssertTrue(app.staticTexts["Waiting for tap"].waitForExistence(timeout: 5))
            let play = app.buttons["播放"]
            XCTAssertTrue(play.waitForExistence(timeout: 4))
            XCTAssertEqual(app.buttons["上一部"].exists, slot > 0)
            XCTAssertEqual(app.buttons["下一部"].exists, slot < 2)
            let frame = play.frame
            XCTAssertEqual(frame.midX, app.frame.midX, accuracy: 1, "slot \(slot): \(frame) vs \(app.frame)")
            XCTAssertEqual(frame.midY, app.frame.midY, accuracy: 1, "slot \(slot): \(frame) vs \(app.frame)")
            app.terminate()
        }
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
