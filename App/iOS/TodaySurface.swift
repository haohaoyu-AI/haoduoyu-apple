import ActivityKit
import UIKit
import UserNotifications
import WidgetKit

/// 网页以外看得见的待办和专注：小组件、锁屏计时、到点提醒。都跟着同一份内容走，内容一变就一起换。
@MainActor
final class TodaySurface {
    static let shared = TodaySurface()
    nonisolated static let alarm = "focus-end"

    private let today = Today.shared
    private let reminders = Reminders()
    /// 网页刚改过，正等着去问网站。
    private var waiting: Task<Void, Never>?
    private var showing: Task<Void, Never>?

    /// 网页里现在的登录，nil 表示没登录。
    func bind(_ token: String?) async {
        if await today.bind(token) { await refresh() }
    }

    func signOut() async {
        if await today.signOut() { await show() }
    }

    func refresh() async {
        await today.refresh()
        await show()
    }

    /// 网页刚改了待办或专注。连着改几下只刷新一次。
    func changedOnPage() {
        waiting?.cancel()
        waiting = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            waiting = nil
            await refresh()
        }
    }

    /// 网页上刚开始、暂停或结束了专注。很多人点了开始就锁屏，所以不等再问一遍网站，马上把锁屏计时和到点提醒放好。
    func focusOnPage(_ session: Reply) {
        Task {
            await today.took(session)
            await show()
        }
        changedOnPage()
    }

    func focus(_ action: Today.FocusAction, session: String, version: Int, epoch: Int) async {
        await today.focus(action, session: session, version: version, epoch: epoch)
        await show()
    }

    /// 切走时：趁还有几秒，把小组件换成最新的。
    func leave() {
        let time = BackgroundTime("刷新小组件")
        // 网页刚改过、还没来得及问的，不管上次刷新有多近，都要问。
        let changed = waiting != nil
        waiting?.cancel()
        waiting = nil
        Task {
            await today.refresh(ifOlderThan: changed ? 0 : 10)
            await show()
            time.giveBack()
        }
    }

    /// 照手机里现在存着的那份，把小组件、锁屏计时和到点提醒都换一遍。
    /// 一次一次地来：两次挤在一起，会给同一次专注放两个锁屏计时。
    func show() async {
        let mine = Task { [showing] in
            await showing?.value
            await update()
        }
        showing = mine
        await mine.value
    }

    private func update() async {
        let state = await today.state
        // 重启后还没解锁过，什么都读不到：先别动锁屏上的东西。
        guard state != .notYet else { return }
        WidgetCenter.shared.reloadAllTimelines()
        guard case .ready(let content, let epoch) = state, let session = content.focus else {
            await Self.end(except: nil, atOnce: state == .signedOut)
            return hush(delivered: state == .signedOut)
        }
        await Self.end(except: session.id, epoch)
        // 每次专注只放一次，人划掉了就不再冒出来。App 在后台时系统不让放，等回到前台再放。
        let fresh = content.activityFor != session.id
        let shown = await Self.update(session)
        if !shown, fresh, Self.start(session, epoch) { await today.gaveActivity(session.id) }
        await remind(session, fresh: fresh)
    }

    // MARK: 锁屏计时

    // 这几个不放在主线程上：系统给的计时对象不能跨线程传，取出来当场用完。

    nonisolated private static func content(_ session: FocusSession, done: Bool = false) -> ActivityContent<FocusActivity.ContentState> {
        // 到点换成“时间到了”。两小时没核对过的也标出来：别的设备可能早结束了。
        let unsure = session.asOf.addingTimeInterval(7200)
        return ActivityContent(state: FocusActivity.ContentState(session: session, done: done), staleDate: done ? nil : min(session.end ?? unsure, unsure), relevanceScore: 50)
    }

    nonisolated private static func update(_ session: FocusSession) async -> Bool {
        var found = false
        for activity in Activity<FocusActivity>.activities where activity.attributes.id == session.id && isOn(activity) {
            await activity.update(content(session))
            found = true
        }
        return found
    }

    nonisolated private static func start(_ session: FocusSession, _ epoch: Int) -> Bool {
        // 主人可能关了“实时活动”，那就没有，不影响别的。
        (try? Activity.request(attributes: FocusActivity(id: session.id, epoch: epoch), content: content(session), pushType: nil)) != nil
    }

    nonisolated private static func isOn(_ activity: Activity<FocusActivity>) -> Bool { activity.activityState == .active || activity.activityState == .stale }

    /// 上一次登录时放的也收走：按钮上带着那次的登录次序，点了没用。
    nonisolated private static func end(except id: String?, _ epoch: Int = 0, atOnce: Bool = false) async {
        for activity in Activity<FocusActivity>.activities where activity.attributes.id != id || activity.attributes.epoch != epoch {
            let last = activity.content.state.session
            // 正常到点的留一刻钟给人看见。提前结束的、退出登录的，马上收走。
            if atOnce || id != nil || !last.isOver(at: .now) { await activity.end(nil, dismissalPolicy: .immediate) }
            else if isOn(activity) { await activity.end(content(last, done: true), dismissalPolicy: .after(Date.now.addingTimeInterval(900))) }
        }
    }

    // MARK: 到点提醒

    private func remind(_ session: FocusSession, fresh: Bool) async {
        let center = UNUserNotificationCenter.current()
        if fresh { center.removeDeliveredNotifications(withIdentifiers: [Self.alarm]) }
        guard let end = session.end, let planned = session.planned, end > .now else { return center.removePendingNotificationRequests(withIdentifiers: [Self.alarm]) }
        if UIApplication.shared.applicationState == .active { await reminders.ask() }
        let content = UNMutableNotificationContent()
        content.title = "专注结束 · " + session.title
        content.body = "本次 \(max(1, planned / 60)) 分钟"
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        // 同一个编号，后来的替换先前的：暂停再继续，时间就跟着往后挪。
        try? await center.add(UNNotificationRequest(identifier: Self.alarm, content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, end.timeIntervalSinceNow), repeats: false)))
    }

    private func hush(delivered: Bool) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.alarm])
        if delivered { center.removeDeliveredNotifications(withIdentifiers: [Self.alarm]) }
    }
}
