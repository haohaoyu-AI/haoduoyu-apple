import Foundation

/// 可以拨的钟。
final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date) { self.value = value }
    var now: Date {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// 放在内存里的钥匙串。
final class FakeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var login: SiteLogin?
    private var closed = false
    var locked: Bool {
        get { lock.withLock { closed } }
        set { lock.withLock { closed = newValue } }
    }
    var box: LoginBox {
        LoginBox(read: { [self] in lock.withLock { closed ? .notYet : login.map(LoginBox.Found.login) ?? .nothing } },
                 write: { [self] new in lock.withLock { login = new } }, clear: { [self] in lock.withLock { login = nil } })
    }
}

/// 照着网站的规矩回话的假网站，只管小组件用到的几个接口。
final class FakeToday: @unchecked Sendable {
    struct Todo { let id: String; var text: String, version = 1, completed = false, note = "", tag = "" }
    struct Focus {
        let id: String
        var status: String, planned: Int?, focused: Int, version: Int
        var endAt: String? = nil
    }

    static let token = String(repeating: "1", count: 64)

    private let lock = NSRecursiveLock()
    var todos = [Todo(id: "a", text: "整理选题", note: "2/5 次 · 先列标题", tag: "工作"), Todo(id: "b", text: "给相机充电", tag: "生活"), Todo(id: "c", text: "去取快递")]
    var focus: Focus?
    var owner = String(repeating: "a", count: 64)
    var offline = false
    var signedOut = false
    /// 这种方法的下一次请求照办，但回答丢掉。
    var loseAnswerOnce = ""
    var beforeAnswer: ((String) -> Void)?
    /// 收到的每一个：方法 路径 状态码。
    var log: [String] = []
    private(set) var requests: [URLRequest] = []

    var send: SiteClient.Send { { [self] request, _ in try lock.withLock { try answer(request) } } }

    private func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        if offline { throw URLError(.notConnectedToInternet) }
        requests.append(request)
        let method = request.httpMethod!, url = request.url!, path = url.path.replacingOccurrences(of: "/api/v1", with: "")
        let input = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let (status, body) = signedOut ? (401, "LOGIN_REQUIRED" as Any) : handle(method, path, input)
        log.append("\(method) \(path) \(status)")
        beforeAnswer?(path)
        if loseAnswerOnce == method {
            loseAnswerOnce = ""
            throw URLError(.networkConnectionLost)
        }
        let whole: [String: Any] = status == 200 ? ["data": body] : ["error": ["code": body, "message": ""]]
        return (try JSONSerialization.data(withJSONObject: whole), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    private func handle(_ method: String, _ path: String, _ input: [String: Any]) -> (Int, Any) {
        let parts = path.split(separator: "/").map(String.init)
        switch (method, parts[0]) {
        case ("GET", "auth"): return (200, ["login": true, "recordingScope": owner])
        case ("POST", "todo-carry"): return (200, ["date": "2026-12-23", "carried": [Any]()])
        case ("GET", "todos"): return (200, ["date": "2026-12-23", "items": todos.map(show)])
        case ("POST", "todos"):
            let id = input["id"] as! String
            if !todos.contains(where: { $0.id == id }) { todos.append(Todo(id: id, text: input["text"] as! String)) }
            return (200, show(todos.first { $0.id == id }!))
        case ("PATCH", "todos"):
            guard let index = todos.firstIndex(where: { $0.id == parts[1] }) else { return (404, "NOT_FOUND") }
            guard input["version"] as? Int == todos[index].version else { return (409, "VERSION_CONFLICT") }
            todos[index].version += 1
            todos[index].completed = true
            return (200, show(todos[index]))
        case ("GET", "todo-tags"): return (200, ["tags": Dictionary(uniqueKeysWithValues: todos.filter { !$0.tag.isEmpty }.map { ($0.id, $0.tag) })])
        case ("GET", "widget-settings"): return (200, ["tags": ["全部", "工作", "生活", "读书"]])
        case ("GET", "focus") where parts[1] == "current":
            var open: Any = NSNull()
            if let focus, focus.status != "finished" { open = show(focus) }
            return (200, ["session": open, "today": ["date": "2026-12-23", "total_seconds": 2760] as [String: Any]])
        case ("GET", "focus"): return focus?.id == parts[2] ? (200, show(focus!)) : (404, "NOT_FOUND")
        case ("POST", "focus") where parts.count == 2:
            guard focus == nil || focus?.status == "finished" else { return (409, "FOCUS_ACTIVE") }
            focus = Focus(id: input["id"] as! String, status: "running", planned: nil, focused: 0, version: 1)
            return (200, show(focus!))
        case ("POST", "focus"):
            guard focus?.id == parts[2] else { return (404, "NOT_FOUND") }
            guard focus?.version == input["version"] as? Int, focus?.status != "finished" else { return (409, "VERSION_CONFLICT") }
            focus?.version += 1
            focus?.status = ["pause": "paused", "resume": "running", "finish": "finished"][parts[3]]!
            focus?.endAt = input["end_at"] as? String
            return (200, show(focus!))
        default: return (404, "NOT_FOUND")
        }
    }

    private func show(_ row: Todo) -> [String: Any] {
        ["id": row.id, "text": row.text, "version": row.version, "completed": row.completed, "deleted_at": NSNull(), "note": row.note]
    }

    private func show(_ row: Focus) -> [String: Any] {
        ["id": row.id, "status": row.status, "version": row.version, "planned_seconds": row.planned.map { $0 as Any } ?? NSNull(),
         "focused_seconds": row.focused, "todo_text": "写稿", "label": NSNull()]
    }
}
