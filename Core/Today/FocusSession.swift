import Foundation

/// 一次专注。几台设备共用一个，算多久以网站为准，手机上的钟只负责走字。
struct FocusSession: Codable, Hashable, Sendable {
    let id: String
    var version: Int
    var running: Bool
    var title: String
    /// 定时专注一共多少秒，不限时是 nil。
    var planned: Int?
    /// asOf 那一刻已经专注了多少秒。
    var focused: Int
    var asOf: Date

    /// 网站：不限时的最多算 24 小时。
    var limit: Int { planned ?? 86_400 }

    /// 中间没停过的话，相当于从这一刻开始的。
    var start: Date { asOf.addingTimeInterval(-Double(focused)) }

    /// 什么时候到点。暂停着的、不限时的没有。
    var end: Date? {
        guard running, let planned else { return nil }
        return start.addingTimeInterval(Double(planned))
    }

    func seconds(at now: Date) -> Int { min(limit, focused + (running ? max(0, Int(now.timeIntervalSince(asOf))) : 0)) }

    func isOver(at now: Date) -> Bool { end.map { $0 <= now } ?? false }
}

extension FocusSession {
    /// 网站给的一条。结束了的、看不懂的都当没有。
    init?(_ row: Reply?, at now: Date) {
        guard let row, ["running", "paused"].contains(row.text("status")), !row.text("id").isEmpty else { return nil }
        let names = [row.text("todo_text"), row.text("label")].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        self.init(id: row.text("id"), version: row.number("version"), running: row.text("status") == "running",
                  title: String((names.first { !$0.isEmpty } ?? "专注").prefix(60)),
                  planned: row.isNull("planned_seconds") ? nil : row.number("planned_seconds"), focused: row.number("focused_seconds"), asOf: now)
    }

    /// 和网页一样的写法：12:34，满一小时是 1:05:12。
    static func clock(_ seconds: Int) -> String {
        let minutes = seconds / 60 % 60, rest = seconds % 60
        return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    static func words(_ seconds: Int) -> String {
        let hours = seconds / 3600, minutes = seconds / 60 % 60
        return hours > 0 ? "\(hours) 小时 \(minutes) 分" : "\(minutes) 分钟"
    }
}
