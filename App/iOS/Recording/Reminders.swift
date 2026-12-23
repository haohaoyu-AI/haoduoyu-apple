import UserNotifications

/// 录音意外停了要让人知道：手机多半在口袋里。隔一分钟提醒一次，共三次。
@MainActor
final class Reminders {
    private static let ids = (1...3).map { "recording-interrupted-\($0)" }

    /// 第一次录音时问一次。不给也能录，只是停了没法提醒。
    func ask() async { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }

    func allowed() async -> Bool { await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized }

    func interrupted() {
        for (index, id) in Self.ids.enumerated() {
            send(id, "长录音已暂停", "录音中断了，点此返回按「继续」。", after: 1 + Double(index) * 60)
        }
    }

    func say(_ text: String) { send("recording-note", "好多鱼录音", text, after: 1) }

    func cancel() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: Self.ids)
        center.removeDeliveredNotifications(withIdentifiers: Self.ids)
    }

    private func send(_ id: String, _ title: String, _ text: String, after seconds: Double) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)))
    }
}
