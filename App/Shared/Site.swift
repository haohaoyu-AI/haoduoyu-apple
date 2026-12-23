import Foundation

/// 外壳只信一个网站。
enum Site {
    /// 正式版只连好多鱼。测试版（Debug）只连这台机器上的假数据网站，没给地址时哪里也不连，碰不到正式网站。
    static let origin: URL = {
        #if DEBUG
        // 这个名字要长过 15 个字节：更短的字符串在正式版里会编进指令，云端检查用 strings 搜不到。
        if let value = ProcessInfo.processInfo.environment["HDY_TEST_SITE_ORIGIN"],
           let url = URL(string: value), let host = url.host(), host == "127.0.0.1" || host.hasSuffix(".test") {
            return url
        }
        return URL(string: "http://127.0.0.1:9/")!
        #else
        return URL(string: "https://haoduoyu.xyz/")!
        #endif
    }()

    static var home: URL { origin.appending(queryItems: [URLQueryItem(name: "page", value: "todos")]) }

    static func owns(_ url: URL) -> Bool {
        url.scheme == origin.scheme && url.host() == origin.host() && url.port == origin.port
            && url.user() == nil && url.password() == nil
    }

    /// 可以交给系统浏览器、邮件或电话打开的链接。
    static func opensOutside(_ url: URL) -> Bool {
        ["https", "http", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "")
    }
}
