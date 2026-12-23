import Foundation

/// 外壳只信一个网站。
enum Site {
    /// 正式版只连好多鱼。测试版（Debug）只连本机的假数据网站，没给地址时哪里也不连，碰不到正式网站。
    static let origin: URL = {
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment["HDY_TEST_ORIGIN"],
           let url = URL(string: value), url.scheme == "http", url.host() == "127.0.0.1" {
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
