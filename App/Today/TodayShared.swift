import ActivityKit
import Foundation

extension Today {
    /// 这个进程里的那一个。App 和小组件各有一个，用的是同一个文件夹、同一份登录。
    static let shared: Today = {
        let folder = (Site.shared ?? .applicationSupportDirectory).appending(path: "today", directoryHint: .isDirectory)
        let site = SiteClient(origin: Site.origin.absoluteString, patience: 8)
        #if WIDGET_EXTENSION
        let limit = 15.0
        #else
        let limit = 25.0
        #endif
        return Today(files: TodayFiles(folder: folder), box: .keychain(group: Site.group, account: site.origin), site: site, limit: limit)
    }()
}

/// 小组件和锁屏计时上点一下，要打开 App 的哪里。
enum Route: String, Sendable {
    case todos, add, focus, notes, record

    var url: URL { URL(string: "haoduoyu-app://" + rawValue)! }
    init?(_ url: URL) {
        guard url.scheme == "haoduoyu-app", let route = url.host().flatMap(Route.init(rawValue:)) else { return nil }
        self = route
    }
}

/// 锁屏和灵动岛上的专注计时。
struct FocusActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var session: FocusSession
        /// 结束了，留在锁屏上给人看一眼的样子。
        var done = false
    }

    let id: String
    let epoch: Int
}

/// 锁屏和灵动岛上的录音计时。
struct RecordingActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var recording: Bool
        /// asOf 那一刻已经录了多少秒。
        var elapsed: Int
        var asOf: Date
        /// 意外停下的原因。
        var note = ""
    }

    let id: String
}
