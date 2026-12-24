import Foundation
import UserNotifications

/// 录音意外停了要让人知道：手机多半在口袋里。
@MainActor
final class Reminders {
    private static let guardID = "recording-watchdog", silentID = "recording-silent"
    /// 马上一次，之后隔 3、10、30 分钟。一个长电话不会把提醒都用光。
    private static let waits = [1.0, 180, 600, 1800]
    private static let ids = waits.indices.map { "recording-interrupted-\($0)" }
    private static let stopped = ("长录音已暂停", "录音中断了，点此返回按「继续」。")

    /// 第一次录音、开始定时专注时问，系统的弹框只出一次。不给也能用，只是录音停了、专注到点了没法提醒。
    func ask() async {
        #if DEBUG
        // 云端的模拟器里没人点这个弹框，它会一直盖在屏幕上，App 到不了前台，网页就不去打开。
        // 走查每次打开 App 都带 -asked-notices YES（check.mjs 的 launch），带了就不问。
        if ProcessInfo.processInfo.arguments.contains("-asked-notices") { return }
        #endif
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func allowed() async -> Bool { await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized }

    func interrupted() {
        for (id, wait) in zip(Self.ids, Self.waits) { send(id, Self.stopped.0, Self.stopped.1, after: wait) }
    }

    /// 录着的时候每分钟叫一次，把两分半后的提醒往后推。App 被系统杀了、卡死了，没人来推，它就会响。
    func keepGuard() { send(Self.guardID, Self.stopped.0, Self.stopped.1, after: 150) }

    func silent() { send(Self.silentID, "麦克风没有收到声音", "录音还在继续，但可能没录到。点此返回检查。", after: 1) }

    func heardAgain() { remove([Self.silentID]) }

    func say(_ text: String) { send("recording-note", "好多鱼录音", text, after: 1) }

    func cancel() { remove(Self.ids + [Self.guardID, Self.silentID]) }

    /// TestFlight 的一版快到期时提醒一次。每次打开都重新排，换了新版日子就跟着往后挪。
    func beforeTheEnd(_ date: Date?) {
        guard let wait = date?.timeIntervalSinceNow, wait > 0 else { return }
        send("app-expiry", "好多鱼这一版快到期了", "打开好多鱼看一眼。要是还提醒，就去 TestFlight 里点“更新”。", after: wait)
    }

    private func remove(_ ids: [String]) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    private func send(_ id: String, _ title: String, _ text: String, after seconds: Double) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)))
    }
}
