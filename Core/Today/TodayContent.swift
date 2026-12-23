import Foundation

/// 小组件上看得见的全部内容，只是网站的一份副本。读坏了就当没有，下次再取。
struct TodayContent: Codable, Equatable, Sendable {
    struct Row: Codable, Hashable, Sendable, Identifiable {
        let id: String
        var text: String
        var version: Int
        var tag = ""
        /// 计数的待办，写成 2/5。没有计数是空的。
        var tally = ""
    }

    struct Tick: Codable, Equatable, Sendable {
        let version: Int
        let at: Date
    }

    /// 没连上网时点的“结束”，带着点的那一刻，连上以后补交。
    struct Ending: Codable, Equatable, Sendable {
        let id: String
        let version: Int
        let at: Date
    }

    struct Notice: Codable, Equatable, Sendable {
        /// 说十分钟。
        static let lasts: TimeInterval = 600
        let text: String
        let until: Date
    }

    /// 这份清单是哪一天的，由网站说了算。
    var day = ""
    var rows: [Row] = []
    /// 刚在手机上勾掉的。网站的旧回答晚到时，不能让它们又冒出来。
    var ticked: [String: Tick] = [:]
    var tags: [String] = []
    var tagsAt: Date?

    var focus: FocusSession?
    var ending: Ending?
    /// 今天一共专注了多少秒，包含正在进行的这一次。
    var focusToday = 0
    var focusDay = ""
    var focusAt: Date?
    /// 最近一次在手机上改专注的时刻。比它更早发出的读取，回来时已经过时了。
    var focusWritten: Date?

    var updatedAt: Date?
    /// 最近一次没刷新成。刷新成了就是 nil。
    var failedAt: Date?
    /// 最近一次在小组件或锁屏上点完的时刻。刚点完，手上这份就是最新的，先画出来，不等再问一遍网站。
    var actedAt: Date?
    /// 最近一次网站还认这个登录。
    var verifiedAt: Date?
    /// 昨天没做完的，已经带到哪一天了。
    var carriedFor = ""
    /// 已经给哪一次专注放过锁屏计时。人把它划掉以后不再放。
    var activityFor = ""
    var notice: Notice?

    mutating func say(_ text: String, at now: Date) { notice = Notice(text: text, until: now.addingTimeInterval(Notice.lasts)) }

    // MARK: 收下网站的回答

    mutating func take(list: Reply, at now: Date) {
        day = list.text("date")
        ticked = ticked.filter { now.timeIntervalSince($0.value.at) < 900 }
        let old = Dictionary(rows.map { ($0.id, $0.tag) }) { first, _ in first }
        rows = list.list("items").compactMap { item in
            let id = item.text("id"), version = item.number("version")
            guard !id.isEmpty, !item.flag("completed"), item.isNull("deleted_at") else { return nil }
            if let tick = ticked[id], tick.version > version { return nil }
            return Row(id: id, text: item.text("text"), version: version, tag: old[id] ?? "", tally: Self.tally(item.text("note")))
        }
    }

    mutating func take(tags found: Reply) {
        for index in rows.indices { rows[index].tag = found.text(rows[index].id) }
    }

    /// asked 是发出这次读取的时刻。
    mutating func take(focus answer: Reply, askedAt asked: Date, at now: Date) {
        // 比发出时晚一分钟以上的不算：那是手机的钟往回拨过。
        guard focusWritten.map({ $0 <= asked || $0.timeIntervalSince(asked) > 60 }) ?? true else { return }
        let session = FocusSession(answer.part("session"), at: now)
        if let session, let focus, session.id == focus.id, session.version < focus.version { return }
        focus = session?.id == ending?.id ? nil : session
        let today = answer.part("today")
        focusToday = today?.number("total_seconds") ?? 0
        focusDay = today?.text("date") ?? ""
        focusAt = now
    }

    /// 备注开头的“2/5 次”。∞ 表示没有目标，写成“3 次”。
    static func tally(_ note: String) -> String {
        guard let found = note.firstMatch(of: /^\s*(\d{1,3})\/(\d{1,3}|∞) ?次/) else { return "" }
        if found.2 == "∞" { return "\(found.1) 次" }
        guard let done = Int(found.1), let goal = Int(found.2), (1...99).contains(goal), goal >= done else { return "" }
        return "\(done)/\(goal)"
    }
}
