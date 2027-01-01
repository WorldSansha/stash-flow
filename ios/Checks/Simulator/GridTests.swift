import XCTest
import UIKit

final class GridTests: XCTestCase {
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

        let home = app.navigationBars.buttons["自定义首页"]
        func open(_ id: String, title: String, towardTop: Bool = false) {
            let row = app.descendants(matching: .any).matching(identifier: "sidebar.\(id)").firstMatch
            for _ in 0..<4 {
                if row.exists && row.isHittable { break }
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: towardTop ? 0.30 : 0.74))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: towardTop ? 0.74 : 0.30))
                start.press(forDuration: 0.05, thenDragTo: end)
            }
            XCTAssertTrue(row.exists && row.isHittable, "\(id)\n\(app.debugDescription)")
            row.tap()
            let bar = app.navigationBars.matching(
                NSPredicate(format: "identifier BEGINSWITH %@ OR label BEGINSWITH %@", title, title)
            ).firstMatch
            XCTAssertTrue(bar.waitForExistence(timeout: 6), "\(id)\n\(app.debugDescription)")
            XCTAssertEqual(home.exists && home.isHittable, id == "home")
            if id == "watchlist" || id == "smart4K" {
                let shot = XCTAttachment(screenshot: app.screenshot())
                shot.name = "Sidebar \(id)"
                shot.lifetime = .keepAlways
                add(shot)
            }
        }

        XCTAssertTrue(home.waitForExistence(timeout: 12) && home.isHittable, app.debugDescription)
        open("watchlist", title: "稍后观看")
        XCTAssertTrue(app.staticTexts["稍后观看里还没有视频"].exists, app.debugDescription)
        open("performers", title: "演员 (52)")
        let sort = app.navigationBars.buttons["排序"]
        XCTAssertTrue(sort.isHittable, app.debugDescription)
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
        XCTAssertTrue(sort.isHittable && last.isHittable, app.debugDescription)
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

        let home = app.navigationBars.buttons["自定义首页"]
        let title = app.descendants(matching: .any).matching(identifier: "spotlight.details").firstMatch
        let collapse = app.buttons["缩回视频详情"]
        let directBack = app.navigationBars.buttons.matching(identifier: "detail.return")
        let bar = app.navigationBars["视频详情"]
        func collapseVideo(_ name: String) {
            XCTAssertTrue(collapse.waitForExistence(timeout: 10) && collapse.isHittable, app.debugDescription)
            collapse.tap()
            let inlineClose = app.buttons["关闭内嵌播放器"]
            XCTAssertTrue(inlineClose.waitForExistence(timeout: 6), app.debugDescription)
            // Returning must still work after the player's own controls have disappeared.
            let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: inlineClose)
            XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 12), .completed, app.debugDescription)
            XCTAssertTrue(bar.exists, app.debugDescription)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }

        XCTAssertTrue(home.waitForExistence(timeout: 12) && home.isHittable, app.debugDescription)
        let play = app.buttons.matching(identifier: "播放").firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8) && play.isHittable, app.debugDescription)
        play.tap()
        collapseVideo("Home direct playback")
        XCTAssertEqual(directBack.count, 1)
        XCTAssertEqual(directBack.firstMatch.label, "返回首页")
        XCTAssertTrue(directBack.firstMatch.isHittable)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(directBack.firstMatch.waitForExistence(timeout: 6) && directBack.firstMatch.isHittable)
        XCTAssertEqual(directBack.count, 1)
        directBack.firstMatch.tap()
        XCTAssertTrue(home.waitForExistence(timeout: 6) && home.isHittable, app.debugDescription)

        XCTAssertTrue(title.waitForExistence(timeout: 6) && title.isHittable, app.debugDescription)
        title.tap()
        let expand = app.buttons["全屏播放"]
        XCTAssertTrue(expand.waitForExistence(timeout: 6) && expand.isHittable, app.debugDescription)
        expand.tap()
        collapseVideo("Home pushed detail")
        XCTAssertEqual(directBack.count, 0)
        let systemBack = bar.buttons.element(boundBy: 0)
        XCTAssertTrue(systemBack.isHittable, app.debugDescription)
        systemBack.tap()
        XCTAssertTrue(home.waitForExistence(timeout: 6) && home.isHittable, app.debugDescription)
    }

    func testToolbarActionsBelongOnlyToVisiblePage() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Requires the regular-width sidebar")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--sidebar"]
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launch()

        func open(_ id: String) {
            let row = app.descendants(matching: .any).matching(identifier: "sidebar.\(id)").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
            row.tap()
        }

        @discardableResult
        func check(_ title: String, refresh: String, detail: Bool = false, capture: String? = nil) -> XCUIElement {
            let bar = app.navigationBars.matching(
                NSPredicate(format: "identifier BEGINSWITH %@ OR label BEGINSWITH %@", title, title)
            ).firstMatch
            XCTAssertTrue(bar.waitForExistence(timeout: 12), app.debugDescription)
            if let capture {
                let shot = XCTAttachment(screenshot: app.screenshot())
                shot.name = capture
                shot.lifetime = .keepAlways
                add(shot)
            }
            // Count across all navigation bars. Looking up just the first matching
            // button misses duplicated actions and ones left over from another page.
            let actions = app.navigationBars.buttons.allElementsBoundByIndex.map(\.label)
            XCTAssertEqual(actions.filter { $0.hasPrefix("刷新") }, [refresh], "\(title): \(actions)")
            XCTAssertEqual(actions.filter { $0 == "排序" }.count, title == "首页" ? 0 : 1, "\(actions)")
            XCTAssertEqual(actions.filter { $0 == "自定义首页" }.count, title == "首页" ? 1 : 0, "\(actions)")
            if !detail {
                let toggles = ["Hide Sidebar", "Show Sidebar", "隐藏侧边栏", "显示侧边栏", "切换侧边栏"]
                XCTAssertEqual(actions.filter { toggles.contains($0) }.count, 1, "\(actions)")
            }
            return bar
        }

        check("首页", refresh: "刷新首页", capture: "Native sidebar")
        let sidebar = app.navigationBars["StashFlow"]
        let hide = sidebar.buttons.firstMatch
        XCTAssertTrue(hide.exists && hide.isHittable, app.debugDescription)
        hide.tap()
        XCTAssertFalse(sidebar.exists && sidebar.isHittable, app.debugDescription)
        let show = app.navigationBars.buttons["切换侧边栏"]
        XCTAssertTrue(show.waitForExistence(timeout: 6) && show.isHittable, app.debugDescription)
        show.tap()
        XCTAssertTrue(sidebar.waitForExistence(timeout: 6))
        open("scenes")
        check("全部视频", refresh: "刷新视频")
        open("performers")
        check("演员 (52)", refresh: "刷新演员")
        let actor = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Actor 01")).firstMatch
        XCTAssertTrue(actor.waitForExistence(timeout: 8), app.debugDescription)
        actor.tap()
        let detail = check("Actor 01", refresh: "刷新视频", detail: true)
        detail.buttons.element(boundBy: 0).tap()
        check("演员 (52)", refresh: "刷新演员", capture: "Toolbar after detail")
        open("scenes")
        XCUIDevice.shared.press(.home)
        app.activate()
        check("全部视频", refresh: "刷新视频", capture: "Toolbar after resume")
        open("home")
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
