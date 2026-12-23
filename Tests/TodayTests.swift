import XCTest

final class TodayTests: XCTestCase {
    private var site: FakeToday!
    private var folder: URL!
    private var login: FakeBox!
    private var clock: Clock!

    /// 2026-12-23 10:00，北京时间。
    private static let morning = Date(timeIntervalSince1970: 1_797_991_200)

    override func setUpWithError() throws {
        site = FakeToday()
        folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        login = FakeBox()
        clock = Clock(Self.morning)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func make() -> Today {
        let clock = clock!
        return Today(files: TodayFiles(folder: folder), box: login.box, site: SiteClient(origin: "https://example.test/", patience: 8, send: site.send), now: { clock.now })
    }

    private func signedIn() async throws -> Today {
        let today = make()
        let changed = await today.bind(FakeToday.token)
        XCTAssertTrue(changed)
        await today.refresh()
        return today
    }

    private func look(_ today: Today, tag: String = TodayCard.all) async -> TodayCard { TodayCard(await today.state, tag: tag, now: clock.now) }

    private func written() -> String {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
    }

    // MARK: 登录

    func testShowsListAfterSignIn() async throws {
        let today = try await signedIn()
        let card = await look(today)
        XCTAssertEqual(card.heading, "今日待办 · 3")
        XCTAssertEqual(card.rows.map(\.text), ["整理选题", "给相机充电", "去取快递"])
        XCTAssertEqual(card.rows.map(\.tag), ["工作", "生活", ""])
        XCTAssertEqual(card.rows.map(\.tally), ["2/5", "", ""])
        XCTAssertEqual(card.stamp, "更新于 10:00")
        XCTAssertEqual(card.focus, .idle("46 分钟"))
        XCTAssertTrue(card.canTick)
    }

    func testEveryRequestCarriesWhatTheSiteAsksFor() async throws {
        let today = try await signedIn()
        let content = await today.state.content
        let first = try XCTUnwrap(content?.rows.first)
        await today.complete(first.id, version: first.version, day: "2026-12-23", epoch: 1)
        XCTAssertFalse(site.requests.isEmpty)
        for request in site.requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "matrix_session=" + FakeToday.token)
            XCTAssertNil(request.value(forHTTPHeaderField: "X-CSRF-Token"))
            XCTAssertEqual(request.timeoutInterval, 8)
            guard request.httpMethod != "GET" else { continue }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "https://example.test")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Public-Business"), "1")
        }
    }

    func testSignOutNeedsNoNetworkAndLeavesNothing() async throws {
        let today = try await signedIn()
        site.offline = true
        let before = site.requests.count
        await today.signOut()
        let card = await look(today)
        XCTAssertEqual(card.heading, "今日待办 · 未登录")
        XCTAssertEqual(card.empty, "打开 App 登录后查看")
        XCTAssertTrue(card.rows.isEmpty)
        XCTAssertNil(card.focus)
        XCTAssertEqual(site.requests.count, before)
        XCTAssertEqual(login.box.read(), .nothing)
        XCTAssertFalse(written().contains("整理选题"))
    }

    func testAnswerArrivingAfterSignOutChangesNothing() async throws {
        let today = try await signedIn()
        site.beforeAnswer = { [login] path in if path == "/focus/current" { login!.box.clear() } }
        await today.signOut()
        await today.refresh()
        let state = await today.state
        XCTAssertEqual(state, .signedOut)

        // 发出去时还登录着，回来时已经退出。
        site.beforeAnswer = nil
        _ = await today.bind(FakeToday.token)
        let files = TodayFiles(folder: folder)
        site.beforeAnswer = { path in
            guard path == "/todos" else { return }
            Self.end(files)
            files.sweep(keep: nil)
        }
        await today.refresh()
        let after = await today.state
        XCTAssertEqual(after, .signedOut)
        XCTAssertFalse(written().contains("整理选题"))
    }

    /// 另一边（App 或小组件）把登录结束了。
    private static func end(_ files: TodayFiles) {
        guard var gate = files.gate else { return XCTFail("应该读得到") }
        gate.epoch += 1
        gate.signedOut = true
        try? files.save(gate)
    }

    func testSigningOutWhileTheLoginIsBeingCheckedStaysSignedOut() async throws {
        let today = try await signedIn()
        let files = TodayFiles(folder: folder), site = site!
        site.beforeAnswer = { path in
            guard path == "/auth/me" else { return }
            site.beforeAnswer = nil
            site.signedOut = true
            Self.end(files)
        }
        let changed = await today.bind(String(repeating: "9", count: 64))
        XCTAssertFalse(changed)
        let state = await today.state
        XCTAssertEqual(state, .signedOut)
    }

    /// 小组件刚发现旧的登录过期，App 正好在存新的：新的要留得住。
    func testTheOldLoginEndingMeanwhileDoesNotStopTheNewOne() async throws {
        let today = try await signedIn()
        let files = TodayFiles(folder: folder), site = site!
        site.beforeAnswer = { path in
            guard path == "/auth/me" else { return }
            site.beforeAnswer = nil
            Self.end(files)
        }
        let changed = await today.bind(String(repeating: "9", count: 64))
        XCTAssertTrue(changed)
        await today.refresh()
        let state = await today.state
        XCTAssertEqual(state.content?.rows.count, 3)
    }

    /// 重启后还没解锁过，共用文件夹里的东西读不到。不能当成没登录，更不能动手删。
    func testFilesThatCannotBeReadYetAreLeftAlone() async throws {
        let today = try await signedIn()
        let file = folder.appending(path: "session.json").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
        let restarted = make()
        let locked = await restarted.state
        XCTAssertEqual(locked, .notYet)
        await restarted.refresh()
        await restarted.signOut()
        XCTAssertEqual(TodayPlan(locked, now: clock.now).reload, clock.now + 900)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        let open = await today.state
        XCTAssertEqual(open.content?.rows.count, 3)
    }

    func testRefusedLoginLocksAtOnce() async throws {
        let today = try await signedIn()
        site.signedOut = true
        await today.refresh()
        let state = await today.state
        XCTAssertEqual(state, .signedOut)
        XCTAssertEqual(login.box.read(), .nothing)
    }

    func testRefusalOfAnOldLoginDoesNotEndTheNewOne() async throws {
        let today = try await signedIn()
        let changed = await today.signOut(ifEpoch: 0)
        XCTAssertFalse(changed)
        let state = await today.state
        XCTAssertNotNil(state.content)
    }

    func testNotUnlockedYetIsNotSignedOut() async throws {
        let today = try await signedIn()
        login.locked = true
        await today.refresh()
        let locked = await look(today)
        XCTAssertEqual(locked.empty, "解锁手机后显示")
        login.locked = false
        let open = await look(today)
        XCTAssertEqual(open.rows.count, 3)
    }

    func testAnotherOwnerNeverSeesTheOldContent() async throws {
        let today = try await signedIn()
        site.owner = String(repeating: "e", count: 64)
        let changed = await today.bind(String(repeating: "9", count: 64))
        XCTAssertTrue(changed)
        XCTAssertFalse(written().contains("整理选题"))
        let card = await look(today)
        XCTAssertEqual(card.empty, "暂未取得待办")
    }

    func testNoAnswerWhenCheckingTheLoginKeepsWhatIsThere() async throws {
        let today = try await signedIn()
        site.offline = true
        let changed = await today.bind(String(repeating: "9", count: 64))
        XCTAssertFalse(changed)
        let state = await today.state
        XCTAssertEqual(state.content?.rows.count, 3)
    }

    func testLoginLeftInKeychainByAnOldInstallIsRemoved() async throws {
        try login.box.write(SiteLogin(token: FakeToday.token, owner: site.owner, epoch: 1))
        let today = make()
        let state = await today.state
        XCTAssertEqual(state, .signedOut)
        XCTAssertEqual(login.box.read(), .nothing)
    }

    // MARK: 打勾

    private func tick(_ today: Today, _ index: Int = 0) async throws {
        let content = await today.state.content
        let row = try XCTUnwrap(content?.rows[index])
        site.log = []
        await today.complete(row.id, version: row.version, day: "2026-12-23", epoch: 1)
    }

    func testTick() async throws {
        let today = try await signedIn()
        try await tick(today)
        XCTAssertEqual(site.log, ["PATCH /todos/a 200"])
        XCTAssertTrue(site.todos[0].completed)
        let card = await look(today)
        XCTAssertEqual(card.heading, "今日待办 · 2")
    }

    /// 点完马上画出来，不等再问一遍网站：网不好时，那要多等二十几秒。
    func testATickIsDrawnWithoutAskingTheSiteAgain() async throws {
        let today = try await signedIn()
        clock.now += 120
        try await tick(today)
        site.log = []
        await today.refresh(ifOlderThan: 60)
        XCTAssertEqual(site.log, [])
        clock.now += 11
        await today.refresh(ifOlderThan: 60)
        XCTAssertTrue(site.log.contains("GET /todos 200"))
    }

    func testTickAfterNoteChangedElsewhereTriesOnceMore() async throws {
        let today = try await signedIn()
        site.todos[0].version = 5
        try await tick(today)
        XCTAssertEqual(site.log, ["PATCH /todos/a 409", "GET /todos 200", "PATCH /todos/a 200"])
        XCTAssertTrue(site.todos[0].completed)
    }

    func testTickAfterTextChangedElsewhereDoesNotGuess() async throws {
        let today = try await signedIn()
        site.todos[0].version = 5
        site.todos[0].text = "改过的话"
        try await tick(today)
        XCTAssertFalse(site.todos[0].completed)
        let card = await look(today)
        XCTAssertEqual(card.rows[0].text, "改过的话")
        XCTAssertEqual(card.stamp, "内容有变化，没勾上")
        XCTAssertTrue(card.stampMatters)
    }

    func testTickWhoseAnswerGotLost() async throws {
        let today = try await signedIn()
        site.loseAnswerOnce = "PATCH"
        try await tick(today)
        XCTAssertEqual(site.log, ["PATCH /todos/a 200", "GET /todos 200"])
        let card = await look(today)
        XCTAssertEqual(card.count, 2)
        XCTAssertEqual(card.stamp, "更新于 10:00")
    }

    func testTickWithoutNetworkComesBack() async throws {
        let today = try await signedIn()
        site.offline = true
        try await tick(today)
        let card = await look(today)
        XCTAssertEqual(card.count, 3)
        XCTAssertEqual(card.stamp, "没连上，没勾上")
    }

    func testTickFromYesterdaysPictureOrOldLoginIsIgnored() async throws {
        let today = try await signedIn()
        site.log = []
        await today.complete("a", version: 1, day: "2026-12-22", epoch: 1)
        await today.complete("a", version: 1, day: "2026-12-23", epoch: 7)
        XCTAssertEqual(site.log, [])
    }

    func testLateListDoesNotBringTickedRowBack() async throws {
        let today = try await signedIn()
        try await tick(today)
        site.todos[0].completed = false
        site.todos[0].version = 1
        await today.refresh()
        let card = await look(today)
        XCTAssertEqual(card.count, 2)
    }

    // MARK: 记待办

    func testAddIsStoredOnceEvenIfTheAnswerGetsLost() async throws {
        let today = try await signedIn()
        site.loseAnswerOnce = "POST"
        try await today.add("  买牛奶 ")
        XCTAssertEqual(site.todos.filter { $0.text == "买牛奶" }.count, 1)
        let card = await look(today)
        XCTAssertEqual(card.count, 4)
    }

    func testAddSaysWhyItFailed() async throws {
        let today = try await signedIn()
        for (text, reason) in [("  ", "没有内容，没记上"), (String(repeating: "字", count: 501), "最多 500 个字，没记上")] {
            do {
                try await today.add(text)
                XCTFail("不该成功")
            } catch { XCTAssertEqual(error as? Today.Trouble, Today.Trouble(text: reason)) }
        }
        site.offline = true
        do {
            try await today.add("买牛奶")
            XCTFail("不该成功")
        } catch { XCTAssertEqual((error as? Today.Trouble)?.text.hasPrefix("没连上，没记上"), true) }
    }

    // MARK: 专注

    private func focusing(_ today: Today) async throws -> FocusSession {
        let content = await today.state.content
        return try XCTUnwrap(content?.focus)
    }

    func testFocusFromStartToFinish() async throws {
        let today = try await signedIn()
        await today.focus(.start, epoch: 1)
        var session = try await focusing(today)
        XCTAssertTrue(session.running)
        XCTAssertNil(session.planned)
        await today.focus(.pause, session: session.id, version: session.version, epoch: 1)
        session = try await focusing(today)
        XCTAssertFalse(session.running)
        await today.focus(.resume, session: session.id, version: session.version, epoch: 1)
        session = try await focusing(today)
        XCTAssertTrue(session.running)
        await today.focus(.finish, session: session.id, version: session.version, epoch: 1)
        let after = await today.state.content
        let left = after?.focus
        XCTAssertNil(left)
        XCTAssertEqual(site.focus?.version, 4)
        XCTAssertEqual(site.focus?.status, "finished")
    }

    func testStartWhileAnotherDeviceIsFocusingShowsThatOne() async throws {
        let today = try await signedIn()
        site.focus = .init(id: "desk", status: "running", planned: 1500, focused: 60, version: 1)
        await today.focus(.start, epoch: 1)
        let card = await look(today)
        guard case .running(let session) = card.focus else { return XCTFail("应该显示那一次专注") }
        XCTAssertEqual(session.id, "desk")
        XCTAssertEqual(card.stamp, "已有专注在进行")
    }

    /// 锁屏上的按钮带着旧版本，点一下也要管用。别人已经暂停了的，就只刷新。
    func testAnOldButtonStillWorksUnlessSomebodyElseWasFaster() async throws {
        let today = try await signedIn()
        site.focus = .init(id: "desk", status: "running", planned: 1500, focused: 60, version: 4)
        await today.focus(.pause, session: "desk", version: 1, epoch: 1)
        XCTAssertEqual(site.focus?.status, "paused")
        let paused = await look(today)
        XCTAssertEqual(paused.stamp, "更新于 10:00")
        guard case .paused = paused.focus else { return XCTFail("应该停着") }
        await today.focus(.pause, session: "desk", version: 1, epoch: 1)
        XCTAssertEqual(site.focus?.version, 5)
        let again = await look(today)
        XCTAssertEqual(again.stamp, "专注在别处有变化，已刷新")
    }

    func testFocusStartedInThePageShowsWithoutAskingTheSite() async throws {
        let today = try await signedIn()
        site.log = []
        await today.took(Reply(fields: ["id": "page", "status": "running", "version": 1, "planned_seconds": 1500, "focused_seconds": 0, "todo_text": "写稿"]))
        let card = await look(today)
        guard case .running(let session) = card.focus else { return XCTFail("应该在走") }
        XCTAssertEqual(session.planned, 1500)
        await today.took(Reply(fields: ["id": "page", "status": "finished", "version": 2]))
        let content = await today.state.content, left = content?.focus
        XCTAssertNil(left)
        XCTAssertEqual(site.log, [])
    }

    func testPauseWithoutNetworkIsNotKeptForLater() async throws {
        let today = try await signedIn()
        site.focus = .init(id: "desk", status: "running", planned: 1500, focused: 60, version: 1)
        await today.refresh()
        site.offline = true
        await today.focus(.pause, session: "desk", version: 1, epoch: 1)
        let card = await look(today)
        XCTAssertEqual(card.stamp, "没连上，没暂停")
        guard case .running = card.focus else { return XCTFail("还在走") }
        site.offline = false
        await today.refresh()
        XCTAssertEqual(site.focus?.status, "running")
    }

    func testFinishWithoutNetworkIsHandedOverWithTheMomentOfTheTap() async throws {
        let today = try await signedIn()
        site.focus = .init(id: "desk", status: "running", planned: nil, focused: 60, version: 1)
        await today.refresh()
        site.offline = true
        await today.focus(.finish, session: "desk", version: 1, epoch: 1)
        let waiting = await look(today)
        XCTAssertEqual(waiting.focus, .ending)
        site.offline = false
        clock.now += 40
        await today.refresh()
        XCTAssertEqual(site.focus?.status, "finished")
        XCTAssertEqual(site.focus?.endAt, "2026-12-23T02:00:00.000Z")
        let done = await look(today)
        XCTAssertEqual(done.focus, .idle("46 分钟"))
    }

    func testPlannedEndIsClosedWithoutMakingItLonger() async throws {
        let today = try await signedIn()
        site.focus = .init(id: "desk", status: "running", planned: 1500, focused: 1500, version: 3)
        await today.refresh()
        XCTAssertEqual(site.focus?.status, "finished")
        XCTAssertNil(site.focus?.endAt)
    }

    // MARK: 早上、半夜、什么时候刷新

    func testLeftoversAreCarriedOnceAndOnlyAfterFive() async throws {
        clock.now = Date(timeIntervalSince1970: 1_797_973_140) // 04:59
        let today = try await signedIn()
        XCTAssertFalse(site.log.contains { $0.contains("todo-carry") })
        clock.now += 120
        await today.refresh()
        await today.refresh()
        XCTAssertEqual(site.log.filter { $0.contains("todo-carry") }.count, 1)
    }

    func testSeveralWidgetsAtOnceAskOnlyOnce() async throws {
        let today = make()
        _ = await today.bind(FakeToday.token)
        async let one: Void = today.refresh(ifOlderThan: 60)
        async let two: Void = today.refresh(ifOlderThan: 60)
        async let three: Void = today.refresh(ifOlderThan: 60)
        _ = await (one, two, three)
        XCTAssertEqual(site.log.filter { $0.hasPrefix("GET /todos ") }.count, 1)
        // 知道网站上刚有变化的，不能拿别人问到一半的充数。
        async let first: Void = today.refresh()
        async let second: Void = today.refresh()
        _ = await (first, second)
        XCTAssertEqual(site.log.filter { $0.hasPrefix("GET /todos ") }.count, 3)
    }

    /// 小组件只有十几秒可用。网很慢时到点就收手，手上的清单还在。
    func testASlowNetworkStopsAtTheLimit() async throws {
        _ = try await signedIn()
        clock.now += 3600
        let clock = clock!
        let slow = Today(files: TodayFiles(folder: folder), box: login.box, site: SiteClient(origin: "https://example.test/", patience: 8) { _, _ in
            try await Task.sleep(for: .seconds(60))
            throw URLError(.timedOut)
        }, limit: 0.2, now: { clock.now })
        let began = Date.now
        await slow.refresh()
        XCTAssertLessThan(Date.now.timeIntervalSince(began), 10)
        let content = await slow.state.content
        XCTAssertEqual(content?.rows.count, 3)
        XCTAssertNotNil(content?.failedAt)
    }

    func testWithoutNetworkItAsksLessAndLess() async throws {
        let today = try await signedIn()
        site.offline = true
        clock.now += 600
        await today.refresh()
        let soon = await today.state
        XCTAssertEqual(TodayPlan(soon, now: clock.now).reload, clock.now + 900)
        clock.now += 7200
        await today.refresh()
        let later = await today.state
        XCTAssertEqual(TodayPlan(later, now: clock.now).reload, clock.now + 3600)
    }

    func testAClockSetBackDoesNotFreezeTheWidget() async throws {
        let today = try await signedIn()
        await today.focus(.start, epoch: 1)
        site.focus?.status = "finished"
        clock.now -= 7200
        site.log = []
        await today.refresh(ifOlderThan: 60)
        XCTAssertTrue(site.log.contains("GET /todos 200"))
        let content = await today.state.content, left = content?.focus
        XCTAssertNil(left)
    }

    func testOldDayCannotBeTicked() async throws {
        let today = try await signedIn()
        clock.now += 86_400
        let card = await look(today)
        XCTAssertEqual(card.heading, "12-23 待办 · 3")
        XCTAssertFalse(card.canTick)
        XCTAssertEqual(card.focus, .idle("—"))
        XCTAssertEqual(card.stamp, "上次更新 12-23 10:00")
    }

    /// 在网页上改了挂件标签，马上就要读到。平时六小时读一次。
    func testChangedTagsAreReadAtOnce() async throws {
        let today = try await signedIn()
        site.log = []
        await today.refresh()
        XCTAssertTrue(site.log.contains("GET /widget-settings 200"))
        clock.now += 120
        site.log = []
        await today.refresh(ifOlderThan: 60)
        XCTAssertFalse(site.log.contains { $0.contains("widget-settings") })
    }

    func testTagFilter() async throws {
        let today = try await signedIn()
        let work = await look(today, tag: "工作"), gone = await look(today, tag: "没有的标签"), empty = await look(today, tag: "读书")
        XCTAssertEqual(work.heading, "今日待办 · 工作 · 1")
        XCTAssertEqual(gone.count, 3)
        XCTAssertEqual(empty.empty, "当前标签没有待办")
    }

    func testPlan() async throws {
        let today = try await signedIn()
        let now = clock.now
        site.focus = .init(id: "desk", status: "running", planned: 1500, focused: 900, version: 1)
        await today.refresh()
        let state = await today.state
        let plan = TodayPlan(state, now: now)
        XCTAssertEqual(plan.moments, [now, now + 600, now + 3 * 3600 + 1, now + 14 * 3600 + 1, now + 7 * 86_400])
        XCTAssertEqual(plan.reload, now + 605)
        XCTAssertNil(TodayPlan(.signedOut, now: now).reload)
        let late = Date(timeIntervalSince1970: 1_798_041_000) // 23:50
        XCTAssertEqual(TodayPlan(state, now: late).reload, late + 660)
    }

    func testUnverifiedForAWeekIsHidden() async throws {
        let today = try await signedIn()
        site.offline = true
        clock.now += 7 * 86_400
        let card = await look(today)
        XCTAssertTrue(card.rows.isEmpty)
        XCTAssertNil(card.count)
    }

    func testBuildLastsNinetyDays() throws {
        let life = try XCTUnwrap(BuildLife("2026-12-23T02:00:00Z"))
        XCTAssertEqual(life.line(Self.morning), "这一版能用到 2027-03-23，到期前会自动换成新的。")
        XCTAssertFalse(life.isEnding(Self.morning + 75 * 86_400 - 1))
        let reminded = try XCTUnwrap(BuildLife("2026-12-23T07:00:00Z")), moment = try XCTUnwrap(reminded.reminder(Beijing.calendar))
        XCTAssertTrue(reminded.isEnding(moment), "下午打的包，提醒那一刻打开 App 也要说快到期")
        XCTAssertEqual(life.line(Self.morning + 77 * 86_400), "这一版还能用 13 天。去 TestFlight 里点“更新”。")
        XCTAssertEqual(life.daysLeft(Self.morning + 200 * 86_400), 0)
        XCTAssertEqual(life.reminder(Beijing.calendar), Self.morning + 76 * 86_400)
        XCTAssertNil(BuildLife(""))
        XCTAssertNil(BuildLife("昨天"))
    }

    func testWords() {
        XCTAssertEqual([59, 754, 3912].map(FocusSession.clock), ["0:59", "12:34", "1:05:12"])
        XCTAssertEqual([0, 2760, 3900].map(FocusSession.words), ["0 分钟", "46 分钟", "1 小时 5 分"])
        XCTAssertEqual(["2/5 次 · 先列标题", "3/∞ 次", "9/5 次", "没有计数", "0/0次"].map(TodayContent.tally), ["2/5", "3 次", "", "", ""])
    }
}
