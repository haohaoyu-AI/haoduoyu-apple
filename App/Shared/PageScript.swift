import WebKit

/// 随 App 带着、注入网页的脚本。写成 {NAME} 的地方填进 JSON，网页里拿到的就是现成的值。
@MainActor
enum PageScript {
    static func load(_ name: String, _ values: [String: any Encodable] = [:]) -> WKUserScript {
        guard let file = Bundle.main.url(forResource: name, withExtension: "js"), var text = try? String(contentsOf: file, encoding: .utf8) else {
            fatalError("缺少 \(name).js")
        }
        var all = values
        all["ORIGIN"] = SiteClient(origin: Site.origin.absoluteString).origin
        for (key, value) in all { text = text.replacingOccurrences(of: "{\(key)}", with: json(value)) }
        return WKUserScript(source: text, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    private static func json(_ value: any Encodable) -> String {
        (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }
}

/// 设置页里 App 自己的小卡片，由 shell.js 放进网站留好的位置。
struct PageCard: Codable {
    struct Row: Codable {
        let kind: String
        let id: String
        let text: String
    }

    let slot: String
    let id: String
    let title: String
    let rows: [Row]
}
