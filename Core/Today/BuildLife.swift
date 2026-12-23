import Foundation

/// TestFlight 的每一版只能用 90 天，到期就打不开。云端每五六周自动换一版，这里是最后一道提醒：万一没换成，主人还来得及。
struct BuildLife: Equatable, Sendable {
    let built: Date

    /// built 是打包时写进来的时间。测试版没有写，那就什么都不提醒。
    init?(_ built: String) {
        guard let date = try? Date(built, strategy: .iso8601) else { return nil }
        self.built = date
    }

    /// 从打包那天算起，比苹果从上传那天算的只早不晚。
    var end: Date { built.addingTimeInterval(90 * 86_400) }

    func daysLeft(_ now: Date) -> Int { max(0, Int(end.timeIntervalSince(now) / 86_400)) }

    /// 和提醒同一天开始算：提醒说“打开看一眼，要是还提醒”，打开就真的要提醒。
    func isEnding(_ now: Date) -> Bool { daysLeft(now) <= 14 }

    /// 设置页卡片上的一句话。
    func line(_ now: Date) -> String {
        isEnding(now) ? "这一版还能用 \(daysLeft(now)) 天。去 TestFlight 里点“更新”。" : "这一版能用到 \(Beijing.day(end))，到期前会自动换成新的。"
    }

    /// 什么时候发通知：第 76 天上午十点，按手机所在地。
    func reminder(_ calendar: Calendar = .current) -> Date? {
        calendar.date(bySettingHour: 10, minute: 0, second: 0, of: built.addingTimeInterval(76 * 86_400))
    }
}
