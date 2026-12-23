import Foundation

/// 照着网站的规矩回话的假网站，只管录音用到的几个接口。
final class FakeSite: @unchecked Sendable {
    struct Segment { let seq: Int, start: Int, duration: Int, sha: String, bytes: Int }
    struct Row {
        let id: String, mode: String, lecture: Bool, title: String, startedAt: Int
        var version = 1, deletedAt = 0, status = "recording", error = ""
        var segments: [Segment] = []
        var archived = false
        /// 先放好的小块，按“段/块”记。
        var blocks: [String: Data] = [:]
    }

    static let origin = "https://haoduoyu.test"
    static let scope = String(repeating: "a", count: 64)
    static let owner = Uploader.owner(origin: origin, account: "public-business", recordingScope: scope, grant: "grant-1")

    private let lock = NSLock()
    private(set) var log: [String] = []
    private(set) var seen: [URLRequest] = []
    var rows: [String: Row] = [:]
    var signedIn = true
    var scope = FakeSite.scope
    /// 对“方法 路径”先问一句要不要捣乱：给出状态码、错误码和 Retry-After。
    var trouble: (String) -> (Int, String, String?)? = { _ in nil }
    /// 没连到网站，连到了酒店 Wi-Fi 的登录页。
    var hotel = false
    /// 网站暂时关了手机长录音。
    var paused = false
    /// 办成了，但回执丢了。
    var losesReplyOnce: Set<String> = []
    var before: (String) -> Void = { _ in }

    func answer(_ request: URLRequest, _ file: URL?) throws -> (Data, HTTPURLResponse) {
        let what = request.httpMethod! + " " + request.url!.path.replacingOccurrences(of: "/api/v1", with: "")
        before(what)
        lock.lock()
        defer { lock.unlock() }
        log.append(what)
        seen.append(request)
        func reply(_ status: Int, _ body: [String: Any], _ headers: [String: String] = [:]) throws -> (Data, HTTPURLResponse) {
            if status == 200, losesReplyOnce.remove(what) != nil { throw URLError(.networkConnectionLost) }
            return (try JSONSerialization.data(withJSONObject: body), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
        func refuse(_ status: Int, _ code: String, _ after: String? = nil) throws -> (Data, HTTPURLResponse) {
            try reply(status, ["error": ["code": code, "message": ""]], after.map { ["Retry-After": $0] } ?? [:])
        }
        if hotel { return (Data("<html>请先登录 Wi-Fi</html>".utf8), HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!) }
        if let (status, code, after) = trouble(what) { return try refuse(status, code, after) }
        guard request.value(forHTTPHeaderField: "Origin") == Self.origin, request.value(forHTTPHeaderField: "Cookie") == "matrix_session=ok", signedIn else {
            return try refuse(401, "LOGIN_REQUIRED")
        }
        if what == "GET /auth/me" { return try reply(200, ["data": ["id": "public-business", "publicBusiness": true, "login": true, "recordingScope": scope]]) }
        if what == "GET /recordings/enabled" {
            if paused { return try reply(200, ["data": ["enabled": true, "lecture": NSNull()]]) }
            return try reply(200, ["data": ["enabled": true, "lecture": ["max_ms": 10_800_000, "max_files": 64, "public": true, "scope": "grant-1"]]])
        }
        guard request.value(forHTTPHeaderField: "X-Recording-Owner") == scope else { return try refuse(403, "RECORDING_OWNER_CHANGED") }
        if request.httpMethod != "GET", request.value(forHTTPHeaderField: "X-Public-Business") != "1" { return try refuse(403, "CSRF") }
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        if what == "POST /recordings" {
            let id = body["id"] as! String
            if rows[id] != nil { return try refuse(409, "DUPLICATE") }
            rows[id] = Row(id: id, mode: body["mode"] as! String, lecture: body["native_lecture"] as! Bool, title: body["title"] as! String, startedAt: body["started_at"] as! Int)
            return try reply(200, ["data": show(rows[id]!)])
        }
        let path = request.url!.path.components(separatedBy: "/").dropFirst(4)
        guard let id = path.first, var row = rows[id] else { return try refuse(404, "NOT_FOUND") }
        defer { rows[id] = row }
        switch (request.httpMethod!, path.dropFirst().first ?? "") {
        case ("GET", ""): break
        case ("DELETE", ""):
            guard body["version"] as? Int == row.version else { return try refuse(409, "VERSION_CONFLICT") }
            row.deletedAt = 99
            row.version += 1
        case ("PUT", "segments") where path.contains("parts"):
            row.blocks[Array(path)[2] + "/" + path.last!] = request.httpBody!
            return try reply(200, ["data": ["stored": true]])
        case ("PUT", "segments"):
            let number = Int(path.last!)!, bytes = try Data(contentsOf: file!)
            let count = (bytes.count + 65_535) / 65_536, whole = (0..<count).reduce(into: Data()) { $0 += row.blocks["\(number)/\($1)"] ?? Data() }
            guard request.value(forHTTPHeaderField: "X-Audio-Staged") == (count > 1 ? "1" : nil), count == 1 || whole == bytes else { return try refuse(409, "AUDIO_INCOMPLETE") }
            func header(_ name: String) -> Int { Int(request.value(forHTTPHeaderField: name) ?? "") ?? -1 }
            let sha = request.value(forHTTPHeaderField: "X-Audio-Sha256") ?? ""
            guard request.value(forHTTPHeaderField: "Content-Type") == "audio/mp4", bytes.count == header("X-Audio-Bytes"), TakeStore.sha(bytes) == sha else {
                return try refuse(400, "INVALID_AUDIO_PART")
            }
            if let known = row.segments.first(where: { $0.seq == number }) {
                if known.sha != sha { return try refuse(409, "SEGMENT_CONFLICT") }
            } else {
                let end = row.segments.last.map { $0.start + $0.duration } ?? 0
                guard number == row.segments.count + 1, header("X-Segment-Start-Ms") == end else { return try refuse(409, "AUDIO_INCOMPLETE") }
                row.segments.append(Segment(seq: number, start: end, duration: header("X-Segment-Duration-Ms"), sha: sha, bytes: bytes.count))
            }
        case ("POST", "finish"):
            guard request.value(forHTTPHeaderField: "X-Recording-Files") == String(row.segments.count) else { return try refuse(409, "AUDIO_INCOMPLETE") }
            row.status = request.value(forHTTPHeaderField: "Prefer") == "respond-async" && row.lecture ? "organizing" : "done"
        case ("POST", "retry"): row.status = "done"
        default: return try refuse(404, "NOT_FOUND")
        }
        return try reply(200, ["data": show(row)])
    }

    private func show(_ row: Row) -> [String: Any] {
        ["id": row.id, "source": "app", "mode": row.mode, "title": row.title, "started_at": row.startedAt, "version": row.version,
         "deleted_at": row.deletedAt > 0 ? row.deletedAt : NSNull(), "status": row.status, "status_label": row.status == "done" ? "已转成文字" : "", "error": row.error,
         "confirmation": NSNull(), "segment_count": row.segments.count, "duration_ms": row.segments.reduce(0) { $0 + $1.duration },
         "audio_store": row.archived ? "drive" : "buffer", "drive_state": row.archived ? "done" : NSNull(), "drive_path": row.archived ? "录音/2026" : NSNull(),
         "segments": row.segments.map { ["seq": $0.seq, "start_ms": $0.start, "duration_ms": $0.duration, "status": "done"] as [String: Any] }]
    }
}
