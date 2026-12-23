import Foundation

/// 网站按北京时间切日，手机走到哪个时区都一样。
enum Beijing {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return calendar
    }()

    static func day(_ date: Date) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year!, day.month!, day.day!)
    }

    static func hour(_ date: Date) -> Int { calendar.component(.hour, from: date) }

    static func clock(_ date: Date) -> String {
        let time = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", time.hour!, time.minute!)
    }

    static func midnight(after date: Date) -> Date { calendar.startOfDay(for: date).addingTimeInterval(86_400) }
}
