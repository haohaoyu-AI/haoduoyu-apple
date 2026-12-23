import Foundation

/// 今日待办和专注在手机里的管家。App 和小组件各有一个，靠同一个文件夹和同一份登录通气。
/// 算数的始终是网站，这里只取一份副本来显示，再把人在小组件上点的交给网站。
actor Today {
    enum State: Equatable, Sendable {
        case signedOut
        /// 重启后还没解锁过，读不到登录。
        case notYet
        case ready(TodayContent, epoch: Int)

        var content: TodayContent? {
            guard case .ready(let content, _) = self else { return nil }
            return content
        }
    }

    enum FocusAction: String, Sendable { case start, pause, resume, finish }

    static let device = "苹果手机"

    private let files: TodayFiles
    private let box: LoginBox
    private let site: SiteClient
    /// 刷新一次最多用多少秒。
    private let limit: TimeInterval
    private let now: @Sendable () -> Date
    /// 正在问网站的那一次刷新。
    private var asking: Task<Void, Never>?

    init(files: TodayFiles, box: LoginBox, site: SiteClient, limit: TimeInterval = 25, now: @escaping @Sendable () -> Date = { .now }) {
        self.files = files
        self.box = box
        self.site = site
        self.limit = limit
        self.now = now
        // 钥匙串里的东西删了 App 还在。刚装好时先清掉，不能一打开就是上一个人；上次退出只办了一半的，这里办完。
        // 只由 App 来做：小组件来做的话，可能正好删掉 App 刚要存下的登录。
        #if !WIDGET_EXTENSION
        if files.gate?.signedOut == true {
            box.clear()
            files.sweep(keep: nil)
        }
        #endif
    }

    // MARK: 现在是谁

    private enum Access { case open(SiteLogin), signedOut, notYet }

    private var access: Access {
        guard let gate = files.gate else { return .notYet }
        guard !gate.signedOut else { return .signedOut }
        switch box.read() {
        case .login(let login) where login.epoch == gate.epoch && login.owner == gate.owner: return .open(login)
        case .login, .nothing: return .signedOut
        case .notYet: return .notYet
        }
    }

    var state: State {
        switch access {
        case .open(let login): .ready(files.content(login.epoch), epoch: login.epoch)
        case .signedOut: .signedOut
        case .notYet: .notYet
        }
    }

    /// 网页里现在的登录。token 是空的表示网页确实没登录。返回 true 表示换了样子，该重画了。
    func bind(_ token: String?) async -> Bool {
        guard let token else { return signOut() }
        for _ in 1...3 {
            guard let before = files.gate else { return false }
            if case .open(let login) = access, login.token == token { return false }
            do {
                let me = try await site.call("GET", "/auth/me", pass: Self.pass(token))
                // 问的工夫里有人退出了，或小组件那边刚结束了旧的登录：这个回答不算，从头再问。真退出了，网站这次会说。
                guard files.gate == before else { continue }
                let owner = me.text("recordingScope")
                guard me.flag("login"), owner.wholeMatch(of: /[0-9a-f]{64}/) != nil else { return signOut() }
                let epoch = before.epoch + 1
                try box.write(SiteLogin(token: token, owner: owner, epoch: epoch))
                try files.save(TodayFiles.Gate(epoch: epoch, signedOut: false, owner: owner))
                files.sweep(keep: epoch)
                return true
            } catch let refusal as Refusal where refusal.status == 401 {
                return signOut(ifEpoch: before.epoch)
            } catch {
                // 没连上：先不动，下次再核对。
                return false
            }
        }
        return false
    }

    /// 退出登录：不用联网，先锁上，再删东西。带着 epoch 来的是某次登录的 401，已经换了新登录就不算数。
    @discardableResult
    func signOut(ifEpoch epoch: Int? = nil) -> Bool {
        guard var gate = files.gate else { return false }
        if let epoch, epoch != gate.epoch { return false }
        guard !gate.signedOut || files.isNew else { return false }
        gate.epoch += 1
        gate.signedOut = true
        try? files.save(gate)
        box.clear()
        files.sweep(keep: nil)
        return true
    }

    // MARK: 请求

    private static func pass(_ token: String) -> SiteClient.Pass { SiteClient.Pass(cookie: "matrix_session=" + token, csrf: "") }

    private func call(_ method: String, _ path: String, _ login: SiteLogin, _ json: [String: any Sendable]? = nil) async throws -> Reply {
        try await site.call(method, path, pass: Self.pass(login.token), json: json)
    }

    /// 过一会儿再试可能就行的。酒店 Wi-Fi 的登录页之类答非所问的也算。
    private static func isLater(_ error: any Error) -> Bool {
        guard let refusal = error as? Refusal else { return true }
        return [408, 425, 429].contains(refusal.status) || refusal.status >= 500 || (300..<400).contains(refusal.status)
    }

    /// 改内容：重新读一遍、改、整个写回去。中间不等网络。登录换过就不写。
    private func change(_ login: SiteLogin, _ edit: (inout TodayContent) -> Void) {
        guard case .open(let current) = access, current.epoch == login.epoch else { return }
        var content = files.content(login.epoch)
        edit(&content)
        try? files.save(content, login.epoch)
        // 写的那一下，另一边可能刚退出、刚扫过文件夹：再看一眼，不把待办留在手机里。
        if let gate = files.gate, gate.epoch != login.epoch { files.sweep(keep: gate.signedOut ? nil : gate.epoch) }
    }

    // MARK: 刷新

    /// age 秒以内刚刷新过就不再问网站。桌面上放着几个，系统会同时来要几份：正在问的那一次，大家一起等。
    func refresh(ifOlderThan age: TimeInterval = 0) async {
        if age > 0, let asking { return await asking.value }
        // 知道网站上刚有变化的，等手上这次问完，再问一次。
        while let asking { await asking.value }
        guard case .open(let login) = access else { return }
        if age > 0 {
            let content = files.content(login.epoch), asked = now()
            // 比现在还晚的不算：那是手机的钟往回拨过。
            if let updated = content.updatedAt, abs(asked.timeIntervalSince(updated)) < age { return }
            if let acted = content.actedAt, abs(asked.timeIntervalSince(acted)) < 10 { return }
        }
        let run = Task {
            await ask(login, changed: age == 0)
            asking = nil
        }
        asking = run
        // 小组件只有十几秒可用。到点还没问完就收手，拿手上有的去画，不然系统会把它关掉，画面一直是旧的。
        let end = Task { [limit] in
            try await Task.sleep(for: .seconds(limit))
            run.cancel()
        }
        await run.value
        end.cancel()
    }

    /// changed：知道刚有变化才来问的。标签设置平时六小时读一次，这时马上读：可能改的就是它。
    private func ask(_ login: SiteLogin, changed: Bool) async {
        let asked = now(), old = files.content(login.epoch)
        do {
            await handOverEnding(login)
            // 昨天没做完的带到今天，网页每天第一次打开时也这么做，做几遍结果都一样。五点以后才带，免得熬夜时把今天当昨天。
            if Beijing.hour(asked) >= 5, old.carriedFor != Beijing.day(asked),
               let carried = try? await call("POST", "/todo-carry", login, [:]) {
                change(login) { $0.carriedFor = carried.text("date") }
            }
            async let list = call("GET", "/todos", login)
            async let focus = call("GET", "/focus/current", login)
            let (todos, session) = try await (list, focus)
            change(login) {
                $0.take(list: todos, at: now())
                $0.take(focus: session, askedAt: asked, at: now())
                $0.updatedAt = now()
                $0.verifiedAt = now()
                $0.failedAt = nil
            }
            await refreshTags(login, changed)
            await closeOver(login)
        } catch { failed(error, login) }
    }

    private func failed(_ error: any Error, _ login: SiteLogin) {
        if (error as? Refusal)?.status == 401 { signOut(ifEpoch: login.epoch) } else { change(login) { $0.failedAt = now() } }
    }

    /// 标签没取到就用旧的，不影响待办。
    private func refreshTags(_ login: SiteLogin, _ changed: Bool) async {
        let content = files.content(login.epoch), ids = content.rows.prefix(200).map(\.id)
        if !ids.isEmpty, let found = try? await call("GET", "/todo-tags?ids=" + ids.joined(separator: ","), login), let tags = found.part("tags") {
            change(login) { $0.take(tags: tags) }
        }
        if changed || content.tagsAt.map({ now().timeIntervalSince($0) > 6 * 3600 }) ?? true, let settings = try? await call("GET", "/widget-settings", login) {
            change(login) {
                $0.tags = settings.fields["tags"] as? [String] ?? []
                $0.tagsAt = now()
            }
        }
    }

    /// 定时专注到点了还没人结束：替主人结束。算多久网站按计划封顶，晚一点结束不会多算。
    private func closeOver(_ login: SiteLogin) async {
        guard let session = files.content(login.epoch).focus, session.isOver(at: now()) else { return }
        _ = try? await call("POST", "/focus/sessions/\(session.id)/finish", login, ["version": session.version, "device": Self.device])
        await readFocus(login)
    }

    private func readFocus(_ login: SiteLogin) async {
        let asked = now()
        do {
            let answer = try await call("GET", "/focus/current", login)
            change(login) { $0.take(focus: answer, askedAt: asked, at: now()) }
        } catch { failed(error, login) }
    }

    // MARK: 勾待办

    func complete(_ id: String, version: Int, day: String, epoch: Int) async {
        guard case .open(let login) = access, login.epoch == epoch else { return }
        defer { change(login) { $0.actedAt = now() } }
        guard day == Beijing.day(now()) else { return change(login) { $0.say("日期变了，打开 App 再勾", at: now()) } }
        let text = files.content(epoch).rows.first { $0.id == id }?.text
        var version = version
        for attempt in 1...2 {
            do {
                let row = try await call("PATCH", "/todos/" + id, login, ["completed": true, "version": version])
                return change(login) {
                    $0.ticked[id] = TodayContent.Tick(version: row.number("version"), at: now())
                    $0.rows.removeAll { $0.id == id }
                    $0.notice = nil
                    $0.verifiedAt = now()
                }
            } catch let refusal as Refusal where refusal.status == 401 {
                signOut(ifEpoch: epoch)
                return
            } catch {
                // 有可能网站已经勾上了，只是回答丢了；也有可能别处刚改过。都先看一眼现在的样子。
                guard let list = try? await call("GET", "/todos", login) else {
                    return change(login) { $0.say(Self.isLater(error) ? "没连上，没勾上" : "没勾上，打开 App 看看", at: now()) }
                }
                change(login) { $0.take(list: list, at: now()) }
                guard let row = files.content(epoch).rows.first(where: { $0.id == id }) else { return }
                // 只是备注或计数变了，文字还是刚才点的那句，就用新版本再勾一次。
                if attempt == 1, (error as? Refusal)?.code == "VERSION_CONFLICT", row.text == text {
                    version = row.version
                    continue
                }
                let reason = Self.isLater(error) ? "没连上，没勾上" : (error as? Refusal)?.status == 409 ? "内容有变化，没勾上" : "没勾上，打开 App 看看"
                return change(login) { $0.say(reason, at: now()) }
            }
        }
    }

    // MARK: 记待办

    /// 没记上时给人看的原因。
    struct Trouble: Error, Equatable { let text: String }

    /// 编号先定好，回答丢了再发一遍也只会有一条。
    func add(_ text: String) async throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Trouble(text: "没有内容，没记上") }
        guard text.utf16.count <= 500 else { throw Trouble(text: "最多 500 个字，没记上") }
        guard case .open(let login) = access else { throw Trouble(text: "还没登录。先打开好多鱼登录，再记") }
        let row: [String: any Sendable] = ["id": UUID().uuidString.lowercased(), "date": Beijing.day(now()), "text": text]
        for attempt in 1...2 {
            do {
                _ = try await call("POST", "/todos", login, row)
                return await refresh()
            } catch {
                if (error as? Refusal)?.status == 401 { signOut(ifEpoch: login.epoch) }
                if attempt == 1, Self.isLater(error) { continue }
                throw Trouble(text: Self.isLater(error) ? "没连上，没记上。打开好多鱼可以先记在手机里" : "网站没收下，没记上")
            }
        }
    }

    // MARK: 专注

    func focus(_ action: FocusAction, session id: String = "", version: Int = 0, epoch: Int? = nil) async {
        guard case .open(let login) = access, epoch == nil || epoch == login.epoch else { return }
        defer { change(login) { $0.actedAt = now() } }
        let tapped = now(), id = action == .start ? UUID().uuidString.lowercased() : id
        await handOverEnding(login)
        do {
            let answer = try await send(action, id, version, login)
            change(login) {
                $0.focus = FocusSession(answer, at: now())
                $0.focusWritten = now()
                $0.notice = nil
            }
            if action == .finish || action == .start { await readFocus(login) }
        } catch let refusal as Refusal where refusal.status == 401 {
            signOut(ifEpoch: login.epoch)
        } catch let refusal as Refusal where !Self.isLater(refusal) {
            // 别的设备刚动过，或者改过待办的名字，锁屏上的按钮还带着旧版本。先看现在的样子：还是这一次、还停在人看见的那样，就按新版本再来一遍。
            await readFocus(login)
            if let now = files.content(login.epoch).focus, now.id == id, action == .finish || now.running == (action == .pause) {
                let done = try? await send(action, id, now.version, login)
                await readFocus(login)
                if done != nil { return change(login) { $0.notice = nil } }
            }
            let left = files.content(login.epoch).focus
            if action == .start { change(login) { $0.say(left == nil ? "专注没开始，打开 App 看看" : "已有专注在进行", at: now()) } }
            else if action != .finish { change(login) { $0.say("专注在别处有变化，已刷新", at: now()) } }
        } catch {
            await lost(action, id, version, tapped, login)
        }
    }

    private func send(_ action: FocusAction, _ id: String, _ version: Int, _ login: SiteLogin) async throws -> Reply {
        action == .start ? try await call("POST", "/focus/sessions", login, ["id": id, "device": Self.device])
            : try await call("POST", "/focus/sessions/\(id)/\(action.rawValue)", login, ["version": version, "device": Self.device])
    }

    /// 没等到回答：可能其实成了，问一次。没成的，“结束”记下来以后补交，别的如实说没成。
    /// 暂停不能补交：网站会把这中间的时间也算成专注。
    private func lost(_ action: FocusAction, _ id: String, _ version: Int, _ tapped: Date, _ login: SiteLogin) async {
        if let row = try? await call("GET", "/focus/sessions/" + id, login) {
            let done = switch action {
            case .start: true
            case .pause: row.text("status") == "paused"
            case .resume: row.text("status") == "running" && row.number("version") > version
            case .finish: row.text("status") == "finished"
            }
            if done {
                return change(login) {
                    $0.focus = FocusSession(row, at: now())
                    $0.focusWritten = now()
                }
            }
        }
        change(login) {
            switch action {
            case .start: $0.say("没连上，专注没开始", at: now())
            case .pause: $0.say("没连上，没暂停", at: now())
            case .resume: $0.say("没连上，没继续", at: now())
            case .finish:
                $0.ending = TodayContent.Ending(id: id, version: version, at: tapped)
                $0.focus = nil
                $0.focusWritten = now()
            }
        }
    }

    /// 补交没连上时点的“结束”，带着点的那一刻。网站说有变化就算了：也许别的设备又接着用了。
    private func handOverEnding(_ login: SiteLogin) async {
        guard let ending = files.content(login.epoch).ending else { return }
        do {
            _ = try await call("POST", "/focus/sessions/\(ending.id)/finish", login,
                               ["version": ending.version, "device": Self.device, "end_at": Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(ending.at)])
        } catch {
            if Self.isLater(error) || (error as? Refusal)?.status == 401 { return }
        }
        change(login) { $0.ending = nil }
    }

    /// 网页刚开始、暂停或结束了一次专注，网站的回答直接交过来。不用再问一遍：点了开始马上锁屏，也来得及放计时和到点提醒。
    func took(_ answer: Reply) {
        guard case .open(let login) = access, !answer.text("id").isEmpty else { return }
        change(login) {
            $0.focus = FocusSession(answer, at: now())
            $0.focusWritten = now()
        }
    }

    /// 记下已经给这次专注放过锁屏计时。
    func gaveActivity(_ id: String) {
        guard case .open(let login) = access else { return }
        change(login) { $0.activityFor = id }
    }
}
