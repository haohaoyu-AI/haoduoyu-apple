import Foundation

/// 外壳只信一个网站。
enum Site {
    /// 正式版只连好多鱼。测试版（Debug）只连这台机器上的假数据网站，没给地址时哪里也不连，碰不到正式网站。
    static let origin: URL = {
        #if DEBUG
        // 这个名字要长过 15 个字节：更短的字符串在正式版里会编进指令，云端检查用 strings 搜不到。
        let told = ProcessInfo.processInfo.environment["HDY_TEST_SITE_ORIGIN"]
        #if os(iOS)
        // 小组件单独运行，拿不到测试脚本给 App 的地址，由 App 写在共用文件夹里。
        let note = shared?.appending(path: "debug-site-origin")
        if let told, let note { try? told.write(to: note, atomically: true, encoding: .utf8) }
        let value = told ?? note.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        #else
        let value = told
        #endif
        if let value, let url = URL(string: value), let host = url.host(), host == "127.0.0.1" || host.hasSuffix(".test") { return url }
        return URL(string: "http://127.0.0.1:9/")!
        #else
        return URL(string: "https://haoduoyu.xyz/")!
        #endif
    }()

    #if os(iOS)
    static let group = "group.xyz.haoduoyu.apple"
    /// App 和小组件共用的文件夹。签名没配好时是空的。
    static var shared: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) }
    #endif

    static var home: URL { page("todos") }

    static func page(_ name: String) -> URL { origin.appending(queryItems: [URLQueryItem(name: "page", value: name)]) }

    /// 工作台只有首页这一个地址，换页都在它里面。
    static func isWorkbench(_ url: URL) -> Bool { owns(url) && ["", "/", "/index.html"].contains(url.path()) }

    static func owns(_ url: URL) -> Bool {
        url.scheme == origin.scheme && url.host() == origin.host() && url.port == origin.port
            && url.user() == nil && url.password() == nil
    }

    /// 可以交给系统浏览器、邮件或电话打开的链接。
    static func opensOutside(_ url: URL) -> Bool {
        ["https", "http", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "")
    }
}
