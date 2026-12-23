import Foundation

/// 网站没接受这个请求。code 是网站给的错误码。
struct Refusal: Error, Equatable {
    let code: String
    let status: Int
    var retryAfter = 0
}

/// 网站回来的一条数据，只读。字段可能缺、可能是 null，取的时候都给个说法。
struct Reply: @unchecked Sendable {
    let fields: [String: Any]

    func text(_ name: String) -> String { fields[name] as? String ?? "" }
    func number(_ name: String) -> Int { (fields[name] as? NSNumber)?.intValue ?? 0 }
    func flag(_ name: String) -> Bool { fields[name] as? Bool ?? false }
    func isNull(_ name: String) -> Bool { fields[name] == nil || fields[name] is NSNull }
    func part(_ name: String) -> Reply? { (fields[name] as? [String: Any]).map(Reply.init) }
    func list(_ name: String) -> [Reply] { (fields[name] as? [[String: Any]] ?? []).map(Reply.init) }
}

/// 以网页里登录的那个人的身份向网站发请求。登录凭证每次现取，不另外存盘。
struct SiteClient: Sendable {
    /// 真正把请求送出去的那一步。file 不为空时，请求体就是这个文件。
    typealias Send = @Sendable (_ request: URLRequest, _ file: URL?) async throws -> (Data, HTTPURLResponse)

    /// 一次核对过的身份。只在当前这趟活里用。
    struct Pass: Sendable {
        var cookie = ""
        var csrf: String?
        var recordingScope = ""
    }

    let origin: String
    let send: Send
    /// 最多等几秒。传录音要久一点，小组件只有几秒钟可用。
    let patience: TimeInterval

    init(origin: String, patience: TimeInterval = 120, send: @escaping Send = SiteClient.network) {
        self.origin = origin.hasSuffix("/") ? String(origin.dropLast()) : origin
        self.patience = patience
        self.send = send
    }

    func call(_ method: String, _ path: String, pass: Pass, json: [String: any Sendable]? = nil, bytes: Data? = nil, file: URL? = nil,
              headers: [String: String] = [:], patience: TimeInterval? = nil) async throws -> Reply {
        var request = URLRequest(url: URL(string: origin + "/api/v1" + path)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: patience ?? self.patience)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue(pass.cookie, forHTTPHeaderField: "Cookie")
        // 网站按这个标记给手机长录音的能力：3 小时、64 段、免费转写。它说的是协议版本，不是系统。
        request.setValue("android-v1", forHTTPHeaderField: "X-Recording-Client")
        if !pass.recordingScope.isEmpty { request.setValue(pass.recordingScope, forHTTPHeaderField: "X-Recording-Owner") }
        if method != "GET" {
            guard let csrf = pass.csrf else { throw Refusal(code: "ACCOUNT", status: 403) }
            if csrf.isEmpty { request.setValue("1", forHTTPHeaderField: "X-Public-Business") }
            else { request.setValue(csrf, forHTTPHeaderField: "X-CSRF-Token") }
        }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        if let bytes { request.httpBody = bytes }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }

        let (data, response) = try await send(request, file)
        let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard (200..<300).contains(response.statusCode) else {
            let code = (body?["error"] as? [String: Any])?["code"] as? String
            // 不是好多鱼自己的回答（酒店 Wi-Fi 的登录页、代理的拦截页），等于没连上，不能当成网站拒绝。
            guard code != nil || [408, 425, 429].contains(response.statusCode) || response.statusCode >= 500 else { throw URLError(.badServerResponse) }
            throw Refusal(code: code ?? "", status: response.statusCode, retryAfter: Self.wait(response.value(forHTTPHeaderField: "Retry-After")))
        }
        guard let fields = body?["data"] as? [String: Any] else { throw URLError(.cannotParseResponse) }
        return Reply(fields: fields)
    }

    /// Retry-After 可以是秒数，也可以是一个时刻。
    static func wait(_ value: String?, now: Date = .now) -> Int {
        guard let value else { return 0 }
        if let seconds = Int(value) { return max(0, seconds) }
        let reader = DateFormatter()
        reader.locale = Locale(identifier: "en_US_POSIX")
        reader.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return reader.date(from: value).map { max(0, Int($0.timeIntervalSince(now).rounded(.up))) } ?? 0
    }

    // MARK: 网络

    static let network: Send = { request, file in
        let (data, response) = if let file { try await session.upload(for: request, fromFile: file) } else { try await session.data(for: request) }
        guard let answer = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, answer)
    }

    private static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieStorage = nil
        settings.httpShouldSetCookies = false
        settings.urlCache = nil
        settings.waitsForConnectivity = false
        settings.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: settings, delegate: StayHere(), delegateQueue: nil)
    }()

    /// 不跟着跳转走：登录凭证只能交给好多鱼。
    private final class StayHere: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
