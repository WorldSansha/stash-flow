import XCTest
import UIKit

final class GridTests: XCTestCase {
    // A destination can already be in the accessibility tree while a cover
    // or the native sidebar is still animating over its controls.
    private func assertHittable(_ element: XCUIElement, timeout: TimeInterval = 6,
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: timeout),
                      "Not hittable: \(element)\n\(XCUIApplication().debugDescription)", file: file, line: line)
    }

    private func checkHomeLayout(_ app: XCUIApplication) throws {
        let play = app.buttons.matching(identifier: "播放").firstMatch
        assertHittable(play, timeout: 12)
        let bounds = app.frame
        func capture(_ name: String) throws -> CGImage {
            let screenshot = app.screenshot()
            let shot = XCTAttachment(screenshot: screenshot)
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
            return try XCTUnwrap(screenshot.image.cgImage)
        }

        let sample = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let pixel = try XCTUnwrap(sample.data).assumingMemoryBound(to: UInt8.self)
        func brightness(_ image: CGImage, x: CGFloat, y: CGFloat) throws -> Int {
            let scale = CGFloat(image.width) / bounds.width
            let rect = CGRect(x: x - 3, y: y - 3, width: 6, height: 6).applying(CGAffineTransform(scaleX: scale, y: scale))
            sample.draw(try XCTUnwrap(image.cropping(to: rect)), in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return Int(pixel.pointee)
        }

        // Sample away from the clock, camera, and home indicator.
        let home = try capture("Home at rest")
        for y in [CGFloat(6), bounds.height - 6] {
            XCTAssertGreaterThan(try brightness(home, x: bounds.width * 0.25, y: y), 5, "Black band at y=\(y)")
        }
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }

        // The overlay can hide Home from accessibility. Check the white play
        // button's position in the actual dimmed screenshot instead.
        let frame = play.frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        showSidebar(app)
        assertHittable(app.buttons["sidebar.home"])
        let overlay = try capture("Native sidebar over Home")
        let inside = try brightness(overlay, x: frame.minX + 18, y: frame.midY)
        let outside = try brightness(overlay, x: frame.minX - 10, y: frame.midY)
        XCTAssertGreaterThan(inside - outside, 45, "Opening the sidebar moved the centered controls")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        assertHittable(play)
        XCTAssertEqual(play.frame.midX - bounds.minX, frame.midX, accuracy: 1)
    }

    private func pageBar(_ title: String, in app: XCUIApplication) -> XCUIElement {
        if title == "首页" || title == "视频详情" {
            let id = title == "首页" ? "home.bar" : "detail.bar"
            return app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        return app.navigationBars.matching(
            NSPredicate(format: "identifier BEGINSWITH %@ OR label BEGINSWITH %@", title, title)
        ).firstMatch
    }

    private func showSidebar(_ app: XCUIApplication) {
        let show = app.buttons["切换侧边栏"]
        assertHittable(show)
        show.tap()
        XCTAssertTrue(app.navigationBars["StashFlow"].waitForExistence(timeout: 6), app.debugDescription)
    }

    private func selectPage(_ id: String, in app: XCUIApplication, towardTop: Bool = false) {
        showSidebar(app)
        let row = app.descendants(matching: .any).matching(identifier: "sidebar.\(id)").firstMatch
        for _ in 0..<4 {
            if row.exists && row.isHittable { break }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: towardTop ? 0.30 : 0.74))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: towardTop ? 0.74 : 0.30))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        assertHittable(row)
        row.tap()
    }

    func testCompactSystemNavigationAndTabs() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Requires the compact tab layout")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--sidebar"]
        app.launch()
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 12), app.debugDescription)
        let home = app.navigationBars["首页"]
        XCTAssertTrue(home.waitForExistence(timeout: 6), app.debugDescription)
        try checkHomeLayout(app)
        for title in ["首页", "媒体库", "探索", "搜索", "设置"] {
            XCTAssertTrue(tabs.buttons[title].exists, "\(title)\n\(app.debugDescription)")
        }
        tabs.buttons["设置"].tap()
        let settings = app.navigationBars["设置"]
        XCTAssertTrue(settings.waitForExistence(timeout: 6), app.debugDescription)
        app.swipeUp()
        XCTAssertTrue(settings.exists && tabs.buttons["设置"].isSelected)
        XCTAssertLessThan(settings.frame.maxY, tabs.frame.minY)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "System bars after scrolling"
        shot.lifetime = .keepAlways
        add(shot)
        tabs.buttons["首页"].tap()
        XCTAssertTrue(home.waitForExistence(timeout: 6) && tabs.buttons["首页"].isSelected)
    }

    func testSidebarNavigationAndScrollRestoration() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Requires the regular-width sidebar")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--sidebar"]
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launch()

        let home = pageBar("首页", in: app).buttons["自定义首页"]
        func open(_ id: String, title: String, towardTop: Bool = false) {
            selectPage(id, in: app, towardTop: towardTop)
            let bar = pageBar(title, in: app)
            XCTAssertTrue(bar.waitForExistence(timeout: 6), "\(id)\n\(app.debugDescription)")
            assertHittable(bar.buttons["切换侧边栏"])
            if id == "home" {
                assertHittable(home)
            } else {
                XCTAssertFalse(home.exists && home.isHittable, "Home toolbar still active on \(id)")
            }
            if id == "watchlist" || id == "smart4K" {
                let shot = XCTAttachment(screenshot: app.screenshot())
                shot.name = "Sidebar \(id)"
                shot.lifetime = .keepAlways
                add(shot)
            }
        }

        assertHittable(home, timeout: 12)
        open("watchlist", title: "稍后观看")
        XCTAssertTrue(app.staticTexts["稍后观看里还没有视频"].exists, app.debugDescription)
        open("performers", title: "演员 (52)")
        let sort = app.navigationBars.buttons["排序"]
        assertHittable(sort)
        let last = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "Actor 52")
        ).firstMatch
        let grid = app.scrollViews.firstMatch
        XCTAssertTrue(grid.waitForExistence(timeout: 6), app.debugDescription)
        for _ in 0..<22 {
            if last.exists && last.isHittable { break }
            grid.swipeUp()
        }
        XCTAssertTrue(last.waitForExistence(timeout: 5) && last.isHittable, app.debugDescription)
        let originalY = last.frame.midY

        open("watchlist", title: "稍后观看", towardTop: true)
        XCTAssertFalse(sort.exists && sort.isHittable)
        open("home", title: "首页", towardTop: true)
        home.tap()
        let cancel = app.navigationBars["自定义首页"].buttons["取消"]
        assertHittable(cancel)
        cancel.tap()
        assertHittable(home)
        open("search", title: "全局搜索")
        open("reels", title: "探索流")
        open("scenes", title: "全部视频")
        open("activity", title: "媒体库统计")
        open("groups", title: "合集")
        open("galleries", title: "图库")
        open("images", title: "图片")
        open("markers", title: "场景标记")
        open("studios", title: "工作室")
        open("tags", title: "标签")
        open("smartUnwatched", title: "未观看")
        open("smart4K", title: "4K 超清")
        open("smartTopRated", title: "高分精选")
        open("smartFavPerformers", title: "收藏演员作品")
        open("smartOrganized", title: "已整理")
        open("downloads", title: "离线下载")
        open("settings", title: "设置")
        XCTAssertFalse(sort.exists && sort.isHittable)
        open("performers", title: "演员 (52)", towardTop: true)
        assertHittable(sort)
        assertHittable(last)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Sidebar restored grid"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertEqual(last.frame.midY, originalY, accuracy: 2)
    }

    func testReturnToHomeAfterCollapsingSpotlightPlayback() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Requires the regular-width sidebar")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--sidebar"]
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launch()

        let home = pageBar("首页", in: app).buttons["自定义首页"]
        let title = app.descendants(matching: .any).matching(identifier: "spotlight.details").firstMatch
        let collapse = app.buttons["缩回视频详情"]
        let directBack = app.buttons.matching(identifier: "detail.return")
        let bar = pageBar("视频详情", in: app)
        func collapseVideo(_ name: String) {
            assertHittable(collapse, timeout: 10)
            collapse.tap()
            let inlineClose = app.buttons["关闭内嵌播放器"]
            XCTAssertTrue(inlineClose.waitForExistence(timeout: 6), app.debugDescription)
            assertHittable(bar.buttons["切换侧边栏"])
            XCTAssertLessThanOrEqual(bar.frame.maxY, inlineClose.frame.minY)
            // Returning must still work after the player's own controls have disappeared.
            let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: inlineClose)
            XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 12), .completed, app.debugDescription)
            XCTAssertTrue(bar.exists, app.debugDescription)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }

        assertHittable(home, timeout: 12)
        let play = app.buttons.matching(identifier: "播放").firstMatch
        assertHittable(play, timeout: 8)
        play.tap()
        collapseVideo("Home direct playback")
        XCTAssertEqual(directBack.count, 1)
        XCTAssertEqual(directBack.firstMatch.label, "返回首页")
        assertHittable(directBack.firstMatch)
        showSidebar(app)
        assertHittable(app.buttons["sidebar.home"])
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        assertHittable(directBack.firstMatch)
        XCUIDevice.shared.press(.home)
        app.activate()
        assertHittable(directBack.firstMatch)
        XCTAssertEqual(directBack.count, 1)
        directBack.firstMatch.tap()
        assertHittable(home)

        assertHittable(title)
        title.tap()
        let expand = app.buttons["全屏播放"]
        assertHittable(expand)
        expand.tap()
        collapseVideo("Home pushed detail")
        XCTAssertEqual(directBack.count, 0)
        let pushedBack = bar.buttons["detail.back"]
        assertHittable(pushedBack)
        pushedBack.tap()
        assertHittable(home)
    }

    func testInlinePlayerSettingsScrollAndSidebar() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Requires the regular-width sidebar")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--sidebar"]
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launch()
        let play = app.buttons.matching(identifier: "播放").firstMatch
        assertHittable(play, timeout: 12)
        play.tap()
        let collapse = app.buttons["缩回视频详情"]
        assertHittable(collapse, timeout: 10)
        let settings = app.buttons["播放器设置"]
        func checkSettings() {
            assertHittable(settings)
            settings.tap()
            assertHittable(app.segmentedControls.buttons["2×"])
            let superres = app.buttons["player.rtx.superres"]
            assertHittable(superres)
            XCTAssertEqual(superres.label, "超分＋去噪")
            app.buttons["关闭播放器设置"].tap()
        }
        checkSettings()
        assertHittable(collapse)
        collapse.tap()
        assertHittable(app.buttons["detail.return"])
        checkSettings()
        let close = app.buttons["关闭内嵌播放器"]
        assertHittable(close)
        let progress = app.descendants(matching: .any)["player.progress"]
        assertHittable(progress)
        let midpoint = CGPoint(x: progress.frame.midX, y: (close.frame.midY + progress.frame.midY) / 2)
        let center = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: midpoint.x - app.frame.minX, dy: midpoint.y - app.frame.minY)
        )
        center.doubleTap()
        assertHittable(app.buttons["播放"])
        let elapsed = app.staticTexts["player.elapsed"]
        let paused = Int(elapsed.label.suffix(2))!
        let right = center.withOffset(CGVector(dx: progress.frame.width * 0.36, dy: 0))
        right.doubleTap()
        let target = String(format: "0:%02d", paused + 10)
        XCTAssertTrue(elapsed.wait(for: \.label, toEqual: target, timeout: 4))
        right.press(forDuration: 0.05, thenDragTo: center)
        XCTAssertLessThan(Int(elapsed.label.suffix(2))!, paused + 5)
        assertHittable(app.buttons["播放"])
        let initialY = progress.frame.midY
        center.press(forDuration: 0.05, thenDragTo: center.withOffset(CGVector(dx: 0, dy: -120)))
        XCTAssertLessThan(progress.frame.midY, initialY - 50)
        assertHittable(app.buttons["detail.return"])
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.002, dy: 0.45))
        edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.44, dy: 0.45)))
        assertHittable(app.buttons["sidebar.home"])
    }

    func testToolbarActionsBelongOnlyToVisiblePage() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Requires the regular-width sidebar")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--sidebar"]
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launch()

        @discardableResult
        func check(_ title: String, refresh: String, detail: Bool = false, capture: String? = nil) -> XCUIElement {
            let bar = pageBar(title, in: app)
            XCTAssertTrue(bar.waitForExistence(timeout: 12), app.debugDescription)
            if !detail { assertHittable(bar.buttons["切换侧边栏"]) }
            if let capture {
                let shot = XCTAttachment(screenshot: app.screenshot())
                shot.name = capture
                shot.lifetime = .keepAlways
                add(shot)
            }
            // Count across all navigation bars. Looking up just the first matching
            // button misses duplicated actions and ones left over from another page.
            let native = app.navigationBars.buttons.allElementsBoundByIndex
            let homeBar = pageBar("首页", in: app)
            let fixed = homeBar.exists ? homeBar.buttons.allElementsBoundByIndex : []
            let actions = (native + fixed).map(\.label)
            XCTAssertEqual(actions.filter { $0.hasPrefix("刷新") }, [refresh], "\(title): \(actions)")
            XCTAssertEqual(actions.filter { $0 == "排序" }.count, title == "首页" ? 0 : 1, "\(actions)")
            XCTAssertEqual(actions.filter { $0 == "自定义首页" }.count, title == "首页" ? 1 : 0, "\(actions)")
            if !detail {
                let toggles = ["Hide Sidebar", "Show Sidebar", "隐藏侧边栏", "显示侧边栏", "切换侧边栏"]
                XCTAssertEqual(actions.filter { toggles.contains($0) }.count, 1, "\(actions)")
            }
            return bar
        }

        let home = check("首页", refresh: "刷新首页")
        XCTAssertEqual(home.frame.width, app.frame.width, accuracy: 2)
        try checkHomeLayout(app)
        XCTAssertEqual(check("首页", refresh: "刷新首页").frame.width, app.frame.width, accuracy: 2)
        selectPage("scenes", in: app)
        check("全部视频", refresh: "刷新视频")
        selectPage("performers", in: app)
        check("演员 (52)", refresh: "刷新演员")
        let actor = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Actor 01")).firstMatch
        XCTAssertTrue(actor.waitForExistence(timeout: 8), app.debugDescription)
        actor.tap()
        let detail = check("Actor 01", refresh: "刷新视频", detail: true)
        detail.buttons.element(boundBy: 0).tap()
        check("演员 (52)", refresh: "刷新演员", capture: "Toolbar after detail")
        selectPage("scenes", in: app, towardTop: true)
        XCUIDevice.shared.press(.home)
        app.activate()
        check("全部视频", refresh: "刷新视频", capture: "Toolbar after resume")
        selectPage("home", in: app, towardTop: true)
        check("首页", refresh: "刷新首页", capture: "Toolbar after switching")
    }

    func testImageReuseAndPerformerPagination() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--image-grid"]
        app.launch()
        let result = app.staticTexts["grid.result"]
        let check = app.buttons["Check requests"]
        XCTAssertTrue(check.waitForExistence(timeout: 20), app.debugDescription)
        print(result.label)
        let logo = app.descendants(matching: .any).matching(identifier: "grid.logo").firstMatch
        assertLogoLoops(logo)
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
        assertLogoLoops(logo)
        check.tap()
        let passed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Grid passed'"), object: result)
        XCTAssertEqual(XCTWaiter.wait(for: [passed], timeout: 6), .completed, result.label)
    }

    // Sample the actual rendered view. A decoded poster or one pass through the GIF must fail.
    private func assertLogoLoops(_ logo: XCUIElement) {
        XCTAssertTrue(logo.waitForExistence(timeout: 5))
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        let pixel = context.data!.assumingMemoryBound(to: UInt8.self)
        var colors = ""
        let deadline = Date().addingTimeInterval(6)
        while colors.count < 3 && Date() < deadline {
            guard let image = logo.screenshot().image.cgImage else { return XCTFail("No logo screenshot") }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            if pixel[0] > 180 && pixel[2] < 80 && colors.last != "R" { colors.append("R") }
            if pixel[2] > 180 && pixel[0] < 80 && colors.last != "B" { colors.append("B") }
            Thread.sleep(forTimeInterval: 0.09)
        }
        XCTAssertTrue(colors == "RBR" || colors == "BRB", "Studio logo failed to loop: \(colors)")
    }
}
