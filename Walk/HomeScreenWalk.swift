import XCTest

/// 像人一样把小组件放到桌面上，再点一下圆圈。只在云端的模拟器里跑，系统语言是英文。
/// 每一步都把看到的东西存下来：系统换个版本，按钮的名字和位置就可能变。
@MainActor
final class HomeScreenWalk: XCTestCase {
    private let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var step = 0

    override func setUp() async throws { continueAfterFailure = false }

    /// 只看不点：把屏幕上有什么记下来。App 到不了前台时用，多半是有系统弹框盖着。
    func testLook() throws { note("screen") }

    func testPutTodayWidgetOnHomeScreen() throws {
        goHome()
        note("start")
        // 按住空白处，进入编辑。
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72)).press(forDuration: 2.5)
        note("editing")
        try tap(["Edit"])
        try tap(["Add Widget"])
        note("gallery")
        let search = board.searchFields.firstMatch.waitForExistence(timeout: 30) ? board.searchFields.firstMatch : board.textFields.firstMatch
        search.tap()
        search.typeText("好多鱼")
        note("found")
        try tap(["好多鱼"], in: [board.cells, board.collectionViews.staticTexts, board.staticTexts, board.buttons])
        note("sizes")
        // 第一页是小号，往左翻一页是中号。
        board.swipeLeft()
        note("medium")
        try tap(["Add Widget", " Add Widget"])
        note("added")
        try tap(["Done"])
        sleep(5)
        note("home")
    }

    func testTickInWidget() throws {
        goHome()
        note("start")
        let circle = board.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "勾选完成")).firstMatch
        guard circle.waitForExistence(timeout: 60) else {
            note("no-circle")
            return XCTFail("桌面上没看到小组件里的圆圈")
        }
        circle.tap()
        sleep(8)
        note("ticked")
    }

    func testStartFocusInWidget() throws {
        goHome()
        note("start")
        try tap(["开始专注"], in: [board.buttons, board.staticTexts])
        sleep(8)
        note("focusing")
    }

    // MARK: 帮手

    private func goHome() {
        XCUIDevice.shared.press(.home)
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(2)
    }

    private func tap(_ names: [String], in places: [XCUIElementQuery]? = nil) throws {
        let places = places ?? [board.buttons, board.menuItems, board.cells, board.staticTexts]
        for _ in 0..<20 {
            for place in places {
                for name in names {
                    let found = place.matching(NSPredicate(format: "label == %@", name)).firstMatch
                    if found.exists, found.isHittable { return found.tap() }
                }
            }
            sleep(1)
        }
        note("missing-" + names[0])
        XCTFail("没找到“\(names[0])”")
        throw XCTSkip()
    }

    /// 存一张截图和当时屏幕上所有东西的清单。
    private func note(_ name: String) {
        step += 1
        let folder = URL.documentsDirectory.appending(path: "walk", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let walk = self.name.contains("Tick") ? "tick" : self.name.contains("Focus") ? "focus" : self.name.contains("Look") ? "look" : "add"
        let label = String(format: "%@-%02d-%@", walk, step, name)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appending(path: label + ".png"))
        try? board.debugDescription.write(to: folder.appending(path: label + ".txt"), atomically: true, encoding: .utf8)
    }
}
