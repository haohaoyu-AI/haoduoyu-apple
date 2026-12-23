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
    private var waiting: Task<Void, Never>?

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
            if !Task.isCancelled { await refresh() }
        }
    }

    func focus(_ action: Today.FocusAction, session: String, version: Int, epoch: Int) async {
        await today.focus(action, session: session, version: version, epoch: epoch)
        await show()
    }

    /// 切走时：趁还有几秒，把小组件换成最新的。
    func leave() {
        let time = UIApplication.shared.beginBackgroundTask(withName: "刷新小组件")
        Task {
            await today.refresh(ifOlderThan: 10)
            await show()
            UIApplication.shared.endBackgroundTask(time)
        }
    }

    private func show() async {
        WidgetCenter.shared.reloadAllTimelines()
        let state = await today.state
        guard case .ready(let content, let epoch) = state, let session = content.focus else {
            await Self.end(except: nil, atOnce: state == .signedOut)
            return hush(delivered: state == .signedOut)
        }
        await Self.end(except: session.id)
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

    nonisolated private static func end(except id: String?, atOnce: Bool = false) async {
        for activity in Activity<FocusActivity>.activities where activity.attributes.id != id {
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
