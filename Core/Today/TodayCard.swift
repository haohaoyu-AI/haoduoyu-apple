import Foundation

/// 小组件上每个位置写什么。规则都在这里，界面只管摆。
struct TodayCard: Equatable, Sendable {
    enum Focus: Equatable, Sendable {
        /// 没在专注，写今天一共多久。
        case idle(String)
        case running(FocusSession)
        /// 停在多少。
        case paused(FocusSession, String)
        /// 到点了，还没结束。
        case over(FocusSession)
        /// 点了结束，等联网补交。
        case ending
    }

    static let all = "全部"
    /// 网站自己的规矩：登录 7 天没核对上，就不再显示内容。
    static let trust: TimeInterval = 7 * 86_400

    var heading = "今日待办"
    /// 筛过以后一共几条，不管放不放得下。
    var count: Int?
    var rows: [TodayContent.Row] = []
    var canTick = false
    /// 一条都没有时写的话。
    var empty = ""
    var stamp = ""
    /// 刷新没成，或者有话要说：地方再小也要写出来。
    var stampMatters = false
    var focus: Focus?

    init(_ state: Today.State, tag: String = all, now: Date) {
        guard case .ready(let content, _) = state else {
            if state == .signedOut {
                heading = "今日待办 · 未登录"
                empty = "打开 App 登录后查看"
            } else { empty = "解锁手机后显示" }
            return
        }
        guard let updated = content.updatedAt, let verified = content.verifiedAt else {
            empty = "暂未取得待办"
            stamp = "等待更新"
            return
        }
        guard now.timeIntervalSince(verified) < Self.trust else {
            empty = "很久没连上网站了，打开 App 看看"
            return
        }
        let today = Beijing.day(now), chosen = content.tags.contains(tag) ? tag : Self.all
        rows = chosen == Self.all ? content.rows : content.rows.filter { $0.tag == chosen }
        count = rows.count
        canTick = content.day == today
        let day = canTick ? "今日待办" : Self.short(content.day) + " 待办"
        heading = [day, chosen == Self.all ? nil : chosen, String(rows.count)].compactMap { $0 }.joined(separator: " · ")
        if rows.isEmpty { empty = !canTick ? "上次没有未完成待办" : content.rows.isEmpty ? "今天的待办都完成了" : "当前标签没有待办" }

        let old = content.failedAt != nil || now.timeIntervalSince(updated) > 3 * 3600
        let updatedDay = Beijing.day(updated)
        stamp = [old ? "上次更新" : "更新于", updatedDay == today ? nil : Self.short(updatedDay), Beijing.clock(updated)].compactMap { $0 }.joined(separator: " ")
        stampMatters = old
        if let notice = content.notice, notice.until > now, notice.until.timeIntervalSince(now) <= TodayContent.Notice.lasts {
            stamp = notice.text
            stampMatters = true
        }

        if content.ending != nil { focus = .ending }
        else if let session = content.focus {
            let clock = FocusSession.clock(session.planned.map { $0 - session.seconds(at: now) } ?? session.seconds(at: now))
            focus = !session.running ? .paused(session, clock) : session.isOver(at: now) ? .over(session) : .running(session)
        } else { focus = .idle(content.focusDay == today ? FocusSession.words(content.focusToday) : "—") }
    }

    /// 2026-12-23 写成 12-23。
    private static func short(_ day: String) -> String { String(day.dropFirst(5)) }
}

/// 小组件接下来哪几刻要换样子，什么时候再去问网站。系统一天大约只给 40 到 70 次。
struct TodayPlan: Equatable, Sendable {
    let moments: [Date]
    /// nil 表示不用自己醒来，等 App 来叫。
    let reload: Date?

    init(_ state: Today.State, now: Date) {
        guard case .ready(let content, _) = state else {
            moments = [now]
            reload = state == .signedOut ? nil : now.addingTimeInterval(900)
            return
        }
        let midnight = Beijing.midnight(after: now), end = content.focus?.end
        let changes = [end, content.notice?.until, content.updatedAt?.addingTimeInterval(3 * 3600 + 1), midnight.addingTimeInterval(1),
                       content.verifiedAt?.addingTimeInterval(TodayCard.trust)]
        moments = [now] + changes.compactMap { $0 }.filter { $0 > now }.sorted()

        // 没连上就一刻钟后再试；一个多小时都没连上，改成一小时一次，不把一天的次数用光。
        let lost = content.updatedAt.map { now.timeIntervalSince($0) > 4500 } ?? false
        let calm = content.failedAt != nil ? (lost ? 3600.0 : 900) : content.updatedAt == nil ? 900 : Beijing.hour(now) < 6 ? 7200 : 1800
        reload = [now.addingTimeInterval(calm), midnight.addingTimeInterval(60), end.map { $0.addingTimeInterval(5) }]
            .compactMap { $0 }.filter { $0 > now }.min()
    }
}
